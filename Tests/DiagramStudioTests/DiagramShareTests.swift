import AppKit
import Foundation
import Testing
@testable import DiagramStudio
@testable import DiagramStudioCore

/// Returns a 120 × 60 point PDF for any source, and fails for a source that
/// contains "fail".
private final class ShareStubRenderer: DiagramRenderer {
    let id: String
    let displayName = "Stub"

    init(id: String = "plantuml") { self.id = id }

    func render(_ source: String, appearance: DiagramAppearance, folder: URL?) async throws -> String {
        "<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"120\" height=\"60\"></svg>"
    }

    func renderPDF(_ source: String, folder: URL?) async throws -> Data {
        if source.contains("fail") { throw RendererError.renderFailed("Line 2: Syntax error.") }
        let data = NSMutableData()
        var box = CGRect(x: 0, y: 0, width: 120, height: 60)
        guard let consumer = CGDataConsumer(data: data), let context = CGContext(consumer: consumer, mediaBox: &box, nil) else { return Data() }
        context.beginPDFPage(nil)
        context.fill(CGRect(x: 10, y: 10, width: 40, height: 20))
        context.endPDFPage()
        context.closePDF()
        return data as Data
    }
}

/// Writes to a temporary folder only.
@MainActor
struct DiagramShareTests {
    private let registry = RendererRegistry(renderers: [ShareStubRenderer(), ShareStubRenderer(id: "mermaid")])

    private func withFolder(_ body: (URL) async throws -> Void) async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        try await body(folder)
    }

    @Test func sharesTheDocumentFile() async throws {
        let url = URL(fileURLWithPath: "/tmp/Flow.puml")
        let share = DiagramShare(documentURL: url, diagram: DiagramSource("A -> B", renderer: "plantuml"), diagramName: "Flow")
        #expect([.document, .diagramPNG, .diagramPDF].allSatisfy(share.canShare))
        // A diagram file is not shared as a document PDF or Word file.
        #expect(!share.canShare(.documentPDF) && !share.canShare(.documentWord))
        try await withFolder { folder in
            let files = try await share.files(for: .document, registry: registry, in: folder)
            #expect(files == [url])
            // The document's own file is shared, so nothing is written.
            #expect(!FileManager.default.fileExists(atPath: folder.path))
        }
    }

    @Test func sharesNoFileForAnUntitledDocument() async throws {
        let share = DiagramShare(documentURL: nil, diagram: DiagramSource("A -> B", renderer: "plantuml"), diagramName: "Diagram")
        #expect(!share.canShare(.document))
        #expect(share.canShare(.diagramPNG) && share.canShare(.diagramPDF))
        try await withFolder { folder in
            await #expect(throws: RendererError.self) { try await share.files(for: .document, registry: registry, in: folder) }
        }
    }

    @Test func sharesNoDiagramWithoutOne() {
        let share = DiagramShare(documentURL: URL(fileURLWithPath: "/tmp/Notes.md"), diagram: nil, diagramName: "Diagram")
        #expect(share.canShare(.document))
        #expect(!share.canShare(.diagramPNG) && !share.canShare(.diagramPDF))
    }

    @Test func writesThePNGWithTheDragName() async throws {
        let share = DiagramShare(documentURL: nil, diagram: DiagramSource("A -> B", renderer: "plantuml"), diagramName: "Flow")
        try await withFolder { folder in
            let files = try await share.files(for: .diagramPNG, registry: registry, in: folder)
            let file = try #require(files.first)
            #expect(files.count == 1)
            #expect(file.lastPathComponent == "Flow.png")
            #expect(file.deletingLastPathComponent().deletingLastPathComponent().standardizedFileURL == folder.standardizedFileURL)
            // The same light PNG at two pixels per point as Copy Image.
            let png = try #require(NSBitmapImageRep(data: try Data(contentsOf: file)))
            #expect(png.pixelsWide == 240 && png.size == NSSize(width: 120, height: 60))
        }
    }

    @Test func writesThePDF() async throws {
        let share = DiagramShare(documentURL: nil, diagram: DiagramSource("A -> B", renderer: "plantuml"), diagramName: "Flow")
        try await withFolder { folder in
            let file = try #require(try await share.files(for: .diagramPDF, registry: registry, in: folder).first)
            #expect(file.lastPathComponent == "Flow.pdf")
            let pdf = try Data(contentsOf: file)
            #expect(pdf.starts(with: Data("%PDF".utf8)))
        }
    }

    @Test func keepsEachShareInItsOwnFolder() async throws {
        let share = DiagramShare(documentURL: nil, diagram: DiagramSource("A -> B", renderer: "plantuml"), diagramName: "Flow")
        try await withFolder { folder in
            let first = try await share.files(for: .diagramPNG, registry: registry, in: folder)
            let second = try await share.files(for: .diagramPNG, registry: registry, in: folder)
            #expect(first != second)
            #expect(FileManager.default.fileExists(atPath: first[0].path) && FileManager.default.fileExists(atPath: second[0].path))
        }
    }

    @Test func reportsAFailedRender() async throws {
        let share = DiagramShare(documentURL: nil, diagram: DiagramSource("fail", renderer: "plantuml"), diagramName: "Flow")
        try await withFolder { folder in
            await #expect(throws: RendererError.self) { try await share.files(for: .diagramPNG, registry: registry, in: folder) }
            #expect(!FileManager.default.fileExists(atPath: folder.path))
        }
    }

    @Test func sharesAMarkdownDocumentAsPDF() async throws {
        let markdown = "# Fmt\n\nSome **bold** text.\n\n```plantuml\nA -> B\n```\n"
        let share = DiagramShare(documentURL: URL(fileURLWithPath: "/tmp/fmt.md"), markdown: markdown, diagram: nil, diagramName: "Diagram")
        #expect(share.canShare(.documentPDF))
        #expect(share.canShare(.documentWord) == DocumentExporter.isIncluded)
        try await withFolder { folder in
            let file = try #require(try await share.files(for: .documentPDF, registry: registry, in: folder).first)
            #expect(file.lastPathComponent == "fmt.pdf")
            #expect(file.deletingLastPathComponent().deletingLastPathComponent().standardizedFileURL == folder.standardizedFileURL)
            #expect(try Data(contentsOf: file).starts(with: Data("%PDF".utf8)))
        }
    }

    @Test(.enabled(if: DocumentExporter.isIncluded && PandocEngine.isBundled))
    func sharesAMarkdownDocumentAsWord() async throws {
        let share = DiagramShare(documentURL: URL(fileURLWithPath: "/tmp/fmt.md"), markdown: "# Fmt\n\nText.\n", diagram: nil, diagramName: "Diagram")
        try await withFolder { folder in
            let file = try #require(try await share.files(for: .documentWord, registry: registry, in: folder).first)
            #expect(file.lastPathComponent == "fmt.docx")
            // A Word file is a zip archive.
            #expect(try Data(contentsOf: file).starts(with: Data("PK".utf8)))
        }
    }

    @Test func namesAnUntitledDocumentUntitled() async throws {
        let share = DiagramShare(documentURL: nil, markdown: "# Notes\n", diagram: nil, diagramName: "Diagram")
        #expect(!share.canShare(.document) && share.canShare(.documentPDF))
        try await withFolder { folder in
            let file = try #require(try await share.files(for: .documentPDF, registry: registry, in: folder).first)
            #expect(file.lastPathComponent == "Untitled.pdf")
        }
    }

    @Test func sharesNoEmptyMarkdownDocument() async throws {
        let share = DiagramShare(documentURL: URL(fileURLWithPath: "/tmp/fmt.md"), markdown: " \n", diagram: nil, diagramName: "Diagram")
        #expect(!share.canShare(.documentPDF) && !share.canShare(.documentWord))
        try await withFolder { folder in
            await #expect(throws: RendererError.self) { try await share.files(for: .documentPDF, registry: registry, in: folder) }
        }
    }

    /// The App Store build has no pandoc, so its Share menus have no Word item.
    @Test func offersWordOnlyWithPandoc() {
        #expect(DiagramShare.Item.available.contains(.documentWord) == DocumentExporter.isIncluded)
        #expect(DiagramShare.Item.available.first == .document)
    }

    @Test func namesTheDiagramFileAfterTheDocument() {
        let model = DiagramDocumentModel(document: DiagramDocument(text: "@startuml\nA -> B\n@enduml", kind: .plantUML), registry: registry)
        model.fileURLChanged(URL(fileURLWithPath: "/tmp/Login Flow.puml"))
        let share = DiagramShare(model: model)
        #expect(share.documentURL?.lastPathComponent == "Login Flow.puml")
        #expect(share.diagram?.source == model.source)
        #expect(share.diagramName == "Login Flow")
    }

    @Test func namesTheSelectedMarkdownDiagram() async {
        let model = DiagramDocumentModel(document: DiagramDocument(text: "# Notes\n```plantuml\nA -> B\n```\n```plantuml\nC -> D\n```", kind: .markdown), registry: registry,
                                         delays: DiagramDocumentModel.Delays(render: .zero, markdownRender: .zero, focusedDiagramRender: .zero), appearanceSetting: { .system })
        model.fileURLChanged(URL(fileURLWithPath: "/tmp/Notes.md"))
        model.renderDocument()
        await model.waitForRender()
        // Without a selected diagram there is only the document to share.
        #expect(DiagramShare(model: model).diagram == nil)
        #expect(model.focusDiagram(1))
        let share = DiagramShare(model: model)
        #expect(share.diagram?.source == "C -> D")
        #expect(share.diagramName == "Notes Diagram 2")
        #expect(share.markdown == model.document.text && share.documentName == "Notes")
    }
}
