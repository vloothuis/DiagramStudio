import Foundation

enum DocumentExportError: LocalizedError {
    case pandocMissing
    case pandocFailed(String)

    var errorDescription: String? {
        switch self {
        case .pandocMissing: return "Exporting Word and OpenDocument files needs pandoc. Install it with “brew install pandoc”."
        case .pandocFailed(let message): return message.isEmpty ? "pandoc could not convert the document." : message
        }
    }
}

/// Exports Markdown to a word-processor format with pandoc. Diagram blocks are
/// rendered to PNG first and replaced by image references, so the output file
/// embeds the diagrams.
struct DocumentExporter {
    enum Format: String {
        case docx, odt

        var displayName: String { self == .docx ? "Word document" : "OpenDocument text" }
    }

    /// Diagrams render at twice PlantUML's default resolution and are sized back
    /// down, so they stay sharp when zoomed or printed. Mermaid PNGs have the
    /// same resolution.
    static let diagramDPI = 192
    var registry = RendererRegistry()

    func export(markdown: String, baseDirectory: URL?, format: Format, to destination: URL) async throws {
        let pandoc = try Self.pandocPath()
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
                let name = "diagram-\(block.id + 1).png"
                try png.write(to: workDirectory.appendingPathComponent(name))
                let size = dpi.flatMap { dpi in Self.pngWidth(png).map { Self.widthAttribute(inches: Double($0) / Double(dpi)) } } ?? ""
                return "![](\(name))\(size)"
            } catch {
                let message = error.localizedDescription.replacingOccurrences(of: "\n", with: " ")
                return "Diagram \(block.id + 1) could not be rendered: \(message)"
            }
        }

        let input = workDirectory.appendingPathComponent("document.md")
        try document.write(to: input, atomically: true, encoding: .utf8)
        // Relative image paths in the document resolve against its own folder.
        let resourcePath = [workDirectory.path, baseDirectory?.path].compactMap { $0 }.joined(separator: ":")
        try await Self.run(pandoc, arguments: ["--from", "markdown", "--to", format.rawValue, "--resource-path", resourcePath, "--output", destination.path, input.path], in: workDirectory)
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

    private static func pandocPath() throws -> String {
        let candidates = ["/opt/homebrew/bin/pandoc", "/usr/local/bin/pandoc", "/usr/bin/pandoc"]
        guard let path = candidates.first(where: { FileManager.default.isExecutableFile(atPath: $0) }) else {
            throw DocumentExportError.pandocMissing
        }
        return path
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
