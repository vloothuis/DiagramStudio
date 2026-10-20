import Foundation
import Testing
import UniformTypeIdentifiers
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

    @Test func detectsKindFromContentType() {
        #expect(DiagramDocument.Kind(contentType: .markdownText) == .markdown)
        #expect(DiagramDocument.Kind(contentType: .plantUMLSource) == .plantUML)
        #expect(DiagramDocument.Kind(contentType: .plainText) == .plantUML)
        #expect(DiagramDocument.Kind.markdown.contentType == .markdownText)
        #expect(DiagramDocument.Kind.plantUML.contentType == .plantUMLSource)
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
    private static let noDelays = DiagramDocumentModel.Delays(render: .zero, markdownRender: .zero, focusedDiagramRender: .zero)

    private func makeModel(_ document: DiagramDocument = DiagramDocument(), renderer: StubRenderer = StubRenderer()) -> DiagramDocumentModel {
        DiagramDocumentModel(document: document, registry: RendererRegistry(renderers: [renderer]), diagramRenderer: renderer, delays: Self.noDelays)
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
        model.onEdit = { edits += 1 }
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
        diagram.onEdit = { edits += 1 }
        diagram.editSource("A -> C")
        #expect(edits == 3)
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
        #expect(declared == [UTType.plantUMLSource.identifier, UTType.markdownText.identifier])
    }

    @Test func declaresFileExtensions() throws {
        let declarations = try #require(try infoPlist()["UTImportedTypeDeclarations"] as? [[String: Any]])
        func extensions(_ type: UTType) -> [String] {
            let declaration = declarations.first { $0["UTTypeIdentifier"] as? String == type.identifier }
            return (declaration?["UTTypeTagSpecification"] as? [String: Any])?["public.filename-extension"] as? [String] ?? []
        }
        #expect(extensions(.plantUMLSource) == ["puml", "plantuml", "pu", "iuml", "wsd"])
        #expect(extensions(.markdownText) == ["md", "markdown"])
        for pathExtension in extensions(.markdownText) {
            #expect(DiagramDocument.Kind(url: URL(fileURLWithPath: "/a/b.\(pathExtension)")) == .markdown)
        }
        for pathExtension in extensions(.plantUMLSource) {
            #expect(DiagramDocument.Kind(url: URL(fileURLWithPath: "/a/b.\(pathExtension)")) == .plantUML)
        }
    }
}
