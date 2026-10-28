import AppKit
import SwiftUI

/// What the table commands can do at the Markdown editor's cursor, as the
/// page reports it. There is none when the cursor is not in a table. See
/// `WebEditor/src/table-commands.js`.
///
/// A GFM table always has a header row, its first row. So no row can go
/// above it, and it cannot be deleted or moved.
struct MarkdownTableState: Equatable {
    var canInsertRowAbove = false
    var canDeleteRow = false
    var canDeleteColumn = false
    var canMoveRowUp = false
    var canMoveRowDown = false
    var canMoveColumnLeft = false
    var canMoveColumnRight = false
    /// The alignment of the selected columns: "left", "center" or "right",
    /// or empty when they differ. A column without alignment counts as left.
    var alignment = "left"

    init(canInsertRowAbove: Bool = false, canDeleteRow: Bool = false, canDeleteColumn: Bool = false, canMoveRowUp: Bool = false, canMoveRowDown: Bool = false, canMoveColumnLeft: Bool = false, canMoveColumnRight: Bool = false, alignment: String = "left") {
        self.canInsertRowAbove = canInsertRowAbove
        self.canDeleteRow = canDeleteRow
        self.canDeleteColumn = canDeleteColumn
        self.canMoveRowUp = canMoveRowUp
        self.canMoveRowDown = canMoveRowDown
        self.canMoveColumnLeft = canMoveColumnLeft
        self.canMoveColumnRight = canMoveColumnRight
        self.alignment = alignment
    }

    /// The page's report, or nil outside a table.
    init?(_ value: Any?) {
        guard let values = value as? [String: Any] else { return nil }
        canInsertRowAbove = values["canInsertRowAbove"] as? Bool ?? false
        canDeleteRow = values["canDeleteRow"] as? Bool ?? false
        canDeleteColumn = values["canDeleteColumn"] as? Bool ?? false
        canMoveRowUp = values["canMoveRowUp"] as? Bool ?? false
        canMoveRowDown = values["canMoveRowDown"] as? Bool ?? false
        canMoveColumnLeft = values["canMoveColumnLeft"] as? Bool ?? false
        canMoveColumnRight = values["canMoveColumnRight"] as? Bool ?? false
        alignment = values["alignment"] as? String ?? ""
    }
}

/// The commands that edit the table with the cursor. The Table menu, the
/// toolbar's Table menu and the context menu of a table cell offer them.
/// The raw value is the command's name in the page.
enum MarkdownTableCommand: String, CaseIterable {
    case insertRowAbove, insertRowBelow, insertColumnLeft, insertColumnRight
    case deleteRow, deleteColumn, deleteTable
    case moveRowUp, moveRowDown, moveColumnLeft, moveColumnRight
    case alignLeft, alignCenter, alignRight

    /// The commands in the groups that the menus separate.
    static let groups: [[MarkdownTableCommand]] = [
        [.insertRowAbove, .insertRowBelow, .insertColumnLeft, .insertColumnRight],
        [.deleteRow, .deleteColumn, .deleteTable],
        [.moveRowUp, .moveRowDown, .moveColumnLeft, .moveColumnRight],
        [.alignLeft, .alignCenter, .alignRight],
    ]

    var title: String {
        switch self {
        case .insertRowAbove: String(localized: "Insert Row Above")
        case .insertRowBelow: String(localized: "Insert Row Below")
        case .insertColumnLeft: String(localized: "Insert Column Left")
        case .insertColumnRight: String(localized: "Insert Column Right")
        case .deleteRow: String(localized: "Delete Row")
        case .deleteColumn: String(localized: "Delete Column")
        case .deleteTable: String(localized: "Delete Table")
        case .moveRowUp: String(localized: "Move Row Up")
        case .moveRowDown: String(localized: "Move Row Down")
        case .moveColumnLeft: String(localized: "Move Column Left")
        case .moveColumnRight: String(localized: "Move Column Right")
        case .alignLeft: String(localized: "Align Left")
        case .alignCenter: String(localized: "Align Centre")
        case .alignRight: String(localized: "Align Right")
        }
    }

    var symbol: String {
        switch self {
        case .insertRowAbove: "rectangle.tophalf.inset.filled"
        case .insertRowBelow: "rectangle.bottomhalf.inset.filled"
        case .insertColumnLeft: "rectangle.lefthalf.inset.filled"
        case .insertColumnRight: "rectangle.righthalf.inset.filled"
        case .deleteRow: "minus.rectangle"
        case .deleteColumn: "minus.rectangle.portrait"
        case .deleteTable: "trash"
        case .moveRowUp: "arrow.up"
        case .moveRowDown: "arrow.down"
        case .moveColumnLeft: "arrow.left"
        case .moveColumnRight: "arrow.right"
        case .alignLeft: "text.alignleft"
        case .alignCenter: "text.aligncenter"
        case .alignRight: "text.alignright"
        }
    }

    /// The keys. Inserting and deleting follow Numbers; the alignments are
    /// the text alignments of TextEdit. The arrows with ⌥⌘ do nothing in
    /// the editor's text, and the items are disabled outside a table, so
    /// the keys then reach the editor.
    var shortcut: KeyboardShortcut? {
        switch self {
        case .insertRowAbove: KeyboardShortcut(.upArrow, modifiers: [.option, .command])
        case .insertRowBelow: KeyboardShortcut(.downArrow, modifiers: [.option, .command])
        case .insertColumnLeft: KeyboardShortcut(.leftArrow, modifiers: [.option, .command])
        case .insertColumnRight: KeyboardShortcut(.rightArrow, modifiers: [.option, .command])
        case .deleteRow: KeyboardShortcut(.delete, modifiers: [.option, .command])
        case .deleteColumn: KeyboardShortcut(.delete, modifiers: [.control, .command])
        case .deleteTable: nil
        case .moveRowUp: KeyboardShortcut(.upArrow, modifiers: [.control, .option, .command])
        case .moveRowDown: KeyboardShortcut(.downArrow, modifiers: [.control, .option, .command])
        case .moveColumnLeft: KeyboardShortcut(.leftArrow, modifiers: [.control, .option, .command])
        case .moveColumnRight: KeyboardShortcut(.rightArrow, modifiers: [.control, .option, .command])
        case .alignLeft: KeyboardShortcut("{", modifiers: .command)
        case .alignCenter: KeyboardShortcut("|", modifiers: .command)
        case .alignRight: KeyboardShortcut("}", modifiers: .command)
        }
    }

    /// The page's name for the alignment that the command sets, or nil.
    var alignment: String? {
        switch self {
        case .alignLeft: "left"
        case .alignCenter: "center"
        case .alignRight: "right"
        default: nil
        }
    }

    /// Whether the command can run with the cursor where `table` says, or
    /// outside a table when it is nil.
    func isEnabled(in table: MarkdownTableState?) -> Bool {
        guard let table else { return false }
        switch self {
        case .insertRowAbove: return table.canInsertRowAbove
        case .deleteRow: return table.canDeleteRow
        case .deleteColumn: return table.canDeleteColumn
        case .moveRowUp: return table.canMoveRowUp
        case .moveRowDown: return table.canMoveRowDown
        case .moveColumnLeft: return table.canMoveColumnLeft
        case .moveColumnRight: return table.canMoveColumnRight
        case .insertRowBelow, .insertColumnLeft, .insertColumnRight, .deleteTable, .alignLeft, .alignCenter, .alignRight: return true
        }
    }

    /// Whether the menu marks the command: the alignment of the selected columns.
    func isChecked(in table: MarkdownTableState?) -> Bool {
        alignment != nil && table?.alignment == alignment
    }

    /// The shortcut as the menus show it, such as ⌥⌘↑.
    var shortcutText: String? {
        guard let shortcut else { return nil }
        var text = ""
        if shortcut.modifiers.contains(.control) { text += "⌃" }
        if shortcut.modifiers.contains(.option) { text += "⌥" }
        if shortcut.modifiers.contains(.shift) { text += "⇧" }
        if shortcut.modifiers.contains(.command) { text += "⌘" }
        switch shortcut.key {
        case .upArrow: text += "↑"
        case .downArrow: text += "↓"
        case .leftArrow: text += "←"
        case .rightArrow: text += "→"
        case .delete: text += "⌫"
        default: text += String(shortcut.key.character)
        }
        return text
    }

    /// An item for an AppKit menu, such as the context menu of a table cell.
    func menuItem(in table: MarkdownTableState?, action: @escaping () -> Void) -> NSMenuItem {
        let item = ClosureMenuItem(title: title, handler: action)
        item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        item.canRun = isEnabled(in: table)
        item.isEnabled = item.canRun
        item.state = isChecked(in: table) ? .on : .off
        if let shortcut {
            item.keyEquivalent = String(shortcut.key.character)
            item.keyEquivalentModifierMask = NSEvent.ModifierFlags(shortcut.modifiers)
        }
        return item
    }

    /// The table commands for the context menu of a table cell, after a separator.
    static func menuItems(in table: MarkdownTableState, action: @escaping (MarkdownTableCommand) -> Void) -> [NSMenuItem] {
        groups.flatMap { group in
            [NSMenuItem.separator()] + group.map { command in command.menuItem(in: table) { action(command) } }
        }
    }

    /// The names of Crepe's own table buttons in the page, as
    /// `window.diagramStudioTableStrings`. See `WebEditor/src/table-controls.js`.
    static func pageStringsScript() -> String? {
        let strings = [
            "alignLeft": MarkdownTableCommand.alignLeft.title, "alignCenter": MarkdownTableCommand.alignCenter.title,
            "alignRight": MarkdownTableCommand.alignRight.title, "deleteRow": MarkdownTableCommand.deleteRow.title,
            "deleteColumn": MarkdownTableCommand.deleteColumn.title, "insertRow": String(localized: "Insert Row"),
            "insertColumn": String(localized: "Insert Column"), "moveRow": String(localized: "Move Row"),
            "moveColumn": String(localized: "Move Column"),
        ]
        guard let data = try? JSONSerialization.data(withJSONObject: strings), let json = String(data: data, encoding: .utf8) else { return nil }
        return "window.diagramStudioTableStrings = \(json);"
    }
}

/// The sizes that Insert Table offers: columns by rows, with the header row.
struct MarkdownTableSize: Hashable {
    var columns: Int
    var rows: Int

    static let choices = [MarkdownTableSize(columns: 2, rows: 2), MarkdownTableSize(columns: 3, rows: 3), MarkdownTableSize(columns: 4, rows: 4), MarkdownTableSize(columns: 5, rows: 5)]

    /// The menu's name, such as "3 × 3".
    var title: String { String(localized: "\(columns) × \(rows)", comment: "A table size: columns by rows") }
    /// What VoiceOver reads, such as "3 columns, 3 rows".
    var accessibilityTitle: String { String(localized: "\(columns) columns, \(rows) rows") }
    /// The page's name for the size; see `tableSize` in table-commands.js.
    var payload: String { "\(columns)x\(rows)" }
}

extension NSEvent.ModifierFlags {
    init(_ modifiers: EventModifiers) {
        self = []
        if modifiers.contains(.command) { insert(.command) }
        if modifiers.contains(.option) { insert(.option) }
        if modifiers.contains(.control) { insert(.control) }
        if modifiers.contains(.shift) { insert(.shift) }
    }
}

/// The items of the Table menu and of the toolbar's Table menu: Insert
/// Table with its sizes, then the table commands, which are disabled
/// outside a table. Only the Table menu has the keys, so the toolbar's
/// copy does not take them a second time.
struct MarkdownTableMenuItems: View {
    let table: MarkdownTableState?
    let canInsertTable: Bool
    var showsShortcuts = true
    let run: (MarkdownTableCommand) -> Void
    let insert: (MarkdownTableSize) -> Void

    var body: some View {
        Menu {
            ForEach(MarkdownTableSize.choices, id: \.self) { size in
                Button(size.title) { insert(size) }
                    .accessibilityLabel(size.accessibilityTitle)
            }
        } label: {
            Label("Insert Table", systemImage: DocumentToolbarItem.table.symbol)
        }
        .disabled(!canInsertTable)
        ForEach(MarkdownTableCommand.groups, id: \.self) { group in
            Divider()
            ForEach(group, id: \.self) { command in item(command) }
        }
    }

    @ViewBuilder
    private func item(_ command: MarkdownTableCommand) -> some View {
        let shortcut = showsShortcuts ? command.shortcut : nil
        if command.alignment != nil {
            Toggle(isOn: Binding(get: { command.isChecked(in: table) }, set: { _ in run(command) })) {
                Label(command.title, systemImage: command.symbol)
            }
            .keyboardShortcut(shortcut)
            .disabled(!command.isEnabled(in: table))
        } else {
            Button { run(command) } label: { Label(command.title, systemImage: command.symbol) }
                .keyboardShortcut(shortcut)
                .disabled(!command.isEnabled(in: table))
        }
    }
}
