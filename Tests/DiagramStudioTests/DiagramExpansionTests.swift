import Foundation
import SwiftUI
import Testing
@testable import DiagramStudio
import DiagramStudioCore

struct DiagramExpansionTests {
    static let packageDirectory = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

    private func block(_ id: Int, _ code: String) -> MarkdownDiagramBlock {
        MarkdownDiagramBlock(id: id, code: code, range: NSRange(location: 0, length: 0), blockRange: NSRange(location: 0, length: 0))
    }

    /// The inspected diagram comes first, then the one the editor reports.
    /// An empty diagram or one that no longer exists is not a target.
    @Test func targetPrefersTheInspectedDiagram() {
        let diagrams = [block(0, "@startuml\nA -> B\n@enduml"), block(1, "flowchart LR\n A --> B"), block(2, " \n")]
        #expect(DiagramExpansion.target(inspected: 1, reported: 0, diagrams: diagrams) == 1)
        #expect(DiagramExpansion.target(inspected: nil, reported: 0, diagrams: diagrams) == 0)
        #expect(DiagramExpansion.target(inspected: 7, reported: 1, diagrams: diagrams) == 1)
        #expect(DiagramExpansion.target(inspected: nil, reported: 2, diagrams: diagrams) == nil)
        #expect(DiagramExpansion.target(inspected: nil, reported: nil, diagrams: diagrams) == nil)
    }

    @Test func titleAndSymbolFollowTheState() {
        #expect(DiagramExpansion.title(isExpanded: false) == "Expand Diagram")
        #expect(DiagramExpansion.title(isExpanded: true) == "Collapse Diagram")
        #expect(DiagramExpansion.symbol(isExpanded: false) == "arrow.up.left.and.arrow.down.right")
        #expect(DiagramExpansion.symbol(isExpanded: true) == "arrow.down.right.and.arrow.up.left")
    }

    /// The menu command uses Option-Command-E, no other menu command uses
    /// it, and the Help book lists it once.
    @Test func shortcutIsFreeAndDocumented() throws {
        #expect(DiagramExpansion.shortcut.key == KeyEquivalent("e"))
        #expect(DiagramExpansion.shortcut.modifiers == [.command, .option])
        let app = try String(contentsOf: Self.packageDirectory.appendingPathComponent("Sources/DiagramStudio/DiagramStudioApp.swift"), encoding: .utf8)
        #expect(app.contains(".keyboardShortcut(DiagramExpansion.shortcut)"))
        let others = try Regex(#"KeyboardShortcut\("e", modifiers: \[(\.command, \.option|\.option, \.command)\]\)|keyboardShortcut\("e", modifiers: \[(\.command, \.option|\.option, \.command)\]\)"#)
        #expect(app.matches(of: others).isEmpty)
        let help = try String(contentsOf: Self.packageDirectory.appendingPathComponent("Resources/DiagramStudio.help/Contents/Resources/en.lproj/shortcuts.html"), encoding: .utf8)
        #expect(help.components(separatedBy: "<kbd>⌥⌘E</kbd>").count == 2)
    }

    /// The page script gives the Markdown editor the localised text and
    /// both symbols as images.
    @MainActor @Test func pageScriptHasTextAndIcons() throws {
        let script = try #require(DiagramExpansion.pageStringsScript())
        #expect(script.hasPrefix("window.diagramStudioStrings = "))
        #expect(script.contains("Expand Diagram") && script.contains("Collapse Diagram"))
        #expect(script.components(separatedBy: ";base64,").count == 3)
    }
}
