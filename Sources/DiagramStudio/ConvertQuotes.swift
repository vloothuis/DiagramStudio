import SwiftUI

/// Edit > Convert to Smart Quotes and Convert to Straight Quotes change the
/// quotes and apostrophes of the Markdown editor's prose, in the selection or
/// in the whole document. Code, diagrams, front matter and link addresses
/// stay as they are. See `WebEditor/src/smart-quotes.js`.
enum QuoteStyle: String, CaseIterable {
    /// The raw value is the command's name in the page.
    case smart = "smartQuotes", straight = "straightQuotes"

    var title: String {
        switch self {
        case .smart: String(localized: "Convert to Smart Quotes")
        case .straight: String(localized: "Convert to Straight Quotes")
        }
    }
}

/// The Edit menu's quote commands for the key window's Markdown editor.
struct ConvertQuotesButtons: View {
    @FocusedValue(\.documentActions) private var actions

    var body: some View {
        ForEach(QuoteStyle.allCases, id: \.self) { style in
            Button(style.title) { actions?.convertQuotes(style) }
                .disabled(actions?.canConvertQuotes != true)
        }
    }
}
