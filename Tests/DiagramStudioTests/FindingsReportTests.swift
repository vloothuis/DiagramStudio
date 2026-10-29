import Foundation
import Testing
@testable import DiagramStudio

struct FindingsReportTests {
    private let report = FindingsReport(
        document: "Notes.md",
        date: Date(timeIntervalSince1970: 1_793_268_000), // 2026-10-29 10:00 UTC
        profile: "Profile: Plain Language, the default",
        readability: ReadabilitySummary(words: 21, sentences: 3, syllables: 26, longestSentence: 8, distribution: [3, 0, 0, 0, 0],
                                        passiveSentences: 1, level: .english(grade: 1.75, ease: 94.99)),
        items: [
            FindingsReport.Item(rule: "DiagramStudio.PassiveVoice", line: 7, column: 30, severity: .note, message: "Passive voice. Say who does what, if you can.",
                                text: "was written", suggestions: []),
            FindingsReport.Item(rule: "DiagramStudio.DifficultWords", line: 9, column: 4, severity: .warning, message: "Use \"use\", not \"utilize\".",
                                text: "utilize", suggestions: ["use"]),
            FindingsReport.Item(rule: "DiagramStudio.DifficultWords", line: 3, column: 12, severity: .warning, message: "Say it, plainly",
                                text: "a | b, c\nd", suggestions: ["", "x"]),
            FindingsReport.Item(rule: "My checker", line: 1, column: 1, severity: .error, message: "=SUM(A1)", text: "-x", suggestions: []),
        ],
        timeZone: TimeZone(identifier: "UTC")!)

    @Test func writesMarkdownGroupedByRule() {
        let text = report.markdown
        #expect(text.hasPrefix("# Findings report: Notes.md\n\n- Document: Notes.md\n- Date: 2026-10-29 10:00\n- Configuration: Profile: Plain Language, the default\n- Findings: 4\n"))
        #expect(text.contains("## Readability\n\n- Reading level: Grade 2 (very easy)\n"))
        // Numbers in the user's format, such as 7.0 or 7,0.
        let average = 7.0.formatted(.number.precision(.fractionLength(1)))
        let share = (1.0 / 3).formatted(.percent.precision(.fractionLength(0)))
        #expect(text.contains("- Words: 21\n- Sentences: 3\n- Average sentence length: \(average) words\n- Longest sentence: 8 words\n- Passive voice: 1 of 3 sentences (\(share))\n"))
        #expect(text.contains("- 1 to 10 words: 3 sentences\n"))
        #expect(text.contains("- More than 25 words: 0 sentences\n"))
        // Rules in order of their names, and findings by line in each.
        let difficult = text.range(of: "### DiagramStudio.DifficultWords (2)")!.lowerBound
        let passive = text.range(of: "### DiagramStudio.PassiveVoice (1)")!.lowerBound
        let mine = text.range(of: "### My checker (1)")!.lowerBound
        #expect(difficult < passive && passive < mine)
        #expect(text.contains("| Line | Column | Severity | Message | Text | Suggestion |\n|---|---|---|---|---|---|\n| 3 | 12 | Warning | Say it, plainly | a \\| b, c d | (remove) / x |\n| 9 | 4 | Warning |"))
        #expect(text.contains("| 7 | 30 | Suggestion | Passive voice. Say who does what, if you can. | was written |  |"))
        #expect(text.hasSuffix("|\n"))
    }

    @Test func writesCSVWithQuoting() {
        let text = report.csv
        let rows = text.components(separatedBy: "\r\n")
        #expect(rows[0] == "Document,Notes.md")
        #expect(rows[1] == "Date,2026-10-29 10:00")
        #expect(rows[2] == "Configuration,\"Profile: Plain Language, the default\"")
        #expect(rows[3] == "Findings,4")
        #expect(rows.contains("Reading level,Grade 2 (very easy)"))
        let share = (1.0 / 3).formatted(.percent.precision(.fractionLength(0)))
        #expect(rows.contains("Passive voice,1 of 3 sentences (\(share))"))
        let header = rows.firstIndex(of: "Rule,Line,Column,Severity,Message,Text,Suggestion")!
        #expect(rows[header - 1] == "")
        #expect(rows[header + 1] == "DiagramStudio.DifficultWords,3,12,Warning,\"Say it, plainly\",\"a | b, c\nd\",(remove) / x")
        #expect(rows[header + 2] == "DiagramStudio.DifficultWords,9,4,Warning,\"Use \"\"use\"\", not \"\"utilize\"\".\",utilize,use")
        #expect(rows[header + 3] == "DiagramStudio.PassiveVoice,7,30,Suggestion,\"Passive voice. Say who does what, if you can.\",was written,")
        // A formula is not run by a spreadsheet.
        #expect(rows[header + 4] == "My checker,1,1,Error,'=SUM(A1),'-x,")
        #expect(text.hasSuffix("\r\n"))
    }

    @Test func quotesCSVFields() {
        #expect(FindingsReport.csvField("plain") == "plain")
        #expect(FindingsReport.csvField("a,b") == "\"a,b\"")
        #expect(FindingsReport.csvField("say \"hi\"") == "\"say \"\"hi\"\"\"")
        #expect(FindingsReport.csvField("two\nlines") == "\"two\nlines\"")
        #expect(FindingsReport.csvField(" padded ") == "\" padded \"")
        #expect(FindingsReport.csvField("=1+1") == "'=1+1")
        #expect(FindingsReport.csvField("@cmd") == "'@cmd")
        #expect(FindingsReport.csvField("-12") == "-12")
        #expect(FindingsReport.csvField("") == "")
    }

    @Test func saysWhenThereIsNothing() {
        let empty = FindingsReport(document: "Empty.md", date: Date(timeIntervalSince1970: 0), profile: "Profile: X", readability: nil, items: [],
                                   timeZone: TimeZone(identifier: "UTC")!)
        #expect(empty.markdown.contains("The document has no sentences to measure."))
        #expect(empty.markdown.contains("The checks found nothing in this document."))
        #expect(empty.csv.hasSuffix("Rule,Line,Column,Severity,Message,Text,Suggestion\r\n"))
    }
}
