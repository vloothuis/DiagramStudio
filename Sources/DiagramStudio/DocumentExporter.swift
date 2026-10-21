import Foundation

enum DocumentExportError: LocalizedError {
    case pandocMissing
    case pandocFailed(String)

    var errorDescription: String? {
        switch self {
        case .pandocMissing: return "Exporting Word and OpenDocument files needs pandoc. Download it in Settings, or install it with Homebrew."
        case .pandocFailed(let message): return message.isEmpty ? "pandoc could not convert the document." : message
        }
    }
}

/// Exports Markdown to a word-processor format with pandoc. Diagram blocks are
/// rendered to PNG first and replaced by images, so the output file embeds
/// the diagrams. Other images follow `ExportImagePolicy`.
struct DocumentExporter {
    enum Format: String, Identifiable {
        case docx, odt

        var id: String { rawValue }
        var displayName: String { self == .docx ? "Word document" : "OpenDocument text" }
    }

    /// Diagrams render at twice PlantUML's default resolution and are sized back
    /// down, so they stay sharp when zoomed or printed. Mermaid PNGs have the
    /// same resolution.
    static let diagramDPI = 192
    var registry = RendererRegistry()

    func export(markdown: String, baseDirectory: URL?, format: Format, to destination: URL) async throws {
        guard let pandoc = PandocExecutable.find() else { throw DocumentExportError.pandocMissing }
        let workDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("DiagramStudio-export-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: workDirectory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: workDirectory) }

        let document = await Self.replacingDiagrams(in: markdown) { block in
            do {
                let png: Data, dpi: Int?
                if block.renderer == "plantuml" {
                    let source: String
                    (source, dpi) = Self.sourceWithDPI(block.code)
                    png = try await PlantUMLRenderer().renderPNG(source)
                } else {
                    guard let renderer = registry.renderer(for: block.renderer) else { throw RendererError.renderFailed("The \(block.renderer) renderer is not available.") }
                    png = try await renderer.renderPNG(block.code)
                    dpi = Self.diagramDPI
                }
                let size = dpi.flatMap { dpi in Self.pngWidth(png).map { Self.widthAttribute(inches: Double($0) / Double(dpi)) } } ?? ""
                return "![](data:image/png;base64,\(png.base64EncodedString()))\(size)"
            } catch {
                let message = error.localizedDescription.replacingOccurrences(of: "\n", with: " ")
                return "Diagram \(block.id + 1) could not be rendered: \(message)"
            }
        }

        // pandoc runs in its sandbox, so it reads only the files named here
        // and fetches nothing. The document becomes pandoc's syntax tree
        // first, so that each image pandoc would embed is checked, and the
        // allowed ones are placed in the tree as data URLs.
        let input = workDirectory.appendingPathComponent("document.md")
        let tree = workDirectory.appendingPathComponent("document.json")
        try document.write(to: input, atomically: true, encoding: .utf8)
        try await Self.run(pandoc.path, arguments: ["--sandbox", "--from", "markdown", "--to", "json", "--output", tree.path, input.path], in: workDirectory)
        let policy = ExportImagePolicy(baseDirectory: baseDirectory)
        try Self.applying(policy, toPandocJSON: try Data(contentsOf: tree)).write(to: tree)
        try await Self.run(pandoc.path, arguments: ["--sandbox", "--from", "json", "--to", format.rawValue, "--output", destination.path, tree.path], in: workDirectory)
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

    /// Replaces each fenced diagram block, fences included, with the text
    /// returned for it.
    static func replacingDiagrams(in markdown: String, with replacement: (MarkdownDiagramBlock) async -> String) async -> String {
        var document = markdown as NSString
        // Replace from the end so the ranges of earlier blocks stay valid.
        for block in MarkdownDiagramParser().parse(markdown).reversed() {
            document = document.replacingCharacters(in: block.blockRange, with: await replacement(block)) as NSString
        }
        return document as String
    }

    /// Adds a dpi setting after the @start line. A diagram that sets its own dpi
    /// keeps it, and is then embedded at its natural size.
    static func sourceWithDPI(_ code: String) -> (String, Int?) {
        if code.range(of: #"(?im)^\s*skinparam\s+dpi\b"#, options: .regularExpression) != nil { return (code, nil) }
        guard let start = code.range(of: #"(?m)^\s*@start\w*.*$"#, options: .regularExpression) else { return (code, nil) }
        var source = code
        source.insert(contentsOf: "\nskinparam dpi \(diagramDPI)", at: start.upperBound)
        return (source, diagramDPI)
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

    private static func run(_ executable: String, arguments: [String], in directory: URL) async throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.currentDirectoryURL = directory
        let errors = Pipe()
        process.standardError = errors
        process.standardOutput = FileHandle.nullDevice
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            process.terminationHandler = { _ in continuation.resume() }
            do { try process.run() } catch { continuation.resume(throwing: error) }
        }
        guard process.terminationStatus == 0 else {
            let message = String(data: errors.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
            throw DocumentExportError.pandocFailed(message.trimmingCharacters(in: .whitespacesAndNewlines))
        }
    }
}

/// Decides which images an exported document may contain, so an export never
/// carries files from outside the document's folder or loads remote images.
/// Allowed are data URLs of raster images, and image files in the document's
/// folder or below it, after symbolic links are followed, whose extension and
/// content are those of a PNG, JPEG, GIF, BMP or TIFF image. Remote images
/// become links; all others are left out.
struct ExportImagePolicy {
    enum Decision: Equatable {
        /// The source is a data URL of an allowed type and stays as it is.
        case keep
        /// The file's contents as a data URL.
        case embed(String)
        case link
        case drop
    }

    let baseDirectory: URL?
    /// Larger files are left out rather than read into memory.
    static let maximumFileSize = 50 * 1024 * 1024
    static let fileExtensions: Set = ["png", "jpg", "jpeg", "gif", "bmp", "tif", "tiff"]
    static let dataURLTypes = ["image/png", "image/jpeg", "image/gif", "image/bmp", "image/tiff"]

    func decision(for source: String) -> Decision {
        let source = source.trimmingCharacters(in: .whitespaces)
        if let scheme = source.range(of: #"^[A-Za-z][A-Za-z0-9+.-]*:"#, options: .regularExpression).map({ source[$0].dropLast().lowercased() }) {
            switch scheme {
            case "http", "https": return .link
            case "data":
                let type = source.dropFirst(5).prefix { $0 != ";" && $0 != "," }.lowercased()
                return Self.dataURLTypes.contains(type) ? .keep : .drop
            default: return .drop
            }
        }
        guard !source.hasPrefix("/"), let baseDirectory,
              let base = Self.realPath(baseDirectory.path),
              let path = Self.realPath(baseDirectory.appendingPathComponent(source.removingPercentEncoding ?? source).path),
              path.hasPrefix(base.hasSuffix("/") ? base : base + "/"),
              Self.fileExtensions.contains(URL(fileURLWithPath: path).pathExtension.lowercased()),
              let size = (try? FileManager.default.attributesOfItem(atPath: path))?[.size] as? Int, size <= Self.maximumFileSize,
              let data = FileManager.default.contents(atPath: path), let type = Self.imageType(of: data) else { return .drop }
        return .embed("data:\(type);base64,\(data.base64EncodedString())")
    }

    /// The image type that the data starts with, if it is an allowed one.
    static func imageType(of data: Data) -> String? {
        let bytes = [UInt8](data.prefix(8))
        if bytes.starts(with: [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]) { return "image/png" }
        if bytes.starts(with: [0xFF, 0xD8, 0xFF]) { return "image/jpeg" }
        if bytes.starts(with: Array("GIF87a".utf8)) || bytes.starts(with: Array("GIF89a".utf8)) { return "image/gif" }
        if bytes.starts(with: [0x42, 0x4D]) { return "image/bmp" }
        if bytes.starts(with: [0x49, 0x49, 0x2A, 0x00]) || bytes.starts(with: [0x4D, 0x4D, 0x00, 0x2A]) { return "image/tiff" }
        return nil
    }

    /// The path with `.`, `..` and symbolic links resolved, or nil when there
    /// is no such file.
    private static func realPath(_ path: String) -> String? {
        guard let resolved = realpath(path, nil) else { return nil }
        defer { free(resolved) }
        return String(cString: resolved)
    }
}
