import Foundation
import Testing
@testable import DiagramStudio
@testable import DiagramStudioCore

struct DocumentExporterTests {
    @Test func replacesEachDiagramBlock() async {
        let markdown = "# Title\n\n```plantuml\nA -> B\n```\n\nMiddle\n\n~~~plantuml\nC -> D\n~~~\n\nEnd"
        let result = await MarkdownDiagramParser().replacingDiagrams(in: markdown) { block in "[\(block.id + 1): \(block.code)]" }
        #expect(result == "# Title\n\n[1: A -> B]\n\nMiddle\n\n[2: C -> D]\n\nEnd")
    }

    @Test func leavesDocumentWithoutDiagramsUnchanged() async {
        let markdown = "Text\n\n```swift\nlet a = 1\n```"
        #expect(await MarkdownDiagramParser().replacingDiagrams(in: markdown) { _ in "X" } == markdown)
    }

    @Test func keepsRangesValidWhenLengthsChange() async {
        let markdown = "😀\n```plantuml\nA\n```\nx\n```plantuml\nB\n```\ny"
        let result = await MarkdownDiagramParser().replacingDiagrams(in: markdown) { block in
            String(repeating: block.code, count: block.id == 0 ? 20 : 1)
        }
        #expect(result == "😀\n\(String(repeating: "A", count: 20))\nx\nB\ny")
    }

    @Test func insertsDPIAfterStartLine() {
        let (source, dpi) = DocumentExporter.sourceWithDPI("@startuml\nA -> B\n@enduml")
        #expect(source == "@startuml\nskinparam dpi 192\nA -> B\n@enduml")
        #expect(dpi == 192)
    }

    @Test func insertsDPIAfterIndentedNamedStartLine() {
        let (source, dpi) = DocumentExporter.sourceWithDPI("' comment\n  @startmindmap name\n* root\n@endmindmap")
        #expect(source == "' comment\n  @startmindmap name\nskinparam dpi 192\n* root\n@endmindmap")
        #expect(dpi == 192)
    }

    @Test func keepsExistingDPI() {
        let code = "@startuml\n  SkinParam  DPI 300\nA -> B\n@enduml"
        let (source, dpi) = DocumentExporter.sourceWithDPI(code)
        #expect(source == code)
        #expect(dpi == nil)
    }

    @Test func leavesSourceWithoutStartLineUnchanged() {
        let (source, dpi) = DocumentExporter.sourceWithDPI("A -> B")
        #expect(source == "A -> B")
        #expect(dpi == nil)
    }

    @Test func formatsWidthAttribute() {
        #expect(DocumentExporter.widthAttribute(inches: 2.5) == "{width=2.50in}")
        #expect(DocumentExporter.widthAttribute(inches: 6) == "{width=6.00in}")
        #expect(DocumentExporter.widthAttribute(inches: 6.01) == "{width=100%}")
    }

    @Test func readsPNGWidth() {
        var png = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0, 0, 0, 13, 0x49, 0x48, 0x44, 0x52])
        png.append(contentsOf: [0x00, 0x00, 0x03, 0x20, 0x00, 0x00, 0x01, 0x00])
        #expect(DocumentExporter.pngWidth(png) == 800)
        #expect(DocumentExporter.pngWidth(Data([0x89, 0x50])) == nil)
        #expect(DocumentExporter.pngWidth(Data(repeating: 0, count: 24)) == nil)
    }
}

@MainActor
struct DiagramExporterTests {
    @Test func explainsWhyNothingCanBeExported() {
        var messages: [String] = []
        let model = DiagramDocumentModel(document: DiagramDocument(text: ""))
        let exporter = DiagramExporter(model: model) { messages.append($0) }
        exporter.exportSVG()
        exporter.exportPNG()
        exporter.exportSource()
        #expect(messages.count == 3)
        #expect(messages.first?.hasPrefix("There is no rendered diagram to export yet.") == true)
        #expect(messages.last == "The document is empty, so there is nothing to export.")
    }
}
