import AppKit
import DiagramStudioCore
import Foundation
import WebKit

/// Review mode in one document window: reviewers read the whole document
/// and leave a verdict and comments, round after round. The comments'
/// quotes are highlighted in the editor as findings with the severity
/// `review`, which the findings panel does not list. See
/// docs/review-design.md.
@MainActor
final class ReviewSession: ObservableObject {
    /// The state of one reviewer's request in a round.
    struct Progress: Identifiable, Equatable {
        enum State: Equatable {
            case waiting, running, done
            case failed(String)
        }

        var reviewer: String
        var state: State
        var id: String { reviewer }
    }

    /// Where the document's review is kept.
    enum Storage: Equatable {
        /// In the project's `.diagramstudio/reviews/`.
        case project(URL)
        /// In Application Support.
        case support(URL)
        /// Not kept: the document has no file yet.
        case none
    }

    /// The question before the first review is kept in a project folder.
    struct FolderQuestion: Identifiable, Equatable {
        var project: URL
        var id: String { project.path }
    }

    static let checkerID = "review"
    static let projectChoiceKey = "reviewProjectFolders"
    static let selectionKey = "reviewSelection"
    static let suggestsEditsKey = "reviewSuggestsEdits"
    /// The message of the editor page for Accept and Reject in the text.
    static let suggestionMessage = "reviewSuggestion"

    let service: AssistantService
    weak var assistant: AssistantSession?
    weak var checkerSession: CheckerSession?
    weak var model: DiagramDocumentModel?
    var window: () -> NSWindow? = { nil }
    let defaults: UserDefaults

    @Published private(set) var review = Review()
    @Published private(set) var locations: [UUID: ReviewAnchoring.Location] = [:]
    /// The comments whose quoted text is not as the reviewer read it.
    private var edited: Set<UUID> = []
    /// The suggestions accepted in this window, to follow their Undo and Redo.
    private var accepted = AcceptedSuggestions()
    @Published private(set) var outline = ReviewOutline("")
    @Published private(set) var progress: [Progress] = []
    @Published private(set) var isRunning = false
    @Published var showsSheet = false
    @Published private(set) var reviewers: [Reviewer] = []
    /// The names of the reviewers that the sheet selects.
    @Published var selection: Set<String> = []
    @Published var folderQuestion: FolderQuestion?
    /// Suggest Edits in the sheet: reviewers write the edits where they
    /// can, and the writer accepts or rejects each one in the text.
    @Published var suggestsEdits: Bool {
        didSet { defaults.set(suggestsEdits, forKey: Self.suggestsEditsKey) }
    }
    /// The number of characters that a review sends, for the sheet.
    @Published private(set) var characters = 0
    @Published private(set) var storage = Storage.none
    /// Whether the Review tab shows, so the editor highlights the quotes.
    var isPanelVisible = false {
        didSet { if isPanelVisible != oldValue { Task { await highlight() } } }
    }

    /// The comments that Suggest Fix asks edits for now.
    @Published private(set) var fixing: Set<UUID> = []
    /// What Suggest Fix answered for a comment that got no edits.
    @Published private(set) var fixNotes: [UUID: String] = [:]

    private var task: Task<Void, Never>?
    private var relocation: Task<Void, Never>?
    private var loadedURL: URL?
    /// The editors whose pages report Accept and Reject to this session.
    private let listening = NSHashTable<WKUserContentController>.weakObjects()

    init(service: AssistantService? = nil, defaults: UserDefaults = .standard) {
        self.service = service ?? .shared
        self.defaults = defaults
        suggestsEdits = defaults.bool(forKey: Self.suggestsEditsKey)
        #if DEBUG
        Self.sessions.add(self)
        #endif
    }

    #if DEBUG
    private static let sessions = NSHashTable<ReviewSession>.weakObjects()

    /// The session of a document window, for the debug control server.
    static func session(for window: NSWindow) -> ReviewSession? {
        sessions.allObjects.first { $0.window() === window }
    }
    #endif

    // MARK: Opening

    /// Reads the stored review of the document, when its file changed.
    func documentOpened() {
        let url = model?.fileURL
        guard url != loadedURL else { return }
        loadedURL = url
        storage = Self.storage(for: url, defaults: defaults)
        switch storage {
        case .project(let file), .support(let file): review = ReviewStore.load(file) ?? Review()
        case .none: review = Review()
        }
        // Reviews from before repeats were merged have them; the next save keeps the result.
        _ = review.mergeRepeats()
        textChanged(after: .zero)
    }

    /// Where a document's review is: the project's folder when the project
    /// has `.diagramstudio` or the user chose it, else Application Support.
    static func storage(for document: URL?, defaults: UserDefaults) -> Storage {
        guard let document else { return .none }
        if let project = ReviewerLibrary.projectFolder(for: document), let file = ReviewStore.projectFile(for: document, project: project) {
            let marker = project.appendingPathComponent(".diagramstudio")
            let chosen = (defaults.dictionary(forKey: projectChoiceKey) as? [String: Bool])?[project.standardizedFileURL.path]
            if chosen == true || (chosen == nil && FileManager.default.fileExists(atPath: marker.path)) || FileManager.default.fileExists(atPath: file.path) {
                return .project(file)
            }
        }
        return .support(ReviewStore.supportFile(for: document))
    }

    // MARK: The sheet

    /// Assistant > Review Document…
    func showSheet() {
        guard model?.isMarkdownDocument == true else { return }
        reviewers = ReviewerLibrary.all(for: model?.fileURL)
        let names = Set(reviewers.map(\.name))
        let stored = Set(storedSelection()).intersection(names)
        let last = Set(review.latestVerdicts.map(\.reviewer)).intersection(names)
        selection = !stored.isEmpty ? stored : !last.isEmpty ? last : Set(reviewers.first.map { [$0.name] } ?? [])
        characters = (model?.source).map { (ReviewRequestText.body(of: $0) as NSString).length } ?? 0
        showsSheet = true
    }

    private func storedSelection() -> [String] {
        let key = model?.fileURL?.standardizedFileURL.path ?? ""
        return (defaults.dictionary(forKey: Self.selectionKey) as? [String: [String]])?[key] ?? []
    }

    private func storeSelection() {
        guard let key = model?.fileURL?.standardizedFileURL.path else { return }
        var all = defaults.dictionary(forKey: Self.selectionKey) as? [String: [String]] ?? [:]
        all[key] = selection.sorted()
        defaults.set(all, forKey: Self.selectionKey)
    }

    /// Whether a reviewer wants a strong model and the review provider is
    /// on the Mac, where models are small.
    var warnsAboutModel: Bool {
        guard let kind = service.effectiveReviewKind, !kind.sendsTextOffDevice else { return false }
        return reviewers.contains { selection.contains($0.name) && $0.model == .strong }
    }

    /// The number of findings of the writing checks.
    var openFindings: Int { checkerSession?.panelFindings.count ?? 0 }

    // MARK: Rounds

    /// Start in the sheet: a full review by the selected reviewers.
    func start() {
        showsSheet = false
        storeSelection()
        let chosen = reviewers.filter { selection.contains($0.name) }
        guard !chosen.isEmpty else { return }
        run(.full, chosen)
    }

    /// The reviewers of the last round whose comments are still active.
    var reviewersToAskAgain: [String] {
        let names = Set(review.comments.filter { $0.status.isActive }.map(\.reviewer))
        return review.latestVerdicts.map(\.reviewer).filter { names.contains($0) }
    }

    /// Review Again: each reviewer checks its active comments against the
    /// current text of their sections.
    func reviewAgain() {
        let library = ReviewerLibrary.all(for: model?.fileURL)
        let chosen = reviewersToAskAgain.compactMap { name in library.first { $0.name == name } }
        guard !chosen.isEmpty else { return }
        run(.again, chosen)
    }

    /// Full Review from the Review tab, with the reviewers of the last round.
    func reviewFullAgain() {
        let library = ReviewerLibrary.all(for: model?.fileURL)
        let chosen = review.latestVerdicts.compactMap { verdict in library.first { $0.name == verdict.reviewer } }
        guard !chosen.isEmpty else { return showSheet() }
        run(.full, chosen)
    }

    func stop() {
        task?.cancel()
        task = nil
        isRunning = false
        progress = progress.map { $0.state == .running || $0.state == .waiting ? Progress(reviewer: $0.reviewer, state: .failed(String(localized: "Stopped."))) : $0 }
    }

    /// Stops what runs, as when the window closes.
    func close() {
        task?.cancel()
        relocation?.cancel()
    }

    private func run(_ kind: ReviewRound.Kind, _ chosen: [Reviewer]) {
        guard let kindOfProvider = service.effectiveReviewKind else {
            assistant?.report(AssistantError.notConfigured, title: AssistantFeature.review.title)
            return
        }
        task?.cancel()
        progress = chosen.map { Progress(reviewer: $0.name, state: .waiting) }
        isRunning = true
        task = Task {
            defer { if !Task.isCancelled { isRunning = false } }
            guard let snapshot = await checkerSession?.currentSnapshot() else {
                fail(chosen, String(localized: "The editor did not give the text."))
                return
            }
            do {
                try await service.ensureConsent(for: kindOfProvider) { [weak assistant] question in
                    await assistant?.consent.ask(question) ?? false
                }
            } catch {
                fail(chosen, error.localizedDescription)
                assistant?.report(error, title: AssistantFeature.review.title)
                return
            }
            let number = (review.rounds.last?.number ?? 0) + 1
            let outline = ReviewOutline(snapshot.text)
            let language = AssistantPrompts.Language.of(snapshot.text)
            let earlier = review.comments
            let requests = chosen.map { reviewer in
                (reviewer, Self.request(kind, reviewer: reviewer, earlier: earlier.filter { $0.reviewer == reviewer.name },
                                        outline: outline, text: snapshot.text, language: language, provider: kindOfProvider, suggestsEdits: suggestsEdits))
            }
            // A server on the Mac answers one request at a time.
            let parallel = kindOfProvider.sendsTextOffDevice
            var results: [(Reviewer, Result<String, Error>)] = []
            if parallel {
                await withTaskGroup(of: (Int, Result<String, Error>).self) { group in
                    for (index, item) in requests.enumerated() {
                        group.addTask { @MainActor in (index, await self.send(item.1, for: item.0, kind: kind, provider: kindOfProvider)) }
                    }
                    var byIndex: [Int: Result<String, Error>] = [:]
                    for await (index, result) in group { byIndex[index] = result }
                    results = requests.indices.map { (requests[$0].0, byIndex[$0] ?? .failure(CancellationError())) }
                }
            } else {
                for item in requests {
                    guard !Task.isCancelled else { break }
                    results.append((item.0, await send(item.1, for: item.0, kind: kind, provider: kindOfProvider)))
                }
            }
            guard !Task.isCancelled else { return }
            finish(kind, number: number, results: results, outline: outline, snapshot: snapshot, provider: kindOfProvider)
        }
    }

    private func fail(_ chosen: [Reviewer], _ message: String) {
        progress = chosen.map { Progress(reviewer: $0.name, state: .failed(message)) }
        isRunning = false
    }

    /// The most tokens of a reviewer's answer. With high effort, Claude's
    /// thinking counts toward the limit too, so it gets more room. Other
    /// services stay under 16,384, a common limit of their models.
    static func maxTokens(_ kind: ReviewRound.Kind, provider: AssistantProviderKind?) -> Int {
        switch provider {
        case .anthropic, .claudeCode: 32_000
        default: kind == .full ? 16_000 : 12_000
        }
    }

    /// When a reviewer gives a suggestion, without Suggest Edits.
    static let fewSuggestionsPrompt = "Give a suggestion only for a small edit that fixes the comment by itself: a better term, a corrected fact, a clearer phrase or sentence. The suggestion replaces exactly the quoted words, so it must fit the text around them. For a suggestion, the quote may be one whole sentence instead of at most twelve words. Leave the suggestion out when the fix needs the writer's knowledge, a new section or larger changes. Most comments have no suggestion." // Not localised: prompt text
    /// With Suggest Edits: the reviewer writes the edit wherever it can.
    static let editsPrompt = "The writer wants you to propose the edits. Give a suggestion for every comment that a change of the quoted text can fix: a better term, a corrected fact, a clearer or added sentence, or a rewritten passage. The writer sees each suggestion in the text as a tracked change and accepts or rejects it. The suggestion replaces exactly the quoted words, so it must fit the text around them and keep the writer's voice. For a suggestion, the quote may be up to three whole sentences in one paragraph instead of at most twelve words. Quotes of suggestions must not overlap. Do not invent facts: leave the suggestion out when the fix needs the writer's knowledge, a new section or a change of structure." // Not localised: prompt text

    /// The request of one reviewer.
    static func request(_ kind: ReviewRound.Kind, reviewer: Reviewer, earlier: [ReviewComment], outline: ReviewOutline, text: String,
                        language: AssistantPrompts.Language?, provider: AssistantProviderKind? = nil, suggestsEdits: Bool = false) -> Result<AssistantRequest, Error> {
        Result {
            let suggestions = suggestsEdits ? editsPrompt : fewSuggestionsPrompt
            var request: AssistantRequest
            switch kind {
            case .full:
                // Dismissed and resolved comments go along, so the reviewer
                // does not raise them again.
                let context = earlier.isEmpty ? "" :
                    "Your comments from earlier rounds, with their status. Do not repeat comments that were dismissed or resolved. When another comment still applies, give it again with the same heading and quote:\n" // Not localised: prompt text
                    + ReviewRequestText.earlier(earlier)
                request = try AssistantPrompts.request("review", ["reviewer": ReviewRequestText.reviewer(reviewer), "earlier": context, "limit": "25", "suggestions": suggestions,
                                                                  "outline": outline.listing, "document": ReviewRequestText.body(of: text)],
                                                       language: language, maxTokens: maxTokens(kind, provider: provider))
            case .again:
                let active = earlier.filter { $0.status.isActive }
                request = try AssistantPrompts.request("review-again", ["reviewer": ReviewRequestText.reviewer(reviewer), "limit": "10", "suggestions": suggestions,
                                                                        "outline": outline.listing, "earlier": ReviewRequestText.earlier(active),
                                                                        "sections": ReviewRequestText.sections(for: active, outline: outline, text: text)],
                                                       language: language, maxTokens: maxTokens(kind, provider: provider))
            }
            request.effort = .high
            return request
        }
    }

    private func send(_ request: Result<AssistantRequest, Error>, for reviewer: Reviewer, kind: ReviewRound.Kind,
                      provider: AssistantProviderKind) async -> Result<String, Error> {
        setState(.running, of: reviewer.name)
        do {
            let reply = try await service.send(try request.get(), for: kind == .full ? .review : .reviewAgain, to: provider) { _ in false }
            setState(.done, of: reviewer.name)
            return .success(reply.text)
        } catch {
            setState(error is CancellationError ? .failed(String(localized: "Stopped.")) : .failed(error.localizedDescription), of: reviewer.name)
            return .failure(error)
        }
    }

    private func setState(_ state: Progress.State, of reviewer: String) {
        guard let index = progress.firstIndex(where: { $0.reviewer == reviewer }) else { return }
        progress[index].state = state
    }

    private func finish(_ kind: ReviewRound.Kind, number: Int, results: [(Reviewer, Result<String, Error>)], outline: ReviewOutline,
                        snapshot: CheckerSnapshot, provider: AssistantProviderKind) {
        var round = ReviewRound(number: number, date: Date(), kind: kind, provider: provider.displayName, model: service.model(for: provider))
        var next = review
        for (reviewer, result) in results {
            guard case .success(let text) = result else { continue }
            guard let object = AssistantReplies.json(in: text) as? [String: Any],
                  let answer = ReviewAnswer.read(object, reviewer: reviewer.name, round: number, outline: outline, text: snapshot.text) else {
                setState(.failed(String(localized: "The answer was not a review.")), of: reviewer.name)
                continue
            }
            round.verdicts.append(answer.verdict)
            next.reviewers[reviewer.name] = reviewer.hash
            if kind == .again {
                let active = review.comments.filter { $0.reviewer == reviewer.name && $0.status.isActive }
                for update in answer.updates where update.comment >= 1 && update.comment <= active.count {
                    guard let index = next.comments.firstIndex(where: { $0.id == active[update.comment - 1].id }) else { continue }
                    next.comments[index].status = update.status
                    // The reviewer read the edited text and still has the comment.
                    next.comments[index].edit = update.status == .open ? .kept : nil
                    if update.status == .open { next.comments[index].reason = update.reason }
                }
            }
            // A reviewer raises its earlier comments again; see `Review.add`.
            next.add(answer.comments)
        }
        guard !round.verdicts.isEmpty else { return }
        next.rounds.append(round)
        review = next
        save()
        textChanged(after: .zero)
        let open = review.comments.filter { $0.status == .open }.count
        AccessibilityAnnouncer.announce(String(localized: "The review is done: \(open) open comments."), about: "review", in: window())
    }

    // MARK: Comments

    /// Sets a comment's status, as the writer does. Reopening a comment
    /// keeps it open while its text stays edited.
    func setStatus(_ status: ReviewComment.Status, of id: UUID, reason: String? = nil) {
        guard let index = review.comments.firstIndex(where: { $0.id == id }) else { return }
        // The writer decided, so Undo and Redo of an accept no longer do.
        accepted.forget(id)
        review.comments[index].status = status
        review.comments[index].edit = status == .open && edited.contains(id) ? .kept : nil
        review.comments[index].reason = status == .dismissed ? reason.flatMap { $0.isEmpty ? nil : $0 } : review.comments[index].reason
        save()
        Task { await highlight() }
    }

    /// Whether a comment's suggestion can replace its quote now: the quote
    /// is found and the Review tab shows, so the editor has it.
    func canApplySuggestion(_ comment: ReviewComment) -> Bool {
        guard comment.suggestion != nil, comment.status == .open, isPanelVisible,
              case .text = locations[comment.id] else { return false }
        return true
    }

    /// Accept Suggestion: replaces the comment's quote with the reviewer's
    /// suggestion, as one undo step, and marks the comment as addressed.
    func applySuggestion(_ comment: ReviewComment) {
        guard comment.suggestion != nil, canApplySuggestion(comment) else { return }
        Task { await accept([comment], name: String(localized: "Accept Suggestion")) }
    }

    /// Replaces the quotes of comments with their suggestions as one undo
    /// step `name`. The comments become addressed and stay so, whatever
    /// the writer does with the new text: only Undo of the step opens
    /// them again, and Redo addresses them again. A suggestion may keep
    /// its quote and add to it, so the words at the quote do not tell
    /// whether it was accepted.
    private func accept(_ comments: [ReviewComment], name: String) async {
        guard let checker = checkerSession else { return }
        let edits = comments.compactMap { comment in comment.suggestion.map { (id: Self.findingID(comment.id), text: $0, source: comment.anchor?.quote ?? comment.quote) } }
        guard !edits.isEmpty, let before = await checker.currentSnapshot()?.text else { return }
        let count = await checker.replace(findings: edits, name: name)
        guard count > 0 else { return }
        // The editor may skip an edit whose text changed. Which one is not
        // known, so then the comments follow the edit of their quotes.
        if count == edits.count, let after = await checker.currentSnapshot()?.text {
            let ids = Set(comments.map(\.id))
            accepted.record(Array(ids), before: before, after: after)
            for index in review.comments.indices where ids.contains(review.comments[index].id) {
                review.comments[index].status = .addressed
                review.comments[index].edit = nil
            }
            save()
        }
        textChanged(after: .zero)
    }

    /// Reject: drops a comment's suggestion. The comment stays open, because
    /// the problem that it names is still there.
    func rejectSuggestion(_ comment: ReviewComment) {
        rejectSuggestions([comment])
    }

    /// The open comments whose suggestion the editor shows as a change.
    var pendingSuggestions: [ReviewComment] {
        review.comments.filter { canApplySuggestion($0) }
    }

    /// Accept All: applies every suggestion as one undo step. Of
    /// suggestions for overlapping text only the first is applied.
    func acceptAllSuggestions() {
        var taken: [NSRange] = []
        let comments = pendingSuggestions.filter { comment in
            guard case .text(let range) = locations[comment.id], !taken.contains(where: { NSIntersectionRange($0, range).length > 0 || $0 == range }) else { return false }
            taken.append(range)
            return true
        }
        guard !comments.isEmpty else { return }
        Task { await accept(comments, name: String(localized: "Accept All Suggestions")) }
    }

    /// Reject All: drops every suggestion that the editor shows.
    func rejectAllSuggestions() {
        rejectSuggestions(pendingSuggestions)
    }

    private func rejectSuggestions(_ comments: [ReviewComment]) {
        let ids = Set(comments.map(\.id))
        var changed = false
        for index in review.comments.indices where ids.contains(review.comments[index].id) && review.comments[index].suggestion != nil {
            review.comments[index].suggestion = nil
            changed = true
        }
        guard changed else { return }
        save()
        Task { await highlight() }
    }

    // MARK: Suggest Fix

    /// Whether Suggest Fix can ask for edits for a comment: it is open and
    /// has no suggestion yet, such as a comment about the whole document.
    func canSuggestFix(_ comment: ReviewComment) -> Bool {
        comment.status == .open && comment.suggestion == nil && !fixing.contains(comment.id) && service.effectiveReviewKind != nil
    }

    /// The request of Suggest Fix for one comment.
    static func fixRequest(for comment: ReviewComment, reviewer: Reviewer?, outline: ReviewOutline, text: String,
                           language: AssistantPrompts.Language?, provider: AssistantProviderKind? = nil) -> Result<AssistantRequest, Error> {
        Result {
            let role = reviewer.map(ReviewRequestText.reviewer) ?? "Your name: \(comment.reviewer)" // Not localised: prompt text
            var request = try AssistantPrompts.request("review-fix", ["reviewer": role, "comment": ReviewRequestText.earlier([comment]), "limit": "8",
                                                                      "outline": outline.listing, "document": ReviewRequestText.body(of: text)],
                                                       language: language, maxTokens: maxTokens(.again, provider: provider))
            request.effort = .high
            return request
        }
    }

    /// Suggest Fix: asks the comment's reviewer for the edits that fix it.
    /// Each edit becomes a comment with a suggestion at its quote, which
    /// the writer accepts or rejects in the text. Nothing changes the text.
    func suggestFix(for comment: ReviewComment) {
        guard canSuggestFix(comment), let provider = service.effectiveReviewKind else { return }
        let title = AssistantFeature.reviewFix.title
        fixing.insert(comment.id)
        Task {
            defer { fixing.remove(comment.id) }
            do {
                guard let snapshot = await checkerSession?.currentSnapshot() else { throw AssistantError.notConfigured }
                try await service.ensureConsent(for: provider) { [weak assistant] question in
                    await assistant?.consent.ask(question) ?? false
                }
                let outline = ReviewOutline(snapshot.text)
                let reviewer = ReviewerLibrary.all(for: model?.fileURL).first { $0.name == comment.reviewer }
                let request = try Self.fixRequest(for: comment, reviewer: reviewer, outline: outline, text: snapshot.text,
                                                  language: AssistantPrompts.Language.of(snapshot.text), provider: provider).get()
                let reply = try await service.send(request, for: .reviewFix, to: provider) { _ in false }
                guard let object = AssistantReplies.json(in: reply.text) as? [String: Any] else {
                    fixNotes[comment.id] = String(localized: "The answer had no edits.")
                    return
                }
                let fixes = ReviewAnswer.fixes(object, for: comment, outline: outline, text: snapshot.text)
                guard review.comments.contains(where: { $0.id == comment.id }) else { return }
                if fixes.isEmpty {
                    fixNotes[comment.id] = ReviewAnswer.fixNote(object) ?? String(localized: "The reviewer gave no edits for this comment.")
                    return
                }
                fixNotes[comment.id] = nil
                review.comments += fixes
                save()
                textChanged(after: .zero)
                AccessibilityAnnouncer.announce(String(localized: "\(fixes.count) suggested edits are in the text."), about: "review", in: window())
            } catch is CancellationError {
            } catch {
                assistant?.report(error, title: title)
            }
        }
    }

    /// Accept or Reject in the text: `id` is the finding's id.
    fileprivate func suggestionChosen(findingID id: String, accept: Bool) {
        guard let comment = review.comments.first(where: { Self.findingID($0.id) == id }) else { return }
        if accept { applySuggestion(comment) } else { rejectSuggestion(comment) }
    }

    /// The page's Accept and Reject buttons report to this session.
    private func listen(to editor: WKWebView) {
        let controller = editor.configuration.userContentController
        guard !listening.contains(controller) else { return }
        listening.add(controller)
        controller.add(SuggestionMessageHandler(session: self), name: Self.suggestionMessage)
    }

    /// Selects a comment's quote in the editor, or scrolls to its heading.
    func reveal(_ comment: ReviewComment) {
        Task {
            switch locations[comment.id] {
            case .text where comment.status == .open:
                await highlight()
                _ = await checkerSession?.reveal(id: Self.findingID(comment.id), focus: false)
            case .text, .heading, .outdated:
                revealHeading(comment.heading)
            case .document, nil:
                break
            }
        }
    }

    /// Scrolls the editor to a section.
    func revealHeading(_ title: String) {
        guard let target = outline.section(titled: title)?.target, let editor = checkerSession?.editor else { return }
        let argument: [String: Any] = ["kind": target.kind, "index": target.index, "level": target.level, "text": target.text]
        editor.window?.makeFirstResponder(editor)
        Task { _ = try? await editor.callAsyncJavaScript("return window.diagramStudio?.revealOutlineItem?.(target) ?? null", arguments: ["target": argument], contentWorld: .page) }
    }

    static func findingID(_ id: UUID) -> String { "\(checkerID)#\(id.uuidString)" }

    /// Clears the review of the document.
    func clear() {
        stop()
        review = Review()
        progress = []
        save()
        textChanged(after: .zero)
    }

    // MARK: Locations

    /// The text changed: the comments' locations are resolved again after
    /// a pause in typing, off the main thread.
    func textChanged(after delay: Duration = .milliseconds(600)) {
        relocation?.cancel()
        relocation = Task {
            if delay > .zero { try? await Task.sleep(for: delay) }
            guard !Task.isCancelled, let snapshot = await checkerSession?.currentSnapshot() ?? model.map({ CheckerSnapshot(text: $0.source, revision: -1) }) else { return }
            let comments = review.comments
            let text = snapshot.text
            let (outline, locations, edited) = await Task.detached(priority: .utility) {
                let locations = ReviewAnchoring.locate(comments, in: text)
                return (ReviewOutline(text), locations, ReviewAnchoring.edited(comments, locations: locations, in: text))
            }.value
            guard !Task.isCancelled else { return }
            self.outline = outline
            self.locations = locations
            self.edited = edited
            followEdits(edited, of: comments, in: text)
            await highlight(snapshot)
        }
    }

    /// Marks the comments whose quoted text the writer edited as addressed,
    /// and opens them again when the edit is undone.
    private func followEdits(_ edited: Set<UUID>, of comments: [ReviewComment], in text: String) {
        let before = review.comments.filter { $0.status == .open }.count
        let accepts = accepted.changes(in: text)
        // Both run: an accepted suggestion first, then the writer's edits.
        let followedAccepts = review.followAccepts(undone: accepts.undone, redone: accepts.redone)
        let followedEdits = review.followEdits(edited: edited, located: Set(comments.map(\.id)))
        guard followedAccepts || followedEdits else { return }
        save()
        let open = review.comments.filter { $0.status == .open }.count
        if open < before {
            AccessibilityAnnouncer.announce(String(localized: "Your edit addressed a comment: \(open) open comments."), about: "review", in: window())
        }
    }

    /// Shows the quotes of the open comments in the editor while the
    /// Review tab shows; clears them when it does not.
    private func highlight(_ given: CheckerSnapshot? = nil) async {
        guard let checker = checkerSession, let editor = checker.editor else { return }
        let snapshot: CheckerSnapshot?
        if let given, given.revision >= 0 { snapshot = given } else { snapshot = await checker.currentSnapshot() }
        guard let snapshot else { return }
        listen(to: editor)
        var findings: [[String: Any]] = []
        if isPanelVisible {
            for comment in review.comments where comment.status == .open {
                guard case .text(let range) = locations[comment.id],
                      let position = ReviewAnchoring.lineColumns(of: range, in: snapshot.text) else { continue }
                var finding: [String: Any] = ["id": Self.findingID(comment.id), "line": position.line, "column": position.column,
                                              "endLine": position.endLine, "endColumn": position.endColumn, "severity": "review",
                                              "message": "\(comment.reviewer): \(comment.message)"]
                // The editor shows a suggestion as a change to accept or reject.
                if let suggestion = comment.suggestion { finding["suggestion"] = suggestion }
                findings.append(finding)
            }
        }
        let payload: [String: Any] = ["checker": Self.checkerID, "name": String(localized: "Review"), "revision": snapshot.revision, "findings": findings,
                                      "strings": ["accept": String(localized: "Accept Suggestion"), "reject": String(localized: "Reject Suggestion")]]
        _ = try? await editor.callAsyncJavaScript("return window.diagramStudio?.setFindings?.(payload) ?? null", arguments: ["payload": payload], contentWorld: .page)
    }

    // MARK: Storage

    private func save() {
        switch storage {
        case .none:
            return
        case .support(let file):
            if let project = model?.fileURL.flatMap(ReviewerLibrary.projectFolder(for:)), askedAboutProject(project) == nil {
                folderQuestion = FolderQuestion(project: project)
            }
            write(to: file)
        case .project(let file):
            // A link may have appeared since the document opened.
            guard let project = model?.fileURL.flatMap(ReviewerLibrary.projectFolder(for:)), ReviewStore.isInside(file, project) else {
                assistant?.report(CocoaError(.fileWriteNoPermission), title: String(localized: "The review could not be saved."))
                return
            }
            write(to: file)
        }
    }

    private func write(to file: URL) {
        do {
            try ReviewStore.save(review, to: file)
        } catch {
            assistant?.report(error, title: String(localized: "The review could not be saved."))
        }
    }

    private func askedAboutProject(_ project: URL) -> Bool? {
        (defaults.dictionary(forKey: Self.projectChoiceKey) as? [String: Bool])?[project.standardizedFileURL.path]
    }

    /// The answer to the question whether reviews go in the project folder.
    func answerFolderQuestion(useProject: Bool) {
        guard let question = folderQuestion else { return }
        folderQuestion = nil
        var choices = defaults.dictionary(forKey: Self.projectChoiceKey) as? [String: Bool] ?? [:]
        choices[question.project.standardizedFileURL.path] = useProject
        defaults.set(choices, forKey: Self.projectChoiceKey)
        guard useProject, case .support(let old) = storage, let document = model?.fileURL,
              let file = ReviewStore.projectFile(for: document, project: question.project) else { return }
        storage = .project(file)
        write(to: file)
        try? FileManager.default.removeItem(at: old)
    }
}

/// Receives Accept and Reject from the editor page. The page's content
/// controller keeps it, so it holds the session weakly.
private final class SuggestionMessageHandler: NSObject, WKScriptMessageHandler {
    weak var session: ReviewSession?

    init(session: ReviewSession) { self.session = session }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let body = message.body as? [String: Any], let id = body["id"] as? String, let action = body["action"] as? String else { return }
        MainActor.assumeIsolated { session?.suggestionChosen(findingID: id, accept: action == "accept") }
    }
}
