import AppKit
import Foundation
import UniformTypeIdentifiers

/// File > Export > Findings Report and Export Report in the findings
/// panel: the findings of a document as Markdown or CSV, with the document's
/// name, the date, the profile and the readability summary. Findings are
/// grouped by rule, then sorted by line and column.
struct FindingsReport {
    enum Format: String, CaseIterable, Identifiable {
        case markdown, csv

        var id: String { rawValue }

        var title: String {
            switch self {
            case .markdown: String(localized: "Markdown")
            case .csv: String(localized: "CSV (spreadsheet)")
            }
        }

        var fileExtension: String { self == .markdown ? "md" : "csv" } // Not localised: file extension

        var contentType: UTType { self == .markdown ? UTType(filenameExtension: "md") ?? .plainText : .commaSeparatedText }
    }

    struct Item: Equatable {
        /// The rule, such as `DiagramStudio.LongSentences`, or the checker
        /// script's name.
        var rule: String
        var line: Int
        var column: Int
        var severity: FindingSeverity
        var message: String
        /// The text that the finding is about.
        var text: String
        /// The replacements that Fix offers, empty when there are none.
        var suggestions: [String]
    }

    var document: String
    var date: Date
    /// The configuration line of the findings panel, such as "Profile: Plain
    /// Language, the default".
    var profile: String
    var readability: ReadabilitySummary?
    var items: [Item]
    var timeZone: TimeZone = .current

    /// The findings by rule, in the order of the rules' names.
    var groups: [(rule: String, items: [Item])] {
        Dictionary(grouping: items, by: \.rule)
            .map { (rule: $0.key, items: $0.value.sorted { ($0.line, $0.column) < ($1.line, $1.column) }) }
            .sorted { $0.rule.localizedStandardCompare($1.rule) == .orderedAscending }
    }

    var dateText: String {
        var style = Date.ISO8601FormatStyle(timeZone: timeZone)
        style = style.year().month().day().time(includingFractionalSeconds: false).dateTimeSeparator(.space).timeSeparator(.colon)
        return String(date.formatted(style).prefix(16))
    }

    func text(_ format: Format) -> String {
        format == .markdown ? markdown : csv
    }

    // MARK: Markdown

    var markdown: String {
        var lines: [String] = []
        lines.append("# " + String(localized: "Findings report: \(document)"))
        lines.append("")
        lines.append("- " + String(localized: "Document: \(document)"))
        lines.append("- " + String(localized: "Date: \(dateText)"))
        lines.append("- " + String(localized: "Configuration: \(profile)"))
        lines.append("- " + String(localized: "Findings: \(items.count)"))
        lines.append("")
        lines.append("## " + String(localized: "Readability"))
        lines.append("")
        if let readability {
            for (label, value) in Self.readabilityRows(readability) { lines.append("- \(label): \(value)") }
        } else {
            lines.append(String(localized: "The document has no sentences to measure."))
        }
        lines.append("")
        lines.append("## " + String(localized: "Findings"))
        if items.isEmpty {
            lines.append("")
            lines.append(String(localized: "The checks found nothing in this document."))
        }
        for group in groups {
            lines.append("")
            lines.append("### " + Self.escapeMarkdown(group.rule) + " (\(group.items.count))")
            lines.append("")
            let header = [String(localized: "Line"), String(localized: "Column"), String(localized: "Severity"), String(localized: "Message"),
                          String(localized: "Text"), String(localized: "Suggestion")]
            lines.append("| " + header.joined(separator: " | ") + " |")
            lines.append("|" + String(repeating: "---|", count: header.count))
            for item in group.items {
                let cells = [String(item.line), String(item.column), item.severity.title, item.message, item.text, Self.suggestionText(item.suggestions)]
                lines.append("| " + cells.map(Self.tableCell).joined(separator: " | ") + " |")
            }
        }
        return lines.joined(separator: "\n") + "\n"
    }

    /// A table cell: one line, with `|` and Markdown's marks escaped.
    static func tableCell(_ text: String) -> String {
        escapeMarkdown(text.replacingOccurrences(of: "\r\n", with: " ").replacingOccurrences(of: "\n", with: " ")).replacingOccurrences(of: "|", with: "\\|")
    }

    static func escapeMarkdown(_ text: String) -> String {
        var result = ""
        for character in text {
            if "\\`*_[]<>#".contains(character) { result.append("\\") }
            result.append(character)
        }
        return result
    }

    static func suggestionText(_ suggestions: [String]) -> String {
        suggestions.map { $0.isEmpty ? String(localized: "(remove)") : $0 }.joined(separator: " / ")
    }

    // MARK: CSV

    /// RFC 4180: a block of `key,value` rows about the document, an empty
    /// row, then a header and one row per finding. Line breaks are CRLF.
    var csv: String {
        var rows: [[String]] = []
        rows.append([String(localized: "Document"), document])
        rows.append([String(localized: "Date"), dateText])
        rows.append([String(localized: "Configuration"), profile])
        rows.append([String(localized: "Findings"), String(items.count)])
        if let readability {
            rows += Self.readabilityRows(readability).map { [$0.label, $0.value] }
        }
        rows.append([])
        rows.append([String(localized: "Rule"), String(localized: "Line"), String(localized: "Column"), String(localized: "Severity"),
                     String(localized: "Message"), String(localized: "Text"), String(localized: "Suggestion")])
        for group in groups {
            for item in group.items {
                rows.append([group.rule, String(item.line), String(item.column), item.severity.title, item.message, item.text, Self.suggestionText(item.suggestions)])
            }
        }
        return rows.map { $0.map(Self.csvField).joined(separator: ",") }.joined(separator: "\r\n") + "\r\n"
    }

    /// A CSV field, in quotes when it has a comma, a quote, a line break or
    /// spaces at its ends, with quotes doubled. A field that a spreadsheet
    /// would read as a formula gets an apostrophe first.
    static func csvField(_ text: String) -> String {
        var text = text
        if let first = text.first, "=+-@\t\r".contains(first), Double(text) == nil { text = "'" + text }
        let needsQuotes = text.contains { $0 == "," || $0 == "\"" || $0 == "\n" || $0 == "\r" || $0 == ";" }
            || text.first == " " || text.last == " "
        return needsQuotes ? "\"" + text.replacingOccurrences(of: "\"", with: "\"\"") + "\"" : text
    }

    // MARK: Readability

    /// The rows of the readability summary, in the panel's words.
    static func readabilityRows(_ summary: ReadabilitySummary) -> [(label: String, value: String)] {
        var rows: [(String, String)] = []
        if let level = summary.levelText {
            rows.append((String(localized: "Reading level"), level))
        }
        if let score = summary.scoreText {
            rows.append((String(localized: "Score"), score))
        }
        rows.append((String(localized: "Words"), String(summary.words)))
        rows.append((String(localized: "Sentences"), String(summary.sentences)))
        rows.append((String(localized: "Average sentence length"), String(localized: "\(summary.averageSentenceLength.formatted(.number.precision(.fractionLength(1)))) words")))
        rows.append((String(localized: "Longest sentence"), String(localized: "\(summary.longestSentence) words")))
        if let passive = summary.passiveSentences, let share = summary.passiveShare {
            rows.append((String(localized: "Passive voice"), String(localized: "\(passive) of \(summary.sentences) sentences (\(share.formatted(.percent.precision(.fractionLength(0)))))")))
        }
        for (index, count) in summary.distribution.enumerated() {
            rows.append((Readability.bucketTitle(index), String(localized: "\(count) sentences")))
        }
        return rows
    }
}

/// Asks where to save a findings report and writes it.
@MainActor
enum FindingsReportExporter {
    static func run(_ session: CheckerSession) {
        // The panel's list is current only while the panel shows.
        Task { @MainActor in
            await session.updatePanelFindings()
            save(session.report(), session: session)
        }
    }

    private static func save(_ report: FindingsReport, session: CheckerSession) {
        let panel = NSSavePanel()
        panel.title = String(localized: "Export Findings Report")
        panel.nameFieldStringValue = String(localized: "\((report.document as NSString).deletingPathExtension) Findings.md")
        panel.allowedContentTypes = [FindingsReport.Format.markdown.contentType]
        panel.isExtensionHidden = false
        let popUp = NSPopUpButton(frame: .zero, pullsDown: false)
        for format in FindingsReport.Format.allCases { popUp.addItem(withTitle: format.title) }
        let label = NSTextField(labelWithString: String(localized: "Format:"))
        let accessory = NSStackView(views: [label, popUp])
        accessory.edgeInsets = NSEdgeInsets(top: 8, left: 8, bottom: 8, right: 8)
        panel.accessoryView = accessory
        let handler = FormatHandler(panel: panel)
        popUp.target = handler
        popUp.action = #selector(FormatHandler.changed(_:))
        let save: (NSApplication.ModalResponse) -> Void = { response in
            withExtendedLifetime(handler) {}
            guard response == .OK, let url = panel.url else { return }
            let format = FindingsReport.Format.allCases[max(0, popUp.indexOfSelectedItem)]
            do {
                try Data(report.text(format).utf8).write(to: url, options: .atomic)
            } catch {
                NSAlert(error: error).runModal()
            }
        }
        if let window = session.window() { panel.beginSheetModal(for: window, completionHandler: save) } else { save(panel.runModal()) }
    }

    /// Changes the file's extension with the format.
    private final class FormatHandler: NSObject {
        weak var panel: NSSavePanel?
        init(panel: NSSavePanel) { self.panel = panel }

        @MainActor @objc func changed(_ sender: NSPopUpButton) {
            guard let panel else { return }
            let format = FindingsReport.Format.allCases[max(0, sender.indexOfSelectedItem)]
            panel.allowedContentTypes = [format.contentType]
            let base = (panel.nameFieldStringValue as NSString).deletingPathExtension
            panel.nameFieldStringValue = base + "." + format.fileExtension
        }
    }
}
