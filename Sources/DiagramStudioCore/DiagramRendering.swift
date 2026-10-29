import Foundation

/// The look of a rendered diagram. Exports are always light, because
/// documents usually go on white paper.
package enum DiagramAppearance: String, Sendable {
    case light, dark
}

package enum RendererError: LocalizedError {
    /// The source has an error, which the message describes.
    case renderFailed(String)
    /// The engine could not run, for example because its page did not load.
    case engineUnavailable(String)

    package var errorDescription: String? {
        switch self {
        case .renderFailed(let message): return message.isEmpty ? String(localized: "PlantUML could not render this source.") : message
        case .engineUnavailable(let message): return message
        }
    }
}

package enum PlantUMLDiagnostics {
    private static let fallback = String(localized: "The diagram source could not be rendered. Check the highlighted source.")
    private static let advice = " " + String(localized: "Check the highlighted diagram source.")

    /// `sourceLine` turns a line of the text that PlantUML read into a line
    /// of the diagram's source, which differ when a theme was added.
    package static func summary(from data: Data, sourceLine: (Int) -> Int = { $0 }) -> String {
        guard let decoded = String(data: data, encoding: .utf8) else { return fallback }

        // PlantUML's error image repeats the source and writes the error in red
        // below the failing line. That red text is the most precise message.
        let errorText = decoded.matches(of: #/(?is)<text\b[^>]*\bfill="#(?:f00|ff0000)"[^>]*>(.*?)</text>/#)
            .map { plainText(String($0.output.1)) }.filter { !$0.isEmpty }.joined(separator: " ")
        let text = plainText(decoded)
        guard !text.isEmpty else { return fallback }
        let line = (text.firstMatch(of: #/\(line (\d+)\)/#).flatMap { Int($0.output.1) } ?? lineNumber(in: text)).map(sourceLine).map(linePrefix(line:)) ?? ""

        // PlantUML prepends marketing and welcome text to its error responses.
        // Prefer the actionable diagnostic and keep service metadata out of the UI.
        let detail = errorText.isEmpty ? text : errorText
        if let message = includeMessage(detail, line: line) { return message }
        if !errorText.isEmpty { return "\(line)\(sentence(errorText))\(advice)" }
        if let match = text.range(of: #"(?i)(syntax error[^.]*)(?:\.|$)"#, options: .regularExpression) {
            return "\(line)\(sentence(String(text[match])))\(advice)"
        }
        return fallback
    }

    /// The summary of an error that PlantUML wrote as text, as the native
    /// engine does: the message and the failing line of the diagram's
    /// source, when PlantUML named one.
    package static func summary(error message: String, line: Int?) -> String {
        let message = message.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !message.isEmpty else { return fallback }
        let prefix = line.map(linePrefix(line:)) ?? ""
        return includeMessage(message, line: prefix) ?? "\(prefix)\(sentence(message))\(advice)"
    }

    /// The message for an include that failed, or nil for another error.
    private static func includeMessage(_ detail: String, line: String) -> String? {
        guard let range = detail.range(of: #"(?i)cannot include\s+(.+)$"#, options: .regularExpression) else { return nil }
        let file = String(detail[range]).replacingOccurrences(of: #"(?i)^cannot include\s+"#, with: "", options: .regularExpression)
        if file.hasPrefix("<") {
            return String(localized: "\(line)Could not include ‘\(file)’. Diagram Studio does not bundle this part of PlantUML's standard library.")
        }
        return String(localized: "\(line)Could not include ‘\(file)’. Only files in the document's folder or below it can be included, and only when the document is saved.")
    }

    /// The browser build of PlantUML reports a source error as an ordinary
    /// SVG image. It repeats the source, names the failing line in
    /// `[From textarea (line N) ]` and writes the error in red. Returns the
    /// summary of such an image, or nil for a diagram.
    package static func errorImageSummary(_ svg: String, sourceLine: (Int) -> Int = { $0 }) -> String? {
        guard errorSource.occurs(in: svg), redText.occurs(in: svg) else { return nil }
        return summary(from: Data(svg.utf8), sourceLine: sourceLine)
    }

    /// The file name has no `[`, so diagram text of many `[From ` does not
    /// take quadratic time.
    private static let errorSource = Pattern(#"\[From [^\[\]<]*\(line \d+\)\s*\]"#)
    private static let redText = Pattern(##"(?i)<text\b[^>]*\bfill="#(?:f00|ff0000)""##)

    /// The part of a summary that the source editor shows at the failing line,
    /// without the line number and the advice to check the highlighted line.
    package static func editorMessage(for summary: String) -> String {
        var message = summary
        if let prefix = linePrefix(of: message) { message.removeFirst(prefix.length) }
        if message.hasSuffix(advice) { message.removeLast(advice.count) }
        return message
    }

    /// The prefix that names the failing line, such as "Line 3: ", in the
    /// app's language.
    package static func linePrefix(line: Int) -> String { String(localized: "Line \(line): ") }

    private static func linePrefix(of message: String) -> (line: Int, length: Int)? {
        guard let digits = message.firstMatch(of: #/\d+/#), let line = Int(digits.output) else { return nil }
        let prefix = linePrefix(line: line)
        return message.hasPrefix(prefix) ? (line, prefix.count) : nil
    }

    package static func lineNumber(in message: String) -> Int? {
        if let prefix = linePrefix(of: message) { return prefix.line }
        guard let match = message.range(of: #"(?i)\bline\s+(\d+)"#, options: .regularExpression),
              let number = Int(message[match].split(whereSeparator: { !$0.isNumber }).last ?? "") else { return nil }
        return number
    }

    /// Text without tags, scripts and styles, with entities decoded and whitespace collapsed.
    private static func plainText(_ markup: String) -> String {
        var text = markup
        for pattern in [#"(?is)<(script|style)\b[^>]*>.*?</\1>"#, #"(?s)<[^>]+>"#] {
            if let regex = try? NSRegularExpression(pattern: pattern) {
                text = regex.stringByReplacingMatches(in: text, range: NSRange(text.startIndex..., in: text), withTemplate: " ")
            }
        }
        let entities = ["&nbsp;": " ", "&quot;": "\"", "&#39;": "'", "&apos;": "'", "&lt;": "<", "&gt;": ">", "&amp;": "&"]
        for (entity, replacement) in entities { text = text.replacingOccurrences(of: entity, with: replacement) }
        return text.components(separatedBy: .whitespacesAndNewlines).filter { !$0.isEmpty }.joined(separator: " ")
    }

    /// Ends the text with a period unless it already ends a sentence.
    private static func sentence(_ text: String) -> String {
        text.last.map { ".!?".contains($0) } == true ? text : text + "."
    }
}
