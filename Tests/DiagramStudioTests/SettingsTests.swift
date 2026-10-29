import Foundation
import SwiftUI
import Testing
@testable import DiagramStudio

/// The tabs of Settings, opening the Checks tab with a selection, and the
/// items of Edit > Writing Checks.
@MainActor
struct SettingsTests {
    private func defaults() throws -> UserDefaults {
        let name = "SettingsTests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name))
        defaults.removePersistentDomain(forName: name)
        return defaults
    }

    @Test func remembersTheLastTab() throws {
        let defaults = try defaults()
        #expect(SettingsTab.stored(in: defaults) == .general)
        let navigation = SettingsNavigation(defaults: defaults)
        navigation.tab = .diagrams
        #expect(defaults.string(forKey: SettingsTab.key) == "diagrams")
        #expect(SettingsTab.stored(in: defaults) == .diagrams)
        // A value from another version falls back to General.
        defaults.set("advanced", forKey: SettingsTab.key)
        #expect(SettingsTab.stored(in: defaults) == .general)
    }

    @Test func tabsHaveTitlesAndSymbols() {
        #expect(SettingsTab.allCases.map(\.title) == ["General", "Diagrams", "Checks"])
        for tab in SettingsTab.allCases {
            #expect(NSImage(systemSymbolName: tab.symbol, accessibilityDescription: nil) != nil, "\(tab.symbol)")
        }
    }

    @Test func opensTheChecksTabWithASelection() throws {
        let defaults = try defaults()
        let navigation = SettingsNavigation(defaults: defaults)
        var opened = 0
        navigation.showChecks(.rule("DiagramStudio.LongSentences")) { opened += 1 }
        #expect(opened == 1)
        #expect(SettingsTab.stored(in: defaults) == .checks)
        #expect(navigation.checksRequest == ChecksSelection(source: .style("DiagramStudio"), rule: "DiagramStudio.LongSentences"))
        // The tab takes the request once.
        #expect(navigation.takeChecksRequest()?.rule == "DiagramStudio.LongSentences")
        #expect(navigation.takeChecksRequest() == nil)
        // Without a selection the tab keeps what it shows.
        navigation.tab = .general
        navigation.showChecks { opened += 1 }
        #expect(opened == 2 && navigation.tab == .checks && navigation.checksRequest == nil)
        let script = URL(fileURLWithPath: "/tmp/Checkers/Probe.sh")
        navigation.showChecks(.script(script)) {}
        #expect(navigation.takeChecksRequest()?.source == .script(script))
    }

    @Test func readsRuleNames() {
        #expect(ChecksSelection.rule("Mine.Rule") == ChecksSelection(source: .style("Mine"), rule: "Mine.Rule"))
        for bad in ["NoDot", ".Rule", "Style.", ""] {
            #expect(ChecksSelection.rule(bad) == nil, "\(bad)")
        }
    }

    @Test func validatesTheWritingChecksItems() {
        let none = WritingChecksItem.State(hasDocument: false, showsFindings: false, checksDocuments: false)
        let document = WritingChecksItem.State(hasDocument: true, showsFindings: true, checksDocuments: true)
        // Without a document window only Check Document and Checks Settings work.
        #expect(WritingChecksItem.allCases.filter { $0.isEnabled(in: none) } == [.checkDocument, .settings])
        #expect(WritingChecksItem.allCases.allSatisfy { $0.isEnabled(in: document) })
        #expect(WritingChecksItem.showFindings.title(in: none) == "Show Findings")
        #expect(WritingChecksItem.showFindings.title(in: document) == "Hide Findings")
        #expect(WritingChecksItem.settings.title(in: none) == "Checks Settings\u{2026}")
        #expect(!WritingChecksItem.checkDocument.isOn(in: none))
        #expect(WritingChecksItem.checkDocument.isOn(in: document))
        #expect(!WritingChecksItem.nextFinding.isOn(in: document))
    }

    @Test func keepsTheShortcuts() {
        #expect(WritingChecksItem.showFindings.shortcut == KeyboardShortcut("'", modifiers: [.command, .option]))
        #expect(WritingChecksItem.nextFinding.shortcut == KeyboardShortcut("'", modifiers: .command))
        #expect(WritingChecksItem.previousFinding.shortcut == KeyboardShortcut("'", modifiers: [.command, .shift]))
        #expect(WritingChecksItem.checkDocument.shortcut == nil && WritingChecksItem.settings.shortcut == nil)
    }
}
