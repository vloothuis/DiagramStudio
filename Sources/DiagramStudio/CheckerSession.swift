import AppKit
import DiagramStudioCore
import os
import WebKit

/// The text that the editor gave the checkers. The revision changes with
/// each change of the editor's text, so the editor can tell whether
/// findings are for the text it shows.
struct CheckerSnapshot: Equatable {
    var text: String
    var revision: Int
}

/// Decides when a document's checkers run. A change of the text stops the
/// runs for the old text and starts new ones after a pause in typing.
/// Opening and saving the document start them soon. Each checker has at
/// most one run per document at a time: a new run waits until the old one
/// has stopped. Findings of a run whose text has changed since are dropped.
/// The closures do the work, so tests can replace them.
@MainActor
final class CheckerScheduler {
    /// How long typing must pause before the checkers run.
    var pause: Duration = .seconds(1)
    /// How long to wait for an editor that has no text yet, and how often.
    var retryDelay: Duration = .milliseconds(300)
    var retries = 50

    /// The checkers that are on.
    var checkers: @MainActor () -> [Checker] = { [] }
    /// The editor's text, or nil while it has none.
    var read: @MainActor () async -> CheckerSnapshot? = { nil }
    /// Runs a checker and gives its findings, or nil when the run failed,
    /// took too long or was cancelled. It must stop the checker when its
    /// task is cancelled.
    var run: @MainActor (Checker, CheckerSnapshot) async -> [CheckerFinding]? = { _, _ in nil }
    /// Gives the findings to the editor.
    var deliver: @MainActor (Checker, CheckerSnapshot, [CheckerFinding]) async -> Void = { _, _, _ in }

    private var timer: Task<Void, Never>?
    private var runs: [String: Task<Void, Never>] = [:]
    /// Changes with each change of the text, so runs for an older text
    /// deliver nothing.
    private var generation = 0

    /// The text changed: the runs stop, and new ones start after the pause.
    func textChanged() {
        generation += 1
        for task in runs.values { task.cancel() }
        schedule(after: pause)
    }

    /// Runs the checkers soon, as when the document opens or is saved, or
    /// when a checker was turned on.
    func runSoon(after delay: Duration = .zero) {
        schedule(after: delay)
    }

    /// Stops everything, as when the window closes.
    func stop() {
        generation += 1
        timer?.cancel()
        for task in runs.values { task.cancel() }
    }

    /// Waits until the runs that started have ended. For tests.
    func waitForRuns() async {
        await timer?.value
        for task in runs.values { await task.value }
    }

    private func schedule(after delay: Duration, attempt: Int = 0) {
        timer?.cancel()
        timer = Task { [weak self] in
            if delay > .zero { try? await Task.sleep(for: delay) }
            guard !Task.isCancelled, let self else { return }
            await self.start(attempt: attempt)
        }
    }

    private func start(attempt: Int) async {
        let checkers = checkers()
        guard !checkers.isEmpty else { return }
        let generation = self.generation
        guard let snapshot = await read() else {
            if attempt < retries, generation == self.generation { schedule(after: retryDelay, attempt: attempt + 1) }
            return
        }
        // A change while the editor gave its text schedules a new start.
        guard generation == self.generation, !Task.isCancelled else { return }
        for checker in checkers { start(checker, on: snapshot, generation: generation) }
    }

    private func start(_ checker: Checker, on snapshot: CheckerSnapshot, generation: Int) {
        let id = checker.id
        let previous = runs[id]
        previous?.cancel()
        runs[id] = Task { [weak self] in
            await previous?.value
            guard !Task.isCancelled, let self, generation == self.generation else { return }
            let findings = await self.run(checker, snapshot)
            guard !Task.isCancelled, generation == self.generation, let findings,
                  self.checkers().contains(where: { $0.id == id }) else { return }
            await self.deliver(checker, snapshot, findings)
        }
    }
}

/// Runs Vale and the checker scripts of the Checks window on one window's
/// document and shows their findings in its editor. See CheckerScripts.swift,
/// ValeChecker.swift, ChecksLibrary.swift, and
/// `checkText` and `setFindings` in WebEditor/src/main.js.
@MainActor
final class CheckerSession: ObservableObject {
    /// A run that takes longer is stopped, and its findings are dropped.
    static var timeout: Duration = .seconds(5)
    /// How long after a save the checkers run, so the file is written.
    static let saveDelay: Duration = .milliseconds(500)

    /// The editor web view of the document: Milkdown for Markdown, and the
    /// source editor of a diagram file.
    weak var editor: WKWebView?
    /// The window, for the debug server and VoiceOver.
    var window: () -> NSWindow? = { nil }
    /// The document's file and kind, read when a checker starts.
    var document: () -> (fileURL: URL?, kind: DocumentKind) = { (nil, .markdown) }

    let scheduler = CheckerScheduler()
    /// The language of the last text, which all checkers of a run share.
    private var language: (snapshot: CheckerSnapshot, code: String)?

    private static var sessions: [WeakCheckerSession] = []
    private static let log = Logger(subsystem: "com.adaptiveconstant.diagramstudio", category: "Checkers")

    init() {
        Self.sessions.removeAll { $0.session == nil }
        Self.sessions.append(WeakCheckerSession(session: self))
        scheduler.checkers = { ChecksLibrary.shared.enabledCheckers }
        scheduler.read = { [weak self] in await self?.readText() }
        scheduler.run = { [weak self] checker, snapshot in await self?.execute(checker, on: snapshot) }
        scheduler.deliver = { [weak self] checker, snapshot, findings in await self?.show(findings, of: checker, for: snapshot) }
    }

    /// The session of a document window.
    static func session(for window: NSWindow) -> CheckerSession? {
        sessions.lazy.compactMap(\.session).first { $0.window() === window }
    }

    func documentOpened() { scheduler.runSoon() }
    func textChanged() { scheduler.textChanged() }
    func documentSaved() { scheduler.runSoon(after: Self.saveDelay) }
    func stop() { scheduler.stop() }

    /// A checker, style or rule was turned on or off: the findings of
    /// checkers that are off go, and the checkers that are on run again.
    static func checkersChanged() {
        let ids = ChecksLibrary.shared.enabledCheckers.map(\.id)
        for session in sessions.compactMap(\.session) {
            Task { [weak session] in
                _ = try? await session?.editor?.callAsyncJavaScript("return window.diagramStudio?.keepFindings?.(ids) ?? null", arguments: ["ids": ids], contentWorld: .page)
                session?.scheduler.runSoon()
            }
        }
    }

    /// Scripts > Next Finding and Previous Finding: selects the next or
    /// previous finding, and VoiceOver reads its message.
    func revealFinding(_ direction: Int) async {
        let subject = "\(ObjectIdentifier(self)) finding"
        AccessibilityAnnouncer.clear(subject)
        guard let editor, let finding = try? await editor.callAsyncJavaScript("return window.diagramStudio?.revealFinding?.(direction) ?? null", arguments: ["direction": direction], contentWorld: .page) as? [String: Any],
              let message = finding["message"] as? String else {
            NSSound.beep()
            AccessibilityAnnouncer.announce(String(localized: "No findings"), about: subject, in: window())
            return
        }
        let checker = finding["name"] as? String ?? ""
        AccessibilityAnnouncer.announce(String(localized: "\(message) From \(checker)."), about: subject, in: window())
    }

    /// The findings that the editor shows, for the debug server.
    func findings() async -> Any? {
        try? await editor?.callAsyncJavaScript("return window.diagramStudio?.findings?.() ?? null", arguments: [:], contentWorld: .page)
    }

    // MARK: Runs

    private func readText() async -> CheckerSnapshot? {
        guard let editor, let value = try? await editor.callAsyncJavaScript("return window.diagramStudio?.checkText?.() ?? null", arguments: [:], contentWorld: .page) as? [String: Any],
              let text = value["text"] as? String, let revision = value["revision"] as? Int else { return nil }
        return CheckerSnapshot(text: text, revision: revision)
    }

    private func execute(_ checker: Checker, on snapshot: CheckerSnapshot) async -> [CheckerFinding]? {
        let (fileURL, kind) = document()
        let code: String
        if let language, language.snapshot == snapshot { code = language.code } else {
            let text = snapshot.text
            code = await Task.detached(priority: .utility) { DocumentLanguage.detect(text, kind: kind) }.value
            language = (snapshot, code)
        }
        guard !Task.isCancelled else { return nil }
        let lines = snapshot.text.split(separator: "\n", omittingEmptySubsequences: false).count
        let context = ScriptContext(fileURL: fileURL, kind: kind, isSelection: false, firstLine: 1, lastLine: lines)
        var environment = context.environment()
        environment[DocumentLanguage.variable] = code
        let run: Run
        switch checker {
        case .script(let script):
            run = await Self.run(script, input: snapshot.text, environment: environment, directory: context.workingDirectory, timeout: Self.timeout)
        case .vale:
            // Vale reads Markdown only. A diagram's source is not prose.
            guard kind == .markdown else { return [] }
            guard let invocation = valeInvocation(fileURL: fileURL, language: ValeLanguage(code: code), environment: environment) else { return [] }
            run = await Self.run(invocation.executable, arguments: invocation.arguments, input: snapshot.text,
                                 environment: invocation.environment, directory: invocation.directory, timeout: Self.timeout)
        }
        switch run {
        case .finished(let result):
            let outcome = CheckerOutcome.evaluate(result.exit, output: result.output, error: result.error)
            if let message = outcome.logMessage {
                Self.log.error("The checker \(checker.title, privacy: .public) failed: \(message, privacy: .public)") // Not localised: log
            }
            return outcome.findings
        case .timedOut:
            Self.log.info("The checker \(checker.title, privacy: .public) took longer than \(Self.timeout, privacy: .public), so it was stopped.") // Not localised: log
            return nil
        case .cancelled:
            return nil
        case .failed(let message):
            Self.log.error("The checker \(checker.title, privacy: .public) could not run: \(message, privacy: .public)") // Not localised: log
            return nil
        }
    }

    /// The command that runs the bundled Vale on the document: with the
    /// project's .vale.ini when the document's folder or one above it has
    /// one, or else with the app's configuration for the language. Nil when
    /// the app has no Vale or no style applies.
    private func valeInvocation(fileURL: URL?, language: ValeLanguage, environment: [String: String]) -> ValeInvocation? {
        guard let program = BuiltInVale.bundledProgram, let profile = BuiltInVale.profile, let template = BuiltInVale.outputTemplate else { return nil }
        let folder = fileURL?.deletingLastPathComponent()
        if let folder, let project = ValeProjectConfiguration.find(from: folder) {
            return ValeInvocation(program: program, profile: profile, template: template, configuration: project, isProject: true, directory: folder, environment: environment)
        }
        guard let configuration = ChecksLibrary.shared.configuration(for: language) else { return nil }
        return ValeInvocation(program: program, profile: profile, template: template, configuration: configuration, isProject: false,
                              directory: folder ?? configuration.deletingLastPathComponent(), environment: environment)
    }

    private func show(_ findings: [CheckerFinding], of checker: Checker, for snapshot: CheckerSnapshot) async {
        let payload: [String: Any] = ["checker": checker.id, "name": checker.title, "revision": snapshot.revision, "findings": findings.map(\.json)]
        _ = try? await editor?.callAsyncJavaScript("return window.diagramStudio?.setFindings?.(payload) ?? null", arguments: ["payload": payload], contentWorld: .page)
    }

    /// How a checker's process ended.
    enum Run {
        case finished(ScriptProcess.Result)
        case timedOut
        case cancelled
        case failed(String)
    }

    /// Runs a checker script with a time limit.
    nonisolated static func run(_ checker: TextScript, input: String, environment: [String: String], directory: URL?, timeout: Duration) async -> Run {
        // Built-in scripts run with zsh, so they need not be executable in the app.
        let executable = checker.isBuiltIn ? BuiltInScripts.shell : checker.url
        let arguments = checker.isBuiltIn ? [checker.url.path] : []
        return await run(executable, arguments: arguments, input: input, environment: environment, directory: directory, timeout: timeout)
    }

    /// Runs a checker's program with a time limit. Cancelling the task
    /// stops the process, as the time limit does.
    nonisolated static func run(_ executable: URL, arguments: [String], input: String, environment: [String: String], directory: URL?, timeout: Duration) async -> Run {
        guard !Task.isCancelled else { return .cancelled }
        let process = ScriptProcess()
        let timedOut = OSAllocatedUnfairLock(initialState: false)
        let timer = Task.detached {
            try? await Task.sleep(for: timeout)
            guard !Task.isCancelled else { return }
            timedOut.withLock { $0 = true }
            process.stop()
        }
        defer { timer.cancel() }
        do {
            let result = try await withTaskCancellationHandler {
                try await process.run(executable, arguments: arguments, environment: environment, directory: directory, input: Data(input.utf8))
            } onCancel: {
                process.stop()
            }
            if timedOut.withLock({ $0 }) { return .timedOut }
            if Task.isCancelled { return .cancelled }
            return .finished(result)
        } catch {
            return .failed(error.localizedDescription)
        }
    }
}

private struct WeakCheckerSession {
    weak var session: CheckerSession?
}
