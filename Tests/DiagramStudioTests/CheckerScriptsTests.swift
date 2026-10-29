import Foundation
import Testing
@testable import DiagramStudio
@testable import DiagramStudioCore

struct CheckerOutputTests {
    private func parse(_ line: String) -> CheckerFinding? {
        CheckerOutput.finding(in: Substring(line))
    }

    @Test func readsLineColumnAndMessage() {
        #expect(parse("3:7: Too long") == CheckerFinding(line: 3, column: 7, severity: .warning, message: "Too long"))
        #expect(parse("3:7:no space") == CheckerFinding(line: 3, column: 7, severity: .warning, message: "no space"))
    }

    @Test func readsTheSeverity() {
        #expect(parse("1:2: error: Broken")?.severity == .error)
        #expect(parse("1:2: warning: Hmm")?.severity == .warning)
        #expect(parse("1:2: note: By the way")?.severity == .note)
        #expect(parse("1:2: Note: By the way")?.message == "By the way")
        // A word before a colon that is not a severity is part of the message.
        #expect(parse("1:2: Tip: use a list") == CheckerFinding(line: 1, column: 2, severity: .warning, message: "Tip: use a list"))
    }

    @Test func readsRanges() {
        #expect(parse("4:3-9: note: Word") == CheckerFinding(line: 4, column: 3, endLine: 4, endColumn: 9, severity: .note, message: "Word"))
        #expect(parse("4:3-6:2: warning: Over lines") == CheckerFinding(line: 4, column: 3, endLine: 6, endColumn: 2, severity: .warning, message: "Over lines"))
        // An end before the start is left out.
        #expect(parse("4:9-3: Backwards") == CheckerFinding(line: 4, column: 9, severity: .warning, message: "Backwards"))
    }

    @Test func readsValeAndCompilerOutput() {
        #expect(parse("stdin.md:3:7:Vale.Spelling:Did you really mean 'teh'?")
            == CheckerFinding(line: 3, column: 7, severity: .warning, message: "Did you really mean 'teh'?", rule: "Vale.Spelling"))
        #expect(parse("/tmp/a b/file.md:12:1: error: Bad: really")
            == CheckerFinding(line: 12, column: 1, severity: .error, message: "Bad: really"))
        let finding = parse("stdin.md:3:7:Vale.Spelling:Did you really mean 'teh'?")
        #expect(finding?.json["message"] as? String == "Did you really mean 'teh'? (Vale.Spelling)")
    }

    @Test func ignoresLinesInOtherForms() {
        let output = """
        Checking 1 file...
        12: no column
        a:b: letters
        0:1: line zero
        3:4:
        3:4:
        ✔ 0 errors

        2:1: Kept
        """
        #expect(CheckerOutput.findings(in: output) == [CheckerFinding(line: 2, column: 1, severity: .warning, message: "Kept")])
    }

    @Test func limitsTheNumberOfFindings() {
        let output = (1...3000).map { "\($0):1: x" }.joined(separator: "\n")
        #expect(CheckerOutput.findings(in: output).count == CheckerOutput.maximumFindings)
    }

    @Test func logsAFailureWithoutFindings() {
        let error = Data("vale: config not found\n".utf8)
        #expect(CheckerOutcome.evaluate(.exited(2), output: Data(), error: error).logMessage?.contains("config not found") == true)
        // Linters exit with 1 when they find something.
        let found = CheckerOutcome.evaluate(.exited(1), output: Data("1:1: x\n".utf8), error: error)
        #expect(found.findings.count == 1 && found.logMessage == nil)
        // No findings and no message: nothing to log.
        #expect(CheckerOutcome.evaluate(.exited(3), output: Data("junk\n".utf8), error: Data()) == CheckerOutcome(findings: []))
    }

    @Test func detectsTheLanguageWithoutCode() {
        let english = "# Notes\n\nThe team writes the report and the manager reads it before the meeting on Friday.\n"
        let dutch = "# Notities\n\nHet team schrijft het verslag en de manager leest het voor de vergadering op vrijdag.\n"
        let code = "\n```js\nconst value = readTheFileAndReturnTheContents(path) // the value of the thing\n```\n"
        #expect(DocumentLanguage.detect(english, kind: .markdown) == "en")
        #expect(DocumentLanguage.detect(dutch + code + code, kind: .markdown) == "nl")
        #expect(DocumentLanguage.detect("", kind: .markdown) == "und")
        #expect(!DocumentLanguage.prose(of: dutch + code).contains("const"))
        #expect(!DocumentLanguage.prose(of: "Use `const value` here").contains("const"))
    }

    @Test func namesCheckersForTheirSetting() {
        let builtIn = TextScript(url: URL(fileURLWithPath: "/x/Checkers/10 Long Sentences.zsh"), path: [], isBuiltIn: true)
        #expect(builtIn.checkerID == "built-in:Long Sentences")
        let user = TextScript(url: URL(fileURLWithPath: "/x/Checkers/Style/Vale.zsh"), path: ["Style", "Vale"], isBuiltIn: false)
        #expect(user.checkerID == "Style/Vale")
    }

    @Test func keepsTheEnabledCheckers() throws {
        let defaults = try #require(UserDefaults(suiteName: "CheckerOutputTests-\(UUID().uuidString)"))
        #expect(CheckerSettings.enabled(in: defaults).isEmpty)
        CheckerSettings.setEnabled(["b", "a"], in: defaults)
        #expect(CheckerSettings.enabled(in: defaults) == ["a", "b"])
    }
}

@MainActor
struct CheckerSchedulerTests {
    private let checker = TextScript(url: URL(fileURLWithPath: "/x/Checkers/Test.zsh"), path: [], isBuiltIn: false)

    /// A scheduler with a short pause, whose runs take `duration` and are
    /// counted, and whose deliveries are kept.
    private final class Probe {
        var runs: [Int] = []
        var delivered: [Int] = []
        var running = 0
        var mostAtOnce = 0
        var revision = 0
    }

    private func scheduler(_ probe: Probe, duration: Duration = .milliseconds(10)) -> CheckerScheduler {
        let scheduler = CheckerScheduler()
        scheduler.pause = .milliseconds(60)
        scheduler.retryDelay = .milliseconds(10)
        scheduler.checkers = { [checker] in [checker] }
        scheduler.read = { CheckerSnapshot(text: "text \(probe.revision)", revision: probe.revision) }
        scheduler.run = { _, snapshot in
            probe.runs.append(snapshot.revision)
            probe.running += 1
            probe.mostAtOnce = max(probe.mostAtOnce, probe.running)
            defer { probe.running -= 1 }
            try? await Task.sleep(for: duration)
            return Task.isCancelled ? nil : [CheckerFinding(line: 1, column: 1, severity: .note, message: "m")]
        }
        scheduler.deliver = { _, snapshot, _ in probe.delivered.append(snapshot.revision) }
        return scheduler
    }

    private func settle(_ scheduler: CheckerScheduler, for duration: Duration = .milliseconds(150)) async {
        try? await Task.sleep(for: duration)
        await scheduler.waitForRuns()
    }

    /// Waits until `condition` holds, for at most 5 seconds, so the tests
    /// also pass on a busy machine.
    private func wait(until condition: () -> Bool) async {
        let end = ContinuousClock.now + .seconds(5)
        while !condition(), ContinuousClock.now < end { try? await Task.sleep(for: .milliseconds(10)) }
    }

    @Test func waitsForAPauseInTyping() async {
        let probe = Probe()
        let scheduler = scheduler(probe)
        scheduler.pause = .milliseconds(400)
        for revision in 1...5 {
            probe.revision = revision
            scheduler.textChanged()
            try? await Task.sleep(for: .milliseconds(15))
        }
        #expect(probe.runs.isEmpty)
        await wait { !probe.delivered.isEmpty }
        await settle(scheduler)
        #expect(probe.runs == [5])
        #expect(probe.delivered == [5])
    }

    @Test func dropsFindingsForTextThatChanged() async {
        let probe = Probe()
        let scheduler = scheduler(probe, duration: .milliseconds(500))
        probe.revision = 1
        scheduler.runSoon()
        await wait { probe.running == 1 }
        #expect(probe.runs == [1])
        // Typing while the checker runs stops it, and its findings never show.
        probe.revision = 2
        scheduler.textChanged()
        await wait { !probe.delivered.isEmpty }
        await settle(scheduler)
        #expect(probe.runs == [1, 2])
        #expect(probe.delivered == [2])
    }

    @Test func runsEachCheckerOnceAtATime() async {
        let probe = Probe()
        let scheduler = scheduler(probe, duration: .milliseconds(40))
        // Saves while a run is still going wait for it to end.
        scheduler.runSoon()
        try? await Task.sleep(for: .milliseconds(10))
        scheduler.runSoon()
        try? await Task.sleep(for: .milliseconds(10))
        scheduler.runSoon()
        await settle(scheduler, for: .milliseconds(200))
        #expect(probe.mostAtOnce == 1)
        #expect(probe.delivered.count >= 1)
    }

    @Test func waitsForTheEditorToHaveText() async {
        let probe = Probe()
        let scheduler = scheduler(probe)
        var reads = 0
        scheduler.read = {
            reads += 1
            return reads < 3 ? nil : CheckerSnapshot(text: "ready", revision: 7)
        }
        scheduler.runSoon()
        await wait { !probe.delivered.isEmpty }
        await settle(scheduler)
        #expect(reads == 3)
        #expect(probe.delivered == [7])
    }

    @Test func stopsWithTheWindow() async {
        let probe = Probe()
        let scheduler = scheduler(probe, duration: .milliseconds(80))
        scheduler.runSoon()
        try? await Task.sleep(for: .milliseconds(30))
        scheduler.stop()
        await settle(scheduler)
        #expect(probe.delivered.isEmpty)
    }

    @Test func runsNothingWithoutCheckers() async {
        let probe = Probe()
        let scheduler = scheduler(probe)
        scheduler.checkers = { [] }
        scheduler.runSoon()
        await settle(scheduler)
        #expect(probe.runs.isEmpty)
    }
}

struct CheckerProcessTests {
    private func withScript(_ body: String, _ test: (TextScript) async throws -> Void) async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("CheckerProcessTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("Checker.zsh")
        try ("#!/bin/zsh\n" + body).write(to: url, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
        try await test(TextScript(url: url, path: [], isBuiltIn: false))
    }

    @Test func givesTheLanguageAndTheText() async throws {
        try await withScript("print -r -- \"1:1: $DIAGRAM_STUDIO_LANGUAGE $(wc -l | tr -d ' ')\"\n") { checker in
            let run = await CheckerSession.run(checker, input: "a\nb\n", environment: ["DIAGRAM_STUDIO_LANGUAGE": "nl"], directory: nil, timeout: .seconds(5))
            guard case .finished(let result) = run else { Issue.record("The checker did not finish: \(run)"); return }
            #expect(String(decoding: result.output, as: UTF8.self) == "1:1: nl 2\n")
        }
    }

    @Test func stopsACheckerThatTakesTooLong() async throws {
        try await withScript("sleep 30\n") { checker in
            let start = ContinuousClock.now
            let run = await CheckerSession.run(checker, input: "", environment: [:], directory: nil, timeout: .milliseconds(200))
            guard case .timedOut = run else { Issue.record("Expected a time-out, got \(run)"); return }
            #expect(ContinuousClock.now - start < .seconds(5))
        }
    }

    @Test func stopsACheckerWhenCancelled() async throws {
        try await withScript("sleep 30\n") { checker in
            let start = ContinuousClock.now
            let task = Task { await CheckerSession.run(checker, input: "", environment: [:], directory: nil, timeout: .seconds(20)) }
            try await Task.sleep(for: .milliseconds(200))
            task.cancel()
            guard case .cancelled = await task.value else { Issue.record("Expected a cancelled run"); return }
            #expect(ContinuousClock.now - start < .seconds(5))
        }
    }
}

struct BuiltInCheckersTests {
    private static let emDash = "\u{2014}"

    private func checkers() throws -> [TextScript] {
        let folder = try #require(BuiltInScripts.checkersFolder)
        return ScriptFolder.entries(in: folder, isBuiltIn: true, excluding: [ScriptFolder.examplesFolderName]).flatMap(\.scripts)
    }

    private func run(_ title: String, _ input: String, language: String, kind: String = "markdown") async throws -> [CheckerFinding] {
        let checker = try #require(try checkers().first { $0.title == title })
        let result = try await ScriptProcess().run(BuiltInScripts.shell, arguments: [checker.url.path],
                                                   environment: ["DIAGRAM_STUDIO_KIND": kind, DocumentLanguage.variable: language],
                                                   directory: nil, input: Data(input.utf8))
        #expect(result.exit == .exited(0))
        #expect(result.error.isEmpty, "\(String(decoding: result.error, as: UTF8.self))")
        let output = String(decoding: result.output, as: UTF8.self)
        let findings = CheckerOutput.findings(in: output)
        // Every line of the output is a finding.
        #expect(findings.count == output.split(separator: "\n").count)
        return findings
    }

    /// The text that a finding underlines.
    private func text(of finding: CheckerFinding, in input: String) -> String {
        let lines = input.split(separator: "\n", omittingEmptySubsequences: false).map { Array($0) }
        let line = lines[finding.line - 1]
        let endLine = finding.endLine ?? finding.line
        let end = finding.endColumn ?? finding.column
        if endLine == finding.line { return String(line[(finding.column - 1)..<min(end, line.count)]) }
        return String(line[(finding.column - 1)...]) + "\n" + String(lines[endLine - 1][..<end])
    }

    private var english: String { """
    ---
    title: The CEFR test
    ---

    # Plain Language Check

    The report was written by the team and it is based on the data that we collected over many months from numerous sources across the whole country and abroad in order to facilitate decisions.

    We are interested in the results. The file is not used to store data. Data is stored in the cloud.

    The API (Application Programming Interface) is fine, but the SDK is not explained. The SDK again.

    Use `utilize the API was written` in code, and see [the docs](https://example.com/utilize-path) for more.

    This tool \(Self.emDash) like others \(Self.emDash) is useful. Prices are approx. 5 euros, e.g. for J. Smith.

    ```plantuml
    Alice -> Bob : The data was written by Alice \(Self.emDash) utilize it
    ```

    * The change was approved.

    | Column | Value |
    |---|---|
    | The table is updated | yes |

    Ünïcode wörds \(Self.emDash) and then the TLA.
    """ }

    private var dutch: String { """
    # Controle van eenvoudige taal

    Het rapport wordt door de commissie geschreven. De gegevens worden verwerkt en opgeslagen. Het besluit is gisteren genomen.

    Hij is gisteren naar huis gegaan. Wat is er gebeurd? Dat is twee jaar geleden. Er zijn twee gebieden.

    Wij vinden dat het rapport geschreven wordt. Het is gezond. De wijziging is doorgevoerd.

    Indien u vragen heeft, kunt u middels dit formulier contact opnemen met betrekking tot de aanvraag bij het UWV of de Belastingdienst (BD) en de BD.

    Deze zin is erg lang omdat hij veel woorden bevat die allemaal achter elkaar staan zonder dat er een punt komt en dat maakt het lezen voor veel mensen echt moeilijk en vermoeiend.

    Gebruik `indien` in code, bijv. in een voorbeeld, en zie [de pagina](https://example.com/indien).
    """ }

    @Test func listsTheBuiltInCheckers() throws {
        #expect(try checkers().map(\.title) == ["Long Sentences", "Passive Voice", "Em Dashes", "Abbreviations", "Difficult Words"])
        // The Vale example is not a built-in checker.
        let examples = try #require(BuiltInScripts.checkersFolder).appendingPathComponent(ScriptFolder.examplesFolderName)
        #expect(FileManager.default.fileExists(atPath: examples.appendingPathComponent("Vale.zsh").path))
    }

    @Test func shareTheSameProseCode() throws {
        let blocks = try checkers().map { checker -> String in
            let text = try String(contentsOf: checker.url, encoding: .utf8)
            let start = try #require(text.range(of: "# --- Prose: the same in each built-in checker ---"))
            let end = try #require(text.range(of: "# --- End of prose ---"))
            return String(text[start.lowerBound..<end.upperBound])
        }
        #expect(Set(blocks).count == 1)
    }

    @Test func findsLongSentences() async throws {
        let findings = try await run("Long Sentences", english, language: "en")
        #expect(findings.map(\.line) == [7])
        #expect(findings.first?.message.hasPrefix("This sentence has 34 words.") == true)
        #expect(findings.first?.severity == .warning)
        let dutchFindings = try await run("Long Sentences", dutch, language: "nl")
        #expect(dutchFindings.map(\.line) == [9, 11])
        #expect(dutchFindings.last?.message.hasPrefix("Deze zin heeft 33 woorden.") == true)
        #expect(try await run("Long Sentences", english, language: "fr").isEmpty)
    }

    @Test func findsPassiveVoiceInEnglish() async throws {
        let findings = try await run("Passive Voice", english, language: "en")
        #expect(findings.map { text(of: $0, in: english) } == ["was written", "is stored", "is not explained", "was approved", "is updated"])
        #expect(findings.allSatisfy { $0.severity == .note })
    }

    @Test func findsPassiveVoiceInDutch() async throws {
        let findings = try await run("Passive Voice", dutch, language: "nl")
        #expect(findings.map { text(of: $0, in: dutch) } == ["wordt door de commissie geschreven", "worden verwerkt", "is gisteren genomen", "geschreven wordt", "is doorgevoerd"])
    }

    @Test func findsEmDashesOutsideCode() async throws {
        let findings = try await run("Em Dashes", english, language: "en")
        #expect(findings.map(\.line) == [15, 15, 27])
        #expect(findings.allSatisfy { text(of: $0, in: english) == Self.emDash })
        // Columns count characters: the line starts with two letters that are two bytes each in UTF-8.
        #expect(findings.last?.column == 15)
        #expect(try await run("Em Dashes", "Een zin \(Self.emDash) met een streepje.", language: "nl").first?.message.hasPrefix("Lang streepje.") == true)
    }

    @Test func findsAbbreviationsThatAreNotWrittenOut() async throws {
        let findings = try await run("Abbreviations", english, language: "en")
        #expect(findings.map { text(of: $0, in: english) } == ["SDK", "TLA"])
        let dutchFindings = try await run("Abbreviations", dutch, language: "nl")
        #expect(dutchFindings.map { text(of: $0, in: dutch) } == ["UWV"])
    }

    @Test func findsDifficultWordsOutsideCodeAndLinks() async throws {
        let findings = try await run("Difficult Words", english, language: "en")
        #expect(Set(findings.map { text(of: $0, in: english) }) == ["facilitate", "in order to", "numerous"])
        let dutchFindings = try await run("Difficult Words", dutch, language: "nl")
        #expect(Set(dutchFindings.map { text(of: $0, in: dutch) }) == ["Indien", "middels", "met betrekking tot"])
        #expect(dutchFindings.allSatisfy { $0.line == 9 })
    }

    @Test func checkOnlyMarkdown() async throws {
        for checker in try checkers() {
            #expect(try await run(checker.title, "Alice -> Bob : it was written \(Self.emDash) by numerous SDK users", language: "en", kind: "plantuml").isEmpty)
        }
    }

    @Test func reportFindingsOverSeveralLines() async throws {
        let words = { (count: Int) in Array(repeating: "word", count: count).joined(separator: " ") }
        // Word 26 is on line 1, and the sentence ends on line 2.
        let spanning = "\(words(27))\n\(words(5)) end.\n"
        let findings = try await run("Long Sentences", spanning, language: "en")
        #expect(findings == [CheckerFinding(line: 1, column: 126, endLine: 2, endColumn: 28, severity: .warning, message: findings.first?.message ?? "")])
        #expect(findings.first?.message.hasPrefix("This sentence has 33 words.") == true)
        // On one line, the end is a column of that line.
        let single = try await run("Long Sentences", "\(words(26)) end.\n", language: "en")
        #expect(single.first.map { [$0.line, $0.column, $0.endLine, $0.endColumn] } == [1, 126, 1, 133])
    }
}

struct CheckerLibraryTests {
    @Test func copiesTheCheckersAndTheExamples() async throws {
        let source = try #require(BuiltInScripts.folder)
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("CheckerLibraryTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let copied = try ScriptLibrary.copyBuiltInScripts(from: source, to: folder)
        #expect(copied.map { $0.deletingLastPathComponent().lastPathComponent + "/" + $0.lastPathComponent }.filter { $0.hasPrefix("Checkers/") } == [
            "Checkers/10 Long Sentences.zsh", "Checkers/20 Passive Voice.zsh", "Checkers/30 Em Dashes.zsh",
            "Checkers/40 Abbreviations.zsh", "Checkers/50 Difficult Words.zsh", "Checkers/Vale.zsh",
        ])
        #expect(copied.allSatisfy { FileManager.default.isExecutableFile(atPath: $0.path) })
        #expect(try ScriptLibrary.copyBuiltInScripts(from: source, to: folder).isEmpty)
        // The text filters do not list the Checkers folder; the checkers do.
        #expect(ScriptFolder.entries(in: folder, excluding: [ScriptFolder.checkersFolderName]).flatMap(\.scripts).count == 3)
        let checkers = ScriptFolder.entries(in: folder.appendingPathComponent(ScriptFolder.checkersFolderName)).flatMap(\.scripts)
        #expect(checkers.map(\.title).contains("Vale"))
    }
}
