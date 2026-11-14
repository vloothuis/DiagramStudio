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
        #expect(SettingsTab.allCases.map(\.title) == ["General", "Diagrams", "Checks", "Assistant", "Reviews"])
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

    // MARK: Window size

    @Test func onlyTheChecksTabResizes() {
        let fixed: NSWindow.StyleMask = [.titled, .closable]
        for tab in SettingsTab.allCases {
            let resizable = tab == .checks
            #expect(SettingsWindowSize.isResizable(tab) == resizable, "\(tab)")
            #expect(SettingsWindowSize.styleMask(fixed, for: tab).contains(.resizable) == resizable, "\(tab)")
            // Back from the Checks tab, the window loses the style.
            #expect(SettingsWindowSize.styleMask(fixed.union(.resizable), for: tab).contains(.resizable) == resizable, "\(tab)")
            #expect(SettingsWindowSize.styleMask(fixed, for: tab).isSuperset(of: fixed))
        }
    }

    @Test func settingsDoNotGoFullScreen() {
        let resizable: NSWindow.StyleMask = [.titled, .closable, .resizable]
        // A resizable window goes full screen unless its behaviour says otherwise.
        #expect(SettingsWindowSize.allowsFullScreen(resizable, []))
        #expect(!SettingsWindowSize.allowsFullScreen([.titled, .closable], []))
        for behavior: NSWindow.CollectionBehavior in [[], [.fullScreenPrimary], [.fullScreenAuxiliary], [.fullScreenNone], [.fullScreenPrimary, .moveToActiveSpace]] {
            let changed = SettingsWindowSize.collectionBehavior(behavior)
            #expect(!SettingsWindowSize.allowsFullScreen(resizable, changed), "\(behavior.rawValue)")
            #expect(!changed.contains(.fullScreenPrimary))
            // AppKit refuses two full screen behaviours at once.
            #expect(!(changed.contains(.fullScreenNone) && changed.contains(.fullScreenAuxiliary)))
        }
        #expect(SettingsWindowSize.collectionBehavior([.fullScreenPrimary, .moveToActiveSpace]).contains(.moveToActiveSpace))
    }

    @Test func remembersTheChecksSize() throws {
        let defaults = try defaults()
        #expect(SettingsWindowSize.storedChecksSize(in: defaults) == nil)
        SettingsWindowSize.storeChecksSize(CGSize(width: 1000, height: 700), in: defaults)
        #expect(SettingsWindowSize.storedChecksSize(in: defaults) == CGSize(width: 1000, height: 700))
        for bad in ["", "wide", "{-5, 400}", "{800, 0}", "{nan, 400}"] {
            defaults.set(bad, forKey: SettingsWindowSize.checksKey)
            #expect(SettingsWindowSize.storedChecksSize(in: defaults) == nil, "\(bad)")
        }
    }

    @Test func restoresTheChecksSizeWithinLimits() {
        let minimum = SettingsWindowSize.checksMinimum
        // The first time the tab has its default size.
        #expect(SettingsWindowSize.checksSize(stored: nil, limit: nil) == SettingsWindowSize.checksDefault)
        #expect(SettingsWindowSize.checksSize(stored: CGSize(width: 1000, height: 700), limit: nil) == CGSize(width: 1000, height: 700))
        // Never below the smallest size.
        #expect(SettingsWindowSize.checksSize(stored: CGSize(width: 300, height: 200), limit: nil) == minimum)
        // Not larger than the screen, as after a move to a smaller screen,
        // but never below the smallest size.
        #expect(SettingsWindowSize.checksSize(stored: CGSize(width: 2000, height: 1400), limit: CGSize(width: 1200, height: 800)) == CGSize(width: 1200, height: 800))
        #expect(SettingsWindowSize.checksSize(stored: nil, limit: CGSize(width: 700, height: 500)) == minimum)
        #expect(SettingsWindowSize.checksDefault.width >= minimum.width && SettingsWindowSize.checksDefault.height >= minimum.height)
    }

    @Test func remembersTheSidebarWidth() throws {
        let defaults = try defaults()
        #expect(ChecksSidebarWidth.stored(in: defaults) == ChecksSidebarWidth.standard)
        ChecksSidebarWidth.store(300, in: defaults)
        #expect(ChecksSidebarWidth.stored(in: defaults) == 300)
        // A width outside the limits is not stored, and a stored one is kept within them.
        ChecksSidebarWidth.store(1000, in: defaults)
        ChecksSidebarWidth.store(.nan, in: defaults)
        #expect(ChecksSidebarWidth.stored(in: defaults) == 300)
        defaults.set(50.0, forKey: ChecksSidebarWidth.key)
        #expect(ChecksSidebarWidth.stored(in: defaults) == ChecksSidebarWidth.minimum)
        defaults.set(900.0, forKey: ChecksSidebarWidth.key)
        #expect(ChecksSidebarWidth.stored(in: defaults) == ChecksSidebarWidth.maximum)
    }

    @Test func theRuleTableFitsTheSmallestWindow() {
        let window = SettingsWindowSize.checksMinimum.width
        // The sidebar, its divider and the detail with the table.
        #expect(ChecksSidebarWidth.standard + 1 + ChecksSidebarWidth.detailMinimum <= window)
        #expect(ChecksSidebarWidth.minimum < ChecksSidebarWidth.standard && ChecksSidebarWidth.standard < ChecksSidebarWidth.maximum)
        #expect(ChecksSidebarWidth.detailMinimum >= RuleTableLayout.minimumWidth)
        #expect(RuleTableLayout.exampleMaximum > RuleTableLayout.exampleMinimum)
    }

    @Test func sheetsStayInsideTheTab() {
        let ideal = CGSize(width: 680, height: 760)
        #expect(SheetSize.fitting(ideal, within: .zero) == ideal)
        #expect(SheetSize.fitting(ideal, within: CGSize(width: 1400, height: 1000)) == ideal)
        let small = SettingsWindowSize.checksMinimum
        let fitted = SheetSize.fitting(ideal, within: small)
        #expect(fitted == CGSize(width: 680, height: small.height - SheetSize.margin.height))
        #expect(fitted.width <= small.width && fitted.height <= small.height)
    }

    @Test func shortensLanguagesForTheTable() {
        #expect(ChecksText.languageCodes(["en", "nl"]) == "EN, NL")
        #expect(ChecksText.languageCodes(["nl"]) == "NL")
        #expect(ChecksText.languageCodes([]) == "All")
        // The full names stay in the tooltip and for VoiceOver.
        #expect(ChecksText.languages(["en", "nl"]).count > ChecksText.languageCodes(["en", "nl"]).count)
    }
}
