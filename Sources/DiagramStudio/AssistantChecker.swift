import CryptoKit
import Foundation

/// The Assistant checker: a check by the model for what rules cannot find,
/// such as unclear references and jargon. It sends only the paragraphs that
/// changed since its last run, and keeps findings per paragraph by a hash
/// of its text. Its findings go through `CheckerFinding`, as Vale's do.
/// See docs/assistant-design.md.
enum AssistantChecker {
    /// The checker's id in the editor and the findings panel.
    static let id = "assistant" // Not localised: identifier
    static var title: String { String(localized: "Assistant") }
    /// The most characters of paragraphs in one request.
    static let batchLimit = 8_000

    /// A paragraph of the Markdown: its first line, from 1, its text and
    /// the hash of that text.
    struct Paragraph: Equatable {
        var line: Int
        var text: String
        var hash: String
    }

    /// A finding in a paragraph: its line in the paragraph, from 0, and
    /// its columns in characters, from 1, both included.
    struct Finding: Equatable {
        var line: Int
        var column: Int
        var endColumn: Int
        var message: String
    }

    /// The paragraphs of a Markdown text: runs of lines between blank
    /// lines, without front matter, fenced code, tables, headings and HTML.
    static func paragraphs(of markdown: String) -> [Paragraph] {
        let lines = markdown.split(separator: "\n", omittingEmptySubsequences: false).map { String($0.hasSuffix("\r") ? $0.dropLast() : $0) }
        var result: [Paragraph] = []
        var current: [String] = []
        var start = 0
        var fence: String?
        func finish() {
            let text = current.joined(separator: "\n")
            if text.contains(where: \.isLetter) { result.append(Paragraph(line: start + 1, text: text, hash: hash(text))) }
            current = []
        }
        var index = 0
        // Front matter at the very start.
        if lines.first == "---", let end = lines.dropFirst().firstIndex(where: { $0 == "---" || $0 == "..." }) { index = end + 1 }
        while index < lines.count {
            let line = lines[index]
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            let marker = trimmed.prefix { $0 == "`" || $0 == "~" }
            if let open = fence {
                if marker.count >= open.count, marker.first == open.first, trimmed.dropFirst(marker.count).allSatisfy(\.isWhitespace) { fence = nil }
            } else if marker.count >= 3, Set(marker).count == 1 {
                finish()
                fence = String(marker)
            } else if trimmed.isEmpty || trimmed.hasPrefix("#") || trimmed.hasPrefix("|") || trimmed.hasPrefix("<") {
                finish()
            } else {
                if current.isEmpty { start = index }
                current.append(line)
            }
            index += 1
        }
        finish()
        return result
    }

    static func hash(_ text: String) -> String {
        SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined() // Not localised: hash format
    }

    /// The paragraphs in requests of at most `limit` characters each. A
    /// longer paragraph gets a request of its own.
    static func batches(_ paragraphs: [Paragraph], limit: Int = batchLimit) -> [[Paragraph]] {
        var result: [[Paragraph]] = []
        var batch: [Paragraph] = []
        var size = 0
        for paragraph in paragraphs {
            if !batch.isEmpty, size + paragraph.text.count > limit {
                result.append(batch)
                batch = []
                size = 0
            }
            batch.append(paragraph)
            size += paragraph.text.count
        }
        if !batch.isEmpty { result.append(batch) }
        return result
    }

    /// The text of a request: each paragraph after its number in brackets.
    static func prompt(_ batch: [Paragraph]) -> String {
        batch.enumerated().map { "[\($0.offset + 1)] \($0.element.text)" }.joined(separator: "\n\n") // Not localised: prompt text
    }

    /// The findings of an answer for each paragraph of the batch, by its
    /// hash. Each paragraph of the batch gets an entry, so one without
    /// findings is not sent again. A quote that the paragraph does not
    /// have is left out.
    static func findings(in answer: String, for batch: [Paragraph]) -> [String: [Finding]] {
        var result = Dictionary(batch.map { ($0.hash, [Finding]()) }, uniquingKeysWith: { first, _ in first })
        for object in AssistantReplies.objects(in: answer) {
            let number = (object["paragraph"] as? Int) ?? Int(object["paragraph"] as? String ?? "") ?? 0
            guard batch.indices.contains(number - 1), let quote = object["quote"] as? String,
                  let message = (object["message"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !message.isEmpty else { continue }
            let paragraph = batch[number - 1]
            guard let finding = locate(quote, in: paragraph.text, message: message) else { continue }
            result[paragraph.hash, default: []].append(finding)
        }
        return result
    }

    /// Where a quote is in a paragraph. The quote stays on its first line.
    static func locate(_ quote: String, in text: String, message: String) -> Finding? {
        let quote = quote.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !quote.isEmpty, let range = text.range(of: quote) ?? text.range(of: quote, options: .caseInsensitive) else { return nil }
        let before = text[..<range.lowerBound]
        let line = before.filter { $0 == "\n" }.count
        let lineStart = before.lastIndex(of: "\n").map { text.index(after: $0) } ?? text.startIndex
        let column = text.unicodeScalars[lineStart..<range.lowerBound].count + 1
        let quoted = text[range.lowerBound..<range.upperBound]
        let firstLine = quoted.prefix { $0 != "\n" }
        return Finding(line: line, column: column, endColumn: column + max(1, firstLine.unicodeScalars.count) - 1, message: message)
    }

    /// The checker's findings in the document from those of its paragraphs.
    static func documentFindings(_ paragraphs: [Paragraph], cache: [String: [Finding]]) -> [CheckerFinding] {
        paragraphs.flatMap { paragraph in
            (cache[paragraph.hash] ?? []).map { finding in
                CheckerFinding(line: paragraph.line + finding.line, column: finding.column, endLine: paragraph.line + finding.line,
                               endColumn: finding.endColumn, severity: .note, message: finding.message, rule: nil)
            }
        }
    }
}
