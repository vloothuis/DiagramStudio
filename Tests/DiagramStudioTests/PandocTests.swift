import Foundation
import Testing
@testable import DiagramStudio
@testable import DiagramStudioCore

struct PandocPageTests {
    @Test func servesOnlyBundledFiles() throws {
        let folder = try #require(PandocEngine.bundledFolder)
        let file = { (url: String) in PandocPageSchemeHandler.file(for: URL(string: url), in: folder)?.lastPathComponent }
        #expect(file("diagramstudio-pandoc://app/index.html") == "index.html")
        #expect(file("diagramstudio-pandoc://app/worker.js") == "worker.js")
        #expect(file("diagramstudio-pandoc://app/../PlantUML/index.html") == nil)
        #expect(file("diagramstudio-pandoc://app/%2E%2E/Mermaid/index.html") == nil)
        #expect(file("diagramstudio-pandoc://other/index.html") == nil)
        #expect(file("diagramstudio-plantuml://app/index.html") == nil)
        #expect(file("diagramstudio-pandoc://app/missing.js") == nil)
        #expect(PandocPageSchemeHandler.contentType(of: folder.appendingPathComponent("pandoc.wasm")) == "application/wasm")
    }

    /// The page and its worker may run WebAssembly and read the bundled
    /// pandoc.wasm, and load nothing else.
    @Test func allowsOnlyItsOwnFiles() throws {
        let page = try #require(WebPagePolicy.bundledPage("Pandoc"))
        let html = try String(contentsOf: page, encoding: .utf8)
        let policy = try ContentSecurityPolicyTests.policy(in: html)
        #expect(policy["default-src"] == "'none'")
        #expect(policy["script-src"] == "'self' 'wasm-unsafe-eval'")
        #expect(policy["connect-src"] == "'self'")
        #expect(policy["base-uri"] == "'none'" && policy["form-action"] == "'none'")
        #expect(html.range(of: #"<script(?![^>]*\bsrc=)"#, options: .regularExpression) == nil)
        let header = PandocPageSchemeHandler.policy.split(separator: ";").map { $0.trimmingCharacters(in: .whitespaces) }
        #expect(Set(header) == Set(policy.map { "\($0.key) \($0.value)" }))
    }
}

/// The App Store build refuses Word and OpenDocument export, also when the
/// test bundle has pandoc.
@Test(.disabled(if: DocumentExporter.isIncluded)) func appStoreBuildDoesNotExportWord() async throws {
    let destination = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).docx")
    await #expect(throws: DocumentExportError.self) {
        try await DocumentExporter().export(markdown: "# A", baseDirectory: nil, format: .docx, to: destination)
    }
    #expect(!FileManager.default.fileExists(atPath: destination.path))
}

/// Conversions with the bundled pandoc in a real web view.
@MainActor
@Suite(.enabled(if: PandocEngine.isBundled), .serialized)
struct PandocEngineTests {
    /// The files in a zip archive, such as a .docx or .odt file.
    static func unzip(_ data: Data, file: String) throws -> String {
        let archive = FileManager.default.temporaryDirectory.appendingPathComponent("DiagramStudio-\(UUID().uuidString).zip")
        try data.write(to: archive)
        defer { try? FileManager.default.removeItem(at: archive) }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
        process.arguments = ["-p", archive.path, file]
        let output = Pipe()
        process.standardOutput = output
        try process.run()
        let contents = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return String(decoding: contents, as: UTF8.self)
    }

    static let markdown = "# Title\n\n- one\n- two\n\n| A | B |\n|---|---|\n| 1 | 2 |\n\n![logo](logo.png)\n\n```swift\nlet x = 1\n```\n"

    @Test func convertsToWordAndOpenDocument() async throws {
        let engine = PandocEngine()
        defer { engine.close() }
        let files = ["logo.png": CraftedDocument.png]
        let docx = try await engine.convert(["from": "markdown", "to": "docx", "output-file": "out.docx"], input: Self.markdown, files: files)
        let document = try Self.unzip(try #require(docx.output), file: "word/document.xml")
        #expect(document.contains(#"<w:pStyle w:val="Heading1" />"#) && document.contains("Title"))
        #expect(document.contains("<w:tbl>") && document.contains("<w:numPr>") && document.contains("<a:blip"))
        let odt = try await engine.convert(["from": "markdown", "to": "odt", "output-file": "out.odt"], input: Self.markdown, files: files)
        let content = try Self.unzip(try #require(odt.output), file: "content.xml")
        #expect(content.contains("<text:h") && content.contains("Title"))
        #expect(content.contains("<table:table ") && content.contains("<text:list ") && content.contains("Pictures/"))
    }

    @Test func returnsStandardOutputAndErrors() async throws {
        let engine = PandocEngine()
        defer { engine.close() }
        let tree = try await engine.convert(["from": "markdown", "to": "json"], input: "# A\n")
        #expect(tree.stdout.hasPrefix(#"{"pandoc-api-version":"#) && tree.output == nil)
        let failure = await Self.error { _ = try await engine.convert(["from": "nonsense", "to": "docx", "output-file": "out.docx"], input: "x") }
        #expect(failure == "ERROR: Unknown input format 'nonsense'")
        // A file that was not passed cannot be read, and nothing is fetched.
        let missing = try await engine.convert(["from": "markdown", "to": "docx", "output-file": "out.docx"], input: "![x](/etc/hosts) ![y](https://example.com/a.png)")
        let document = try Self.unzip(try #require(missing.output), file: "word/document.xml")
        #expect(!document.contains("<a:blip") && document.contains(">x<") && document.contains(">y<"))
    }

    /// The page closes after the idle time and loads again for the next conversion.
    @Test func closesWhenIdle() async throws {
        let engine = PandocEngine(idleTime: .seconds(1))
        defer { engine.close() }
        _ = try await engine.convert(["from": "markdown", "to": "json"], input: "first")
        #expect(engine.isLoaded)
        try await Task.sleep(for: .seconds(3))
        #expect(!engine.isLoaded)
        let tree = try await engine.convert(["from": "markdown", "to": "json"], input: "second")
        #expect(tree.stdout.contains("second"))
    }

    /// A conversion that does not finish in time stops the worker, and the
    /// next conversion uses a new one.
    @Test func stopsAConversionThatTakesTooLong() async throws {
        let engine = PandocEngine(timeout: .seconds(2))
        defer { engine.close() }
        // pandoc takes minutes for this list.
        let long = String(repeating: "- *item* with **some** text\n  - nested `code`\n", count: 20000)
        let failure = await Self.error { _ = try await engine.convert(["from": "markdown", "to": "docx", "output-file": "out.docx"], input: long) }
        #expect(failure == "pandoc did not finish converting the document within 2 seconds.")
        let tree = try await engine.convert(["from": "markdown", "to": "json"], input: "after")
        #expect(tree.stdout.contains("after"))
    }

    /// Without pandoc.wasm, a conversion says that this copy has no pandoc.
    @Test func failsWithoutPandoc() async throws {
        let engine = PandocEngine(folder: FileManager.default.temporaryDirectory.appendingPathComponent("no-pandoc-\(UUID().uuidString)"))
        let failure = await Self.error { _ = try await engine.convert(["from": "markdown", "to": "json"], input: "x") }
        #expect(failure == "This copy of Diagram Studio does not include pandoc.")
    }

    /// The message of the error that `body` throws, or nil.
    static func error(_ body: () async throws -> Void) async -> String? {
        do {
            try await body()
            return nil
        } catch {
            return error.localizedDescription
        }
    }
}
