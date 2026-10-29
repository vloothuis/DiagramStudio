import Foundation
import Testing
@testable import DiagramStudio
@testable import DiagramStudioCore

/// Front matter at the start of a Markdown file. The rules match
/// `frontMatterText` in WebEditor/src/front-matter.js.
struct MarkdownFrontMatterTests {
    static let file = "---\ntitle: Something\ntags: [a, b]\n---\n\n# Heading\n"

    @Test func findsYAMLAndTOML() throws {
        let yaml = try #require(MarkdownFrontMatter(Self.file))
        #expect(yaml.kind == .yaml && yaml.content == "title: Something\ntags: [a, b]" && yaml.title == "Something")
        #expect(yaml.range == NSRange(location: 0, length: 38))
        #expect(MarkdownFrontMatter.body(of: Self.file) == "\n# Heading\n")
        let toml = try #require(MarkdownFrontMatter("\u{FEFF}+++ \r\ntitle = \"Notes\"\r\n+++\t\r\nText"))
        #expect(toml.kind == .toml && toml.title == "Notes")
        #expect(MarkdownFrontMatter.body(of: "\u{FEFF}+++ \r\ntitle = \"Notes\"\r\n+++\t\r\nText") == "Text")
        #expect(MarkdownFrontMatter("---\n---")?.content == "")
    }

    @Test func needsFencesAtTheStart() {
        #expect(MarkdownFrontMatter("---\ntitle: x\n") == nil)
        #expect(MarkdownFrontMatter("\n---\ntitle: x\n---\n") == nil)
        #expect(MarkdownFrontMatter(" ---\ntitle: x\n---\n") == nil)
        #expect(MarkdownFrontMatter("----\ntitle: x\n----\n") == nil)
        #expect(MarkdownFrontMatter("---\ntitle: x\n+++\n") == nil)
        #expect(MarkdownFrontMatter("---") == nil)
        #expect(MarkdownFrontMatter("---\na: ---\n---x\n---\n")?.content == "a: ---\n---x")
    }

    @Test func outlineLeavesOutFrontMatter() {
        let items = MarkdownOutlineParser().parse(Self.file)
        #expect(items.map(\.title) == ["Heading"])
        #expect(items.first?.range.location == 39)
        // Without a closing fence the lines are read as before.
        #expect(MarkdownOutlineParser().parse("---\n# Title\n").map(\.title) == ["Title"])
    }

    @Test func diagramsInFrontMatterAreText() {
        let markdown = "---\nnote: |\n  ```plantuml\n  A -> B\n  ```\n---\n\n```mermaid\ngraph TD\n```\n"
        #expect(MarkdownDiagramParser().parse(markdown).map(\.renderer) == ["mermaid"])
    }

    @Test func spotlightTakesTheTitle() {
        #expect(SpotlightMetadata(text: Self.file, kind: .markdown).title == "Something")
        #expect(SpotlightMetadata(text: "+++\ntitle = 'TOML'\n+++\n# Heading", kind: .markdown).title == "TOML")
        #expect(SpotlightMetadata(text: Self.file, kind: .markdown).keywords == ["Heading"])
    }

    @Test func htmlExportLeavesOutFrontMatterAndTakesTheTitle() async throws {
        let html = try await HTMLDocumentExporter().html(markdown: Self.file, baseDirectory: nil, title: "file.md")
        #expect(html.contains("<title>Something</title>"))
        #expect(html.contains("<h1>Heading</h1>") && !html.contains("tags") && !html.contains("<hr>"))
        let plain = try await HTMLDocumentExporter().html(markdown: "# Heading\n", baseDirectory: nil, title: "file.md")
        #expect(plain.contains("<title>file.md</title>"))
    }
}

/// Word export with the bundled pandoc: YAML front matter becomes the
/// document's metadata, TOML front matter is left out, and front matter that
/// pandoc cannot read does not stop the export.
@MainActor
@Suite(.enabled(if: PandocEngine.isBundled && DocumentExporter.isIncluded), .serialized)
struct FrontMatterPandocTests {
    func exported(_ markdown: String) async throws -> String {
        let destination = FileManager.default.temporaryDirectory.appendingPathComponent("front-matter-\(UUID().uuidString).docx")
        defer { try? FileManager.default.removeItem(at: destination) }
        try await DocumentExporter().export(markdown: markdown, baseDirectory: nil, format: .docx, to: destination)
        return try PandocEngineTests.unzip(try Data(contentsOf: destination), file: "word/document.xml")
    }

    @Test func yamlBecomesTheTitle() async throws {
        let document = try await exported(MarkdownFrontMatterTests.file)
        #expect(document.contains(#"<w:pStyle w:val="Title" />"#) && document.contains("Something"))
        #expect(!document.contains("tags") && document.contains("Heading"))
    }

    @Test func tomlIsLeftOut() async throws {
        let document = try await exported("+++\ntitle = \"Notes\"\n+++\n\n# Heading\n")
        #expect(!document.contains("+++") && !document.contains("Notes") && document.contains("Heading"))
    }

    @Test func unreadableYAMLIsLeftOut() async throws {
        let document = try await exported("---\ntitle: [unclosed\n  - : :\n---\n\n# Heading\n")
        #expect(!document.contains("unclosed") && document.contains("Heading"))
    }
}
