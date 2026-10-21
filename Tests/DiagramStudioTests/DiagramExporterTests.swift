import Testing
@testable import DiagramStudio

/// File > Export lists the diagram exports first, then the document exports.
@Test func exportKindsKeepMenuOrder() {
    #expect(DiagramExporter.Kind.allCases.map(\.menuTitle) == ["SVG…", "PNG…", "PDF…", "Word Document…", "OpenDocument Text…", "HTML Document…", "PDF Document…"])
}
