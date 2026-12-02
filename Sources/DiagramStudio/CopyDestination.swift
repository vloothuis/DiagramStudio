import AppKit
import DiagramStudioCore

/// Where the user pastes a copy: Edit > Copy for <destination> writes what
/// that place takes. See docs/copy-destination-design.md.
enum CopyDestination: String, CaseIterable, Identifiable {
    case github, slack, confluence, png, svg

    var id: String { rawValue }

    var title: String {
        switch self {
        case .github: String(localized: "GitHub")
        case .slack: String(localized: "Slack")
        case .confluence: String(localized: "Confluence")
        case .png: String(localized: "PNG Image")
        case .svg: String(localized: "SVG")
        }
    }

    var copyTitle: String { String(localized: "Copy for \(title)") }

    var symbol: String {
        switch self {
        case .github: "chevron.left.forwardslash.chevron.right"
        case .slack: "bubble.left.and.bubble.right"
        case .confluence: "doc.richtext"
        case .png: "photo"
        case .svg: "square.on.circle"
        }
    }

    /// Whether the destination shows a diagram of this renderer from its
    /// source. GitHub renders Mermaid fences but not PlantUML.
    func rendersSource(of renderer: String) -> Bool {
        self == .github && renderer == "mermaid"
    }
}

/// Remembers the destination of each saved document, by its path, and the
/// destination that was picked last, for untitled documents.
struct CopyDestinationStore {
    static let pathsKey = "copyDestinations"
    static let lastKey = "copyDestinationLast"
    /// The most paths the store keeps; the oldest go first.
    static let limit = 200
    var defaults: UserDefaults = .standard

    func destination(for url: URL?) -> CopyDestination {
        if let url, let stored = entries.first(where: { $0.first == url.standardizedFileURL.path }),
           stored.count == 2, let destination = CopyDestination(rawValue: stored[1]) { return destination }
        return defaults.string(forKey: Self.lastKey).flatMap(CopyDestination.init) ?? .github
    }

    func remember(_ destination: CopyDestination, for url: URL?) {
        defaults.set(destination.rawValue, forKey: Self.lastKey)
        guard let url else { return }
        let path = url.standardizedFileURL.path
        var list = entries.filter { $0.first != path }
        list.append([path, destination.rawValue])
        defaults.set(Array(list.suffix(Self.limit)), forKey: Self.pathsKey)
    }

    /// Pairs of path and destination, oldest first.
    private var entries: [[String]] { defaults.array(forKey: Self.pathsKey) as? [[String]] ?? [] }
}

/// What to copy: a diagram file or a selected diagram, or Markdown text.
enum CopyForDestinationContent {
    case diagram(DiagramSource)
    /// Markdown, with the folder its images and includes are read from.
    case markdown(String, folder: URL?)
}

enum CopyForDestinationError: LocalizedError {
    case nothingToCopy
    case needsDiagram(CopyDestination)

    var errorDescription: String? {
        switch self {
        case .nothingToCopy: String(localized: "There is nothing to copy.")
        case .needsDiagram(let destination): String(localized: "Select a diagram to copy it for \(destination.title).")
        }
    }
}

/// Builds the pasteboard item for a destination.
enum CopyForDestination {
    static let htmlType = NSPasteboard.PasteboardType.html

    static func item(for content: CopyForDestinationContent, destination: CopyDestination, registry: RendererRegistry) async throws -> NSPasteboardItem {
        switch (destination, content) {
        case (.github, .diagram(let diagram)):
            return textItem(GitHubMarkdown.convert("```\(diagram.renderer)\n\(diagram.source)\n```\n"))
        case (.github, .markdown(let markdown, _)):
            return textItem(GitHubMarkdown.convert(markdown))
        case (.slack, .diagram(let diagram)), (.png, .diagram(let diagram)):
            return try await DiagramClipboard.item(for: diagram, as: .png, renderer: renderer(for: diagram.renderer, in: registry))
        case (.svg, .diagram(let diagram)):
            return try await DiagramClipboard.item(for: diagram, as: .svg, renderer: renderer(for: diagram.renderer, in: registry))
        case (.png, .markdown), (.svg, .markdown):
            throw CopyForDestinationError.needsDiagram(destination)
        case (.confluence, .diagram(let diagram)):
            let item = NSPasteboardItem()
            let png = try await png(for: diagram, registry: registry)
            item.setString(imageTag(png, alt: String(localized: "Diagram")), forType: htmlType)
            item.setString(diagram.source, forType: .string)
            return item
        case (.slack, .markdown(let markdown, let folder)), (.confluence, .markdown(let markdown, let folder)):
            let body = try await DocumentHTML.body(markdown: markdown, policy: ExportImagePolicy(baseDirectory: folder)) { block in
                guard let diagram = DiagramSource(block.code, renderer: block.renderer, folder: folder) else { return .text("") }
                do { return .figure(imageTag(try await png(for: diagram, registry: registry), alt: String(localized: "Diagram \(block.id + 1)"))) }
                catch {
                    let message = error.localizedDescription.replacingOccurrences(of: "\n", with: " ")
                    return .text(String(localized: "Diagram \(block.id + 1) could not be rendered: \(message)"))
                }
            }
            let item = NSPasteboardItem()
            item.setString("<meta charset=\"utf-8\">" + body, forType: htmlType)
            item.setString(markdown, forType: .string)
            return item
        }
    }

    private static func textItem(_ text: String) -> NSPasteboardItem {
        let item = NSPasteboardItem()
        item.setString(text, forType: .string)
        return item
    }

    private static func renderer(for id: String, in registry: RendererRegistry) throws -> any DiagramRenderer {
        guard let renderer = registry.renderer(for: id) else {
            throw RendererError.renderFailed(String(localized: "The \(id) renderer is not available."))
        }
        return renderer
    }

    /// The light PNG at two pixels per point, as Copy Image makes it.
    private static func png(for diagram: DiagramSource, registry: RendererRegistry) async throws -> Data {
        try await DiagramClipboard.imageData(for: diagram, renderer: renderer(for: diagram.renderer, in: registry)).png
    }

    /// An image with the PNG as a data URL, at its size in points.
    static func imageTag(_ png: Data, alt: String) -> String {
        let width = DocumentExporter.pngWidth(png).map { " width=\"\(Int((Double($0) / DiagramClipboard.imageScale).rounded()))\"" } ?? ""
        return "<img src=\"data:image/png;base64,\(png.base64EncodedString())\" alt=\"\(DocumentHTML.escaped(alt))\"\(width)>"
    }
}

/// Markdown for GitHub. GitHub renders Mermaid fences, so they stay. It
/// does not render PlantUML and drops `data:` images, so each PlantUML fence
/// becomes a note with the source in a collapsed `<details>` block.
enum GitHubMarkdown {
    static func convert(_ markdown: String) -> String {
        let text = markdown as NSString
        var result = text
        for block in MarkdownDiagramParser().parse(markdown).reversed() where !CopyDestination.github.rendersSource(of: block.renderer) {
            let original = text.substring(with: block.blockRange)
            let indent = String(original.prefix { $0 == " " || $0 == "\t" })
            result = result.replacingCharacters(in: block.blockRange, with: note(for: block.code, indent: indent)) as NSString
        }
        return result as String
    }

    /// The note and the source. The fence is longer than any run of
    /// backticks in the source, so the source cannot end it.
    static func note(for source: String, indent: String = "") -> String {
        let longest = source.split(whereSeparator: { $0 != "`" }).map(\.count).max() ?? 0
        let fence = String(repeating: "`", count: max(3, longest + 1))
        let lines = [
            "> [!NOTE]",
            "> " + String(localized: "GitHub does not render PlantUML. To show this diagram, paste its image with Copy for PNG Image."),
            "",
            "<details>",
            "<summary>" + String(localized: "PlantUML source") + "</summary>",
            "",
            "\(fence)plantuml",
        ] + source.components(separatedBy: "\n") + [fence, "", "</details>"]
        return lines.map { $0.isEmpty ? $0 : indent + $0 }.joined(separator: "\n")
    }
}
