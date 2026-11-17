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
    @Published private(set) var outline = ReviewOutline("")
    @Published private(set) var progress: [Progress] = []
    @Published private(set) var isRunning = false
    @Published var showsSheet = false
    @Published private(set) var reviewers: [Reviewer] = []
    /// The names of the reviewers that the sheet selects.
    @Published var selection: Set<String> = []
    @Published var folderQuestion: FolderQuestion?
    /// The number of characters that a review sends, for the sheet.
    @Published private(set) var characters = 0
    @Published private(set) var storage = Storage.none
    /// Whether the Review tab shows, so the editor highlights the quotes.
    var isPanelVisible = false {
        didSet { if isPanelVisible != oldValue { Task { await highlight() } } }
    }

    private var task: Task<Void, Never>?
    private var relocation: Task<Void, Never>?
    private var loadedURL: URL?

    init(service: AssistantService? = nil, defaults: UserDefaults = .standard) {
        self.service = service ?? .shared
        self.defaults = defaults
    }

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
                                        outline: outline, text: snapshot.text, language: language, provider: kindOfProvider))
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

    /// The request of one reviewer.
    static func request(_ kind: ReviewRound.Kind, reviewer: Reviewer, earlier: [ReviewComment], outline: ReviewOutline, text: String,
                        language: AssistantPrompts.Language?, provider: AssistantProviderKind? = nil) -> Result<AssistantRequest, Error> {
        Result {
            var request: AssistantRequest
            switch kind {
            case .full:
                // Dismissed and resolved comments go along, so the reviewer
                // does not raise them again.
                let context = earlier.isEmpty ? "" :
                    "Your comments from earlier rounds, with their status. Do not repeat comments that were dismissed or resolved:\n" // Not localised: prompt text
                    + ReviewRequestText.earlier(earlier)
                request = try AssistantPrompts.request("review", ["reviewer": ReviewRequestText.reviewer(reviewer), "earlier": context, "limit": "25",
                                                                  "outline": outline.listing, "document": ReviewRequestText.body(of: text)],
                                                       language: language, maxTokens: maxTokens(kind, provider: provider))
            case .again:
                let active = earlier.filter { $0.status.isActive }
                request = try AssistantPrompts.request("review-again", ["reviewer": ReviewRequestText.reviewer(reviewer), "limit": "10",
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
            next.comments += answer.comments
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

    /// Sets a comment's status. `byEdit` says that an edit of the quoted
    /// text addressed it, so undoing the edit opens it again. Reopening a
    /// comment keeps it open while its text stays edited.
    func setStatus(_ status: ReviewComment.Status, of id: UUID, reason: String? = nil, byEdit: Bool = false) {
        guard let index = review.comments.firstIndex(where: { $0.id == id }) else { return }
        review.comments[index].status = status
        review.comments[index].edit = byEdit ? .addressed : status == .open && edited.contains(id) ? .kept : nil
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

    /// Apply Suggestion: replaces the comment's quote with the reviewer's
    /// suggestion, as one undo step, and marks the comment as addressed.
    func applySuggestion(_ comment: ReviewComment) {
        guard let suggestion = comment.suggestion, canApplySuggestion(comment) else { return }
        Task {
            guard await checkerSession?.replace(findingID: Self.findingID(comment.id), with: suggestion,
                                                name: String(localized: "Apply Suggestion")) == true else { return }
            setStatus(.addressed, of: comment.id, byEdit: true)
        }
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
            followEdits(edited, of: comments)
            await highlight(snapshot)
        }
    }

    /// Marks the comments whose quoted text the writer edited as addressed,
    /// and opens them again when the edit is undone.
    private func followEdits(_ edited: Set<UUID>, of comments: [ReviewComment]) {
        let before = review.comments.filter { $0.status == .open }.count
        guard review.followEdits(edited: edited, located: Set(comments.map(\.id))) else { return }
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
        var findings: [[String: Any]] = []
        if isPanelVisible {
            for comment in review.comments where comment.status == .open {
                guard case .text(let range) = locations[comment.id],
                      let position = ReviewAnchoring.lineColumns(of: range, in: snapshot.text) else { continue }
                findings.append(["id": Self.findingID(comment.id), "line": position.line, "column": position.column,
                                 "endLine": position.endLine, "endColumn": position.endColumn, "severity": "review",
                                 "message": "\(comment.reviewer): \(comment.message)"])
            }
        }
        let payload: [String: Any] = ["checker": Self.checkerID, "name": String(localized: "Review"), "revision": snapshot.revision, "findings": findings]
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
