import AppKit
import Foundation
import Testing
@testable import DiagramStudio
@testable import DiagramStudioCore

/// Returns an SVG and a 120 × 60 point PDF for any source, and fails for a
/// source that contains "fail". It records the appearances it renders in.
private final class ClipboardStubRenderer: DiagramRenderer {
    let id = "plantuml"
    let displayName = "Stub"
    private(set) var appearances: [DiagramAppearance] = []

    func render(_ source: String, appearance: DiagramAppearance) async throws -> String {
        appearances.append(appearance)
        if source.contains("fail") { throw RendererError.renderFailed("Line 2: Syntax error.") }
        return "<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"120\" height=\"60\"/>"
    }

    func renderPDF(_ source: String) async throws -> Data {
        if source.contains("fail") { throw RendererError.renderFailed("Line 2: Syntax error.") }
        let data = NSMutableData()
        var box = CGRect(x: 0, y: 0, width: 120, height: 60)
        guard let consumer = CGDataConsumer(data: data), let context = CGContext(consumer: consumer, mediaBox: &box, nil) else { return Data() }
        context.beginPDFPage(nil)
        context.setFillColor(.black)
        context.fill(CGRect(x: 10, y: 10, width: 40, height: 20))
        context.endPDFPage()
        context.closePDF()
        return data as Data
    }
}

/// Writes to a private pasteboard, never to the general one.
@MainActor
struct DiagramClipboardTests {
    private let pasteboard = NSPasteboard(name: NSPasteboard.Name("DiagramStudioTests.\(UUID().uuidString)"))
    private let diagram = DiagramSource("A -> B", renderer: "plantuml")!

    private func copy(_ format: DiagramClipboard.Format, renderer: ClipboardStubRenderer = ClipboardStubRenderer()) async throws -> NSPasteboardItem {
        #expect(try await DiagramClipboard(pasteboard: pasteboard).copy(diagram, as: format, renderer: renderer))
        let items = try #require(pasteboard.pasteboardItems)
        #expect(items.count == 1)
        return try #require(items.first)
    }

    @Test func copiesAnImageAsPNGThenPDFThenTIFF() async throws {
        defer { pasteboard.releaseGlobally() }
        let item = try await copy(.image)
        #expect(item.types == [.png, .pdf, .tiff])
        // No text, so a text field pastes the image, and no SVG.
        #expect(item.string(forType: .string) == nil)
        let png = try #require(item.data(forType: .png).flatMap(NSBitmapImageRep.init(data:)))
        #expect(png.pixelsWide == 240 && png.pixelsHigh == 120)
        // The PNG records twice the resolution, so apps place it at the diagram's size.
        #expect(png.size == NSSize(width: 120, height: 60))
        #expect(item.data(forType: .pdf)?.starts(with: Data("%PDF".utf8)) == true)
        let tiff = try #require(item.data(forType: .tiff).flatMap(NSBitmapImageRep.init(data:)))
        #expect(tiff.pixelsWide == 240 && tiff.size == NSSize(width: 120, height: 60))
    }

    @Test func copiesOtherFormats() async throws {
        defer { pasteboard.releaseGlobally() }
        let png = try await copy(.png)
        #expect(png.types == [.png])

        let renderer = ClipboardStubRenderer()
        let svg = try await copy(.svg, renderer: renderer)
        #expect(svg.types == [DiagramClipboard.svgType, .string])
        #expect(DiagramClipboard.svgType.rawValue == "public.svg-image")
        #expect(svg.string(forType: .string)?.hasPrefix("<svg") == true)
        #expect(svg.data(forType: DiagramClipboard.svgType).flatMap { String(data: $0, encoding: .utf8) } == svg.string(forType: .string))
        // Copies are light, like exports.
        #expect(renderer.appearances == [.light])

        let source = try await copy(.source)
        #expect(source.types == [.string])
        #expect(source.string(forType: .string) == "A -> B")
    }

    /// Uses the bundled mermaid.js, and stops early when WebKit cannot load it.
    @Test func copiesAMermaidDiagramAtTwiceItsSize() async throws {
        defer { pasteboard.releaseGlobally() }
        let renderer = MermaidRenderer(cache: RenderCache(directory: nil))
        let source = try #require(DiagramSource("graph TD\nA --> B", renderer: "mermaid"))
        let svg: String
        do { svg = try await renderer.render(source.source, appearance: .light) } catch RendererError.mermaidUnavailable { return }
        let width = try #require(svg.firstMatch(of: #/width="(\d+)"/#).flatMap { Int($0.output.1) })
        #expect(try await DiagramClipboard(pasteboard: pasteboard).copy(source, as: .image, renderer: renderer))
        let png = try #require(pasteboard.data(forType: .png).flatMap(NSBitmapImageRep.init(data:)))
        #expect(png.pixelsWide == width * 2)
        #expect(pasteboard.availableType(from: [.pdf]) == .pdf)
    }

    @Test func keepsThePasteboardWhenTheRenderFails() async throws {
        defer { pasteboard.releaseGlobally() }
        pasteboard.clearContents()
        pasteboard.setString("earlier", forType: .string)
        let failing = try #require(DiagramSource("fail", renderer: "plantuml"))
        await #expect(throws: RendererError.self) {
            try await DiagramClipboard(pasteboard: pasteboard).copy(failing, as: .image, renderer: ClipboardStubRenderer())
        }
        #expect(pasteboard.string(forType: .string) == "earlier")
    }

    @Test func reportsTheResultInTheStatus() async throws {
        defer { pasteboard.releaseGlobally() }
        let copier = DiagramCopier()
        copier.clipboard = DiagramClipboard(pasteboard: pasteboard)
        let registry = RendererRegistry(renderers: [ClipboardStubRenderer()])
        copier.copy(diagram, as: .image, registry: registry)
        #expect(copier.status == .copying)
        await copier.waitForCopy()
        #expect(copier.status == .copied("Copied diagram as image"))

        copier.copy(DiagramSource("fail", renderer: "plantuml"), as: .image, registry: registry)
        await copier.waitForCopy()
        #expect(copier.status == .failed("Could not copy the diagram: Line 2: Syntax error."))
    }

    @Test func hasNothingToCopyWithoutADiagram() async {
        #expect(DiagramSource(" \n", renderer: "plantuml") == nil)
        let registry = RendererRegistry(renderers: [ClipboardStubRenderer()])
        let delays = DiagramDocumentModel.Delays(render: .zero, markdownRender: .zero, focusedDiagramRender: .zero)

        let file = DiagramDocumentModel(document: DiagramDocument(text: "A -> B"), registry: registry, delays: delays, engineSettings: { "" }, appearanceSetting: { .light })
        #expect(file.copyableDiagram == diagram)
        file.editSource("")
        #expect(file.copyableDiagram == nil)

        let markdown = DiagramDocumentModel(document: DiagramDocument(text: "x\n```plantuml\nA\n```\n```mermaid\ngraph TD\n```", kind: .markdown), registry: registry, delays: delays, engineSettings: { "" }, appearanceSetting: { .light })
        markdown.renderDocument()
        await markdown.waitForRender()
        // Edit > Copy Diagram needs a focused diagram in a Markdown document.
        #expect(markdown.copyableDiagram == nil)
        #expect(markdown.markdownDiagram(1) == DiagramSource("graph TD", renderer: "mermaid"))
        #expect(markdown.markdownDiagram(2) == nil)
        #expect(markdown.focusDiagram(0))
        #expect(markdown.copyableDiagram == DiagramSource("A", renderer: "plantuml"))
        markdown.clearDiagramFocus()
        #expect(markdown.copyableDiagram == nil)
    }
}
