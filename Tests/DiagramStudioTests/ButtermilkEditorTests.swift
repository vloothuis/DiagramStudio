#if canImport(ButtermilkView)
import ButtermilkCore
@testable import DiagramStudio
import XCTest

@MainActor
final class ButtermilkEditorTests: XCTestCase {
    func testDiagramBlocksKeepMilkdown() {
        XCTAssertTrue(ButtermilkEditorSetting.hasDiagramBlock("# A\n\n```plantuml\nA -> B\n```\n"))
        XCTAssertTrue(ButtermilkEditorSetting.hasDiagramBlock("  ~~~mermaid\ngraph TD\n~~~\n"))
        XCTAssertFalse(ButtermilkEditorSetting.hasDiagramBlock("```swift\nlet x = 1\n```\n"))
        XCTAssertFalse(ButtermilkEditorSetting.hasDiagramBlock("Text about plantuml.\n"))
    }

    func testFormattingStateReportsBlockAndTable() throws {
        let view = ButtermilkMarkdownEditorView(markdown: "", command: "", commandPayload: "", commandSequence: 0,
                                                onFormattingState: { _ in }, onChange: { _, _ in }, onError: { _ in }, onReady: {})
        let coordinator = ButtermilkMarkdownEditorView.Coordinator(parent: view)
        let heading = coordinator.makeState("## Title\n")
        XCTAssertEqual(ButtermilkMarkdownEditorView.Coordinator.formatting(heading).blockStyle, "heading2")
        let table = coordinator.makeState("| a | b |\n| - | - |\n| 1 | 2 |\n")
        let state = ButtermilkMarkdownEditorView.Coordinator.formatting(table)
        XCTAssertTrue(state.inTable)
        XCTAssertNotNil(state.table)
    }
}
#endif
