import AppKit
import Foundation
import PDFKit
import Testing
@testable import DiagramStudio
@testable import DiagramStudioCore

/// Returns an SVG with a label and a 120 × 60 point PDF with a black box at
/// (10, 10, 40, 20) for any source.
private final class PrintStubRenderer: DiagramRenderer {
    let id = "plantuml"
    let displayName = "Stub"

    func render(_ source: String, appearance: DiagramAppearance, folder: URL?) async throws -> String {
        #"<svg xmlns="http://www.w3.org/2000/svg" width="1600" height="400" viewBox="0 0 1600 400"><text x="10" y="40" font-size="30">PrintedDiagramLabel</text></svg>"#
    }

    func renderPDF(_ source: String, folder: URL?) async throws -> Data {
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

/// Prints only to PDF files, never to a printer.
@MainActor
struct DocumentPrinterTests {
    private let registry = RendererRegistry(renderers: [PrintStubRenderer()])

    private func printToPDF(_ content: DocumentPrinter.Content, configure: (NSPrintInfo) -> Void = { _ in }, fitsToPage: Bool = true) async throws -> PDFDocument {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("DiagramStudio-\(UUID().uuidString).pdf")
        defer { try? FileManager.default.removeItem(at: url) }
        let info = DocumentPrinter.defaultPrintInfo(from: NSPrintInfo(dictionary: [:]))
        info.dictionary()[NSPrintInfo.AttributeKey.jobDisposition] = NSPrintInfo.JobDisposition.save
        info.dictionary()[NSPrintInfo.AttributeKey.jobSavingURL] = url
        info.paperSize = NSSize(width: 595.28, height: 841.89)
        configure(info)
        #expect(try await DocumentPrinter.print(content, title: "Report", info: info, registry: registry, window: nil, fitsToPage: fitsToPage))
        return try #require(PDFDocument(url: url))
    }

    /// The bounds of the dark pixels of the first page, in points from the bottom left.
    private func inkBounds(_ pdf: PDFDocument) throws -> CGRect {
        let data = try #require(pdf.dataRepresentation())
        let bitmap = try PDFRasterizer.bitmap(fromPDF: data, scale: 1)
        var minX = Int.max, minY = Int.max, maxX = -1, maxY = -1
        for y in 0..<bitmap.pixelsHigh { for x in 0..<bitmap.pixelsWide {
            guard let color = bitmap.colorAt(x: x, y: y), color.brightnessComponent < 0.5 else { continue }
            minX = min(minX, x); maxX = max(maxX, x); minY = min(minY, y); maxY = max(maxY, y)
        } }
        guard maxX >= 0 else { return .null }
        // Bitmap rows run from the top.
        return CGRect(x: minX, y: bitmap.pixelsHigh - 1 - maxY, width: maxX - minX + 1, height: maxY - minY + 1)
    }

    @Test func fitsAndCentresDiagrams() {
        let area = CGRect(x: 0, y: 0, width: 400, height: 600)
        #expect(DiagramPrintView.diagramRect(size: CGSize(width: 200, height: 100), in: area, fitsToPage: true) == CGRect(x: 0, y: 200, width: 400, height: 200))
        #expect(DiagramPrintView.diagramRect(size: CGSize(width: 100, height: 300), in: area, fitsToPage: true) == CGRect(x: 100, y: 0, width: 200, height: 600))
        #expect(DiagramPrintView.diagramRect(size: CGSize(width: 200, height: 100), in: area, fitsToPage: false) == CGRect(x: 100, y: 250, width: 200, height: 100))
        // At actual size, a large diagram stays centred and is clipped.
        #expect(DiagramPrintView.diagramRect(size: CGSize(width: 800, height: 100), in: area, fitsToPage: false) == CGRect(x: -200, y: 250, width: 800, height: 100))
        #expect(DiagramPrintView.diagramRect(size: .zero, in: area, fitsToPage: true) == .zero)
    }

    @Test func usesTheAreaWithinTheMarginsAtTheChosenScale() {
        let info = DocumentPrinter.defaultPrintInfo(from: NSPrintInfo(dictionary: [:]))
        #expect(info.leftMargin == HTMLPrinter.margin && info.topMargin == HTMLPrinter.margin)
        info.paperSize = NSSize(width: 612, height: 792)
        func isClose(_ size: NSSize, _ width: CGFloat, _ height: CGFloat) -> Bool { abs(size.width - width) < 0.01 && abs(size.height - height) < 0.01 }
        #expect(isClose(DiagramPrintView.printableSize(info), 500, 680))
        info.scalingFactor = 0.5
        #expect(isClose(DiagramPrintView.printableSize(info), 1000, 1360))
    }

    @Test func printsOnlyDocumentsWithContent() {
        let delays = DiagramDocumentModel.Delays(render: .zero, markdownRender: .zero, focusedDiagramRender: .zero)
        func model(_ text: String, _ kind: DiagramDocument.Kind) -> DiagramDocumentModel {
            DiagramDocumentModel(document: DiagramDocument(text: text, kind: kind), registry: registry, delays: delays, appearanceSetting: { .light })
        }
        #expect(model("A -> B", .plantUML).printContent == .diagram(DiagramSource("A -> B", renderer: "plantuml")!))
        #expect(model(" \n", .plantUML).printContent == nil)
        #expect(model("# Title", .markdown).printContent == .markdown("# Title", baseDirectory: nil))
        #expect(model("\n\n", .markdown).printContent == nil)
    }

    @Test func printsTheExportedPageOfAMarkdownDocument() async throws {
        let paragraphs = (1...80).map { "Paragraph \($0) of the printed document." }.joined(separator: "\n\n")
        let markdown = "# Report\n\n```plantuml\nA -> B\n```\n\n\(paragraphs)\n"
        let pdf = try await printToPDF(.markdown(markdown, baseDirectory: nil))
        #expect(pdf.pageCount > 1)
        let size = try #require(pdf.page(at: 0)?.bounds(for: .mediaBox).size)
        #expect(abs(size.width - 595.28) < 1 && abs(size.height - 841.89) < 1)
        let text = try #require(pdf.string)
        #expect(text.contains("Report") && text.contains("PrintedDiagramLabel") && text.contains("Paragraph 80"))

        // Landscape paper and a smaller scale give fewer, wider pages.
        let scaled = try await printToPDF(.markdown(markdown, baseDirectory: nil)) { info in
            info.orientation = .landscape
            info.scalingFactor = 0.5
        }
        let landscape = try #require(scaled.page(at: 0)?.bounds(for: .mediaBox).size)
        #expect(landscape.width > landscape.height)
        #expect(scaled.pageCount < pdf.pageCount)
    }

    @Test func printsADiagramOnOnePage() async throws {
        let diagram = DiagramSource("A -> B", renderer: "plantuml")!
        let fitted = try await printToPDF(.diagram(diagram))
        #expect(fitted.pageCount == 1)
        let size = try #require(fitted.page(at: 0)?.bounds(for: .mediaBox).size)
        #expect(abs(size.width - 595.28) < 1 && abs(size.height - 841.89) < 1)
        // The diagram fills the width within the margins, so its box of 40 × 20
        // points of 120 grows about four times, centred on the page.
        let scale = (595.28 - 2 * HTMLPrinter.margin) / 120
        let ink = try inkBounds(fitted)
        #expect(abs(ink.width - 40 * scale) < 3 && abs(ink.height - 20 * scale) < 3)
        let diagramOrigin = CGPoint(x: HTMLPrinter.margin, y: 841.89 / 2 - 30 * scale)
        #expect(abs(ink.minX - (diagramOrigin.x + 10 * scale)) < 3 && abs(ink.minY - (diagramOrigin.y + 10 * scale)) < 3)

        let actual = try await printToPDF(.diagram(diagram), fitsToPage: false)
        let actualInk = try inkBounds(actual)
        #expect(abs(actualInk.width - 40) < 2 && abs(actualInk.height - 20) < 2)
        #expect(abs(actualInk.minX - (595.28 / 2 - 50)) < 2 && abs(actualInk.minY - (841.89 / 2 - 20)) < 2)
    }
}
