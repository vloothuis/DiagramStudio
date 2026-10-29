import DiagramStudioCore
import SwiftUI

/// The items of Edit > Writing Checks, next to Spelling and Grammar, as
/// macOS groups text checking: Check Document turns the checks on and off
/// for all documents, Show Findings, Next Finding and Previous Finding act
/// on the key window's document, and Checks Settings opens the Checks tab
/// of Settings. See `CheckerSession`.
enum WritingChecksItem: CaseIterable {
    case checkDocument, showFindings, nextFinding, previousFinding, settings

    /// What the items depend on.
    struct State: Equatable {
        /// Whether the key window has a document.
        var hasDocument: Bool
        /// Whether its findings panel is open.
        var showsFindings: Bool
        /// Check Document.
        var checksDocuments: Bool
    }

    static let menuTitle = String(localized: "Writing Checks")

    func title(in state: State) -> String {
        switch self {
        case .checkDocument: String(localized: "Check Document")
        case .showFindings: state.showsFindings ? String(localized: "Hide Findings") : String(localized: "Show Findings")
        case .nextFinding: String(localized: "Next Finding")
        case .previousFinding: String(localized: "Previous Finding")
        case .settings: String(localized: "Checks Settings\u{2026}")
        }
    }

    /// The shortcuts of the Scripts menu, where the items were before.
    var shortcut: KeyboardShortcut? {
        switch self {
        case .showFindings: KeyboardShortcut("'", modifiers: [.command, .option])
        case .nextFinding: KeyboardShortcut("'", modifiers: .command)
        case .previousFinding: KeyboardShortcut("'", modifiers: [.command, .shift])
        case .checkDocument, .settings: nil
        }
    }

    /// Check Document and Checks Settings need no document. The others act
    /// on the key window's document.
    func isEnabled(in state: State) -> Bool {
        switch self {
        case .checkDocument, .settings: true
        case .showFindings, .nextFinding, .previousFinding: state.hasDocument
        }
    }

    /// Whether the item shows a checkmark.
    func isOn(in state: State) -> Bool {
        self == .checkDocument && state.checksDocuments
    }
}

/// Edit > Writing Checks.
struct WritingChecksMenu: View {
    @FocusedValue(\.documentActions) private var actions
    @ObservedObject private var checks = ChecksLibrary.shared
    @Environment(\.openSettings) private var openSettings

    var body: some View {
        let state = WritingChecksItem.State(hasDocument: actions != nil, showsFindings: actions?.showsFindings == true,
                                            checksDocuments: checks.checkDocument)
        Menu(WritingChecksItem.menuTitle) {
            Toggle(WritingChecksItem.checkDocument.title(in: state),
                   isOn: Binding(get: { WritingChecksItem.checkDocument.isOn(in: state) }, set: { checks.setCheckDocument($0) }))
            Divider()
            item(.showFindings, state) { actions?.toggleFindings() }
            item(.nextFinding, state) { actions?.revealFinding(1) }
            item(.previousFinding, state) { actions?.revealFinding(-1) }
            Divider()
            item(.settings, state) { SettingsNavigation.shared.showChecks { openSettings() } }
        }
    }

    private func item(_ item: WritingChecksItem, _ state: WritingChecksItem.State, action: @escaping () -> Void) -> some View {
        Button(item.title(in: state), action: action)
            .keyboardShortcut(item.shortcut)
            .disabled(!item.isEnabled(in: state))
    }
}
