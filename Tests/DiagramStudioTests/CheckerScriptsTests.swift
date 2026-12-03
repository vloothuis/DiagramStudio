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
        #expect(finding?.json()["message"] as? String == "Did you really mean 'teh'? (Vale.Spelling)")
        // The app's Vale template: a range, a severity, then the rule.
        #expect(parse("7:12-22: suggestion: DiagramStudio.PassiveVoice: Passive voice. Say who does what.")
            == CheckerFinding(line: 7, column: 12, endLine: 7, endColumn: 22, severity: .note, message: "Passive voice. Say who does what.", rule: "DiagramStudio.PassiveVoice"))
        #expect(parse("1:1-3: error: Not.A rule: message")?.message == "Not.A rule: message")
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
    private let checker = Checker.script(TextScript(url: URL(fileURLWithPath: "/x/Checkers/Test.zsh"), path: [], isBuiltIn: false))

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

    /// Waits until `condition` holds, for at most 30 seconds, so the tests
    /// also pass on a busy machine.
    private func wait(until condition: () -> Bool) async {
        let end = ContinuousClock.now + .seconds(30)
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
