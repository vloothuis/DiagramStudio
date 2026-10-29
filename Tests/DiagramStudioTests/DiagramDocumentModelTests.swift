import Foundation
import Testing
import UniformTypeIdentifiers
@testable import DiagramStudio
@testable import DiagramStudioCore

/// Records the sources it renders and returns them wrapped in SVG after an
/// optional delay. It fails when the source contains "fail", and reports a
/// missing engine when it contains "engine". Results in `cached` are returned
/// without rendering. A dark render is marked in the SVG.
private final class StubRenderer: DiagramRenderer {
    let id: String
    let displayName = "Stub"
    var delay: Duration = .zero
    var cached: [String: String] = [:]
    private(set) var rendered: [String] = []
    private(set) var appearances: [DiagramAppearance] = []

    init(id: String = "plantuml") { self.id = id }

    func cachedRender(_ source: String, appearance: DiagramAppearance) -> String? { appearance == .light ? cached[source] : nil }

    func render(_ source: String, appearance: DiagramAppearance, folder: URL?) async throws -> String {
        rendered.append(source)
        appearances.append(appearance)
        if delay > .zero { try await Task.sleep(for: delay) }
        if source.contains("engine") { throw RendererError.engineUnavailable("The renderer is missing.") }
        if source.contains("fail") { throw RendererError.renderFailed("Syntax error on line 2") }
        return appearance == .dark ? "<svg dark>\(source)</svg>" : "<svg>\(source)</svg>"
    }
}

struct DiagramDocumentTests {
    @Test func detectsKindFromExtension() {
        #expect(DiagramDocument.Kind(url: URL(fileURLWithPath: "/a/b.md")) == .markdown)
        #expect(DiagramDocument.Kind(url: URL(fileURLWithPath: "/a/b.MARKDOWN")) == .markdown)
        #expect(DiagramDocument.Kind(url: URL(fileURLWithPath: "/a/b.puml")) == .plantUML)
        #expect(DiagramDocument.Kind(url: URL(fileURLWithPath: "/a/b.txt")) == .plantUML)
        #expect(DiagramDocument.Kind(url: URL(fileURLWithPath: "/a/md")) == .plantUML)
        #expect(DiagramDocument.Kind(url: URL(fileURLWithPath: "/a/b.mmd")) == .mermaid)
        #expect(DiagramDocument.Kind(url: URL(fileURLWithPath: "/a/b.Mermaid")) == .mermaid)
    }

    @Test func mapsKindsToRenderers() {
        #expect(DiagramDocument.Kind.plantUML.rendererID == "plantuml")
        #expect(DiagramDocument.Kind.mermaid.rendererID == "mermaid")
        #expect(DiagramDocument.Kind.markdown.rendererID == nil)
        let registry = RendererRegistry()
        #expect(registry.ids == ["mermaid", "plantuml"])
        #expect(registry.displayName(for: "mermaid") == "Mermaid")
        #expect(registry.renderer(for: "mermaid") is MermaidRenderer)
    }

    @Test func detectsKindFromContentType() {
        #expect(DiagramDocument.Kind(contentType: .markdownText) == .markdown)
        #expect(DiagramDocument.Kind(contentType: .plantUMLSource) == .plantUML)
        #expect(DiagramDocument.Kind(contentType: .plainText) == .plantUML)
        #expect(DiagramDocument.Kind.markdown.contentType == .markdownText)
        #expect(DiagramDocument.Kind.plantUML.contentType == .plantUMLSource)
        #expect(DiagramDocument.Kind(contentType: .mermaidSource) == .mermaid)
        #expect(DiagramDocument.Kind.mermaid.contentType == .mermaidSource)
    }

    @Test func readsAndWritesUTF8() throws {
        let document = try DiagramDocument(data: Data("# Café\n".utf8), contentType: .markdownText)
        #expect(document == DiagramDocument(text: "# Café\n", kind: .markdown))
        #expect(document.data == Data("# Café\n".utf8))
        #expect(try DiagramDocument(data: Data("A -> B".utf8), contentType: .plainText).kind == .plantUML)
    }

    @Test func rejectsTextThatIsNotUTF8() throws {
        let latin1 = try #require("Caf\u{E9}".data(using: .isoLatin1))
        #expect(throws: DocumentReadError.notUTF8(fileName: "notes.md")) {
            try DiagramDocument(data: latin1, contentType: .markdownText, fileName: "notes.md")
        }
        #expect(throws: DocumentReadError.notUTF8(fileName: nil)) { try DiagramDocument(data: Data([0xFF, 0xFE, 0xFD]), contentType: .plantUMLSource) }
    }

    @Test func explainsReadErrors() {
        let error = DocumentReadError.notUTF8(fileName: "notes.md")
        #expect(error.localizedDescription == "“notes.md” could not be opened because it is not UTF-8 text.")
        #expect(error.recoverySuggestion?.contains("Save the file as UTF-8") == true)
        #expect(DocumentReadError.notAFile(fileName: nil).localizedDescription == "The file could not be opened because it is not a text file.")
    }

    @Test func wrapsSingleDiagramForExport() {
        #expect(DiagramDocument(text: "A -> B").exportMarkdown == "```plantuml\nA -> B\n```\n")
        #expect(DiagramDocument(text: "graph TD", kind: .mermaid).exportMarkdown == "```mermaid\ngraph TD\n```\n")
        #expect(DiagramDocument(text: "# Title", kind: .markdown).exportMarkdown == "# Title")
    }

    @Test func replacesBlockCode() throws {
        let document = DiagramDocument(text: "x\n```plantuml\nA\n```\ny", kind: .markdown)
        let block = try #require(MarkdownDiagramParser().parse(document.text).first)
        #expect(document.replacingCode(of: block, with: "B -> C") == "x\n```plantuml\nB -> C\n```\ny")
        #expect(DiagramDocument(text: "x", kind: .markdown).replacingCode(of: block, with: "B") == nil)
    }

    @Test func fillsEmptyBlock() throws {
        let document = DiagramDocument(text: "x\n```plantuml\n```\ny", kind: .markdown)
        let block = try #require(MarkdownDiagramParser().parse(document.text).first)
        #expect(document.replacingCode(of: block, with: "A -> B") == "x\n```plantuml\nA -> B\n```\ny")
        #expect(document.replacingCode(of: block, with: "") == document.text)
    }
}

@MainActor
struct DiagramDocumentModelTests {
    private static let noDelays = DiagramDocumentModel.Delays(render: .zero, markdownRender: .zero, focusedDiagramRender: .zero)

    private func makeModel(_ document: DiagramDocument = DiagramDocument(), renderer: StubRenderer = StubRenderer(), appearanceSetting: @escaping @MainActor () -> DiagramAppearanceSetting = { .system },
                           themeSetting: @escaping @MainActor () -> DiagramTheme = { .softPastel }) -> DiagramDocumentModel {
        DiagramDocumentModel(document: document, registry: RendererRegistry(renderers: [renderer]), delays: Self.noDelays, appearanceSetting: appearanceSetting, themeSetting: themeSetting)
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

    @Test func updatesTheOutlineWithTheDiagrams() async {
        let model = makeModel(DiagramDocument(text: "", kind: .markdown))
        model.markdownChanged("# One\n```plantuml\nA\n```")
        #expect(model.outline.isEmpty)
        await model.waitForRender()
        #expect(model.outline.map(\.title) == ["One", "Diagram 1"])

        // A title typed in the inspector shows at once.
        #expect(model.focusDiagram(0))
        model.focusedDiagramCode = "title Flow\nA"
        model.focusedDiagramCodeChanged("title Flow\nA")
        #expect(model.outline.map(\.title) == ["One", "Flow"])
        await model.waitForRender()

        model.fileURLChanged(URL(fileURLWithPath: "/tmp/diagram.puml"))
        #expect(model.outline.isEmpty)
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

        // The error stays while the code is edited, so the editor can keep it
        // at the line it moved to, until the new code has rendered.
        model.focusedDiagramCode = "fail"
        model.focusedDiagramCodeChanged("fail")
        #expect(model.markdownDiagramError == "Broken")
        await model.waitForRender()
        #expect(model.focusedDiagramDiagnostic == SourceDiagnostic(message: "Syntax error on line 2", line: 2, source: "fail"))
        #expect(model.markdownDiagramErrorLine == 2)

        model.focusedDiagramCode = "A"
        model.focusedDiagramCodeChanged("A")
        await model.waitForRender()
        #expect(model.focusedDiagramDiagnostic == nil)
    }

    @Test func diagnosticNamesTheSourceThatFailed() async {
        let model = makeModel()
        model.scheduleRender("fail 1")
        await model.waitForRender()
        #expect(model.sourceDiagnostic == SourceDiagnostic(message: "Syntax error on line 2", source: "fail 1"))
        #expect(model.sourceDiagnostic?.line == 2)
        // The same error in other source is a new diagnostic, so the editor marks its line again.
        model.scheduleRender("fail 2")
        await model.waitForRender()
        #expect(model.sourceDiagnostic?.source == "fail 2")
        model.scheduleRender("ok")
        await model.waitForRender()
        #expect(model.sourceDiagnostic == nil)
    }

    @Test func clearsFocusWhenAskedAndKeepsTrackingDiagrams() async throws {
        let model = makeModel(DiagramDocument(text: "```plantuml\nA\n```", kind: .markdown))
        model.renderDocument()
        await model.waitForRender()
        try #require(model.focusDiagram(0))
        model.diagramRenderFailed(0, message: "Broken", line: 1)
        model.clearDiagramFocus()
        #expect(model.focusedDiagramID == nil)
        #expect(model.focusedDiagramCode.isEmpty)
        #expect(model.markdownDiagramError == nil)

        model.markdownChanged("```plantuml\nB\n```\n```plantuml\nC\n```")
        await model.waitForRender()
        #expect(model.markdownDiagrams.map(\.code) == ["B", "C"])
    }

    @Test func rendersEachDiagramWithTheRendererItsFenceNames() async throws {
        let plantUML = StubRenderer(), mermaid = StubRenderer(id: "mermaid")
        let model = DiagramDocumentModel(document: DiagramDocument(text: "```plantuml\nA\n```\n```mermaid\ngraph TD\n```", kind: .markdown), registry: RendererRegistry(renderers: [plantUML, mermaid]), delays: Self.noDelays, appearanceSetting: { .light })
        model.renderDocument()
        await model.waitForRender()
        #expect(model.markdownDiagrams.map(\.renderer) == ["plantuml", "mermaid"])

        #expect(try await model.renderEmbeddedDiagram("graph LR", renderer: "mermaid") == "<svg>graph LR</svg>")
        try #require(model.focusDiagram(1))
        model.focusedDiagramCode = "graph TD\nA --> B"
        model.focusedDiagramCodeChanged("graph TD\nA --> B")
        await model.waitForRender()
        #expect(mermaid.rendered == ["graph LR", "graph TD\nA --> B"])
        #expect(plantUML.rendered.isEmpty)
        #expect(model.source == "```plantuml\nA\n```\n```mermaid\ngraph TD\nA --> B\n```")
    }

    @Test func mermaidFileRendersWithMermaid() async {
        let mermaid = StubRenderer(id: "mermaid")
        let model = DiagramDocumentModel(document: DiagramDocument(text: "graph TD", kind: .mermaid), registry: RendererRegistry(renderers: [StubRenderer(), mermaid]), delays: Self.noDelays, appearanceSetting: { .light })
        #expect(model.selectedRenderer == "mermaid")
        model.renderDocument()
        await model.waitForRender()
        #expect(mermaid.rendered == ["graph TD"])

        // Saving under a PlantUML name chooses PlantUML.
        model.fileURLChanged(URL(fileURLWithPath: "/tmp/diagram.puml"))
        #expect(model.selectedRenderer == "plantuml")
        model.fileURLChanged(URL(fileURLWithPath: "/tmp/diagram.mmd"))
        #expect(model.selectedRenderer == "mermaid")
    }

    @Test func keepsFocusWhileTheDiagramIsUnchanged() async throws {
        let model = makeModel(DiagramDocument(text: "x\n```plantuml\nA\n```", kind: .markdown))
        model.renderDocument()
        await model.waitForRender()
        try #require(model.focusDiagram(0))
        model.markdownChanged("x y\n```plantuml\nA\n```")
        await model.waitForRender()
        #expect(model.focusedDiagramID == 0)

        // The inspector reports its code before the document has it.
        model.focusedDiagramCode = "A -> B"
        model.markdownChanged("x y z\n```plantuml\nA\n```")
        await model.waitForRender()
        #expect(model.focusedDiagramID == 0)
        model.focusedDiagramCodeChanged("A -> B")
        model.markdownChanged(model.source + "\nmore")
        await model.waitForRender()
        #expect(model.focusedDiagram?.code == "A -> B")
    }

    /// The Markdown editor reports its text a moment after each change from
    /// the inspector. A report from before the inspector's last change keeps
    /// that change and the focus.
    @Test func ignoresMarkdownTextThatIsBehindTheInspector() async throws {
        let model = makeModel(DiagramDocument(text: "x\n```plantuml\nA\n```", kind: .markdown))
        model.renderDocument()
        await model.waitForRender()
        try #require(model.focusDiagram(0))
        for code in ["AB", "ABC"] {
            model.focusedDiagramCode = code
            model.focusedDiagramCodeChanged(code)
        }
        model.markdownChanged("x\n```plantuml\nAB\n```")
        await model.waitForRender()
        #expect(model.source == "x\n```plantuml\nABC\n```")
        #expect(model.focusedDiagram?.code == "ABC")

        // Text that changes more than the focused block is taken.
        model.markdownChanged("y\n```plantuml\nABC\n```")
        await model.waitForRender()
        #expect(model.source == "y\n```plantuml\nABC\n```")
        #expect(model.focusedDiagramID == 0)
    }

    @Test func editsTheFocusedDiagramBeforeTheNextDiagramSearch() async throws {
        let model = makeModel(DiagramDocument(text: "x\n```plantuml\nA\n```", kind: .markdown), renderer: StubRenderer())
        model.renderDocument()
        await model.waitForRender()
        try #require(model.focusDiagram(0))
        // The text moves the block before the delayed search has run.
        model.markdownChanged("longer intro\n```plantuml\nA\n```")
        model.focusedDiagramCode = "B"
        model.focusedDiagramCodeChanged("B")
        #expect(model.source == "longer intro\n```plantuml\nB\n```")
        await model.waitForRender()
        #expect(model.focusedDiagram?.code == "B")
    }

    @Test func clearsFocusWhenTheDiagramDisappearsOrChanges() async throws {
        let model = makeModel(DiagramDocument(text: "```plantuml\nA\n```\n```plantuml\nB\n```", kind: .markdown))
        model.renderDocument()
        await model.waitForRender()
        try #require(model.focusDiagram(1))
        model.markdownChanged("```plantuml\nA\n```")
        await model.waitForRender()
        #expect(model.focusedDiagramID == nil)
        #expect(model.markdownDiagrams.map(\.code) == ["A"])

        try #require(model.focusDiagram(0))
        model.markdownChanged("```plantuml\nOther\n```")
        await model.waitForRender()
        #expect(model.focusedDiagramID == nil)
        #expect(model.focusedDiagram == nil)
    }

    @Test func reportsEditsButNotRenders() async throws {
        let model = makeModel(DiagramDocument(text: "```plantuml\nA\n```", kind: .markdown))
        var edits = 0
        model.onEdit = { _ in edits += 1 }
        model.renderDocument()
        await model.waitForRender()
        #expect(edits == 0)

        model.markdownChanged(model.source)
        #expect(edits == 0)
        model.markdownChanged("```plantuml\nB\n```")
        #expect(edits == 1)
        await model.waitForRender()

        try #require(model.focusDiagram(0))
        model.focusedDiagramCodeChanged("B")
        #expect(edits == 1)
        model.focusedDiagramCode = "C"
        model.focusedDiagramCodeChanged("C")
        #expect(edits == 2)

        let diagram = makeModel()
        diagram.onEdit = { _ in edits += 1 }
        diagram.editSource("A -> C")
        #expect(edits == 3)
    }

    @Test func reportsWhenAnUndoRestoresTheSavedFile() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).puml")
        try Data("A -> B".utf8).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        let model = makeModel(DiagramDocument(text: "A -> B"))
        var reports: [Bool] = []
        model.onEdit = { reports.append($0) }

        model.fileURLChanged(url)
        model.editSource("A -> C")
        model.editSource("A -> B")
        model.editSource("A -> C", isUndoOrRedo: true)
        model.editSource("A -> B", isUndoOrRedo: true)
        #expect(reports == [false, false, false, true])
    }

    @Test func untitledDocumentCountsItsOpeningTextAsSaved() {
        let model = makeModel(DiagramDocument(text: "A -> B"))
        var reports: [Bool] = []
        model.onEdit = { reports.append($0) }
        model.editSource("A -> C")
        model.editSource("A -> B")
        model.editSource("A -> C", isUndoOrRedo: true)
        model.editSource("A -> B", isUndoOrRedo: true)
        #expect(reports == [false, false, false, true])
    }

    @Test func markdownUndoRestoresTheSavedFile() async throws {
        let text = "# Notes\n\n```plantuml\nA\n```\n"
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).md")
        try Data(text.utf8).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        let model = makeModel(DiagramDocument(text: text, kind: .markdown))
        model.fileURLChanged(url)
        await model.waitForRender()
        var reports: [Bool] = []
        model.onEdit = { reports.append($0) }

        model.markdownChanged("# Notes!\n\n```plantuml\nA\n```\n")
        model.markdownChanged(text, isUndoOrRedo: true)
        #expect(reports == [false, true])

        // An undo in the diagram inspector also returns to the saved file.
        await model.waitForRender()
        try #require(model.focusDiagram(0))
        model.focusedDiagramCode = "B"
        model.focusedDiagramCodeChanged("B")
        model.focusedDiagramCode = "A"
        model.focusedDiagramCodeChanged("A", isUndoOrRedo: true)
        #expect(reports == [false, true, false, true])
        #expect(model.source == text)
    }

    @Test func eachModelStartsANewUndoHistory() {
        // Revert and reloads replace the model, so the editors reset their history.
        #expect(makeModel().historyID != makeModel().historyID)
    }

    @Test func savingUnderMarkdownNameSwitchesKind() async {
        let model = makeModel(DiagramDocument(text: "```plantuml\nA\n```"))
        model.fileURLChanged(nil)
        #expect(!model.isMarkdownDocument)

        let url = URL(fileURLWithPath: "/tmp/notes.md")
        model.fileURLChanged(url)
        #expect(model.fileURL == url)
        #expect(model.isMarkdownDocument)
        await model.waitForRender()
        #expect(model.markdownDiagrams.map(\.code) == ["A"])

        model.fileURLChanged(URL(fileURLWithPath: "/tmp/notes.puml"))
        #expect(!model.isMarkdownDocument)
        #expect(model.markdownDiagrams.isEmpty)
    }

    @Test func reloadKeepsRendererAndPreview() async {
        let previous = makeModel(renderer: StubRenderer(id: "other"))
        previous.selectRenderer("other")
        await previous.waitForRender()
        let reloaded = makeModel(DiagramDocument(text: "A -> C"), renderer: StubRenderer(id: "other"))
        reloaded.adoptViewState(from: previous)
        #expect(reloaded.selectedRenderer == "other")
        #expect(reloaded.svg == "<svg>\(DiagramDocument.starter)</svg>")
        #expect(reloaded.source == "A -> C")

        let markdown = makeModel(DiagramDocument(text: "# T", kind: .markdown))
        markdown.adoptViewState(from: previous)
        #expect(markdown.svg.isEmpty)
    }

    @Test func rendersUnchangedSourceOnce() async {
        let renderer = StubRenderer()
        let model = makeModel(renderer: renderer)
        model.renderDocument()
        model.renderDocument()
        await model.waitForRender()
        // The view appears again, the renderer is chosen again, or the text is set to what it was.
        model.renderDocument()
        model.selectRenderer("plantuml")
        model.scheduleRender(DiagramDocument.starter)
        await model.waitForRender()
        #expect(renderer.rendered == [DiagramDocument.starter])
    }

    @Test func returningToTheRenderedSourceCancelsThePendingRender() async {
        let renderer = StubRenderer()
        let model = makeModel(DiagramDocument(text: "A"), renderer: renderer)
        model.renderDocument()
        await model.waitForRender()
        model.scheduleRender("B")
        model.scheduleRender("A")
        await model.waitForRender()
        #expect(renderer.rendered == ["A"])
        #expect(model.svg == "<svg>A</svg>")
    }

    @Test func rendersAgainAfterSourceErrorsOnlyWhenTheSourceChanges() async {
        let renderer = StubRenderer()
        let model = makeModel(DiagramDocument(text: "fail"), renderer: renderer)
        model.renderDocument()
        await model.waitForRender()
        model.renderDocument()
        await model.waitForRender()
        #expect(renderer.rendered == ["fail"])
        #expect(model.error == "Syntax error on line 2")
    }

    @Test func rendersAgainAfterEngineFailures() async {
        let renderer = StubRenderer()
        let model = makeModel(DiagramDocument(text: "engine"), renderer: renderer)
        model.renderDocument()
        await model.waitForRender()
        model.renderDocument()
        await model.waitForRender()
        #expect(renderer.rendered == ["engine", "engine"])
    }

    @Test func rendersAgainWhenTheAppearanceChanges() async throws {
        let renderer = StubRenderer()
        var setting = DiagramAppearanceSetting.system
        let model = makeModel(DiagramDocument(text: "A"), renderer: renderer, appearanceSetting: { setting })
        // Before the first render, the appearance only sets how it will render.
        model.setSystemAppearance(.dark)
        #expect(renderer.rendered.isEmpty)
        model.renderDocument()
        await model.waitForRender()
        #expect(model.svg == "<svg dark>A</svg>")
        #expect(model.diagramRevision == 1)

        model.setSystemAppearance(.light)
        await model.waitForRender()
        #expect(model.svg == "<svg>A</svg>")
        #expect(model.diagramRevision == 2)

        // A fixed setting ignores the window.
        setting = .light
        model.setSystemAppearance(.dark)
        await model.waitForRender()
        #expect(renderer.appearances == [.dark, .light])
        #expect(model.diagramRevision == 2)
        setting = .dark
        model.appearanceChanged()
        await model.waitForRender()
        #expect(renderer.appearances == [.dark, .light, .dark])
        #expect(model.diagramRevision == 3)
    }

    @Test func rendersAgainWhenTheThemeChanges() async throws {
        let renderer = StubRenderer()
        var theme = DiagramTheme.softPastel
        let model = makeModel(DiagramDocument(text: "A"), renderer: renderer, appearanceSetting: { .light }, themeSetting: { theme })
        model.renderDocument()
        await model.waitForRender()
        #expect(renderer.rendered == ["A"])
        #expect(model.svgInput?.theme == .softPastel)
        model.appearanceChanged()
        await model.waitForRender()
        #expect(renderer.rendered == ["A"], "The same theme does not render again.")
        let revision = model.diagramRevision
        theme = .graphite
        model.appearanceChanged()
        await model.waitForRender()
        #expect(renderer.rendered == ["A", "A"])
        #expect(model.svgInput?.theme == .graphite)
        #expect(model.diagramRevision == revision + 1, "Markdown documents reload their diagrams.")
        theme = .classic
        model.appearanceChanged()
        await model.waitForRender()
        #expect(renderer.rendered == ["A", "A", "A"])
    }

    /// Light exports of a light preview render again after a theme change.
    @Test func exportsInTheCurrentTheme() async throws {
        let renderer = StubRenderer()
        var theme = DiagramTheme.softPastel
        let model = makeModel(DiagramDocument(text: "A"), renderer: renderer, appearanceSetting: { .light }, themeSetting: { theme })
        model.renderDocument()
        await model.waitForRender()
        _ = try await model.lightSVG()
        #expect(renderer.rendered == ["A"])
        theme = .notes
        _ = try await model.lightSVG()
        #expect(renderer.rendered == ["A", "A"])
    }

    /// Another process can change the theme, such as a second copy of the
    /// app or `defaults write`. UserDefaults posts no didChangeNotification
    /// for that, so open documents must observe the setting itself.
    @Test func rendersAgainWhenAnotherProcessChangesTheTheme() async throws {
        let suiteName = "com.adaptiveconstant.diagramstudio.tests.\(UUID().uuidString)"
        let settings = try #require(UserDefaults(suiteName: suiteName))
        defer { settings.removePersistentDomain(forName: suiteName) }
        settings.set(DiagramTheme.softPastel.rawValue, forKey: DiagramTheme.key)
        let renderer = StubRenderer()
        let model = DiagramDocumentModel(document: DiagramDocument(text: "A"), registry: RendererRegistry(renderers: [renderer]), delays: Self.noDelays,
                                         appearanceSetting: { .light }, themeSetting: { DiagramTheme.chosen(defaults: settings) }, settings: settings)
        model.renderDocument()
        await model.waitForRender()
        #expect(renderer.rendered == ["A"])

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/defaults")
        process.arguments = ["write", suiteName, DiagramTheme.key, DiagramTheme.graphite.rawValue]
        try process.run()
        process.waitUntilExit()
        // The model waits 400 ms after a change; a busy computer takes longer.
        for _ in 0..<100 where model.svgInput?.theme != .graphite {
            try await Task.sleep(for: .milliseconds(100))
            await model.waitForRender()
        }
        #expect(model.svgInput?.theme == .graphite)
        #expect(renderer.rendered == ["A", "A"])
    }

    /// A change of the system's Increase Contrast setting renders open
    /// documents again, in the effective theme. The test posts the app's
    /// notification on its own center and never reads the real setting.
    @Test func rendersAgainWhenTheSystemContrastChanges() async throws {
        let suiteName = "com.adaptiveconstant.diagramstudio.tests.\(UUID().uuidString)"
        let settings = try #require(UserDefaults(suiteName: suiteName))
        defer { settings.removePersistentDomain(forName: suiteName) }
        settings.set(DiagramTheme.graphite.rawValue, forKey: DiagramTheme.key)
        let notifications = NotificationCenter()
        let renderer = StubRenderer()
        var increased = false
        let model = DiagramDocumentModel(document: DiagramDocument(text: "A"), registry: RendererRegistry(renderers: [renderer]), delays: Self.noDelays,
                                         appearanceSetting: { .light }, themeSetting: { DiagramTheme.effective(defaults: settings, systemIncreasesContrast: increased) },
                                         settings: settings, notifications: notifications)
        model.renderDocument()
        await model.waitForRender()
        #expect(model.svgInput?.theme == .graphite)

        func waitForTheme(_ theme: DiagramTheme) async throws {
            // The model waits 400 ms after a change; a busy computer takes longer.
            for _ in 0..<100 where model.svgInput?.theme != theme {
                try await Task.sleep(for: .milliseconds(100))
                await model.waitForRender()
            }
        }
        increased = true
        notifications.post(name: SystemContrast.didChangeNotification, object: nil)
        try await waitForTheme(.increasedContrast)
        #expect(model.svgInput?.theme == .increasedContrast)
        #expect(settings.string(forKey: DiagramTheme.key) == DiagramTheme.graphite.rawValue, "The chosen theme stays.")

        // Turning the Settings checkbox off brings the chosen theme back.
        settings.set(false, forKey: DiagramTheme.followsIncreaseContrastKey)
        try await waitForTheme(.graphite)
        #expect(model.svgInput?.theme == .graphite)

        settings.set(true, forKey: DiagramTheme.followsIncreaseContrastKey)
        try await waitForTheme(.increasedContrast)
        increased = false
        notifications.post(name: SystemContrast.didChangeNotification, object: nil)
        try await waitForTheme(.graphite)
        #expect(model.svgInput?.theme == .graphite)
        #expect(renderer.rendered == ["A", "A", "A", "A", "A"])
    }

    @Test func rendersEmbeddedDiagramsInTheAppearance() async throws {
        let model = makeModel(DiagramDocument(text: "", kind: .markdown), appearanceSetting: { .dark })
        #expect(try await model.renderEmbeddedDiagram("A", renderer: "plantuml") == "<svg dark>A</svg>")
    }

    @Test func exportsADarkPreviewLight() async throws {
        let renderer = StubRenderer()
        let model = makeModel(DiagramDocument(text: "A"), renderer: renderer, appearanceSetting: { .dark })
        model.renderDocument()
        await model.waitForRender()
        #expect(model.svg == "<svg dark>A</svg>")
        #expect(try await model.lightSVG() == "<svg>A</svg>")
    }

    @Test func showsACachedResultWithoutRendering() {
        let renderer = StubRenderer()
        renderer.cached["A"] = "<svg>cached</svg>"
        let model = makeModel(DiagramDocument(text: "A"), renderer: renderer)
        model.renderDocument()
        #expect(model.svg == "<svg>cached</svg>")
        #expect(renderer.rendered.isEmpty)
    }

    @Test func reloadWithTheSameTextDoesNotRender() async {
        let renderer = StubRenderer()
        let previous = makeModel(renderer: renderer)
        previous.renderDocument()
        await previous.waitForRender()
        let reloaded = makeModel(renderer: renderer)
        reloaded.adoptViewState(from: previous)
        reloaded.renderDocument()
        await reloaded.waitForRender()
        #expect(renderer.rendered == [DiagramDocument.starter])

        let changed = makeModel(DiagramDocument(text: "A -> C"), renderer: renderer)
        changed.adoptViewState(from: previous)
        changed.renderDocument()
        await changed.waitForRender()
        #expect(renderer.rendered == [DiagramDocument.starter, "A -> C"])
    }

    @Test func savingUnderTheSameKindDoesNotRender() async {
        let renderer = StubRenderer()
        let model = makeModel(DiagramDocument(text: "```plantuml\nA\n```", kind: .markdown), renderer: renderer)
        model.fileURLChanged(URL(fileURLWithPath: "/tmp/a.md"))
        await model.waitForRender()
        #expect(renderer.rendered.isEmpty)

        model.fileURLChanged(URL(fileURLWithPath: "/tmp/a.puml"))
        model.fileURLChanged(URL(fileURLWithPath: "/tmp/b.puml"))
        model.renderDocument()
        await model.waitForRender()
        #expect(renderer.rendered == ["```plantuml\nA\n```"])
    }

    @Test func sharesRendersOfTheSameDiagram() async throws {
        let renderer = StubRenderer()
        renderer.delay = .milliseconds(50)
        let model = makeModel(renderer: renderer)
        async let first = model.renderEmbeddedDiagram("A", renderer: "plantuml")
        async let second = model.renderEmbeddedDiagram("A", renderer: "plantuml")
        let results = try await [first, second]
        #expect(results == ["<svg>A</svg>", "<svg>A</svg>"])
        #expect(renderer.rendered == ["A"])
        await #expect(throws: RendererError.self) { try await model.renderEmbeddedDiagram("A", renderer: "mermaid") }
    }

    @Test func focusedDiagramUsesTheEditorsRender() async throws {
        let renderer = StubRenderer()
        let model = makeModel(DiagramDocument(text: "```plantuml\nA\n```", kind: .markdown), renderer: renderer)
        model.renderDocument()
        await model.waitForRender()
        try #require(model.focusDiagram(0))

        // The editor requests the new image before the inspector's own render runs.
        model.focusedDiagramCode = "B"
        model.focusedDiagramCodeChanged("B")
        #expect(try await model.renderEmbeddedDiagram("B", renderer: "plantuml") == "<svg>B</svg>")
        await model.waitForRender()
        #expect(renderer.rendered == ["B"])
        #expect(model.svg == "<svg>B</svg>")

        // The inspector renders first; the editor's request then uses that result.
        model.focusedDiagramCode = "C"
        model.focusedDiagramCodeChanged("C")
        await model.waitForRender()
        #expect(try await model.renderEmbeddedDiagram("C", renderer: "plantuml") == "<svg>C</svg>")
        #expect(renderer.rendered == ["B", "C"])
    }

    @Test func focusedDiagramShowsTheErrorAgainWhenTheCodeReturns() async throws {
        let renderer = StubRenderer()
        let model = makeModel(DiagramDocument(text: "```plantuml\nfail\n```", kind: .markdown), renderer: renderer)
        model.renderDocument()
        await model.waitForRender()
        try #require(model.focusDiagram(0))
        model.focusedDiagramCode = "fail 2"
        model.focusedDiagramCodeChanged("fail 2")
        await model.waitForRender()
        model.focusedDiagramCode = "fail 3"
        model.focusedDiagramCodeChanged("fail 3")
        model.focusedDiagramCode = "fail 2"
        model.focusedDiagramCodeChanged("fail 2")
        await model.waitForRender()
        #expect(renderer.rendered == ["fail 2"])
        #expect(model.markdownDiagramError == "Syntax error on line 2")
    }

    @Test func fileSnapshotsTheEditedText() throws {
        let file = DiagramFile(document: DiagramDocument(text: "# Notes", kind: .markdown))
        #expect(file.model.isMarkdownDocument)
        file.model.markdownChanged("# Notes\n\nMore")
        #expect(try file.snapshot(contentType: .markdownText) == DiagramDocument(text: "# Notes\n\nMore", kind: .markdown))
        #expect(DiagramFile().model.source == DiagramDocument.starter)
    }
}

/// Checks that the document types in Info.plist match the types the app reads and writes.
struct InfoPlistDocumentTypeTests {
    private func infoPlist() throws -> [String: Any] {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Resources/Info.plist")
        let plist = try PropertyListSerialization.propertyList(from: Data(contentsOf: url), format: nil)
        return try #require(plist as? [String: Any])
    }

    @Test func declaresEachDocumentType() throws {
        let plist = try infoPlist()
        let documentTypes = try #require(plist["CFBundleDocumentTypes"] as? [[String: Any]])
        let handled = documentTypes.flatMap { $0["LSItemContentTypes"] as? [String] ?? [] }
        #expect(handled == DiagramDocument.contentTypes.map(\.identifier))
        #expect(documentTypes.allSatisfy { $0["CFBundleTypeRole"] as? String == "Editor" && $0["LSHandlerRank"] != nil })

        let declarations = try #require(plist["UTImportedTypeDeclarations"] as? [[String: Any]])
        let declared = declarations.compactMap { $0["UTTypeIdentifier"] as? String }
        #expect(declared == [UTType.plantUMLSource.identifier, UTType.mermaidSource.identifier, UTType.markdownText.identifier])
    }

    @Test func declaresFileExtensions() throws {
        let declarations = try #require(try infoPlist()["UTImportedTypeDeclarations"] as? [[String: Any]])
        func extensions(_ type: UTType) -> [String] {
            let declaration = declarations.first { $0["UTTypeIdentifier"] as? String == type.identifier }
            return (declaration?["UTTypeTagSpecification"] as? [String: Any])?["public.filename-extension"] as? [String] ?? []
        }
        #expect(extensions(.plantUMLSource) == ["puml", "plantuml", "pu", "iuml", "wsd"])
        #expect(extensions(.markdownText) == ["md", "markdown"])
        #expect(extensions(.mermaidSource) == ["mmd", "mermaid"])
        for pathExtension in extensions(.mermaidSource) {
            #expect(DiagramDocument.Kind(url: URL(fileURLWithPath: "/a/b.\(pathExtension)")) == .mermaid)
        }
        for pathExtension in extensions(.markdownText) {
            #expect(DiagramDocument.Kind(url: URL(fileURLWithPath: "/a/b.\(pathExtension)")) == .markdown)
        }
        for pathExtension in extensions(.plantUMLSource) {
            #expect(DiagramDocument.Kind(url: URL(fileURLWithPath: "/a/b.\(pathExtension)")) == .plantUML)
        }
    }
}
