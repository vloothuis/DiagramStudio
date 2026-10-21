import Foundation
import PDFKit
import Testing
@testable import DiagramStudio

/// A folder with a document that references images inside and outside it.
/// `doc/` holds the document; `outside/` and the home-like files must never
/// end up in an export.
struct CraftedDocument {
    static let png = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0, 0, 0, 13, 0x49, 0x48, 0x44, 0x52, 0, 0, 0, 1, 0, 0, 0, 1, 8, 2, 0, 0, 0, 0x90, 0x77, 0x53, 0xDE, 0, 0, 0, 12, 0x49, 0x44, 0x41, 0x54, 0x08, 0xD7, 0x63, 0xF8, 0xCF, 0xC0, 0x00, 0x00, 0x03, 0x01, 0x01, 0x00, 0x18, 0xDD, 0x8D, 0xB0, 0, 0, 0, 0, 0x49, 0x45, 0x4E, 0x44, 0xAE, 0x42, 0x60, 0x82])
    static let secret = "SECRET-KEY-MATERIAL"

    let root: URL
    var directory: URL { root.appendingPathComponent("doc") }

    static let markdown = """
    # Report

    | A | B |
    | - | - |
    | 1 | 2 |

    - [x] done
    - [ ] open

    Allowed: ![logo](images/logo.png) and ![spaced](images/my%20logo.png)

    Outside: ![abs](OUTSIDE/secret.png) ![up](../outside/secret.png) ![link](escape.png) ![key](id_rsa.png)

    Other: ![file](file:///etc/hosts) ![remote](https://example.com/remote.png) ![](https://example.com/bare.png) ![text](notes.txt)

    Reference: ![ref][r]

    [r]: ../outside/secret.png
    """

    init() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("DiagramStudio-crafted-\(UUID().uuidString)")
        let fileManager = FileManager.default
        try fileManager.createDirectory(at: root.appendingPathComponent("doc/images"), withIntermediateDirectories: true)
        try fileManager.createDirectory(at: root.appendingPathComponent("outside"), withIntermediateDirectories: true)
        try Self.png.write(to: directory.appendingPathComponent("images/logo.png"))
        try Self.png.write(to: directory.appendingPathComponent("images/my logo.png"))
        // A PNG outside the folder, reached by a path and by a symbolic link.
        var outside = Self.png
        outside.append(Data(Self.secret.utf8))
        try outside.write(to: root.appendingPathComponent("outside/secret.png"))
        try fileManager.createSymbolicLink(at: directory.appendingPathComponent("escape.png"), withDestinationURL: root.appendingPathComponent("outside/secret.png"))
        // Inside the folder, but not an image.
        try Data(Self.secret.utf8).write(to: directory.appendingPathComponent("id_rsa.png"))
        try Data(Self.secret.utf8).write(to: directory.appendingPathComponent("notes.txt"))
    }

    var markdown: String { Self.markdown.replacingOccurrences(of: "OUTSIDE", with: root.appendingPathComponent("outside").path) }

    func remove() { try? FileManager.default.removeItem(at: root) }
}

struct ExportImagePolicyTests {
    @Test func allowsOnlyImagesInsideTheDocumentFolder() throws {
        let document = try CraftedDocument()
        defer { document.remove() }
        let policy = ExportImagePolicy(baseDirectory: document.directory)
        let dataURL = "data:image/png;base64,\(CraftedDocument.png.base64EncodedString())"
        #expect(policy.decision(for: "images/logo.png") == .embed(dataURL))
        #expect(policy.decision(for: "./images/../images/logo.png") == .embed(dataURL))
        #expect(policy.decision(for: "images/my%20logo.png") == .embed(dataURL))
        #expect(policy.decision(for: document.root.appendingPathComponent("doc/images/logo.png").path) == .drop)
        #expect(policy.decision(for: "../outside/secret.png") == .drop)
        #expect(policy.decision(for: "escape.png") == .drop)
        #expect(policy.decision(for: "id_rsa.png") == .drop)
        #expect(policy.decision(for: "notes.txt") == .drop)
        #expect(policy.decision(for: "missing.png") == .drop)
        #expect(policy.decision(for: "file:///etc/hosts") == .drop)
        #expect(policy.decision(for: "FILE:images/logo.png") == .drop)
        #expect(policy.decision(for: "//example.com/a.png") == .drop)
        #expect(policy.decision(for: "https://example.com/a.png") == .link)
        #expect(policy.decision(for: "http://example.com/a.png") == .link)
        #expect(policy.decision(for: dataURL) == .keep)
        #expect(policy.decision(for: "data:image/svg+xml;base64,PHN2Zz4=") == .drop)
        #expect(policy.decision(for: "data:text/html,<script>") == .drop)
    }

    @Test func allowsNoFilesForAnUntitledDocument() {
        #expect(ExportImagePolicy(baseDirectory: nil).decision(for: "images/logo.png") == .drop)
    }

    @Test func recognisesImageContent() {
        #expect(ExportImagePolicy.imageType(of: CraftedDocument.png) == "image/png")
        #expect(ExportImagePolicy.imageType(of: Data([0xFF, 0xD8, 0xFF, 0xE0])) == "image/jpeg")
        #expect(ExportImagePolicy.imageType(of: Data("GIF89a".utf8)) == "image/gif")
        #expect(ExportImagePolicy.imageType(of: Data("-----BEGIN".utf8)) == nil)
    }

    @Test func rewritesImagesInPandocJSON() throws {
        let document = try CraftedDocument()
        defer { document.remove() }
        let json = #"{"pandoc-api-version":[1,23],"meta":{},"blocks":[{"t":"Para","c":[{"t":"Image","c":[["",[],[]],[{"t":"Str","c":"logo"}],["images/logo.png",""]]},{"t":"Image","c":[["",[],[]],[{"t":"Str","c":"key"}],["../outside/secret.png",""]]},{"t":"Image","c":[["",[],[]],[],["https://example.com/r.png",""]]}]}]}"#
        let result = try DocumentExporter.applying(ExportImagePolicy(baseDirectory: document.directory), toPandocJSON: Data(json.utf8))
        let object = try #require(try JSONSerialization.jsonObject(with: result) as? [String: Any])
        let inlines = try #require(((object["blocks"] as? [[String: Any]])?.first?["c"]) as? [[String: Any]])
        #expect(inlines.map { $0["t"] as? String } == ["Image", "Span", "Link"])
        let target = (inlines[0]["c"] as? [Any])?[2] as? [String]
        #expect(target?.first?.hasPrefix("data:image/png;base64,") == true)
        #expect(String(decoding: result, as: UTF8.self).contains("secret") == false)
        let linkText = ((inlines[2]["c"] as? [Any])?[1] as? [[String: Any]])?.first?["c"] as? String
        #expect(linkText == "https://example.com/r.png")
        #expect((object["pandoc-api-version"] as? [Int]) == [1, 23])
    }

    /// An image in another image's description is checked too, whatever
    /// happens to the outer image.
    @Test(arguments: ["images/logo.png", "data:image/png;base64,AAAA", "https://example.com/outer.png", "../outside/secret.png"])
    func rewritesImagesInImageDescriptions(outer: String) throws {
        let document = try CraftedDocument()
        defer { document.remove() }
        func image(_ source: String, _ description: String) -> String {
            #"{"t":"Image","c":[["",[],[]],\#(description),["\#(source)",""]]}"#
        }
        let nested = "[" + [image("../outside/secret.png", "[]"), image("https://example.com/inner.png", "[]"), image("images/logo.png", "[]")].joined(separator: ",") + "]"
        let json = #"{"pandoc-api-version":[1,23],"meta":{},"blocks":[{"t":"Para","c":[\#(image(outer, nested))]}]}"#
        let result = try DocumentExporter.applying(ExportImagePolicy(baseDirectory: document.directory), toPandocJSON: Data(json.utf8))
        let text = String(decoding: result, as: UTF8.self).replacingOccurrences(of: "\\/", with: "/")
        #expect(!text.contains("secret"))
        #expect(text.contains(#""t":"Link""#) && text.contains("https://example.com/inner.png"))
        #expect(text.components(separatedBy: "data:image/png;base64,iVBOR").count - 1 == (outer == "images/logo.png" ? 2 : 1))
        #expect(!text.contains(#""images/logo.png""#))
    }
}

struct PandocExportTests {
    @Test func findsTheDownloadedPandocFirst() throws {
        let defaults = try #require(UserDefaults(suiteName: "DiagramStudioTests-\(UUID().uuidString)"))
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("DiagramStudio-pandoc-\(UUID().uuidString)/3.1")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder.deletingLastPathComponent()) }
        let executable = folder.appendingPathComponent("pandoc")
        try Data("#!/bin/sh\n".utf8).write(to: executable)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: executable.path)
        defaults.set(executable.path, forKey: PandocExecutable.downloadedPathKey)
        #expect(PandocExecutable.find(defaults: defaults, environment: [:]) == PandocExecutable(path: executable.path, isDownloaded: true))
        #expect(PandocExecutable.find(defaults: defaults, environment: [:])?.version == "3.1")
        // A missing download falls back to a pandoc on the PATH.
        defaults.set("/nonexistent/pandoc", forKey: PandocExecutable.downloadedPathKey)
        #expect(PandocExecutable.find(defaults: defaults, environment: ["PATH": folder.path])?.path.hasPrefix(folder.path) == true)
    }

    /// Exports the crafted document with a real pandoc, when one is installed.
    @Test(.enabled(if: PandocExecutable.find() != nil), arguments: [DocumentExporter.Format.docx, .odt])
    func embedsOnlyAllowedImages(format: DocumentExporter.Format) async throws {
        let document = try CraftedDocument()
        defer { document.remove() }
        let output = document.root.appendingPathComponent("out.\(format.rawValue)")
        try await DocumentExporter().export(markdown: document.markdown, baseDirectory: document.directory, format: format, to: output)
        let listing = try Self.unzip(["-l", output.path])
        let media = listing.split(separator: "\n").filter { $0.contains("media/") || $0.contains("Pictures/") }
        // The logo is embedded twice, through two names; pandoc may share one file.
        #expect((1...2).contains(media.count), "\(listing)")
        let contents = try Self.unzip(["-p", output.path])
        #expect(!contents.contains(CraftedDocument.secret))
        #expect(!contents.contains("broadcasthost"))
        #expect(contents.contains("https://example.com/remote.png"))
    }

    private static func unzip(_ arguments: [String]) throws -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
        process.arguments = arguments
        let output = Pipe()
        process.standardOutput = output
        try process.run()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return String(decoding: data, as: UTF8.self)
    }
}

struct HTMLDocumentExportTests {
    @Test func rendersMarkdownLikeTheEditor() throws {
        let document = try CraftedDocument()
        defer { document.remove() }
        let html = try HTMLDocumentExporter.bodyHTML(markdown: document.markdown, policy: ExportImagePolicy(baseDirectory: document.directory))
        #expect(html.contains("<h1>Report</h1>"))
        #expect(html.contains("<th>A</th>"))
        #expect(html.contains(#"<input type="checkbox" checked disabled> done"#))
        #expect(html.components(separatedBy: #"<img src="data:image/png;base64,"#).count == 3)
        #expect(html.contains(#"<a href="https://example.com/remote.png">remote</a>"#))
        #expect(html.contains(#"<a href="https://example.com/bare.png">https://example.com/bare.png</a>"#))
        #expect(!html.contains("secret.png") && !html.contains("escape.png") && !html.contains("/etc/hosts") && !html.contains("notes.txt"))
        #expect(!html.contains(CraftedDocument.secret.data(using: .utf8)!.base64EncodedString()))
    }

    @Test func dropsRawHTML() throws {
        let html = try HTMLDocumentExporter.bodyHTML(markdown: "<script>alert(1)</script>\n\n<img src=\"/etc/hosts\">", policy: ExportImagePolicy(baseDirectory: nil))
        #expect(!html.contains("script") && !html.contains("hosts"))
    }

    @Test func inlinesDiagramsAsSVG() throws {
        let svg = HTMLDocumentExporter.inlineSVG(#"<?xml version="1.0"?><!DOCTYPE svg><svg width="10"><text>A</text></svg>"#)
        #expect(svg == #"<svg width="10"><text>A</text></svg>"#)
        let html = try HTMLDocumentExporter.bodyHTML(markdown: "Before\n\nKEY-1\n\n- item\n\n  KEY-2\n", policy: ExportImagePolicy(baseDirectory: nil), diagrams: ["KEY-1": svg, "KEY-2": svg])
        #expect(html.components(separatedBy: #"<figure class="diagram"><svg width="10">"#).count == 3)
    }

    @Test func wrapsTheBodyInAStandalonePage() {
        let page = HTMLDocumentExporter.page(title: "A <b>", body: "<p>x</p>")
        #expect(page.contains("<title>A &lt;b&gt;</title>"))
        #expect(page.contains("default-src 'none'"))
        #expect(page.contains("<main>\n<p>x</p>\n</main>"))
    }

    @MainActor
    @Test func printsPaginatedPDF() async throws {
        let paragraphs = (1...150).map { "<p>Paragraph \($0) of the exported document.</p>" }.joined()
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("DiagramStudio-\(UUID().uuidString).pdf")
        defer { try? FileManager.default.removeItem(at: url) }
        try await HTMLPrinter().print(HTMLDocumentExporter.page(title: "Test", body: "<h1>Title</h1>\(paragraphs)"), to: url)
        let pdf = try #require(PDFDocument(url: url))
        #expect(pdf.pageCount > 1)
        let size = try #require(pdf.page(at: 0)?.bounds(for: .mediaBox).size)
        #expect(abs(size.width - HTMLPrinter.paperSize.width) < 1 && abs(size.height - HTMLPrinter.paperSize.height) < 1)
        #expect(pdf.string?.contains("Paragraph 150") == true)
    }
}
