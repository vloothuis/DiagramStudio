import DiagramStudioCore
import Foundation

enum DocumentExportError: LocalizedError {
    case pandocMissing
    case pandocFailed(String)

    var errorDescription: String? {
        switch self {
        case .pandocMissing: return String(localized: "This copy of Diagram Studio does not include pandoc, so it cannot export Word and OpenDocument files.")
        case .pandocFailed(let message): return message.isEmpty ? String(localized: "pandoc could not convert the document.") : message
        }
    }
}

/// Exports Markdown to a word-processor format with the bundled pandoc,
/// `PandocEngine`. Diagram blocks are rendered to PNG first and replaced by
/// images, so the output file embeds the diagrams. Other images follow
/// `ExportImagePolicy`.
struct DocumentExporter {
    enum Format: String, Identifiable {
        case docx, odt

        var id: String { rawValue }
        var displayName: String { self == .docx ? String(localized: "Word document") : String(localized: "OpenDocument text") }
    }

    /// Whether this build has Word and OpenDocument export. The App Store
    /// build, from `build-app.sh --app-store`, leaves pandoc out.
    #if APP_STORE
    static let isIncluded = false
    #else
    static let isIncluded = true
    #endif

    /// Diagram PNGs have two pixels per CSS pixel and are sized back down,
    /// so they stay sharp when zoomed or printed.
    static let diagramDPI = 192
    var registry = RendererRegistry()

    /// `comments` become Word comments by `author`; see WordComments. Only
    /// Word export takes them.
    func export(markdown: String, baseDirectory: URL?, format: Format, to destination: URL,
                comments: [DocumentComment] = [], author: String = "") async throws {
        guard Self.isIncluded, PandocEngine.isBundled else { throw DocumentExportError.pandocMissing }
        let located = format == .docx ? ExportComment.prepare(comments, in: markdown) : []
        let (document, map) = await MarkdownDiagramParser().replacingDiagramsMapped(in: markdown) { block in
            do {
                guard let renderer = registry.renderer(for: block.renderer) else { throw RendererError.renderFailed(String(localized: "The \(block.renderer) renderer is not available.")) }
                let png = try await renderer.renderPNG(block.code, folder: baseDirectory)
                let size = Self.pngWidth(png).map { Self.widthAttribute(inches: Double($0) / Double(Self.diagramDPI)) } ?? ""
                return "![](data:image/png;base64,\(png.base64EncodedString()))\(size)"
            } catch {
                let message = error.localizedDescription.replacingOccurrences(of: "\n", with: " ")
                return String(localized: "Diagram \(block.id + 1) could not be rendered: \(message)")
            }
        }

        // pandoc reads only the input and the files passed to it, and it has
        // no network access. The document becomes pandoc's syntax tree
        // first, so that each image pandoc would embed is checked. The
        // allowed images, the diagrams among them, are then passed as files.
        let engine = await PandocEngine.shared
        let output = "output.\(format.rawValue)"
        do {
            let tree = try await Self.pandocTree(of: document, engine: engine, positions: !located.isEmpty)
            var json = Data(tree.result.stdout.utf8)
            if !located.isEmpty {
                // pandoc read the text without its front matter when it left that out.
                let shift = (document as NSString).length - (tree.input as NSString).length
                let moved = ExportComment.moved(located, by: map).map { comment in
                    var comment = comment
                    comment.range = comment.range.flatMap { $0.location >= shift ? NSRange(location: $0.location - shift, length: $0.length) : nil }
                    return comment
                }
                json = try WordComments.apply(moved, toPandocJSON: json, source: tree.input, author: author)
            }
            let checked = try Self.applying(ExportImagePolicy(baseDirectory: baseDirectory), toPandocJSON: json)
            let (extracted, files) = try Self.extractingImages(fromPandocJSON: checked)
            let result = try await engine.convert(["from": "json", "to": format.rawValue, "output-file": output],
                                                  input: String(decoding: extracted, as: UTF8.self), files: files)
            guard let data = result.output else { throw DocumentExportError.pandocFailed(result.stderr) }
            try data.write(to: destination, options: .atomic)
        } catch let error as RendererError {
            throw DocumentExportError.pandocFailed(error.localizedDescription)
        }
    }

    /// pandoc reads CommonMark with GFM, as the editor and the HTML export
    /// do. With `positions` it also wraps each piece of text in a span with
    /// its source position, for WordComments.
    static func reader(positions: Bool) -> String { positions ? WordComments.reader : "commonmark_x" }

    /// pandoc's syntax tree of the Markdown, and the text that pandoc read.
    /// pandoc reads YAML front matter as the document's metadata, so its
    /// title becomes the document's title. It cannot read TOML front
    /// matter, which is left out, nor YAML that is not valid; that front
    /// matter is left out when pandoc fails.
    @MainActor
    static func pandocTree(of markdown: String, engine: PandocEngine, positions: Bool = false) async throws -> (result: PandocEngine.Result, input: String) {
        let options = ["from": reader(positions: positions), "to": "json"]
        let frontMatter = MarkdownFrontMatter(markdown)
        let body = MarkdownFrontMatter.body(of: markdown)
        if frontMatter?.kind == .toml { return (try await engine.convert(options, input: body), body) }
        do {
            return (try await engine.convert(options, input: markdown), markdown)
        } catch let error as RendererError where frontMatter != nil && error.localizedDescription.contains("YAML") {
            guard let tree = try? await engine.convert(options, input: body) else { throw error }
            return (tree, body)
        }
    }

    /// Applies the image policy to each image in a pandoc JSON document: an
    /// allowed file is embedded, a remote image becomes a link, and other
    /// images are replaced by their description.
    static func applying(_ policy: ExportImagePolicy, toPandocJSON data: Data) throws -> Data {
        func rewrite(_ value: Any) -> Any {
            if let array = value as? [Any] { return array.map(rewrite) }
            guard let object = value as? [String: Any] else { return value }
            if object["t"] as? String == "Image", let content = object["c"] as? [Any], content.count == 3,
               let target = content[2] as? [Any], let source = target.first as? String {
                // The description can hold images too, so it is checked as well.
                let description = (content[1] as? [Any] ?? []).map(rewrite)
                switch policy.decision(for: source) {
                case .keep:
                    return ["t": "Image", "c": [content[0], description, target] as [Any]] as [String: Any]
                case .embed(let dataURL):
                    let embedded: [Any] = [dataURL] + target.dropFirst()
                    return ["t": "Image", "c": [content[0], description, embedded] as [Any]] as [String: Any]
                case .link:
                    let text: [Any] = description.isEmpty ? [["t": "Str", "c": source] as [String: Any]] : description
                    return ["t": "Link", "c": [content[0], text, target] as [Any]] as [String: Any]
                case .drop:
                    let attributes: [Any] = ["", [Any](), [Any]()]
                    return ["t": "Span", "c": [attributes, description] as [Any]] as [String: Any]
                }
            }
            return object.mapValues(rewrite)
        }
        return try JSONSerialization.data(withJSONObject: rewrite(try JSONSerialization.jsonObject(with: data)))
    }

    /// Moves the data URL images of a pandoc JSON document to files, named
    /// `image-1.png` and so on, and points the images at them. Images with
    /// the same data share a file. Run it after `applying(_:toPandocJSON:)`,
    /// which leaves only allowed images.
    static func extractingImages(fromPandocJSON data: Data) throws -> (json: Data, files: [String: Data]) {
        var files: [String: Data] = [:]
        var names: [Data: String] = [:]
        func rewrite(_ value: Any) -> Any {
            if let array = value as? [Any] { return array.map(rewrite) }
            guard var object = value as? [String: Any] else { return value }
            if object["t"] as? String == "Image", var content = object["c"] as? [Any], content.count == 3,
               var target = content[2] as? [Any], let source = target.first as? String,
               let (fileExtension, contents) = imageFile(fromDataURL: source) {
                let name = names[contents] ?? "image-\(names.count + 1).\(fileExtension)"
                names[contents] = name
                files[name] = contents
                target[0] = name
                content[1] = (content[1] as? [Any] ?? []).map(rewrite)
                content[2] = target
                object["c"] = content
                return object
            }
            return object.mapValues(rewrite)
        }
        let json = try JSONSerialization.data(withJSONObject: rewrite(try JSONSerialization.jsonObject(with: data)))
        return (json, files)
    }

    /// The file extension and the contents of a base64 data URL of an
    /// allowed image type, or nil. Other data URLs stay in the document.
    static func imageFile(fromDataURL source: String) -> (String, Data)? {
        guard let match = source.firstMatch(of: #/^data:image\/(png|jpeg|gif|bmp|tiff);base64,/#.ignoresCase()),
              let data = Data(base64Encoded: String(source[match.range.upperBound...]), options: .ignoreUnknownCharacters) else { return nil }
        let type = match.output.1.lowercased()
        return (["jpeg": "jpg", "tiff": "tif"][type] ?? type, data)
    }

    /// Diagrams wider than the text column of a default A4 or Letter page are
    /// scaled down to fit it.
    static func widthAttribute(inches: Double) -> String {
        inches > 6 ? "{width=100%}" : String(format: "{width=%.2fin}", inches)
    }

    /// Reads the pixel width from the PNG header (IHDR chunk).
    static func pngWidth(_ data: Data) -> Int? {
        guard data.count >= 24, data.starts(with: [0x89, 0x50, 0x4E, 0x47]) else { return nil }
        return data[data.startIndex + 16 ..< data.startIndex + 20].reduce(0) { $0 << 8 | Int($1) }
    }
}
