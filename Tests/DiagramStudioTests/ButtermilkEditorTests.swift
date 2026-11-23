#if canImport(ButtermilkView)
import AppKit
import ButtermilkCore
@testable import DiagramStudio
import XCTest

@MainActor
final class ButtermilkEditorTests: XCTestCase {
    static func pdf(width: CGFloat, height: CGFloat) -> Data {
        let view = NSView(frame: NSRect(x: 0, y: 0, width: width, height: height))
        return view.dataWithPDF(inside: view.bounds)
    }

    func testPreviewRendererReadsPDFAndCapsSize() async throws {
        var asked: [String] = []
        let renderer = ButtermilkDiagramRenderer { source, id in
            asked.append(id)
            return source == "big" ? Self.pdf(width: 20000, height: 100) : Self.pdf(width: 120, height: 40)
        }
        let small = try await renderer.image(for: "a", language: "puml")
        XCTAssertEqual(small.size, NSSize(width: 120, height: 40))
        let big = try await renderer.image(for: "big", language: "mermaid")
        XCTAssertEqual(big.size.width, ButtermilkDiagramRenderer.maxSide)
        XCTAssertEqual(asked, ["plantuml", "mermaid"])
    }

    func testPreviewRendererRejectsNonImage() async {
        let renderer = ButtermilkDiagramRenderer { _, _ in Data("not pdf".utf8) }
        do { _ = try await renderer.image(for: "a", language: "d2"); XCTFail("expected an error") } catch {}
    }

    func testFormattingStateReportsBlockAndTable() throws {
        let view = ButtermilkMarkdownEditorView(markdown: "", command: "", commandPayload: "", commandSequence: 0,
                                                onFormattingState: { _ in }, onChange: { _, _ in }, onError: { _ in }, onReady: {}, renderDiagram: { _, _ in Data() })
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
