import AppKit
import DiagramStudioCore
import UniformTypeIdentifiers

/// The data that a dragged diagram carries: the same light PNG, PDF and TIFF
/// as Copy Image, and the light SVG when other apps can draw it.
struct DiagramDragContents {
    let png: Data
    let pdf: Data
    let tiff: Data
    let svg: Data?
}

extension DiagramClipboard {
    /// Renders the data for a drag. The SVG is left out when it has HTML
    /// labels, which Mermaid writes in `<foreignObject>`, because many apps
    /// draw those labels without their text.
    static func dragContents(for diagram: DiagramSource, renderer: any DiagramRenderer) async throws -> DiagramDragContents {
        let image = try await imageData(for: diagram, renderer: renderer)
        let svg = try? await renderer.render(diagram.source, appearance: .light, folder: diagram.folder)
        return DiagramDragContents(png: image.png, pdf: image.pdf, tiff: image.tiff,
                                   svg: svg.flatMap { $0.contains("<foreignObject") ? nil : Data($0.utf8) })
    }
}

/// A diagram that a drag can carry out of the app. It starts to render when
/// the user presses the diagram, so the data is usually ready when the drag
/// starts. Renders are cached, so this is quick for a diagram on screen.
@MainActor
final class DiagramDrag {
    let diagram: DiagramSource
    /// The file name without its extension.
    let fileName: String
    /// The rendered data, once the render has finished.
    private(set) var contents: DiagramDragContents?
    /// Whether the render failed, so a new press tries again.
    private var failed = false
    private let render: Task<DiagramDragContents, Error>

    init?(_ diagram: DiagramSource, fileName: String, registry: RendererRegistry) {
        guard let renderer = registry.renderer(for: diagram.renderer) else { return nil }
        self.diagram = diagram
        self.fileName = fileName
        let render = Task { try await DiagramClipboard.dragContents(for: diagram, renderer: renderer) }
        self.render = render
        Task { [weak self] in
            let contents = try? await render.value
            self?.contents = contents
            self?.failed = contents == nil
        }
    }

    /// A drag of the diagram. It reuses `current` when that has the same
    /// diagram and name and has not failed, so pressing the diagram again
    /// does not render again.
    static func make(_ diagram: DiagramSource?, fileName: String, registry: RendererRegistry, reusing current: DiagramDrag?) -> DiagramDrag? {
        guard let diagram else { return nil }
        if let current, current.diagram == diagram, current.fileName == fileName, !current.failed { return current }
        return DiagramDrag(diagram, fileName: fileName, registry: registry)
    }

    /// The pasteboard writer for a drag that starts now. Before the render
    /// has finished it offers only the file, which it writes when the
    /// render is done.
    func writer() -> DiagramDragWriter {
        DiagramDragWriter(fileName: fileName, contents: contents, pending: render)
    }

    /// Waits until the render has finished. Used by tests and the debug server.
    func waitForRender() async {
        contents = try? await render.value
        failed = contents == nil
    }
}

/// Writes a dragged diagram to the drag pasteboard. Apps read the type they
/// prefer, and some take the first type they can read, so the types come in
/// this order: the PNG at two pixels per point, the PDF, which keeps the
/// diagram as vectors for Keynote and Pages, and the TIFF, as Copy Image
/// writes them. A file promise follows, so Finder and Mail get a PNG file
/// with the diagram's name. The SVG comes last, for apps that prefer it.
///
/// A private type marks the drag, so the app's own web views do not take
/// the diagram as an image.
final class DiagramDragWriter: NSFilePromiseProvider, NSFilePromiseProviderDelegate {
    static let markerType = NSPasteboard.PasteboardType("com.adaptiveconstant.diagramstudio.diagram-drag")

    let fileName: String
    let contents: DiagramDragContents?
    private let pending: Task<DiagramDragContents, Error>

    init(fileName: String, contents: DiagramDragContents?, pending: Task<DiagramDragContents, Error>) {
        self.fileName = fileName
        self.contents = contents
        self.pending = pending
        super.init()
        fileType = UTType.png.identifier
        delegate = self
    }

    override func writableTypes(for pasteboard: NSPasteboard) -> [NSPasteboard.PasteboardType] {
        var types: [NSPasteboard.PasteboardType] = []
        if contents != nil { types += [.png, .pdf, .tiff] }
        types += super.writableTypes(for: pasteboard)
        if contents?.svg != nil { types.append(DiagramClipboard.svgType) }
        return types + [Self.markerType]
    }

    override func writingOptions(forType type: NSPasteboard.PasteboardType, pasteboard: NSPasteboard) -> NSPasteboard.WritingOptions {
        switch type {
        case .png, .pdf, .tiff, DiagramClipboard.svgType, Self.markerType: return []
        default: return super.writingOptions(forType: type, pasteboard: pasteboard)
        }
    }

    override func pasteboardPropertyList(forType type: NSPasteboard.PasteboardType) -> Any? {
        switch type {
        case .png: return contents?.png
        case .pdf: return contents?.pdf
        case .tiff: return contents?.tiff
        case DiagramClipboard.svgType: return contents?.svg
        case Self.markerType: return Data()
        default: return super.pasteboardPropertyList(forType: type)
        }
    }

    func filePromiseProvider(_ provider: NSFilePromiseProvider, fileNameForType fileType: String) -> String {
        fileName + ".png"
    }

    func filePromiseProvider(_ provider: NSFilePromiseProvider, writePromiseTo url: URL, completionHandler: @escaping (Error?) -> Void) {
        if let contents {
            do { try contents.png.write(to: url, options: .atomic); completionHandler(nil) } catch { completionHandler(error) }
            return
        }
        // The drag started before the render finished.
        Task { [pending] in
            do {
                try await pending.value.png.write(to: url, options: .atomic)
                completionHandler(nil)
            } catch { completionHandler(error) }
        }
    }
}

/// Names the file that a dragged diagram becomes in Finder.
enum DiagramDragName {
    /// A diagram file is named after the document, or after its title while
    /// it is untitled.
    static func forFile(_ diagram: DiagramSource, fileURL: URL?) -> String {
        clean(fileURL?.deletingPathExtension().lastPathComponent) ?? clean(title(of: diagram)) ?? String(localized: "Diagram")
    }

    /// A diagram in a Markdown document is named after its title, or after
    /// the document and its number, as the outline counts it.
    static func forMarkdownDiagram(_ diagram: DiagramSource, index: Int, fileURL: URL?) -> String {
        if let title = clean(title(of: diagram)) { return title }
        let number = String(localized: "Diagram \(index + 1)")
        return clean(fileURL?.deletingPathExtension().lastPathComponent).map { "\($0) \(number)" } ?? number
    }

    private static func title(of diagram: DiagramSource) -> String? {
        diagram.renderer == "mermaid" ? MarkdownOutlineParser.mermaidTitle(in: diagram.source) : MarkdownOutlineParser.diagramTitle(in: diagram.source)
    }

    /// A name that Finder accepts: no slashes, colons or control characters,
    /// no leading dot, and at most 100 characters.
    static func clean(_ name: String?) -> String? {
        guard let name else { return nil }
        var cleaned = String(name.unicodeScalars.map { scalar -> Character in
            if scalar == "/" || scalar == ":" { return "-" }
            return CharacterSet.controlCharacters.contains(scalar) ? " " : Character(scalar)
        })
        cleaned = cleaned.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        while cleaned.hasPrefix(".") { cleaned.removeFirst() }
        cleaned = String(cleaned.prefix(100)).trimmingCharacters(in: .whitespaces)
        return cleaned.isEmpty ? nil : cleaned
    }
}

/// Opens PlantUML, Mermaid and Markdown files that the user drops on a
/// document window, as the Dock icon does.
enum DocumentDrop {
    static let extensions: Set<String> = ["puml", "plantuml", "pu", "iuml", "wsd", "mmd", "mermaid", "md", "markdown"]

    /// The dropped files, when there are some and all of them are documents
    /// the app opens. Other drops, such as text or images, are left to the view.
    static func documentURLs(on pasteboard: NSPasteboard) -> [URL]? {
        guard let urls = pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] else { return nil }
        return documentURLs(urls)
    }

    static func documentURLs(_ urls: [URL]) -> [URL]? {
        guard !urls.isEmpty, urls.allSatisfy({ $0.isFileURL && extensions.contains($0.pathExtension.lowercased()) }) else { return nil }
        return urls
    }

    @MainActor
    static func open(_ urls: [URL]) {
        for url in urls {
            NSDocumentController.shared.openDocument(withContentsOf: url, display: true) { _, _, error in
                if let error { NSApp.presentError(error) }
            }
        }
    }
}
