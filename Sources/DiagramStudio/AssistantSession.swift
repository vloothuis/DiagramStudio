import AppKit
import Combine
import DiagramStudioCore
import Foundation
import WebKit

/// The assistant in one document window: Suggest Fix, Diagram from
/// Description, help with findings, words and sentences, the plan, the
/// Assistant checker and ghost text. Each feature proposes; only the user's
/// Accept, Insert or Use changes the document, as one undo step. See
/// docs/assistant-design.md.
@MainActor
final class AssistantSession: ObservableObject {
    /// What the window's assistant sheet shows.
    enum Sheet: Identifiable {
        case working(String)
        case fix(FixProposal)
        case describe(DiagramDraft)
        case options(OptionsProposal)
        case question(SentenceQuestion)
        case hint(Hint)
        case candidates(CandidatesProposal)

        var id: String {
            switch self {
            case .working: "working"
            case .fix: "fix"
            case .describe: "describe"
            case .options: "options"
            case .question: "question"
            case .hint: "hint"
            case .candidates: "candidates"
            }
        }
    }

    /// Where a fixed diagram goes: the diagram file's source editor or the
    /// inspector's editor of a Markdown diagram.
    enum FixTarget { case file, inspector }

    struct FixProposal {
        var target: FixTarget
        var renderer: String
        var original: String
        var source: String
        var svg: String
        var attempts: Int
        var diff: [LineDiff.Line]
    }

    /// A diagram action's candidates that render, to choose from.
    struct CandidatesProposal {
        struct Candidate: Identifiable {
            let id = UUID()
            var title: String
            /// The whole diagram with the candidate in place.
            var source: String
            var svg: String
        }

        var action: DiagramAction
        var target: FixTarget
        /// The editor's text that a choice replaces.
        var original: String
        /// Whether the action changed only the selected lines.
        var isSelection: Bool
        var candidates: [Candidate]
        /// How many candidates were left out because they did not render.
        var dropped: Int
    }

    /// Diagram from Description, before and after the model drew it.
    struct DiagramDraft {
        var description = ""
        var renderer = "mermaid" // Not localised: renderer id
        var source: String?
        var svg: String?
        /// Whether Insert can put it in the Markdown document.
        var canInsert: Bool
    }

    /// Where a chosen option goes.
    enum OptionTarget: Equatable {
        /// The text at the selection, in its paragraph.
        case selection(expected: String)
        /// A sentence in the paragraph of a finding.
        case finding(id: String, expected: String)
    }

    /// Words, rewrites or options for a sentence to choose from.
    struct OptionsProposal {
        var title: String
        /// The text that a choice replaces.
        var original: String
        var options: [AssistantReplies.Option]
        var target: OptionTarget
        /// The undo step's name.
        var changeName: String
        /// A note above the options, such as that each still has the problem.
        var note: String?
    }

    /// Help with Sentence asks what the writer wants to say.
    struct SentenceQuestion {
        var question: String
        var sentence: String
        var request: AssistantRequest
        var reply: String
        var answer = ""
    }

    /// An explanation of a finding.
    struct Hint {
        var title: String
        var text: String
    }

    struct Failure: Identifiable {
        let id = UUID()
        var title: String
        var message: String
        /// Whether the alert offers Assistant Settings, as when no provider is chosen.
        var opensSettings: Bool
    }

    /// A point of the plan: something to cover, or a question to answer first.
    struct PlanPoint: Identifiable, Equatable {
        enum Kind: String { case cover, question }

        let id = UUID()
        var text: String
        var kind: Kind
        /// Whether Check Coverage found it in the text; nil before a check.
        var covered: Bool?
        var note = ""
    }

    let service: AssistantService
    let consent = AssistantConsentPrompt()
    /// The document's editor: Milkdown, or a diagram file's source editor.
    weak var editor: WKWebView? {
        didSet {
            if editor !== oldValue {
                appliedGhostText = nil
                applyGhostText()
            }
        }
    }
    /// The inspector's editor of a Markdown diagram.
    weak var inspectorEditor: WKWebView?
    weak var checkerSession: CheckerSession?
    weak var model: DiagramDocumentModel?
    var window: () -> NSWindow? = { nil }

    @Published var sheet: Sheet?
    @Published var failure: Failure?
    /// The try of a diagram that the working sheet shows, such as "Try 2 of 3".
    @Published private(set) var progress: String?

    @Published var planGoal = ""
    @Published var planPoints: [PlanPoint] = []
    @Published private(set) var planWorking = false
    @Published var planStatus: String?

    /// Whether the Assistant checker runs.
    @Published private(set) var checkerRunning = false
    /// The Assistant checker's findings for each paragraph, by its hash.
    private var checkerCache: [String: [AssistantChecker.Finding]] = [:]
    private var checkerTask: Task<Void, Never>?

    private var task: Task<Void, Never>?
    private var ghostTask: Task<Void, Never>?
    private var planTask: Task<Void, Never>?
    private var subscription: AnyCancellable?

    private struct WeakSession { weak var session: AssistantSession? }
    private static var sessions: [WeakSession] = []

    /// The session of a document window, for the debug server.
    static func session(for window: NSWindow) -> AssistantSession? {
        sessions.lazy.compactMap(\.session).first { $0.window() === window }
    }

    init(service: AssistantService? = nil) {
        self.service = service ?? .shared
        Self.sessions.removeAll { $0.session == nil }
        Self.sessions.append(WeakSession(session: self))
        // The editors follow the ghost text settings and the provider: with
        // no provider, ghost text is off. The change arrives after it is made.
        subscription = self.service.objectWillChange.receive(on: RunLoop.main).sink { [weak self] _ in
            self?.applyGhostTextIfChanged()
        }
    }

    /// Whether a provider is chosen.
    var isConfigured: Bool { service.kind != nil }

    /// Stops what runs, as when the window closes.
    func stop() {
        task?.cancel()
        ghostTask?.cancel()
        planTask?.cancel()
        checkerTask?.cancel()
        consent.answer(false)
        planWorking = false
        checkerRunning = false
        sheet = nil
    }

    /// The Stop button of the working sheet, and Cancel of the others.
    func dismissSheet() {
        task?.cancel()
        task = nil
        consent.answer(false)
        sheet = nil
    }

    // MARK: Requests

    private func send(_ request: AssistantRequest, for feature: AssistantFeature, asks: Bool = true) async throws -> String {
        try await service.send(request, for: feature) { [consent] question in
            asks ? await consent.ask(question) : false
        }.text
    }

    /// Runs a feature with the working sheet, then shows the sheet that it
    /// gives. A failure shows in an alert; declined consent shows nothing.
    private func perform(_ title: String, _ work: @escaping @MainActor () async throws -> Sheet?) {
        task?.cancel()
        progress = nil
        sheet = .working(title)
        task = Task {
            do {
                let next = try await work()
                guard !Task.isCancelled else { return }
                sheet = next
            } catch {
                guard !Task.isCancelled else { return }
                sheet = nil
                report(error, title: title)
            }
        }
    }

    func report(_ error: Error, title: String) {
        if error is CancellationError || (error as? AssistantError) == .consentDeclined { return }
        let opensSettings = [AssistantError.notConfigured, .missingKey, .missingModel].contains(error as? AssistantError)
        failure = Failure(title: title, message: error.localizedDescription, opensSettings: opensSettings)
    }

    private func fail(_ title: String, _ message: String) {
        failure = Failure(title: title, message: message, opensSettings: false)
    }

    /// The document's language, for the prompts of prose features.
    private var language: AssistantPrompts.Language {
        AssistantPrompts.Language.of(model?.source ?? "", kind: model?.document.kind ?? .markdown)
    }

    private func call(_ editor: WKWebView?, _ script: String, _ arguments: [String: Any] = [:]) async -> Any? {
        guard let editor else { return nil }
        return try? await editor.callAsyncJavaScript(script, arguments: arguments, contentWorld: .page)
    }

    /// A paragraph from the editor with the offsets of a selection or a
    /// finding in it.
    struct Context {
        var paragraph: String
        var from: Int
        var to: Int
        var text: String

        init?(_ value: Any?) {
            guard let value = value as? [String: Any], let paragraph = value["paragraph"] as? String,
                  let from = value["from"] as? Int, let to = value["to"] as? Int else { return nil }
            self.paragraph = paragraph
            self.from = from
            self.to = to
            text = value["text"] as? String ?? ""
        }

        var sentence: String { AssistantPrompts.sentence(in: paragraph, from: from, to: to) }
    }

    private func selection() async -> (context: Context?, isEmpty: Bool, markdown: String) {
        let value = await call(editor, "return window.diagramStudio?.assistantSelection?.() ?? null") as? [String: Any]
        return (Context(value?["context"]), value?["isEmpty"] as? Bool ?? true, value?["markdown"] as? String ?? "")
    }

    // MARK: Suggest Fix

    /// Whether the diagram file or the inspector's diagram has a render
    /// error that Suggest Fix can fix.
    var canSuggestFix: Bool { fixInput != nil }

    private var fixInput: (target: FixTarget, renderer: String, source: String, error: String)? {
        guard let model else { return nil }
        if model.isMarkdownDocument {
            guard let block = model.focusedDiagram, let error = model.markdownDiagramError, Self.drawsDiagrams(block.renderer) else { return nil }
            return (.inspector, block.renderer, model.focusedDiagramCode, error)
        }
        guard let error = model.error, Self.drawsDiagrams(model.selectedRenderer) else { return nil }
        return (.file, model.selectedRenderer, model.source, error)
    }

    static func drawsDiagrams(_ renderer: String) -> Bool { ["mermaid", "plantuml"].contains(renderer) }

    /// Assistant > Suggest Fix: a fix that renders, as a diff to accept.
    func suggestFix() {
        let title = AssistantFeature.fixDiagram.title
        guard let input = fixInput, let model else { return }
        let engine = AssistantPrompts.engine(input.renderer)
        perform(title) { [weak self] in
            guard let self else { return nil }
            let values = ["engine": engine.name, "fence": engine.fence, "error": input.error, "source": input.source]
            let first = try AssistantPrompts.request("fix-diagram", values, language: nil, maxTokens: 6_000)
            let loop = AssistantDiagramLoop(send: { try await self.send($0, for: .fixDiagram) },
                                            render: { try await model.renderCandidate($0, renderer: input.renderer) },
                                            progress: { self.progress = $0 > 1 ? String(localized: "Try \($0) of 3") : nil })
            let result = try await loop.run(first, original: input.source) { error in
                guard let retry = try AssistantPrompts.sections("fix-diagram", ["error": error])["retry"] else { throw AssistantPrompts.Failure.missingPrompt("fix-diagram") }
                return retry
            }
            let source = LineDiff.keepingEnding(of: input.source, result.source)
            return .fix(FixProposal(target: input.target, renderer: input.renderer, original: input.source, source: source, svg: result.svg,
                                    attempts: result.attempts, diff: LineDiff.lines(from: input.source, to: source)))
        }
    }

    /// Accept of Suggest Fix: replaces the diagram's code as one undo step,
    /// when it is still the code that was fixed.
    func acceptFix(_ proposal: FixProposal) {
        sheet = nil
        let target = proposal.target == .file ? editor : inspectorEditor
        Task {
            let result = await call(target, "return window.diagramStudio?.replaceText?.(expected, text, name) ?? 'documentChanged'",
                                    ["expected": proposal.original, "text": proposal.source, "name": "Suggest Fix"]) as? String // Not localised: undo name
            if result != "changed" {
                fail(AssistantFeature.fixDiagram.title, String(localized: "The diagram changed since the assistant read it, so the fix was not applied."))
            } else {
                AccessibilityAnnouncer.announce(String(localized: "Fix applied. The diagram renders."), about: "assistant", in: window())
            }
        }
    }

    // MARK: Diagram actions

    /// The diagram that a diagram action works on: the diagram file's
    /// source, or the Markdown diagram that the inspector shows.
    private var actionInput: (target: FixTarget, renderer: String, source: String)? {
        guard let model else { return nil }
        if model.isMarkdownDocument {
            guard let block = model.focusedDiagram, Self.drawsDiagrams(block.renderer) else { return nil }
            return (.inspector, block.renderer, model.focusedDiagramCode)
        }
        guard Self.drawsDiagrams(model.selectedRenderer), !model.source.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return (.file, model.selectedRenderer, model.source)
    }

    /// Whether Diagram Actions has a diagram to work on.
    var canRunDiagramAction: Bool { actionInput != nil }

    /// Assistant > Diagram Actions: asks for candidates, renders them and
    /// shows those that render, to choose from. A selection in the editor
    /// limits the action to its lines.
    func runDiagramAction(_ action: DiagramAction) {
        guard let input = actionInput, let model else { return }
        let title = action.title
        let editor = input.target == .file ? editor : inspectorEditor
        Task {
            var range: NSRange?
            if !action.wholeDiagram, let state = await call(editor, "return window.diagramStudio?.viewState?.() ?? null") as? [String: Any],
               let anchor = state["anchor"] as? Int, let head = state["head"] as? Int {
                range = DiagramCandidates.lineRange(in: input.source, anchor: anchor, head: head)
            }
            let selected = range.map { (input.source as NSString).substring(with: $0) }
            let engine = AssistantPrompts.engine(input.renderer)
            perform(title) { [weak self] in
                guard let self else { return nil }
                let scope = selected == nil
                    ? "Each code block holds the whole diagram." // Not localised: prompt text
                    : "Change only the selected lines. Each code block holds only the new text for the selected lines, not the whole diagram." // Not localised: prompt text
                let selection = selected.map { "\nThe selected lines:\n\n```\(engine.fence)\n\($0)\n```" } ?? "" // Not localised: prompt text
                let values = ["engine": engine.name, "fence": engine.fence, "count": String(DiagramCandidates.limit), "scope": scope,
                              "instruction": action.instruction, "source": input.source, "selection": selection]
                let request = try AssistantPrompts.request("diagram-action", values, language: nil, maxTokens: 12_000)
                let parsed = DiagramCandidates.parse(try await send(request, for: .diagramActions))
                guard !parsed.isEmpty else { throw AssistantError.unreadable }
                var candidates: [CandidatesProposal.Candidate] = []
                for (index, item) in parsed.enumerated() {
                    try Task.checkCancellation()
                    progress = String(localized: "Rendering candidate \(index + 1) of \(parsed.count)")
                    let source = DiagramCandidates.splice(input.source, range: range, with: item.code)
                    guard !DiagramCandidates.sameCode(source, input.source) else { continue }
                    let name = item.title.isEmpty ? String(localized: "Candidate \(index + 1)") : item.title
                    if let rendered = try await renderOrFix(source, renderer: input.renderer, model: model) {
                        candidates.append(.init(title: name, source: rendered.source, svg: rendered.svg))
                    }
                }
                guard !candidates.isEmpty else {
                    throw AssistantDiagramLoop.Failure.noRender(attempts: parsed.count, error: String(localized: "No candidate rendered."))
                }
                AccessibilityAnnouncer.announce(String(localized: "\(candidates.count) candidates to choose from."), about: "assistant", in: window())
                return .candidates(CandidatesProposal(action: action, target: input.target, original: input.source, isSelection: range != nil,
                                                      candidates: candidates, dropped: parsed.count - candidates.count))
            }
        }
    }

    /// Renders a candidate. One that fails gets the Suggest Fix loop for up
    /// to two more tries; nil when it still fails.
    private func renderOrFix(_ source: String, renderer: String, model: DiagramDocumentModel) async throws -> (source: String, svg: String)? {
        do {
            return (source, try await model.renderCandidate(source, renderer: renderer))
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            let engine = AssistantPrompts.engine(renderer)
            let values = ["engine": engine.name, "fence": engine.fence, "error": error.localizedDescription, "source": source]
            let first = try AssistantPrompts.request("fix-diagram", values, language: nil, maxTokens: 6_000)
            let loop = AssistantDiagramLoop(attempts: 2, send: { try await self.send($0, for: .diagramActions) },
                                            render: { try await model.renderCandidate($0, renderer: renderer) })
            do {
                let result = try await loop.run(first, original: source) { error in
                    guard let retry = try AssistantPrompts.sections("fix-diagram", ["error": error])["retry"] else { throw AssistantPrompts.Failure.missingPrompt("fix-diagram") }
                    return retry
                }
                return (LineDiff.keepingEnding(of: source, result.source), result.svg)
            } catch is AssistantDiagramLoop.Failure {
                return nil
            }
        }
    }

    /// Choosing a candidate replaces the editor's text as one undo step,
    /// when it is still the text that the assistant read.
    func choose(_ candidate: CandidatesProposal.Candidate, of proposal: CandidatesProposal) {
        sheet = nil
        let target = proposal.target == .file ? editor : inspectorEditor
        Task {
            let result = await call(target, "return window.diagramStudio?.replaceText?.(expected, text, name) ?? 'documentChanged'",
                                    ["expected": proposal.original, "text": candidate.source, "name": proposal.action.title]) as? String
            if result != "changed" {
                fail(proposal.action.title, String(localized: "The diagram changed since the assistant read it, so nothing was replaced."))
            } else {
                AccessibilityAnnouncer.announce(String(localized: "Diagram replaced."), about: "assistant", in: window())
            }
        }
    }

    // MARK: Diagram from Description

    /// Assistant > Diagram from Description, or from the selection's text.
    func describeDiagram(fromSelection: Bool) {
        guard let model else { return }
        let canInsert = model.isMarkdownDocument
        Task {
            var draft = DiagramDraft(canInsert: canInsert)
            if !model.isMarkdownDocument, Self.drawsDiagrams(model.selectedRenderer) { draft.renderer = model.selectedRenderer }
            if fromSelection, canInsert {
                let markdown = await selection().markdown.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !markdown.isEmpty else {
                    return fail(AssistantFeature.diagramFromDescription.title, String(localized: "Select the text that describes the diagram first."))
                }
                draft.description = markdown
            }
            sheet = .describe(draft)
        }
    }

    /// Draws the draft's description, and shows it in the sheet again.
    func drawDiagram(_ draft: DiagramDraft) {
        let title = AssistantFeature.diagramFromDescription.title
        let description = draft.description.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !description.isEmpty, let model else { return }
        let engine = AssistantPrompts.engine(draft.renderer)
        let rule = draft.renderer == "mermaid"
            ? "Start with the diagram type, such as flowchart TD, sequenceDiagram or classDiagram." // Not localised: prompt text
            : "Start with @startuml and end with @enduml." // Not localised: prompt text
        perform(title) { [weak self] in
            guard let self else { return nil }
            let values = ["engine": engine.name, "engineRule": rule, "description": description]
            let first = try AssistantPrompts.request("describe-diagram", values, language: AssistantPrompts.Language.of(description), maxTokens: 6_000)
            let loop = AssistantDiagramLoop(send: { try await self.send($0, for: .diagramFromDescription) },
                                            render: { try await model.renderCandidate($0, renderer: draft.renderer) },
                                            progress: { self.progress = $0 > 1 ? String(localized: "Try \($0) of 3") : nil })
            let result = try await loop.run(first) { error in
                guard let retry = try AssistantPrompts.sections("describe-diagram", ["error": error])["retry"] else { throw AssistantPrompts.Failure.missingPrompt("describe-diagram") }
                return retry
            }
            var next = draft
            next.source = result.source
            next.svg = result.svg
            return .describe(next)
        }
    }

    /// Insert: the diagram goes after the selection, as one undo step.
    func insertDiagram(_ draft: DiagramDraft, send command: (String, String) -> Void) {
        guard let source = draft.source else { return }
        sheet = nil
        guard let data = try? JSONSerialization.data(withJSONObject: ["language": draft.renderer, "source": source]),
              let payload = String(data: data, encoding: .utf8) else { return }
        command("insertDiagram", payload)
    }

    /// Open as New Document: a diagram file of the draft's language.
    func openDiagram(_ draft: DiagramDraft) {
        guard let source = draft.source else { return }
        sheet = nil
        NewDocumentRequest.open(DiagramDocument(text: source, kind: draft.renderer == "mermaid" ? .mermaid : .plantUML))
    }

    // MARK: Words and sentences

    /// Assistant > Suggest Words: words for the selection, in its sentence.
    func suggestWords() {
        let title = AssistantFeature.suggestWords.title
        Task {
            let selection = await selection()
            guard let context = selection.context, !context.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, context.text.count <= 80 else {
                return fail(title, String(localized: "Select a word or a few words in a paragraph first."))
            }
            let language = language
            perform(title) { [self] in
                let request = try AssistantPrompts.request("suggest-words", ["sentence": context.sentence, "text": context.text], language: language)
                let options = AssistantReplies.options(in: try await send(request, for: .suggestWords), noteKey: "note")
                guard !options.isEmpty else { throw AssistantError.unreadable }
                return .options(OptionsProposal(title: title, original: context.text, options: options,
                                                target: .selection(expected: context.text), changeName: "Replace Words")) // Not localised: undo name
            }
        }
    }

    /// Assistant > Help with Sentence: options for the sentence at the
    /// cursor, or first a question about what the writer wants to say.
    func helpWithSentence() {
        let title = AssistantFeature.sentenceHelp.title
        Task {
            guard let context = await selection().context, !context.sentence.isEmpty else {
                return fail(title, String(localized: "Put the cursor in a sentence of a paragraph first."))
            }
            let sentence = context.sentence
            let language = language
            perform(title) { [self] in
                let request = try AssistantPrompts.request("sentence-help", ["paragraph": context.paragraph, "sentence": sentence], language: language)
                let reply = try await send(request, for: .sentenceHelp)
                if let question = (AssistantReplies.json(in: reply) as? [String: Any])?["question"] as? String,
                   !question.trimmingCharacters(in: .whitespaces).isEmpty {
                    return .question(SentenceQuestion(question: question, sentence: sentence, request: request, reply: reply))
                }
                return try sentenceOptions(reply, sentence: sentence)
            }
        }
    }

    /// The writer's answer to Help with Sentence's question.
    func answer(_ question: SentenceQuestion) {
        let title = AssistantFeature.sentenceHelp.title
        let answer = question.answer.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !answer.isEmpty else { return }
        perform(title) { [weak self] in
            guard let self else { return nil }
            guard let text = try AssistantPrompts.sections("sentence-help", ["answer": answer])["answer"] else { throw AssistantPrompts.Failure.missingPrompt("sentence-help") }
            var request = question.request
            request.messages += [.init(role: .assistant, text: question.reply), .init(role: .user, text: text)]
            return try sentenceOptions(try await send(request, for: .sentenceHelp), sentence: question.sentence)
        }
    }

    private func sentenceOptions(_ reply: String, sentence: String) throws -> Sheet {
        let options = AssistantReplies.options(in: reply, noteKey: "change")
        guard !options.isEmpty else { throw AssistantError.unreadable }
        return .options(OptionsProposal(title: AssistantFeature.sentenceHelp.title, original: sentence, options: options,
                                        target: .selection(expected: sentence), changeName: "Rewrite Sentence")) // Not localised: undo name
    }

    // MARK: Findings

    /// Whether the findings panel offers the assistant for a finding: in
    /// Markdown, with a provider.
    var helpsWithFindings: Bool { isConfigured && model?.isMarkdownDocument == true }

    /// Explain with Assistant, or Suggest Rewrites of the finding's sentence.
    /// Rewrites that Vale still flags with the same rule are left out.
    func help(with finding: PanelFinding, rewrites: Bool) {
        let feature: AssistantFeature = rewrites ? .findingRewrites : .findingHint
        Task {
            let value = await call(editor, "return window.diagramStudio?.findingContext?.(id) ?? null", ["id": finding.id])
            guard let context = Context(value) else {
                return fail(feature.title, String(localized: "The finding is no longer in the text. The checks run again after a pause in typing."))
            }
            let sentence = context.sentence
            let values = ["message": finding.message, "text": finding.match ?? finding.text, "sentence": sentence]
            let language = language
            perform(feature.title) { [self] in
                let request = try AssistantPrompts.request(rewrites ? "finding-rewrites" : "finding-hint", values, language: language)
                let reply = try await send(request, for: feature)
                guard rewrites else { return .hint(Hint(title: finding.message, text: AssistantReplies.plain(reply))) }
                var options = AssistantReplies.options(in: reply, noteKey: "change")
                guard !options.isEmpty else { throw AssistantError.unreadable }
                var note: String?
                if let rule = finding.rule, let checker = checkerSession {
                    var passing: [AssistantReplies.Option] = []
                    for option in options {
                        if let rules = await checker.valeRules(in: option.text), rules.contains(rule) { continue }
                        passing.append(option)
                    }
                    if passing.isEmpty { note = String(localized: "Vale still finds the problem in each rewrite.") } else { options = passing }
                }
                return .options(OptionsProposal(title: feature.title, original: sentence, options: options,
                                                target: .finding(id: finding.id, expected: sentence), changeName: "Rewrite Sentence", note: note)) // Not localised: undo name
            }
        }
    }

    /// Use: puts a chosen option in the text, as one undo step.
    func use(_ option: AssistantReplies.Option, of proposal: OptionsProposal) {
        sheet = nil
        Task {
            let changed: Bool
            switch proposal.target {
            case .selection(let expected):
                changed = await call(editor, "return window.diagramStudio?.assistantReplace?.(expected, replacement, name) ?? false",
                                     ["expected": expected, "replacement": option.text, "name": proposal.changeName]) as? Bool ?? false
            case .finding(let id, let expected):
                changed = await call(editor, "return window.diagramStudio?.replaceAtFinding?.(id, expected, replacement, name) ?? false",
                                     ["id": id, "expected": expected, "replacement": option.text, "name": proposal.changeName]) as? Bool ?? false
            }
            if !changed { fail(proposal.title, String(localized: "The text changed since the assistant read it, so nothing was replaced.")) }
        }
    }

    // MARK: Plan

    /// Suggest Points: points to cover and questions for the plan's goal.
    func suggestPoints() {
        let goal = planGoal.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !goal.isEmpty, let model else { return }
        let headings = model.outline.filter { $0.kind == .heading }.map(\.title).joined(separator: "; ")
        let language = AssistantPrompts.Language.of(goal + "\n" + model.source)
        runPlan(.planPoints) { [weak self] in
            let request = try AssistantPrompts.request("plan-points", ["goal": goal, "headings": headings.isEmpty ? "none" : headings], language: language) // Not localised: prompt text
            guard let reply = try await self?.send(request, for: .planPoints) else { return }
            let points: [PlanPoint] = AssistantReplies.objects(in: reply).compactMap { object in
                guard let text = (object["point"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return nil }
                return PlanPoint(text: text, kind: (object["kind"] as? String) == "question" ? .question : .cover)
            }
            guard !points.isEmpty else { throw AssistantError.unreadable }
            self?.planPoints = points
            self?.planStatus = nil
        }
    }

    /// Check Coverage: which points the text covers.
    func checkCoverage() {
        let points = planPoints.filter { $0.kind == .cover }
        guard !points.isEmpty, let model else { return }
        let list = points.enumerated().map { "\($0.offset + 1). \($0.element.text)" }.joined(separator: "\n")
        let text = model.source
        runPlan(.planCoverage) { [weak self] in
            let request = try AssistantPrompts.request("plan-coverage", ["points": list, "text": text], language: .of(text))
            guard let reply = try await self?.send(request, for: .planCoverage), let self else { return }
            var found = 0
            for object in AssistantReplies.objects(in: reply) {
                let number = (object["point"] as? Int) ?? Int(object["point"] as? String ?? "") ?? 0
                guard points.indices.contains(number - 1), let index = planPoints.firstIndex(where: { $0.id == points[number - 1].id }) else { continue }
                planPoints[index].covered = object["covered"] as? Bool ?? false
                planPoints[index].note = (object["note"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                found += 1
            }
            guard found > 0 else { throw AssistantError.unreadable }
            let covered = planPoints.filter { $0.covered == true }.count
            planStatus = String(localized: "The text covers \(covered) of \(points.count) points.")
            AccessibilityAnnouncer.announce(planStatus ?? "", about: "plan", in: window())
        }
    }

    private func runPlan(_ feature: AssistantFeature, _ work: @escaping @MainActor () async throws -> Void) {
        planTask?.cancel()
        planWorking = true
        planStatus = nil
        planTask = Task {
            defer { if !Task.isCancelled { planWorking = false } }
            do {
                try await work()
            } catch {
                guard !Task.isCancelled else { return }
                report(error, title: feature.title)
            }
        }
    }

    func stopPlan() {
        planTask?.cancel()
        planWorking = false
    }

    // MARK: Assistant checker

    /// Saving runs the checker when the setting is on.
    func documentSaved() {
        guard service.checksOnSave, isConfigured, model?.isMarkdownDocument == true else { return }
        runChecker()
    }

    /// Assistant > Check Document with Assistant: sends the paragraphs that
    /// changed since the last run, and shows the findings of all of them.
    func runChecker() {
        guard model?.isMarkdownDocument == true, let checker = checkerSession else { return }
        checkerTask?.cancel()
        checkerRunning = true
        checkerTask = Task {
            defer { if !Task.isCancelled { checkerRunning = false } }
            guard let snapshot = await checker.currentSnapshot() else { return }
            let paragraphs = AssistantChecker.paragraphs(of: snapshot.text)
            let language = AssistantPrompts.Language.of(snapshot.text)
            let pending = paragraphs.filter { checkerCache[$0.hash] == nil }
            do {
                for batch in AssistantChecker.batches(pending) {
                    try Task.checkCancellation()
                    let request = try AssistantPrompts.request("checker", ["paragraphs": AssistantChecker.prompt(batch)], language: language, maxTokens: 3_000)
                    let reply = try await send(request, for: .checker)
                    checkerCache.merge(AssistantChecker.findings(in: reply, for: batch)) { _, new in new }
                }
            } catch {
                guard !Task.isCancelled else { return }
                report(error, title: AssistantFeature.checker.title)
            }
            guard !Task.isCancelled else { return }
            // Paragraphs that are gone leave the cache.
            let hashes = Set(paragraphs.map(\.hash))
            checkerCache = checkerCache.filter { hashes.contains($0.key) }
            let findings = AssistantChecker.documentFindings(paragraphs, cache: checkerCache)
            await checker.show(findings, checkerID: AssistantChecker.id, title: AssistantChecker.title, for: snapshot)
            AccessibilityAnnouncer.announce(String(localized: "The assistant found \(findings.count) problems."), about: "assistant", in: window())
        }
    }

    // MARK: Ghost text

    /// Sends the ghost text settings to the Markdown editor.
    func applyGhostText() {
        guard model?.isMarkdownDocument == true else { return }
        let settings = service.ghostText
        let mode = isConfigured ? settings.mode.rawValue : GhostTextSettings.Mode.off.rawValue
        Task {
            if await call(editor, "return window.diagramStudio?.setGhostText?.(mode, pauses) ?? false", ["mode": mode, "pauses": settings.pauses]) as? Bool == true {
                appliedGhostText = (mode, settings.pauses)
            }
        }
    }

    /// The mode and pauses that the editor has, so a change of Activity
    /// sends nothing.
    private var appliedGhostText: (mode: String, pauses: Bool)?

    private func applyGhostTextIfChanged() {
        let settings = service.ghostText
        let mode = isConfigured ? settings.mode.rawValue : GhostTextSettings.Mode.off.rawValue
        guard appliedGhostText?.mode != mode || appliedGhostText?.pauses != settings.pauses else { return }
        applyGhostText()
    }

    /// Whether Suggest Next Words can ask for ghost text.
    var offersGhostText: Bool { isConfigured && service.ghostText.mode != .off && model?.isMarkdownDocument == true }

    /// Assistant > Suggest Next Words.
    func requestGhostText() {
        guard offersGhostText else { return }
        Task {
            applyGhostText()
            guard let value = await call(editor, "return window.diagramStudio?.requestGhostText?.() ?? null") as? [String: Any],
                  let id = value["id"] as? Int else { return }
            answerGhostText(id: id, before: value["before"] as? String ?? "", after: value["after"] as? String ?? "", asks: true)
        }
    }

    /// Asks for ghost text and shows it. A request after a pause does not
    /// ask for consent, so a question does not interrupt typing.
    func answerGhostText(id: Int, before: String, after: String, asks: Bool = false) {
        ghostTask?.cancel()
        let language = AssistantPrompts.Language.of(before + after)
        ghostTask = Task {
            do {
                var request = try AssistantPrompts.request("ghost-text", ["before": before, "after": after], language: language, maxTokens: 400)
                request.effort = .low
                let text = AssistantReplies.plain(try await send(request, for: .ghostText, asks: asks))
                guard !Task.isCancelled, !text.isEmpty else { return }
                let shown = await call(editor, "return window.diagramStudio?.showGhostText?.(id, text) ?? false", ["id": id, "text": text]) as? Bool ?? false
                if shown { AccessibilityAnnouncer.announce(String(localized: "Suggestion: \(text)"), about: "ghost-text", in: window()) }
            } catch {
                if asks, !Task.isCancelled { report(error, title: AssistantFeature.ghostText.title) }
            }
        }
    }
}
