import AppKit

/// The system colours that the app's web pages use, as CSS custom
/// properties on the page's root element. The pages draw the selection,
/// the focus ring, links and selected diagrams with them, so they follow
/// the accent and highlight colours of System Settings > Appearance, as
/// the rest of the app does. Milkdown and CodeMirror set fixed colours of
/// their own for these, and a page that sets a selection colour loses
/// WebKit's grey selection in an inactive window, so the app passes both.
///
/// The app sets the properties when a page loads and again when the
/// colours, the appearance, the key window or the first responder change;
/// see `DiagramMenuWebView`. Each page also has fallbacks for them.
enum SystemColors {
    /// The properties for a web view in `appearance`. `isActive` is whether
    /// the web view has the keyboard focus in the key window; otherwise the
    /// selection is grey, as in other Mac apps.
    static func properties(appearance: NSAppearance, isActive: Bool) -> [String: String] {
        var properties: [String: String] = [:]
        appearance.performAsCurrentDrawingAppearance {
            properties = [
                "--system-accent": css(.controlAccentColor),
                "--system-selection": css(isActive ? .selectedTextBackgroundColor : .unemphasizedSelectedTextBackgroundColor),
                // A revealed finding keeps this colour while another view has the focus.
                "--system-selection-active": css(.selectedTextBackgroundColor),
                "--system-selected-content": css(isActive ? .selectedContentBackgroundColor : .unemphasizedSelectedContentBackgroundColor),
                "--system-focus-ring": css(.keyboardFocusIndicatorColor),
                "--system-link": css(.linkColor),
            ]
        }
        return properties
    }

    /// The script that sets `properties` on the page.
    static func script(_ properties: [String: String]) -> String {
        let assignments = properties.keys.sorted().map { "s.setProperty('\($0)', '\(properties[$0]!)')" }
        return "(() => { const s = document.documentElement.style; \(assignments.joined(separator: "; ")) })()"
    }

    /// A colour as a CSS `rgba()` value, in sRGB. Call it in the drawing
    /// appearance of the view, so dynamic colours resolve for it.
    static func css(_ color: NSColor) -> String {
        guard let color = color.usingColorSpace(.sRGB) else { return "transparent" }
        let channel = { (value: CGFloat) in Int((min(max(value, 0), 1) * 255).rounded()) }
        let alpha = (min(max(color.alphaComponent, 0), 1) * 1000).rounded() / 1000
        return "rgba(\(channel(color.redComponent)), \(channel(color.greenComponent)), \(channel(color.blueComponent)), \(alpha))"
    }
}
