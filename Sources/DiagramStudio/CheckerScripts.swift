import DiagramStudioCore
import Foundation
import NaturalLanguage

// Checkers are the third kind of script, after text filters: executable
// files in the Checkers folder of the scripts folder that read the whole
// document on standard input and print findings, one per line. The editors
// underline the findings, with the message on hover, and the document does
// not change. When Edit > Writing Checks > Check Document is on, the app runs Vale (see
// ValeChecker.swift) and the checker scripts that are on in the Checks
// window when a document opens, after a pause in typing and on save.
// docs/mac-app-quality.md has the design; README.md and the Help book
// describe it for users.
//
// This file has the parts without a window: the output format, the
// language of the text and the settings. CheckerSession runs the checkers
// on a window's editor, and WebEditor/src/findings.js places the findings.

/// How serious a finding is. It sets the colour of the underline.
enum FindingSeverity: String, Equatable {
    case error, warning, note

    /// The severity of a word in a checker's output: `error`, `warning`
    /// and `note`, and the names that Vale and other tools use.
    init?(word: String) {
        switch word.lowercased() {
        case "error", "fatal error", "fatal": self = .error // Not localised: output of tools
        case "warning", "warn": self = .warning
        case "note", "info", "information", "suggestion", "hint": self = .note
        default: return nil
        }
    }
}

/// A finding of a checker, in the lines and columns of the text it read.
/// Lines and columns count from 1, and columns count characters.
struct CheckerFinding: Equatable {
    var line: Int
    var column: Int
    /// The last line and column of the finding, which belong to it. Without
    /// them the editor underlines the word at the column.
    var endLine: Int?
    var endColumn: Int?
    var severity: FindingSeverity
    var message: String
    /// The rule that Vale names, such as `Vale.Spelling`, or nil.
    var rule: String?
    /// The text that the finding is about, as Vale reports it, or nil.
    var match: String? = nil
    /// The texts that can replace the match, from Vale's suggestions. An
    /// empty text removes the match. Empty: the finding has no fix.
    var fixes: [String] = []

    /// The form that the editor page reads. `id` names the finding for the
    /// findings panel; see CheckerSession.
    func json(id: String? = nil) -> [String: Any] {
        var value: [String: Any] = ["line": line, "column": column, "severity": severity.rawValue,
                                    "message": rule.map { "\(message) (\($0))" } ?? message]
        if let endColumn {
            value["endLine"] = endLine ?? line
            value["endColumn"] = endColumn
        }
        if let id { value["id"] = id }
        if let rule { value["rule"] = rule }
        if let match { value["match"] = match }
        if !fixes.isEmpty { value["fixes"] = fixes }
        return value
    }
}

/// Reads a checker's output. Each line is one finding, in one of these forms:
///
/// - `line:column: message`
/// - `line:column: severity: message`, with `error`, `warning` or `note`
/// - `line:column-endColumn: …` and `line:column-endLine:endColumn: …`,
///   where the end is the last character of the finding
/// - any of these after a file name and a colon, as compilers write them
/// - `path:line:column:rule:message`, as `vale --output=line` writes it
/// - `line:column-endColumn: severity: rule: message`, as the app's Vale
///   output template writes it
///
/// Lines in other forms are ignored. A finding without a severity is a
/// warning.
enum CheckerOutput {
    /// More findings than this are dropped, so a runaway checker cannot
    /// slow the editor down.
    static let maximumFindings = 2000

    static func findings(in output: String) -> [CheckerFinding] {
        var findings: [CheckerFinding] = []
        for line in output.split(whereSeparator: \.isNewline) {
            guard let finding = finding(in: line) else { continue }
            findings.append(finding)
            if findings.count == maximumFindings { break }
        }
        return findings
    }

    static func finding(in line: Substring) -> CheckerFinding? {
        let fields = line.split(separator: ":", omittingEmptySubsequences: false)
        // The first field that is a line number with a column after it. A
        // file name before it is ignored.
        for start in 0..<min(fields.count, 3) where fields.count > start + 2 {
            guard let lineNumber = number(fields[start]), let position = columns(fields[start + 1]) else { continue }
            var rest = fields[(start + 2)...]
            var endLine: Int?, endColumn = position.end
            // `line:column-endLine:endColumn:` has the end column in the next field.
            if let end = position.end, rest.count > 1, let column = number(rest[rest.startIndex]) {
                endLine = end
                endColumn = column
                rest = rest.dropFirst()
            }
            guard var finding = parse(message: rest.joined(separator: ":")) else { return nil }
            finding.line = lineNumber
            finding.column = max(1, position.column)
            if let endColumn {
                finding.endLine = endLine ?? lineNumber
                finding.endColumn = endColumn
                if finding.endLine! < lineNumber || (finding.endLine == lineNumber && endColumn < finding.column) {
                    finding.endLine = nil
                    finding.endColumn = nil
                }
            }
            return lineNumber >= 1 ? finding : nil
        }
        return nil
    }

    /// The severity, the rule and the message after the position.
    private static func parse(message text: String) -> CheckerFinding? {
        var message = text.trimmingCharacters(in: .whitespaces)
        var severity = FindingSeverity.warning
        var rule: String?
        if let colon = message.firstIndex(of: ":") {
            let head = String(message[..<colon]).trimmingCharacters(in: .whitespaces)
            if let named = FindingSeverity(word: head) {
                severity = named
                message = String(message[message.index(after: colon)...]).trimmingCharacters(in: .whitespaces)
            }
        }
        if let colon = message.firstIndex(of: ":") {
            let head = String(message[..<colon]).trimmingCharacters(in: .whitespaces)
            if isRule(head) {
                rule = head
                message = String(message[message.index(after: colon)...]).trimmingCharacters(in: .whitespaces)
            }
        }
        guard !message.isEmpty else { return nil }
        return CheckerFinding(line: 0, column: 0, severity: severity, message: message, rule: rule)
    }

    /// A rule name of Vale: words with dots between them and no spaces,
    /// such as `Vale.Spelling` or `Microsoft.Passive`.
    private static func isRule(_ text: String) -> Bool {
        let parts = text.split(separator: ".", omittingEmptySubsequences: false)
        return parts.count >= 2 && parts.allSatisfy { part in
            !part.isEmpty && part.allSatisfy { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" }
        }
    }

    private static func number(_ text: Substring) -> Int? {
        guard !text.isEmpty, text.count <= 9, text.allSatisfy({ $0.isASCII && $0.isNumber }) else { return nil }
        return Int(text)
    }

    /// `column` or `column-end`.
    private static func columns(_ text: Substring) -> (column: Int, end: Int?)? {
        let parts = text.split(separator: "-", maxSplits: 1, omittingEmptySubsequences: false)
        guard let column = number(parts[0]) else { return nil }
        if parts.count == 1 { return (column, nil) }
        guard let end = number(parts[1]) else { return nil }
        return (column, end)
    }
}

/// What a checker's run gives: its findings, and a message for the log
/// when it failed without findings. The exit status does not matter
/// otherwise, because linters exit with 1 when they find something.
struct CheckerOutcome: Equatable {
    var findings: [CheckerFinding]
    var logMessage: String?

    static func evaluate(_ exit: ScriptExit, output: Data, error: Data) -> CheckerOutcome {
        let findings = CheckerOutput.findings(in: String(decoding: output, as: UTF8.self))
        let errorText = String(decoding: error, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        guard findings.isEmpty, !errorText.isEmpty else { return CheckerOutcome(findings: findings) }
        return CheckerOutcome(findings: [], logMessage: ScriptOutcome.message(exit, error: error))
    }
}

/// The language of a text, as a checker gets it in DIAGRAM_STUDIO_LANGUAGE:
/// `en`, `nl` or another ISO 639 code, or `und` when it is not clear.
enum DocumentLanguage {
    static let variable = "DIAGRAM_STUDIO_LANGUAGE"
    /// The recogniser reads at most this many characters.
    static let sampleLength = 20_000

    static func detect(_ text: String, kind: DocumentKind) -> String {
        let sample = kind == .markdown ? prose(of: text) : text
        let recognizer = NLLanguageRecognizer()
        recognizer.processString(String(sample.prefix(sampleLength)))
        guard let language = recognizer.dominantLanguage, language != .undetermined else { return "und" }
        return language.rawValue
    }

    /// The text without code and diagram fences and inline code, which
    /// would make the language look like English.
    static func prose(of markdown: String) -> String {
        var lines: [Substring] = []
        var fence: String?
        for line in markdown.split(separator: "\n", omittingEmptySubsequences: false) {
            let trimmed = line.drop { $0 == " " }
            let marker = trimmed.prefix { $0 == "`" || $0 == "~" }
            if let open = fence {
                if marker.count >= open.count, marker.first == open.first, trimmed.dropFirst(marker.count).allSatisfy(\.isWhitespace) { fence = nil }
                continue
            }
            if marker.count >= 3, Set(marker).count == 1 {
                fence = String(marker)
                continue
            }
            lines.append(line)
        }
        return lines.joined(separator: "\n").replacingOccurrences(of: "`[^`\n]*`", with: " ", options: .regularExpression)
    }
}

extension TextScript {
    /// The name that the Checks tab stores for a checker script. Built-in
    /// checkers had the English name of their file, as `built-in:Long
    /// Sentences`; ChecksLibrary.migrate moves those to the built-in style.
    var checkerID: String {
        isBuiltIn ? "built-in:" + ScriptMenuName.parse(url.lastPathComponent).title : name
    }
}

/// Which checker scripts are on. New scripts are off until the user turns
/// them on, so a file that appears in the folder does not run while typing.
enum CheckerSettings {
    static let key = "enabledCheckers"

    static func enabled(in defaults: UserDefaults = .standard) -> Set<String> {
        Set(defaults.stringArray(forKey: key) ?? [])
    }

    static func setEnabled(_ enabled: Set<String>, in defaults: UserDefaults = .standard) {
        defaults.set(enabled.sorted(), forKey: key)
    }
}
