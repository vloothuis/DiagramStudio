import AppKit
import DiagramStudioCore
import os
import SwiftUI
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

/// Runs Vale and the checker scripts of Settings > Checks on one window's
/// document and shows their findings in its editor and its findings panel.
/// See CheckerScripts.swift, ValeChecker.swift, ChecksLibrary.swift,
/// FindingsPanel.swift, and `checkText`, `setFindings` and `fixFindings` in
/// WebEditor/src/main.js.
@MainActor
final class CheckerSession: ObservableObject {
    /// A run that takes longer is stopped, and its findings are dropped.
    static var timeout: Duration = .seconds(5)
    /// How long after a save the checkers run, so the file is written.
    static let saveDelay: Duration = .milliseconds(500)
    /// How long the panel waits after an edit before it reads the findings again.
    static let panelDelay: Duration = .milliseconds(400)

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

    // MARK: Findings panel

    /// The findings that the editor shows, in text order.
    @Published private(set) var panelFindings: [PanelFinding] = []
    /// Which configuration checked the document with Vale.
    @Published private(set) var status: ChecksStatus = .waiting
    /// Vale's message when it refused the configuration or a rule.
    @Published private(set) var valeFailure: String?
    /// The readability of the text that the checkers read last, or nil for
    /// a diagram file or a text without sentences.
    @Published private(set) var readability: ReadabilitySummary?
    /// The text that `readability` is for.
    private var readabilityRevision: CheckerSnapshot?
    /// Whether the panel shows; it reads the findings again after edits.
    var isPanelVisible = false {
        didSet { if isPanelVisible, !oldValue { refreshPanel() } }
    }

    /// The finding that the findings panel selects. A click and the arrow
    /// keys set it through `panelSelection`, and so does the debug server.
    @Published private(set) var selectedFindingID: PanelFinding.ID?
    /// Selects a finding in the editor, scrolls to it and marks it, with
    /// the keyboard focus in the editor when `focus` is true. Gives what
    /// VoiceOver reads, or nil when the editor does not show the finding.
    /// Tests replace it.
    var revealInEditor: @MainActor (_ id: PanelFinding.ID, _ focus: Bool) async -> RevealedFinding?
    private var panelReveal: Task<Void, Never>?

    /// What VoiceOver reads for a revealed finding.
    struct RevealedFinding: Equatable {
        var message: String
        /// The checker's name, such as Vale.
        var checker: String
    }

    /// What the app knows of each finding that the editor shows, by id.
    private var delivered: [String: DeliveredFinding] = [:]
    /// Ignore Once: until the window closes.
    private var ignoredOnce: Set<IgnoredFinding> = []
    /// Ignore in This Document: kept with the file.
    private(set) var ignoredInDocument: Set<IgnoredFinding> = []
    private var panelRefresh: Task<Void, Never>?

    private static var sessions: [WeakCheckerSession] = []
    private static let log = Logger(subsystem: "com.adaptiveconstant.diagramstudio", category: "Checkers")

    init() {
        revealInEditor = { _, _ in nil }
        Self.sessions.removeAll { $0.session == nil }
        Self.sessions.append(WeakCheckerSession(session: self))
        scheduler.checkers = { ChecksLibrary.shared.enabledCheckers }
        scheduler.read = { [weak self] in
            let snapshot = await self?.readText()
            if let snapshot { await self?.updateReadability(snapshot) }
            return snapshot
        }
        scheduler.run = { [weak self] checker, snapshot in await self?.execute(checker, on: snapshot) }
        scheduler.deliver = { [weak self] checker, snapshot, findings in await self?.show(findings, of: checker, for: snapshot) }
        revealInEditor = { [weak self] id, focus in await self?.revealInWebView(id, focus: focus) }
    }

    /// The session of a document window.
    static func session(for window: NSWindow) -> CheckerSession? {
        sessions.lazy.compactMap(\.session).first { $0.window() === window }
    }

    func documentOpened() {
        readIgnores()
        scheduler.runSoon()
    }

    func textChanged() {
        scheduler.textChanged()
        schedulePanelRefresh()
    }

    func documentSaved() {
        // Some ways of saving replace the file without its extended attributes.
        writeIgnores()
        scheduler.runSoon(after: Self.saveDelay)
    }

    func stop() {
        scheduler.stop()
        panelRefresh?.cancel()
    }

    /// A checker, style, rule or profile changed: the findings of checkers
    /// that are off go, and the checkers that are on run again.
    static func checkersChanged() {
        // The Assistant checker and review mode run on their own; see
        // AssistantSession and ReviewSession.
        let ids = ChecksLibrary.shared.enabledCheckers.map(\.id) + [AssistantChecker.id, ReviewSession.checkerID, CommentSession.checkerID]
        for session in sessions.compactMap(\.session) {
            Task { [weak session] in
                _ = try? await session?.editor?.callAsyncJavaScript("return window.diagramStudio?.keepFindings?.(ids) ?? null", arguments: ["ids": ids], contentWorld: .page)
                session?.refreshPanel()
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

    // MARK: Panel selection

    /// The selection of the findings panel's list.
    var panelSelection: Binding<PanelFinding.ID?> {
        Binding(get: { [weak self] in self?.selectedFindingID }, set: { [weak self] id in self?.selectFinding(id) })
    }

    /// A click or an arrow key selected a row: the editor selects and
    /// marks its finding and scrolls to it, while the panel keeps the
    /// keyboard focus, as Xcode's issue navigator does.
    func selectFinding(_ id: PanelFinding.ID?) {
        guard id != selectedFindingID else { return }
        selectedFindingID = id
        if let id { revealFromPanel(id, focus: false) }
    }

    /// A click on the row that the panel already selects: the editor
    /// reveals the finding again, as after the user scrolled away. The
    /// selection does not change, so `selectFinding` does not run. See
    /// `FindingsPanel.clicked`.
    func revealSelectedFinding() {
        if let id = selectedFindingID { revealFromPanel(id, focus: false) }
    }

    /// Return or a double-click: as a click, and the keyboard focus moves
    /// to the editor.
    func openFinding(_ id: PanelFinding.ID) {
        selectedFindingID = id
        revealFromPanel(id, focus: true)
    }

    /// Waits for the reveal of the panel's last selection. For tests.
    func waitForPanelReveal() async {
        await panelReveal?.value
    }

    /// Reveals one finding at a time, in the order of the selections, and
    /// skips those that a later selection replaced, as when an arrow key
    /// repeats.
    private func revealFromPanel(_ id: PanelFinding.ID, focus: Bool) {
        let previous = panelReveal
        previous?.cancel()
        panelReveal = Task { [weak self] in
            await previous?.value
            guard !Task.isCancelled, let self else { return }
            await self.reveal(id: id, focus: focus)
        }
    }

    // MARK: Panel actions

    /// Selects a finding in the editor and scrolls to it. With `focus`, the
    /// editor gets the keyboard focus, as after a double-click.
    @discardableResult
    func reveal(_ finding: PanelFinding, focus: Bool = false) async -> Bool {
        await reveal(id: finding.id, focus: focus)
    }

    /// Reveals a finding in the editor, and VoiceOver reads its message.
    @discardableResult
    func reveal(id: PanelFinding.ID, focus: Bool) async -> Bool {
        let subject = "\(ObjectIdentifier(self)) finding"
        guard let revealed = await revealInEditor(id, focus) else { return false }
        // Two findings can have the same message.
        AccessibilityAnnouncer.clear(subject)
        AccessibilityAnnouncer.announce(String(localized: "\(revealed.message) From \(revealed.checker)."), about: subject, in: window())
        return true
    }

    private func revealInWebView(_ id: PanelFinding.ID, focus: Bool) async -> RevealedFinding? {
        guard let editor else { return nil }
        // The page's focus alone leaves the keys with the panel.
        if focus { editor.window?.makeFirstResponder(editor) }
        guard let value = try? await editor.callAsyncJavaScript("return window.diagramStudio?.revealFindingID?.(id, focus) ?? null", arguments: ["id": id, "focus": focus], contentWorld: .page) as? [String: Any],
              let message = value["message"] as? String else { return nil }
        return RevealedFinding(message: message, checker: value["name"] as? String ?? delivered[id]?.checker ?? "")
    }

    /// Fix: replaces the finding's text, as one undo step "Fix".
    @discardableResult
    func fix(_ finding: PanelFinding, with fix: String) async -> Bool {
        guard let match = finding.match else { return false }
        return await applyFixes([FixEdit(id: finding.id, text: FindingFix.replacement(fix, for: match), expected: match)], name: String(localized: "Fix")) > 0
    }

    /// Fix All: fixes each finding of a rule that has one fix, with that
    /// fix, as one undo step "Fix All". Returns how many were fixed.
    @discardableResult
    func fixAll(rule: String) async -> Int {
        let edits = panelFindings.filter { $0.rule == rule && $0.fixes.count == 1 }.compactMap { finding in
            finding.match.map { FixEdit(id: finding.id, text: FindingFix.replacement(finding.fixes[0], for: $0), expected: $0) }
        }
        guard !edits.isEmpty else { return 0 }
        return await applyFixes(edits, name: String(localized: "Fix All"))
    }

    /// Replaces the texts of findings with Markdown as one undo step
    /// `name`, such as the suggestions of review comments. `source` is the
    /// Markdown that the text replaces, when known: the Markdown editor
    /// then changes the Markdown of the block, so a suggestion can add a
    /// table row. Returns how many were replaced.
    @discardableResult
    func replace(findings: [(id: String, text: String, source: String?)], name: String) async -> Int {
        await applyFixes(findings.map { FixEdit(id: $0.id, text: $0.text, isMarkdown: true, source: $0.source) }, name: name)
    }

    private struct FixEdit {
        var id: String
        var text: String
        /// The text that the finding must still have, when known.
        var expected: String?
        /// Whether the text is Markdown rather than plain text.
        var isMarkdown = false
        /// The Markdown that the text replaces, for a Markdown text.
        var source: String?
        var json: [String: Any] {
            var json: [String: Any] = ["id": id, "text": text]
            if let expected { json["expected"] = expected }
            if isMarkdown { json["markdown"] = true }
            if let source { json["source"] = source }
            return json
        }
    }

    private func applyFixes(_ edits: [FixEdit], name: String) async -> Int {
        let count = (try? await editor?.callAsyncJavaScript("return window.diagramStudio?.fixFindings?.(edits, name) ?? 0", arguments: ["edits": edits.map(\.json), "name": name], contentWorld: .page) as? Int) ?? 0
        if count == 0 { NSSound.beep() }
        // A fix takes its findings out of the editor. An Undo right after it
        // can give the text back before the view sees the change, so the
        // checkers run again here to bring those findings back.
        if count > 0 { scheduler.textChanged() }
        refreshPanel()
        return count
    }

    /// Ignore Once: the finding goes until the window closes.
    func ignoreOnce(_ finding: PanelFinding) async {
        guard let key = delivered[finding.id]?.key else { return }
        ignoredOnce.insert(key)
        await removeIgnored()
    }

    /// Ignore in This Document: the finding goes, also after the document
    /// closes, while its line stays the same.
    func ignoreInDocument(_ finding: PanelFinding) async {
        guard let key = delivered[finding.id]?.key else { return }
        ignoredInDocument.insert(key)
        writeIgnores()
        await removeIgnored()
    }

    /// Brings back the findings that Ignore in This Document hid.
    func clearIgnores() {
        ignoredInDocument = []
        ignoredOnce = []
        writeIgnores()
        scheduler.runSoon()
    }

    /// Takes the findings that are now ignored out of the editor.
    private func removeIgnored() async {
        let ids = delivered.filter { isIgnored($0.value.key) }.map(\.key)
        for id in ids { delivered[id] = nil }
        _ = try? await editor?.callAsyncJavaScript("return window.diagramStudio?.removeFindings?.(ids) ?? null", arguments: ["ids": ids], contentWorld: .page)
        refreshPanel()
    }

    private func isIgnored(_ key: IgnoredFinding) -> Bool {
        ignoredOnce.contains(key) || ignoredInDocument.contains(key)
    }

    private func readIgnores() {
        ignoredInDocument = document().fileURL.map(FindingIgnoreStore.read) ?? []
    }

    /// Writes the ignored findings to the file's extended attribute. A
    /// document that has no file yet keeps them until its first save.
    private func writeIgnores() {
        // After Save As, the new file gets the ignored findings of the old one.
        guard let url = document().fileURL else { return }
        do {
            try FindingIgnoreStore.write(ignoredInDocument, to: url)
        } catch {
            Self.log.error("The ignored findings could not be kept with the file: \(error.localizedDescription, privacy: .public)") // Not localised: log
        }
    }

    /// Whether Turn Off Rule can change the profile that checks the document.
    var canTurnOffRules: Bool {
        if case .profile(let id, _, _) = status { return ChecksLibrary.shared.profile(id)?.isBuiltIn == false }
        return false
    }

    /// Turn Off Rule: turns the rule off in the profile that checks the document.
    func turnOff(rule: String) {
        guard case .profile(let id, _, _) = status else { return }
        ChecksLibrary.shared.turnOff(rule: rule, in: id)
    }

    /// The vocabulary that Add to Accepted Words and Add to Rejected Words
    /// change: the project's, when a project configuration checks the
    /// document, or else the app's.
    var vocabulary: (vocabulary: ValeVocabulary?, isProject: Bool) {
        if case .project(let url) = status { return (ValeVocabulary.project(configuration: url), true) }
        return (ChecksLibrary.shared.vocabulary, false)
    }

    // MARK: Panel contents

    /// Reads the findings again after a pause in typing, while the panel shows.
    private func schedulePanelRefresh() {
        guard isPanelVisible else { return }
        panelRefresh?.cancel()
        panelRefresh = Task { [weak self] in
            try? await Task.sleep(for: Self.panelDelay)
            guard !Task.isCancelled else { return }
            self?.refreshPanel()
        }
    }

    /// Reads the findings that the editor shows, which move with edits.
    func refreshPanel() {
        Task { [weak self] in await self?.updatePanelFindings() }
    }

    /// Reads the findings that the editor shows now into `panelFindings`.
    func updatePanelFindings() async {
        guard let editor,
              let list = try? await editor.callAsyncJavaScript("return window.diagramStudio?.findings?.() ?? []", arguments: [:], contentWorld: .page) as? [[String: Any]] else { return }
        let findings = list.compactMap { item -> PanelFinding? in
            guard let id = item["id"] as? String, let known = delivered[id] else { return nil }
            return PanelFinding(id: id, checker: known.checker, rule: known.finding.rule, severity: known.finding.severity, message: known.finding.message,
                                text: item["text"] as? String ?? known.finding.match ?? "", match: known.finding.match, line: known.finding.line,
                                column: known.finding.column, fixes: known.finding.fixes)
        }
        if findings != panelFindings { panelFindings = findings }
        // A finding that went, as after a fix, is no longer selected.
        if let selected = selectedFindingID, !findings.contains(where: { $0.id == selected }) { selectedFindingID = nil }
    }

    // MARK: Runs

    private func readText() async -> CheckerSnapshot? {
        guard let editor, let value = try? await editor.callAsyncJavaScript("return window.diagramStudio?.checkText?.() ?? null", arguments: [:], contentWorld: .page) as? [String: Any],
              let text = value["text"] as? String, let revision = value["revision"] as? Int else { return nil }
        return CheckerSnapshot(text: text, revision: revision)
    }

    /// The text that the checkers read now, for the Assistant checker.
    func currentSnapshot() async -> CheckerSnapshot? { await readText() }

    /// The Vale rules that find something in a text, such as a rewrite of
    /// a sentence, with the configuration that checks the document. Nil
    /// when Vale cannot check it. The panel's status stays as it is.
    func valeRules(in text: String) async -> Set<String>? {
        let (fileURL, kind) = document()
        guard kind == .markdown else { return nil }
        let markdown = language?.snapshot.text ?? text
        let code = DocumentLanguage.detect(markdown, kind: kind)
        let savedStatus = status, savedFailure = valeFailure
        let invocation = valeInvocation(fileURL: fileURL, markdown: markdown, language: ValeLanguage(code: code), environment: ProcessInfo.processInfo.environment)
        status = savedStatus
        valeFailure = savedFailure
        guard let invocation else { return nil }
        let run = await Self.run(invocation.executable, arguments: invocation.arguments, input: text, environment: invocation.environment,
                                 directory: invocation.directory, timeout: Self.timeout)
        guard case .finished(let result) = run, case .findings(let findings) = ValeOutput.read(result.output, error: result.error) else { return nil }
        return Set(findings.compactMap(\.rule))
    }

    /// The language of a text, found once for all checkers of a run.
    private func languageCode(of snapshot: CheckerSnapshot, kind: DocumentKind) async -> String {
        if let language, language.snapshot == snapshot { return language.code }
        let text = snapshot.text
        let code = await Task.detached(priority: .utility) { DocumentLanguage.detect(text, kind: kind) }.value
        language = (snapshot, code)
        return code
    }

    /// Computes the readability of a Markdown document's text once per text.
    private func updateReadability(_ snapshot: CheckerSnapshot) async {
        guard readabilityRevision != snapshot else { return }
        readabilityRevision = snapshot
        let kind = document().kind
        guard kind == .markdown else {
            readability = nil
            return
        }
        let code = await languageCode(of: snapshot, kind: kind)
        let text = snapshot.text
        let summary = await Task.detached(priority: .utility) { Readability.summary(of: text, language: code) }.value
        // A newer text may have been read meanwhile.
        if readabilityRevision == snapshot, summary != readability { readability = summary }
    }

    /// The findings report of the panel's findings.
    func report(date: Date = Date()) -> FindingsReport {
        let name = document().fileURL?.lastPathComponent ?? window()?.title ?? String(localized: "Untitled")
        let items = panelFindings.map { finding in
            FindingsReport.Item(rule: finding.source, line: finding.line, column: finding.column, severity: finding.severity, message: finding.message,
                                text: finding.match ?? finding.text, suggestions: finding.replacements)
        }
        return FindingsReport(document: name, date: date, profile: status.text ?? String(localized: "Not checked yet"), readability: readability, items: items)
    }

    private func execute(_ checker: Checker, on snapshot: CheckerSnapshot) async -> [CheckerFinding]? {
        let (fileURL, kind) = document()
        let code = await languageCode(of: snapshot, kind: kind)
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
            guard kind == .markdown else {
                status = .notMarkdown
                return []
            }
            guard let invocation = valeInvocation(fileURL: fileURL, markdown: snapshot.text, language: ValeLanguage(code: code), environment: environment) else { return [] }
            run = await Self.run(invocation.executable, arguments: invocation.arguments, input: snapshot.text,
                                 environment: invocation.environment, directory: invocation.directory, timeout: Self.timeout)
        }
        switch run {
        case .finished(let result):
            if case .vale = checker { return valeFindings(result) }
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

    /// Vale's JSON output. A configuration or rule that Vale refuses shows
    /// in the panel and the log, without findings.
    private func valeFindings(_ result: ScriptProcess.Result) -> [CheckerFinding] {
        switch ValeOutput.read(result.output, error: result.error) {
        case .findings(let findings):
            return findings
        case .failure(let failure):
            Self.log.error("Vale failed: \(failure.description, privacy: .public)") // Not localised: log
            valeFailure = failure.description
            return []
        case .unreadable:
            let message = ScriptOutcome.message(result.exit, error: result.error)
            Self.log.error("Vale failed: \(message, privacy: .public)") // Not localised: log
            valeFailure = message
            return []
        }
    }

    /// The command that runs the bundled Vale on the document: with the
    /// project's .vale.ini when the document's folder or one above it has
    /// one, or else with the profile that the front matter names or the
    /// app's default, for the language. Nil when the app has no Vale or no
    /// style applies.
    private func valeInvocation(fileURL: URL?, markdown: String, language: ValeLanguage, environment: [String: String]) -> ValeInvocation? {
        guard let program = BuiltInVale.bundledProgram, let profile = BuiltInVale.profile else { return nil }
        let folder = fileURL?.deletingLastPathComponent()
        let library = ChecksLibrary.shared
        valeFailure = nil
        let (resolution, unknown) = ChecksProfiles.resolve(folder: folder, markdown: markdown, profiles: library.profiles, defaultProfile: library.defaultProfile.id)
        switch resolution {
        case .project(let project):
            status = .project(project)
            return ValeInvocation(program: program, profile: profile, configuration: project, isProject: true, directory: folder ?? project.deletingLastPathComponent(), environment: environment)
        case .profile(let checks, let fromFrontMatter):
            status = .profile(checks.id, name: checks.name, source: unknown.map(ChecksStatus.Source.unknown) ?? (fromFrontMatter ? .frontMatter : .appDefault))
            guard let configuration = library.configuration(for: language, profile: checks) else { return nil }
            return ValeInvocation(program: program, profile: profile, configuration: configuration, isProject: false,
                                  directory: folder ?? configuration.deletingLastPathComponent(), environment: environment)
        }
    }

    private func show(_ findings: [CheckerFinding], of checker: Checker, for snapshot: CheckerSnapshot) async {
        await show(findings, checkerID: checker.id, title: checker.title, for: snapshot)
    }

    /// Shows the findings of a checker that runs outside the scheduler,
    /// such as the Assistant checker. Findings for an older text are dropped.
    func show(_ findings: [CheckerFinding], checkerID: String, title: String, for snapshot: CheckerSnapshot) async {
        let checker = (id: checkerID, title: title)
        delivered = delivered.filter { $0.value.checkerID != checker.id }
        var shown: [[String: Any]] = []
        for (index, finding) in findings.enumerated() {
            let key = IgnoredFinding(rule: finding.rule ?? checker.id, finding: finding, text: snapshot.text)
            guard !isIgnored(key) else { continue }
            let id = "\(checker.id)#\(snapshot.revision)#\(index)"
            delivered[id] = DeliveredFinding(checkerID: checker.id, checker: checker.title, finding: finding, key: key)
            shown.append(finding.json(id: id))
        }
        let payload: [String: Any] = ["checker": checker.id, "name": checker.title, "revision": snapshot.revision, "findings": shown]
        _ = try? await editor?.callAsyncJavaScript("return window.diagramStudio?.setFindings?.(payload) ?? null", arguments: ["payload": payload], contentWorld: .page)
        refreshPanel()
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
