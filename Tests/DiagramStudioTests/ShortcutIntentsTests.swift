import AppIntents
import AppKit
import Foundation
import Testing
@testable import DiagramStudio
@testable import DiagramStudioCore

/// Returns an SVG that names the renderer, and fails for a source that
/// contains "fail".
private struct IntentStubRenderer: DiagramRenderer {
    let id: String
    let displayName = "Stub"

    func render(_ source: String, appearance: DiagramAppearance, folder: URL?) async throws -> String {
        if source.contains("fail") { throw RendererError.renderFailed("Line 2: Syntax error.") }
        return "<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"120\" height=\"60\"><text>\(id) \(appearance == .light ? "light" : "dark")</text></svg>"
    }

    func renderPNG(_ source: String, folder: URL?) async throws -> Data { Data("png \(id)".utf8) }
    func renderPDF(_ source: String, folder: URL?) async throws -> Data { Data("pdf \(id)".utf8) }
}

@MainActor
struct ShortcutIntentsTests {
    nonisolated static let packageDirectory = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    private let actions = ShortcutActions(registry: RendererRegistry(renderers: [IntentStubRenderer(id: "plantuml"), IntentStubRenderer(id: "mermaid")]))

    private func withFolder(_ body: (URL) async throws -> Void) async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try await body(folder)
    }

    /// Export Document offers Word and OpenDocument only in the build that
    /// includes pandoc.
    @Test func offersWordAndOpenDocumentWithPandoc() {
        let formats = ShortcutDocumentFormat.allCases.map(\.rawValue)
        #expect(formats == ["pdf", "html"] + (DocumentExporter.isIncluded ? ["docx", "odt"] : []))
        #expect(Set(ShortcutDocumentFormat.caseDisplayRepresentations.keys) == Set(ShortcutDocumentFormat.allCases))
    }

    @Test func rendersTextWithPlantUMLAsPNGByDefault() async throws {
        let intent = RenderDiagramIntent()
        intent.text = "A -> B"
        intent.format = .png
        let file = try await intent.image(actions: actions)
        #expect(file.filename == "Diagram.png")
        #expect(file.type == .png)
        #expect(file.data == Data("png plantuml".utf8))
    }

    @Test func choosesTheRendererFromTheFileName() async throws {
        let intent = RenderDiagramIntent()
        intent.file = IntentFile(data: Data("graph TD\nA --> B".utf8), filename: "Flow.mmd")
        intent.format = .pdf
        let file = try await intent.image(actions: actions)
        #expect(file.filename == "Flow.pdf")
        #expect(file.data == Data("pdf mermaid".utf8))
        // A chosen renderer wins over the file name.
        intent.renderer = .plantuml
        #expect(try await intent.image(actions: actions).data == Data("pdf plantuml".utf8))
    }

    @Test func rendersLightSVG() async throws {
        let intent = RenderDiagramIntent()
        intent.text = "graph TD\nA --> B"
        intent.renderer = .mermaid
        intent.format = .svg
        let file = try await intent.image(actions: actions)
        #expect(file.filename == "Diagram.svg")
        #expect(String(decoding: file.data, as: UTF8.self).contains("mermaid light"))
    }

    @Test func reportsMissingInputMarkdownAndRenderErrors() async throws {
        let intent = RenderDiagramIntent()
        intent.format = .png
        await #expect(throws: ShortcutError.self) { try await intent.image(actions: actions) }
        intent.text = "  \n"
        await #expect(throws: ShortcutError.self) { try await intent.image(actions: actions) }
        intent.file = IntentFile(data: Data("# Notes".utf8), filename: "Notes.md")
        await #expect(throws: ShortcutError.self) { try await intent.image(actions: actions) }
        intent.file = IntentFile(data: Data([0xFF, 0xFE, 0x00]), filename: "Bad.puml")
        await #expect(throws: ShortcutError.self) { try await intent.image(actions: actions) }
        intent.file = nil
        intent.text = "fail"
        intent.format = .svg
        do {
            _ = try await intent.image(actions: actions)
            Issue.record("A failed render must throw.")
        } catch {
            #expect(error.localizedDescription == ShortcutActions.renderFailed.localizedDescription)
        }
    }

    /// HTML export keeps the image rules of File > Export: files outside the
    /// document's folder and `file:` URLs are left out.
    @Test func exportsSanitisedHTML() async throws {
        try await withFolder { folder in
            let markdown = """
            # Plan

            ```mermaid
            graph TD
            A --> B
            ```

            ![secret](/etc/hosts) ![link](file:///etc/hosts) ![up](../outside.png)
            """
            let url = folder.appendingPathComponent("Plan.md")
            try markdown.write(to: url, atomically: true, encoding: .utf8)
            let intent = ExportDocumentIntent()
            intent.file = IntentFile(fileURL: url)
            intent.format = .html
            let file = try await intent.document(actions: actions)
            #expect(file.filename == "Plan.html")
            let html = String(decoding: file.data, as: UTF8.self)
            #expect(html.contains("Plan"))
            #expect(html.contains("<text>mermaid light</text>"))
            #expect(!html.contains("/etc/hosts"))
            #expect(!html.contains("outside.png\""))
        }
    }

    @Test func exportsADiagramFileAsADocumentWithThatDiagram() async throws {
        let intent = ExportDocumentIntent()
        intent.file = IntentFile(data: Data("A -> B".utf8), filename: "Flow.puml")
        intent.format = .html
        let html = String(decoding: try await intent.document(actions: actions).data, as: UTF8.self)
        #expect(html.contains("<text>plantuml light</text>"))
    }

    @Test func exportsAPDF() async throws {
        let intent = ExportDocumentIntent()
        intent.file = IntentFile(data: Data("# Title\n\nSome text.".utf8), filename: "Notes.md")
        intent.format = .pdf
        let file = try await intent.document(actions: actions)
        #expect(file.filename == "Notes.pdf")
        #expect(file.data.starts(with: Data("%PDF".utf8)))
    }

    @Test func reportsAnEmptyDocument() async throws {
        let intent = ExportDocumentIntent()
        intent.file = IntentFile(data: Data("\n".utf8), filename: "Empty.md")
        intent.format = .pdf
        await #expect(throws: ShortcutError.self) { try await intent.document(actions: actions) }
    }

    @Test func newDiagramUsesTheTextOrAStarter() {
        let intent = NewDiagramIntent()
        intent.kind = .mermaid
        #expect(intent.document == DiagramDocument(text: DiagramDocument.mermaidStarter, kind: .mermaid))
        intent.text = "graph LR\nA --> B"
        #expect(intent.document == DiagramDocument(text: "graph LR\nA --> B", kind: .mermaid))
        intent.kind = .markdown
        intent.text = nil
        #expect(intent.document == DiagramDocument(text: "", kind: .markdown))
        intent.kind = .plantuml
        #expect(intent.document == DiagramDocument())
        // File > New still gets the PlantUML starter.
        #expect(NewDocumentRequest.take() == DiagramDocument())
    }

    /// Checks the App Intents metadata in the app that build-app.sh built,
    /// when there is one.
    @Test(.enabled(if: FileManager.default.fileExists(atPath: packageDirectory.appendingPathComponent("Diagram Studio.app").path)))
    func builtAppHasTheIntentsMetadata() throws {
        let url = Self.packageDirectory.appendingPathComponent("Diagram Studio.app/Contents/Resources/Metadata.appintents/extract.actionsdata")
        let metadata = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        let actions = try #require(metadata["actions"] as? [String: [String: Any]])
        #expect(Set(actions.keys) == ["RenderDiagramIntent", "ExportDocumentIntent", "NewDiagramIntent", "RunScriptIntent"])
        #expect(actions["RenderDiagramIntent"]?["openAppWhenRun"] as? Bool == false)
        #expect(actions["RunScriptIntent"]?["openAppWhenRun"] as? Bool == false)
        #expect(actions["ExportDocumentIntent"]?["openAppWhenRun"] as? Bool == false)
        #expect(actions["NewDiagramIntent"]?["openAppWhenRun"] as? Bool == true)
        let shortcuts = try #require(metadata["autoShortcuts"] as? [[String: Any]])
        #expect(Set(shortcuts.compactMap { $0["actionIdentifier"] as? String }) == Set(actions.keys))
    }
}
