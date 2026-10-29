import Foundation

/// Reads the output of `vale --output=JSON`, which the app uses for the
/// bundled Vale. The JSON has what the line format leaves out: the end of
/// each finding, the text it matched, and Vale's suggestions for a fix,
/// such as the plain word of a `substitution` rule. Checker scripts keep
/// the line format of CheckerOutput.
///
/// The output is an object with one key per file, here `stdin.md`, and a
/// list of alerts for each. `Span` holds the first and last column of the
/// finding on its line, in characters, both inclusive. When Vale fails, as
/// on a rule that does not parse, it prints one object with `Code` and
/// `Text` instead.
enum ValeOutput {
    struct Alert: Decodable {
        struct Action: Decodable {
            var name: String?
            var params: [String]?

            private enum CodingKeys: String, CodingKey { case name = "Name", params = "Params" } // Not localised: JSON keys
        }

        var check: String
        var message: String
        var severity: String
        var line: Int
        var span: [Int]
        var match: String?
        var action: Action?
        var suggestions: [String]?

        private enum CodingKeys: String, CodingKey {
            case check = "Check", message = "Message", severity = "Severity", line = "Line", span = "Span", match = "Match" // Not localised: JSON keys
            case action = "Action", suggestions = "Suggestions" // Not localised: JSON keys
        }
    }

    /// Vale's report of an error, such as a rule that does not parse.
    struct Failure: Decodable, Equatable {
        var code: String
        var text: String
        var path: String?
        var line: Int?

        private enum CodingKeys: String, CodingKey { case code = "Code", text = "Text", path = "Path", line = "Line" } // Not localised: JSON keys

        /// The text for people: the message, with the rule file and line when Vale names them.
        var description: String {
            guard let path else { return text }
            let file = URL(fileURLWithPath: path).lastPathComponent
            return line.map { String(localized: "\(file), line \($0): \(text)") } ?? "\(file): \(text)"
        }
    }

    enum Result: Equatable {
        case findings([CheckerFinding])
        case failure(Failure)
        /// Output that is not Vale's JSON.
        case unreadable
    }

    /// Vale's output. Vale writes the findings to the standard output, and
    /// a configuration or rule that it refuses to the standard error, also
    /// as JSON, with nothing on the standard output.
    static func read(_ data: Data, error: Data = Data()) -> Result {
        let trimmed = data.drop { $0 == 0x20 || $0 == 0x0A || $0 == 0x0D || $0 == 0x09 }
        if trimmed.isEmpty {
            let errorText = error.drop { $0 == 0x20 || $0 == 0x0A || $0 == 0x0D || $0 == 0x09 }
            if errorText.isEmpty { return .findings([]) }
            if let failure = try? JSONDecoder().decode(Failure.self, from: error) { return .failure(failure) }
            return .unreadable
        }
        if let files = try? JSONDecoder().decode([String: [Alert]].self, from: data) {
            var findings: [CheckerFinding] = []
            for key in files.keys.sorted() {
                for alert in files[key] ?? [] {
                    guard let finding = finding(alert) else { continue }
                    findings.append(finding)
                    if findings.count == CheckerOutput.maximumFindings { return .findings(findings) }
                }
            }
            return .findings(findings.sorted { ($0.line, $0.column) < ($1.line, $1.column) })
        }
        if let failure = try? JSONDecoder().decode(Failure.self, from: data) { return .failure(failure) }
        return .unreadable
    }

    static func finding(_ alert: Alert) -> CheckerFinding? {
        guard alert.line >= 1, let start = alert.span.first, !alert.message.isEmpty else { return nil }
        let end = alert.span.count > 1 ? alert.span[1] : start
        var finding = CheckerFinding(line: alert.line, column: max(1, start), severity: FindingSeverity(word: alert.severity) ?? .warning,
                                     message: alert.message.replacingOccurrences(of: "\n", with: " "), rule: alert.check.isEmpty ? nil : alert.check)
        if end >= start {
            finding.endLine = alert.line
            finding.endColumn = end
        }
        finding.match = alert.match
        finding.fixes = fixes(alert)
        return finding
    }

    /// The texts that can replace the match: Vale's suggestions for a
    /// `replace` action, or an empty text for `remove`. Other actions, such
    /// as `edit` and `suggest`, need more than a replacement, so they give
    /// no fix.
    static func fixes(_ alert: Alert) -> [String] {
        switch alert.action?.name {
        case "replace":
            let options = (alert.suggestions?.isEmpty == false ? alert.suggestions : alert.action?.params) ?? []
            var seen = Set<String>()
            return options.filter { !$0.contains("\n") && seen.insert($0).inserted }.prefix(10).map { $0 }
        case "remove":
            return [""]
        default:
            return []
        }
    }
}

/// How a fix replaces a finding's text: a replacement in lower case after
/// a match that starts with a capital starts with a capital too, as Vale's
/// `capitalize` option does for its suggestions.
enum FindingFix {
    static func replacement(_ fix: String, for match: String) -> String {
        guard let first = match.first, first.isUppercase, let head = fix.first, head.isLowercase else { return fix }
        // A match in capitals, such as an abbreviation, keeps the fix as it is.
        if match.count > 1, match.allSatisfy({ !$0.isLetter || $0.isUppercase }) { return fix }
        return head.uppercased() + fix.dropFirst()
    }
}
