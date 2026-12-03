import Foundation

/// Names real fonts after the system font names in an SVG that leaves the
/// app: File > Export SVG, Copy as SVG, a drag, the SVG of Shortcuts and the
/// diagrams of an HTML export.
///
/// The diagram themes set fonts by the generic names that WebKit knows,
/// such as `system-ui` and `ui-monospace`. WebKit does not find the system
/// fonts by their own names, such as "SF Pro Text", so the preview cannot
/// use them. Other apps, such as Inkscape, Illustrator, Figma and browsers
/// on Windows or Linux, often do not know the generic names and draw the
/// text in a serif font. So each font list that holds only system names,
/// the fonts named here and a generic family gets the named fonts after
/// the system names, and a generic family last, as in
/// `system-ui, -apple-system, "SF Pro Text", "Helvetica Neue", Helvetica, Arial, sans-serif`.
/// WebKit still uses the system name, which comes first, so the SVG looks
/// the same in the app, Safari and Quick Look.
///
/// A list with any other font, such as one that a diagram names with
/// `skinparam defaultFontName` or Mermaid's `fontFamily`, is kept, and so
/// is a list with only a generic family, as in the Classic theme. The SVG
/// has passed `SVGSanitizer`; this changes only `font-family` values, to
/// names from the lists below. An SVG that cannot be read is returned as it is.
package enum SVGFontFallback {
    /// The kinds of system font, each with its named fonts in order and its
    /// generic family. The names that WebKit knows come first.
    enum Kind: CaseIterable {
        case sans, rounded, monospace, serif

        var stack: [String] {
            switch self {
            case .sans: return ["system-ui", "-apple-system", "SF Pro Text", "Helvetica Neue", "Helvetica", "Arial"] // Not localised: font names
            case .rounded: return ["ui-rounded", "SF Pro Rounded"] + Kind.sans.stack // Not localised: font names
            case .monospace: return ["ui-monospace", "SF Mono", "Menlo", "Consolas", "DejaVu Sans Mono"] // Not localised: font names
            case .serif: return ["ui-serif", "New York", "Georgia", "Times New Roman"] // Not localised: font names
            }
        }

        var generic: String {
            switch self {
            case .sans, .rounded: return "sans-serif"
            case .monospace: return "monospace"
            case .serif: return "serif"
            }
        }

        /// The kind that a system name stands for.
        init(systemName: String) {
            switch systemName.lowercased() {
            case "ui-rounded": self = .rounded
            case "ui-monospace": self = .monospace
            case "ui-serif": self = .serif
            default: self = .sans
            }
        }
    }

    /// The names that only Apple systems know, which this extends.
    static let systemNames: Set<String> = ["system-ui", "-apple-system", "blinkmacsystemfont", "ui-sans-serif", "ui-serif", "ui-monospace", "ui-rounded"]
    static let genericNames: Set<String> = ["sans-serif", "serif", "monospace"]
    /// Every name that a list may hold to be extended.
    private static let knownNames: Set<String> = systemNames.union(genericNames)
        .union(Kind.allCases.flatMap { $0.stack.map { $0.lowercased() } })

    /// The SVG with named fonts after the system names. It is the same text
    /// when no list changes.
    package static func namingFallbacks(in svg: String) -> String {
        // Most SVGs without a theme have no system name, so they are not read.
        let lowered = svg.lowercased()
        guard lowered.contains("system") || lowered.contains("ui-") else { return svg }
        guard let document = try? XMLDocument(xmlString: svg, options: SVGSanitizer.readOptions),
              let root = document.rootElement(), root.localName?.lowercased() == "svg" else { return svg }
        return extend(root) ? SVGSanitizer.written(root) : svg
    }

    /// Extends the lists in the element and its descendants. Returns whether any changed.
    private static func extend(_ element: XMLElement) -> Bool {
        var changed = false
        for attribute in element.attributes ?? [] {
            guard let value = attribute.stringValue else { continue }
            let extended: String?
            switch attribute.localName?.lowercased() {
            case "font-family": extended = fontList(value)
            case "style": extended = css(value)
            default: extended = nil
            }
            if let extended, extended != value { attribute.stringValue = extended; changed = true }
        }
        if element.localName?.lowercased() == "style", let text = element.stringValue, let extended = css(text), extended != text {
            element.stringValue = extended
            changed = true
        }
        for case let child as XMLElement in element.children ?? [] where extend(child) { changed = true }
        return changed
    }

    /// The CSS with each `font-family` declaration extended, or nil when none changed.
    static func css(_ css: String) -> String? {
        let text = css as NSString
        var result = css
        var changed = false
        // From the last match back, so the earlier ranges stay valid.
        for match in declaration.matches(in: css).reversed() {
            let range = match.range(at: 1)
            var value = text.substring(with: range).trimmingCharacters(in: .whitespacesAndNewlines)
            var important = ""
            if let suffix = value.range(of: #"!\s*important$"#, options: [.regularExpression, .caseInsensitive]) {
                important = " !important"
                value = value[..<suffix.lowerBound].trimmingCharacters(in: .whitespacesAndNewlines)
            }
            guard let extended = fontList(value) else { continue }
            let resultRange = Range(range, in: result)!
            result.replaceSubrange(resultRange, with: extended + important)
            changed = true
        }
        return changed ? result : nil
    }

    // A `font-family` property, not a custom property such as
    // `--mermaid-font-family`. The value ends at `;`, `}` or `{`.
    private static let declaration = Pattern(#"(?i)(?<![-\w])font-family\s*:([^;{}]*+)"#)

    /// The extended list, or nil when the list is kept.
    static func fontList(_ value: String) -> String? {
        guard let names = families(value), !names.isEmpty,
              names.allSatisfy({ knownNames.contains($0.lowercased()) }) else { return nil }
        let system = names.filter { systemNames.contains($0.lowercased()) }
        guard let first = system.first else { return nil }
        let kind = Kind(systemName: first)
        // A generic family of another kind is the diagram's own choice.
        let generics = names.filter { genericNames.contains($0.lowercased()) }
        guard generics.allSatisfy({ $0.lowercased() == kind.generic }) else { return nil }
        var stack = system
        for name in kind.stack where !stack.contains(where: { $0.caseInsensitiveCompare(name) == .orderedSame }) {
            stack.append(name)
        }
        stack.append(kind.generic)
        let extended = stack.map { $0.contains(" ") ? "\"\($0)\"" : $0 }.joined(separator: ", ")
        return extended == value ? nil : extended
    }

    /// The font names of a CSS font list, without quotes, or nil when the
    /// list cannot be read, as with an open quote or an escape.
    static func families(_ value: String) -> [String]? {
        guard !value.contains("\\") else { return nil }
        var names: [String] = []
        var current = ""
        var quote: Character?
        var quoted = false
        func finish() -> Bool {
            let name = quoted ? current : current.split(whereSeparator: \.isWhitespace).joined(separator: " ")
            guard !name.isEmpty else { return false }
            names.append(name)
            current = ""; quoted = false
            return true
        }
        for character in value {
            if let open = quote {
                if character == open { quote = nil } else { current.append(character) }
                continue
            }
            switch character {
            case "\"", "'":
                guard current.allSatisfy(\.isWhitespace), !quoted else { return nil }
                current = ""; quote = character; quoted = true
            case ",":
                guard finish() else { return nil }
            default:
                // Nothing but space may follow a closing quote.
                if quoted && !character.isWhitespace { return nil }
                if !quoted { current.append(character) }
            }
        }
        guard quote == nil, finish() else { return nil }
        return names
    }
}
