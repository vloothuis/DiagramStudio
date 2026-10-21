import Testing
@testable import DiagramStudio

/// File > Export lists the diagram exports first, then the document exports.
/// The App Store build has no Word and OpenDocument export.
@Test func exportKindsKeepMenuOrder() {
    #if APP_STORE
    #expect(DiagramExporter.Kind.allCases.map(\.menuTitle) == ["SVG…", "PNG…", "PDF…", "HTML Document…", "PDF Document…"])
    #expect(DiagramExporter.Kind.firstDocumentExport == .htmlDocument)
    #else
    #expect(DiagramExporter.Kind.allCases.map(\.menuTitle) == ["SVG…", "PNG…", "PDF…", "Word Document…", "OpenDocument Text…", "HTML Document…", "PDF Document…"])
    #expect(DiagramExporter.Kind.firstDocumentExport == .docx)
    #endif
}

/// A Markdown document has no preview, so only the document exports apply.
@Test func markdownDocumentsOfferOnlyDocumentExports() {
    let available = DiagramExporter.Kind.allCases.filter { $0.isAvailable(isMarkdownDocument: true) }
    #expect(available == (DocumentExporter.isIncluded ? [.docx, .odt] : []) + [.htmlDocument, .pdfDocument])
    #expect(DiagramExporter.Kind.allCases.allSatisfy { $0.isAvailable(isMarkdownDocument: false) })
}

/// ⇧⌘E exports a Markdown document as PDF and a diagram as PNG.
@Test func primaryExportIsAvailable() {
    #expect(DiagramExporter.Kind.primary(isMarkdownDocument: true) == .pdfDocument)
    #expect(DiagramExporter.Kind.primary(isMarkdownDocument: false) == .png)
    for isMarkdownDocument in [true, false] {
        #expect(DiagramExporter.Kind.primary(isMarkdownDocument: isMarkdownDocument).isAvailable(isMarkdownDocument: isMarkdownDocument))
    }
}
