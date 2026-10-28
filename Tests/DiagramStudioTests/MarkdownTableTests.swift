import AppKit
import Foundation
import SwiftUI
import Testing
@testable import DiagramStudio

private let repository = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

/// Outside a table every table command is disabled.
@Test func tableCommandsAreDisabledOutsideATable() {
    for command in MarkdownTableCommand.allCases {
        #expect(!command.isEnabled(in: nil))
        #expect(!command.isChecked(in: nil))
    }
}

/// In the header row no row can go above it, and it cannot be deleted or
/// moved; the page reports that, and the menus follow.
@Test func tableCommandsFollowThePageState() {
    let header = MarkdownTableState(["canInsertRowAbove": false, "canDeleteRow": false, "canDeleteColumn": true, "canMoveRowUp": false, "canMoveRowDown": false, "canMoveColumnLeft": false, "canMoveColumnRight": true, "alignment": "center"])
    #expect(header != nil)
    let enabled = Set(MarkdownTableCommand.allCases.filter { $0.isEnabled(in: header) })
    #expect(enabled == [.insertRowBelow, .insertColumnLeft, .insertColumnRight, .deleteColumn, .deleteTable, .moveColumnRight, .alignLeft, .alignCenter, .alignRight])
    #expect(MarkdownTableCommand.allCases.filter { $0.isChecked(in: header) } == [.alignCenter])
    // Columns with different alignments mark none.
    #expect(MarkdownTableCommand.allCases.filter { $0.isChecked(in: MarkdownTableState(alignment: "")) }.isEmpty)
    #expect(MarkdownTableState(NSNull()) == nil)
    let body = MarkdownTableState(canInsertRowAbove: true, canDeleteRow: true, canDeleteColumn: true, canMoveRowUp: true, canMoveRowDown: true, canMoveColumnLeft: true, canMoveColumnRight: true)
    #expect(MarkdownTableCommand.allCases.allSatisfy { $0.isEnabled(in: body) })
}

/// The menus list every command once, and each is a command of the page.
@Test func tableCommandsMatchThePage() throws {
    let grouped = MarkdownTableCommand.groups.flatMap { $0 }
    #expect(grouped.count == MarkdownTableCommand.allCases.count && Set(grouped) == Set(MarkdownTableCommand.allCases))
    let page = try String(contentsOf: repository.appendingPathComponent("WebEditor/src/table-commands.js"), encoding: .utf8)
    let undoNames = try String(contentsOf: repository.appendingPathComponent("WebEditor/src/undo-history.js"), encoding: .utf8)
    for command in MarkdownTableCommand.allCases {
        #expect(page.contains("  \(command.rawValue):") || page.contains("  \(command.rawValue),"), "\(command.rawValue) is not a table command of the page")
        #expect(undoNames.contains("\(command.rawValue): '"), "\(command.rawValue) has no undo name")
    }
    #expect(MarkdownTableSize.choices.map(\.payload) == ["2x2", "3x3", "4x4", "5x5"])
}

/// The keys are different from each other and from every other key of the
/// app and the editors, as the Help book lists them, and the Help book lists
/// each table key once.
@Test func tableShortcutsDoNotClash() throws {
    let shortcuts = MarkdownTableCommand.allCases.compactMap(\.shortcutText)
    #expect(Set(shortcuts).count == shortcuts.count)
    #expect(MarkdownTableCommand.insertRowAbove.shortcutText == "⌥⌘↑")
    #expect(MarkdownTableCommand.deleteColumn.shortcutText == "⌃⌘⌫")
    #expect(MarkdownTableCommand.alignCenter.shortcutText == "⌘|")
    let help = try String(contentsOf: repository.appendingPathComponent("Resources/DiagramStudio.help/Contents/Resources/en.lproj/shortcuts.html"), encoding: .utf8)
    let keys = help.components(separatedBy: "<kbd>").dropFirst().compactMap { $0.components(separatedBy: "</kbd>").first }
    for shortcut in shortcuts {
        #expect(keys.filter { $0 == shortcut }.count == 1, "\(shortcut) is not listed once in the Help book")
    }
    // The app's own menu keys, which the Help book also lists.
    for other in ["⌥⌘T", "⌥⌘E", "⌥⌘I", "⌃⌘S", "⌥⌘C", "⌥⌘X"] {
        #expect(!shortcuts.contains(other))
    }
}

/// The context menu of a table cell shows the same commands, with their
/// state, symbols and keys.
@Test @MainActor func tableContextMenuItems() {
    var ran: [MarkdownTableCommand] = []
    let table = MarkdownTableState(canInsertRowAbove: false, canDeleteRow: true, canDeleteColumn: true, alignment: "right")
    let items = MarkdownTableCommand.menuItems(in: table) { ran.append($0) }
    let commands = items.filter { !$0.isSeparatorItem }
    #expect(commands.count == MarkdownTableCommand.allCases.count)
    #expect(items.filter(\.isSeparatorItem).count == MarkdownTableCommand.groups.count)
    let insertAbove = commands.first { $0.title == MarkdownTableCommand.insertRowAbove.title }
    #expect(insertAbove?.isEnabled == false)
    #expect(insertAbove?.keyEquivalent == String(KeyEquivalent.upArrow.character))
    #expect(insertAbove?.keyEquivalentModifierMask == [.option, .command])
    #expect(insertAbove?.image != nil)
    let alignRight = commands.first { $0.title == MarkdownTableCommand.alignRight.title }
    #expect(alignRight?.state == .on)
    if let item = commands.first(where: { $0.title == MarkdownTableCommand.deleteRow.title }), let action = item.action {
        NSApplication.shared.sendAction(action, to: item.target, from: item)
    }
    #expect(ran == [.deleteRow])
}
