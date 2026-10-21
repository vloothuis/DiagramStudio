import AppKit
import Foundation
import Testing
@testable import DiagramStudio
@testable import DiagramStudioCore

/// Returns an SVG and a 120 × 60 point PDF for any source, and fails for a
/// source that contains "fail". A source that contains "html" gets an SVG
/// with an HTML label, as Mermaid writes them.
private final class DragStubRenderer: DiagramRenderer {
    let id: String
    let displayName = "Stub"

    init(id: String = "plantuml") { self.id = id }

    func render(_ source: String, appearance: DiagramAppearance, folder: URL?) async throws -> String {
        if source.contains("fail") { throw RendererError.renderFailed("Line 2: Syntax error.") }
        let label = source.contains("html") ? "<foreignObject width=\"10\" height=\"10\"><div>A</div></foreignObject>" : ""
        return "<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"120\" height=\"60\">\(label)</svg>"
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

/// Writes to private pasteboards and a temporary folder only.
@MainActor
struct DiagramDragTests {
    private let pasteboard = NSPasteboard(name: NSPasteboard.Name("DiagramStudioTests.\(UUID().uuidString)"))
    private let registry = RendererRegistry(renderers: [DragStubRenderer(), DragStubRenderer(id: "mermaid")])

    private func preparedDrag(_ source: String, renderer: String = "plantuml", fileName: String = "Flow") async throws -> DiagramDrag {
        let drag = try #require(DiagramDrag(DiagramSource(source, renderer: renderer)!, fileName: fileName, registry: registry))
        await drag.waitForRender()
        return drag
    }

    private func written(_ writer: DiagramDragWriter) throws -> NSPasteboardItem {
        pasteboard.clearContents()
        #expect(pasteboard.writeObjects([writer]))
        return try #require(pasteboard.pasteboardItems?.first)
    }

    @Test func offersImagesThenTheFileThenSVG() async throws {
        defer { pasteboard.releaseGlobally() }
        let item = try written(try await preparedDrag("A -> B").writer())
        // Apps that take the first type they read get the PNG, as with Copy Image.
        #expect(Array(item.types.prefix(3)) == [.png, .pdf, .tiff])
        #expect(item.types.contains(NSPasteboard.PasteboardType("com.apple.NSFilePromiseItemMetaData")))
        #expect(item.types.suffix(2) == [DiagramClipboard.svgType, DiagramDragWriter.markerType])
        let png = try #require(item.data(forType: .png).flatMap(NSBitmapImageRep.init(data:)))
        #expect(png.pixelsWide == 240 && png.size == NSSize(width: 120, height: 60))
        #expect(item.data(forType: .pdf)?.starts(with: Data("%PDF".utf8)) == true)
        #expect(item.data(forType: .tiff).flatMap(NSBitmapImageRep.init(data:))?.pixelsWide == 240)
        #expect(item.data(forType: DiagramClipboard.svgType).flatMap { String(data: $0, encoding: .utf8) }?.hasPrefix("<svg") == true)
        // No text, so a text field does not take the drop as text.
        #expect(item.string(forType: .string) == nil)
    }

    @Test func leavesOutSVGWithHTMLLabels() async throws {
        defer { pasteboard.releaseGlobally() }
        let item = try written(try await preparedDrag("graph TD\nA[html]", renderer: "mermaid").writer())
        #expect(!item.types.contains(DiagramClipboard.svgType))
        #expect(item.types.contains(.png) && item.types.contains(.pdf))
    }

    @Test func writesThePromisedFile() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let writer = try await preparedDrag("A -> B").writer()
        let name = writer.filePromiseProvider(writer, fileNameForType: writer.fileType)
        #expect(name == "Flow.png" && writer.fileType == "public.png")
        let url = folder.appendingPathComponent(name)
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            writer.filePromiseProvider(writer, writePromiseTo: url) { error in
                if let error { continuation.resume(throwing: error) } else { continuation.resume() }
            }
        }
        #expect(try Data(contentsOf: url) == writer.contents?.png)
    }

    @Test func offersOnlyTheFileBeforeTheRenderFinishes() async throws {
        defer { pasteboard.releaseGlobally() }
        let drag = try #require(DiagramDrag(DiagramSource("A -> B", renderer: "plantuml")!, fileName: "Flow", registry: registry))
        let early = drag.writer()
        if early.contents == nil {
            let item = try written(early)
            #expect(!item.types.contains(.png) && !item.types.contains(.pdf))
            #expect(item.types.contains(DiagramDragWriter.markerType))
        }
        // The file waits for the render.
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("Flow.png")
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            early.filePromiseProvider(early, writePromiseTo: url) { error in
                if let error { continuation.resume(throwing: error) } else { continuation.resume() }
            }
        }
        #expect(try NSBitmapImageRep(data: Data(contentsOf: url))?.pixelsWide == 240)
    }

    @Test func failsTheFileWhenTheRenderFails() async throws {
        let drag = try #require(DiagramDrag(DiagramSource("fail", renderer: "plantuml")!, fileName: "Flow", registry: registry))
        await drag.waitForRender()
        let writer = drag.writer()
        #expect(writer.contents == nil)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).png")
        await #expect(throws: RendererError.self) {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                writer.filePromiseProvider(writer, writePromiseTo: url) { error in
                    if let error { continuation.resume(throwing: error) } else { continuation.resume() }
                }
            }
        }
        #expect(!FileManager.default.fileExists(atPath: url.path))
    }

    @Test func reusesTheDragOfTheSameDiagram() async throws {
        let diagram = DiagramSource("A -> B", renderer: "plantuml")!
        let first = try #require(DiagramDrag.make(diagram, fileName: "Flow", registry: registry, reusing: nil))
        #expect(DiagramDrag.make(diagram, fileName: "Flow", registry: registry, reusing: first) === first)
        #expect(DiagramDrag.make(DiagramSource("A -> C", renderer: "plantuml"), fileName: "Flow", registry: registry, reusing: first) !== first)
        #expect(DiagramDrag.make(nil, fileName: "Flow", registry: registry, reusing: first) == nil)
        // A failed render is tried again.
        let failing = DiagramSource("fail", renderer: "plantuml")!
        let failed = try #require(DiagramDrag.make(failing, fileName: "Flow", registry: registry, reusing: nil))
        await failed.waitForRender()
        #expect(DiagramDrag.make(failing, fileName: "Flow", registry: registry, reusing: failed) !== failed)
        // Without its renderer there is nothing to drag.
        #expect(DiagramDrag.make(DiagramSource("A", renderer: "other"), fileName: "Flow", registry: registry, reusing: nil) == nil)
    }

    @Test func namesTheFile() throws {
        let plain = DiagramSource("A -> B", renderer: "plantuml")!
        let titled = DiagramSource("title Login: Flow\nA -> B", renderer: "plantuml")!
        let mermaid = DiagramSource("---\ntitle: Sales/Q1\n---\ngraph TD", renderer: "mermaid")!
        let file = URL(fileURLWithPath: "/tmp/Order Process.puml")
        #expect(DiagramDragName.forFile(titled, fileURL: file) == "Order Process")
        #expect(DiagramDragName.forFile(titled, fileURL: nil) == "Login- Flow")
        #expect(DiagramDragName.forFile(plain, fileURL: nil) == "Diagram")

        let notes = URL(fileURLWithPath: "/tmp/Notes.md")
        #expect(DiagramDragName.forMarkdownDiagram(mermaid, index: 0, fileURL: notes) == "Sales-Q1")
        #expect(DiagramDragName.forMarkdownDiagram(plain, index: 2, fileURL: notes) == "Notes Diagram 3")
        #expect(DiagramDragName.forMarkdownDiagram(plain, index: 0, fileURL: nil) == "Diagram 1")

        #expect(DiagramDragName.clean("..hidden\nname\t ") == "hidden name")
        #expect(DiagramDragName.clean(" . ") == nil)
        #expect(DiagramDragName.clean(String(repeating: "x", count: 300))?.count == 100)
    }

    @Test func opensOnlyDocumentDrops() {
        let folder = URL(fileURLWithPath: "/tmp")
        let documents = ["a.puml", "b.MMD", "c.md", "d.markdown", "e.wsd"].map { folder.appendingPathComponent($0) }
        #expect(DocumentDrop.documentURLs(documents) == documents)
        // Images, other files and links stay with the view that gets the drop.
        #expect(DocumentDrop.documentURLs(documents + [folder.appendingPathComponent("photo.png")]) == nil)
        #expect(DocumentDrop.documentURLs([folder.appendingPathComponent("notes.txt")]) == nil)
        #expect(DocumentDrop.documentURLs([URL(string: "https://example.com/a.md")!]) == nil)
        #expect(DocumentDrop.documentURLs([]) == nil)
    }
}
