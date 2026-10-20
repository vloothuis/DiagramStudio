import Foundation
import Testing
@testable import DiagramStudio

/// Records the sources it renders and returns them wrapped in SVG, or fails
/// when the source contains "fail".
private final class StubRenderer: DiagramRenderer {
    let id: String
    let displayName = "Stub"
    private(set) var rendered: [String] = []

    init(id: String = "plantuml") { self.id = id }

    func render(_ source: String) async throws -> String {
        rendered.append(source)
        if source.contains("fail") { throw RendererError.renderFailed("Syntax error on line 2") }
        return "<svg>\(source)</svg>"
    }
}

struct DiagramDocumentTests {
    @Test func detectsKindFromExtension() {
        #expect(DiagramDocument.Kind(url: URL(fileURLWithPath: "/a/b.md")) == .markdown)
        #expect(DiagramDocument.Kind(url: URL(fileURLWithPath: "/a/b.MARKDOWN")) == .markdown)
        #expect(DiagramDocument.Kind(url: URL(fileURLWithPath: "/a/b.puml")) == .plantUML)
        #expect(DiagramDocument.Kind(url: URL(fileURLWithPath: "/a/b.txt")) == .plantUML)
        #expect(DiagramDocument.Kind(url: URL(fileURLWithPath: "/a/md")) == .plantUML)
    }

    @Test func launchURLThatCannotBeReadKeepsKind() {
        let document = DiagramDocument(launchURL: URL(fileURLWithPath: "/nonexistent/notes.md"))
        #expect(document.kind == .markdown)
        #expect(document.text == DiagramDocument.starter)
        #expect(DiagramDocument(launchURL: nil) == DiagramDocument())
    }

    @Test func wrapsSingleDiagramForExport() {
        #expect(DiagramDocument(text: "A -> B").exportMarkdown == "```plantuml\nA -> B\n```\n")
        #expect(DiagramDocument(text: "# Title", kind: .markdown).exportMarkdown == "# Title")
    }

    @Test func replacesBlockCode() throws {
        let document = DiagramDocument(text: "x\n```plantuml\nA\n```\ny", kind: .markdown)
        let block = try #require(MarkdownDiagramParser().parse(document.text).first)
        #expect(document.replacingCode(of: block, with: "B -> C") == "x\n```plantuml\nB -> C\n```\ny")
        #expect(DiagramDocument(text: "x", kind: .markdown).replacingCode(of: block, with: "B") == nil)
    }
}

@MainActor
struct DiagramDocumentModelTests {
    private static let noDelays = DiagramDocumentModel.Delays(render: .zero, markdownRender: .zero, focusedDiagramRender: .zero, autosave: .zero)

    private func makeModel(_ document: DiagramDocument = DiagramDocument(), renderer: StubRenderer = StubRenderer()) -> DiagramDocumentModel {
        DiagramDocumentModel(document: document, registry: RendererRegistry(renderers: [renderer]), diagramRenderer: renderer, delays: Self.noDelays)
    }

    private func temporaryFile(_ name: String, text: String) throws -> URL {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("DiagramStudioTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appendingPathComponent(name)
        try text.write(to: url, atomically: true, encoding: .utf8)
        return url
    }

    @Test func rendersOnlyTheLatestScheduledSource() async {
        let renderer = StubRenderer()
        let model = makeModel(renderer: renderer)
        model.scheduleRender("first")
        model.scheduleRender("second")
        await model.waitForRender()
        #expect(renderer.rendered == ["second"])
        #expect(model.svg == "<svg>second</svg>")
        #expect(model.error == nil)
    }

    @Test func reportsRenderErrorAndKeepsLastSVG() async {
        let model = makeModel()
        model.scheduleRender("ok")
        await model.waitForRender()
        model.scheduleRender("fail")
        await model.waitForRender()
        #expect(model.svg == "<svg>ok</svg>")
        #expect(model.error == "Syntax error on line 2")
    }

    @Test func ignoresUnknownRenderer() async {
        let model = makeModel()
        model.selectRenderer("mermaid")
        #expect(model.selectedRenderer == "plantuml")
        await model.waitForRender()
        #expect(model.svg.isEmpty)
    }

    @Test func parsesMarkdownDiagramsWithoutRendering() async {
        let renderer = StubRenderer()
        let model = makeModel(DiagramDocument(text: "", kind: .markdown), renderer: renderer)
        model.markdownChanged("# T\n```plantuml\nA\n```\n```plantuml\nB\n```")
        await model.waitForRender()
        #expect(model.markdownDiagrams.map(\.code) == ["A", "B"])
        #expect(renderer.rendered.isEmpty)
    }

    @Test func editsFocusedDiagramInDocument() async {
        let renderer = StubRenderer()
        let model = makeModel(DiagramDocument(text: "x\n```plantuml\nA\n```\ny\n```plantuml\nB\n```", kind: .markdown), renderer: renderer)
        model.renderDocument()
        await model.waitForRender()
        #expect(model.focusDiagram(1))
        #expect(model.focusedDiagram?.code == "B")
        #expect(!model.focusDiagram(5))

        model.focusedDiagramCode = "B -> C"
        model.focusedDiagramCodeChanged("B -> C")
        #expect(model.source == "x\n```plantuml\nA\n```\ny\n```plantuml\nB -> C\n```")
        #expect(model.markdownDiagrams.map(\.code) == ["A", "B -> C"])
        await model.waitForRender()
        #expect(renderer.rendered == ["B -> C"])
        #expect(model.svg == "<svg>B -> C</svg>")
    }

    @Test func tracksDiagramErrorsPerBlock() async {
        let model = makeModel(DiagramDocument(text: "```plantuml\nA\n```\n```plantuml\nB\n```", kind: .markdown))
        model.renderDocument()
        await model.waitForRender()
        model.diagramRenderFailed(0, message: "Broken", line: 3)
        model.focusDiagram(1)
        #expect(model.markdownDiagramError == nil)
        model.focusDiagram(0)
        #expect(model.markdownDiagramError == "Broken")
        #expect(model.markdownDiagramErrorLine == 3)

        model.focusedDiagramCode = "fail"
        model.focusedDiagramCodeChanged("fail")
        #expect(model.markdownDiagramError == nil)
        await model.waitForRender()
        #expect(model.markdownDiagramError == "Syntax error on line 2")
        #expect(model.markdownDiagramErrorLine == 2)
    }

    @Test func loadDetectsKindAndResetsState() async throws {
        let model = makeModel()
        let url = try temporaryFile("notes.md", text: "```plantuml\nA\n```")
        model.load(url, text: "```plantuml\nA\n```")
        #expect(model.isMarkdownDocument)
        #expect(model.currentFile == url)
        #expect(model.svg.isEmpty)
        await model.waitForRender()
        #expect(model.markdownDiagrams.count == 1)

        model.newDocument()
        #expect(!model.isMarkdownDocument)
        #expect(model.currentFile == nil)
        #expect(model.source == DiagramDocument.starter)
    }

    @Test func autosavesEditsToCurrentFile() async throws {
        let model = makeModel()
        let url = try temporaryFile("diagram.puml", text: "A -> B")
        model.load(url, text: "A -> B", renderImmediately: false)
        model.editSource("A -> C")
        await model.waitForAutosave()
        #expect(try String(contentsOf: url, encoding: .utf8) == "A -> C")
    }

    @Test func doesNotAutosaveUntitledDocument() async {
        let model = makeModel()
        model.editSource("A -> C")
        await model.waitForAutosave()
        #expect(model.currentFile == nil)
    }

    @Test func savingAsMarkdownSwitchesKind() async throws {
        let model = makeModel()
        let url = try temporaryFile("diagram.md", text: "")
        model.write(to: url)
        #expect(model.isMarkdownDocument)
        #expect(model.currentFile == url)
        #expect(try String(contentsOf: url, encoding: .utf8) == DiagramDocument.starter)
    }
}
