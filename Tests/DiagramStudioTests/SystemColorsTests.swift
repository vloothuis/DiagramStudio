import AppKit
import Testing
@testable import DiagramStudio

/// The pages get the selection colour of an active view, and grey when the
/// view is not active, as in other Mac apps.
@Test func systemColorsFollowActiveState() throws {
    let appearance = try #require(NSAppearance(named: .aqua))
    let active = SystemColors.properties(appearance: appearance, isActive: true)
    let inactive = SystemColors.properties(appearance: appearance, isActive: false)
    var expected: (String, String, String) = ("", "", "")
    appearance.performAsCurrentDrawingAppearance {
        expected = (SystemColors.css(.selectedTextBackgroundColor), SystemColors.css(.unemphasizedSelectedTextBackgroundColor), SystemColors.css(.controlAccentColor))
    }
    #expect(active["--system-selection"] == expected.0)
    #expect(inactive["--system-selection"] == expected.1)
    #expect(active["--system-accent"] == expected.2)
    // A revealed finding keeps the active colour while the findings panel has the focus.
    #expect(inactive["--system-selection-active"] == expected.0)
    #expect(Set(active.keys) == ["--system-accent", "--system-selection", "--system-selection-active", "--system-selected-content", "--system-focus-ring", "--system-link"])
}

/// Dynamic colours resolve for the view's appearance.
@Test func systemColorsResolveForAppearance() throws {
    let light = SystemColors.properties(appearance: try #require(NSAppearance(named: .aqua)), isActive: false)
    let dark = SystemColors.properties(appearance: try #require(NSAppearance(named: .darkAqua)), isActive: false)
    #expect(light["--system-selection"] != dark["--system-selection"])
    #expect(light["--system-link"] != dark["--system-link"])
}

@Test func systemColorsAsCSS() {
    #expect(SystemColors.css(NSColor(srgbRed: 1, green: 0.5, blue: 0, alpha: 0.25)) == "rgba(255, 128, 0, 0.25)")
    let script = SystemColors.script(["--b": "red", "--a": "blue"])
    #expect(script.contains("s.setProperty('--a', 'blue'); s.setProperty('--b', 'red')"))
}

/// The SF Symbols that the menus and the app's views name exist on the
/// oldest macOS the app supports.
@Test func menuSymbolsExist() {
    for name in ["doc.text", "1.magnifyingglass", "arrow.up.left.and.down.right.magnifyingglass", "plus.magnifyingglass",
                 "minus.magnifyingglass", "sidebar.left", "doc.badge.gearshape", "text.book.closed"] {
        #expect(NSImage(systemSymbolName: name, accessibilityDescription: nil) != nil, "\(name)")
    }
}
