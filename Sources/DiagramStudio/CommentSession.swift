import AppKit
import DiagramStudioCore
import Foundation
import TextAnchor
import WebKit

/// The writer's comments in one document window: notes on passages of a
/// Markdown document, anchored with swift-textanchor. The editor
/// highlights the text of open comments as findings with the severity
/// `comment`, which the findings panel does not list. See
/// docs/comments-design.md.
@MainActor
final class CommentSession: ObservableObject {
    /// The sheet that adds a comment or edits one.
    struct Draft: Identifiable, Equatable {
        var id = UUID()
        var quote: String
        var text: String
        /// The comment that the sheet edits, or nil for a new one.
        var editing: UUID?
        /// Where a new comment goes, in the editor's Markdown.
        var anchor: Anchor?
        var heading = ""
    }

    static let checkerID = "comments"

    weak var checkerSession: CheckerSession?
    weak var model: DiagramDocumentModel?
    var window: () -> NSWindow? = { nil }
    let folder: URL

    @Published private(set) var comments = DocumentComments()
    /// Where each comment's text is now; a comment without one is outdated.
    @Published private(set) var locations: [UUID: NSRange] = [:]
    /// The lines and columns of `locations` in the editor's text of
    /// `revision`, for the highlights.
    private var positions: [UUID: CommentAnchoring.LineColumns] = [:]
    private var revision = -1
    @Published var draft: Draft?
    /// Why Add Comment could not add one, for an alert.
    @Published var failure: String?
    /// The file that keeps the comments, or nil for a document without a file.
    @Published private(set) var file: URL?
    /// Why stored comments are missing: the file is broken, or some
    /// comments were over the limits. Nil when all were read.
    @Published private(set) var loadProblem: String?

    /// Comments deleted in this window, so a merge does not bring them back.
    private var deleted: Set<UUID> = []
    private var relocation: Task<Void, Never>?
    private var loadedURL: URL?

    init(folder: URL = CommentStore.supportFolder) {
        self.folder = folder
    }

    // MARK: Opening

    /// Reads the stored comments of the document, when its file changed.
    /// Comments of a new document that is saved for the first time move to
    /// its file.
    func documentOpened() {
        let url = model?.fileURL
        guard url != loadedURL else { return }
        let carried = loadedURL == nil ? comments : DocumentComments()
        loadedURL = url
        file = url.map { CommentStore.file(for: $0, folder: folder) }
        deleted = []
        loadProblem = nil
        switch file.map(CommentStore.load) {
        case .loaded(let stored, let dropped):
            comments = stored
            if dropped > 0 {
                loadProblem = String(localized: "\(dropped) stored comments were too large and are not shown.")
            }
            // Opening the document keeps its comments from expiring; see
            // CommentStore.retention.
            if let file { CommentStore.touch(file) }
        case .broken:
            comments = DocumentComments()
            loadProblem = String(localized: "The stored comments could not be read. A copy is kept with the extension .broken.")
        case .missing, nil:
            comments = DocumentComments()
        }
        if !carried.comments.isEmpty {
            comments.comments += carried.comments
            save()
        }
        textChanged(after: .zero)
    }

    /// The comments in document order: located ones by their place, then
    /// outdated ones by date.
    var ordered: [DocumentComment] {
        comments.comments.enumerated().sorted { a, b in
            switch (locations[a.element.id], locations[b.element.id]) {
            case let (x?, y?): return x.location != y.location ? x.location < y.location : a.offset < b.offset
            case (.some, nil): return true
            case (nil, .some): return false
            case (nil, nil): return a.element.created < b.element.created
            }
        }.map(\.element)
    }

    var openComments: [DocumentComment] { comments.comments.filter { !$0.isResolved } }

    // MARK: Adding and editing

    /// Edit > Add Comment: opens the sheet for the editor's selection.
    /// Anchoring reads the whole document, so it runs off the main thread.
    func beginAdd() {
        guard comments.comments.count < DocumentComments.maxCount else {
            failure = String(localized: "This document has the most comments it can have.")
            return
        }
        Task {
            guard let editor = checkerSession?.editor,
                  let value = try? await editor.callAsyncJavaScript("return window.diagramStudio?.commentSelection?.() ?? null", arguments: [:], contentWorld: .page) as? [String: Any],
                  let text = value["text"] as? String else {
                failure = String(localized: "The editor is not ready for comments.")
                return
            }
            if value["refused"] as? Bool == true {
                failure = String(localized: "Select some text to comment on.")
                return
            }
            let selection: Selection
            if let from = value["from"] as? Int, let to = value["to"] as? Int, to > from {
                selection = .range(NSRange(location: from, length: to - from))
            } else if let quote = value["quote"] as? String, let scope = value["scope"] as? [String: Any],
                      let from = scope["from"] as? Int, let to = scope["to"] as? Int, to >= from {
                selection = .quote(quote, near: NSRange(location: from, length: to - from))
            } else {
                failure = String(localized: "The selected text could not be found in the Markdown, so it cannot have a comment.")
                return
            }
            let result = await Task.detached(priority: .userInitiated) { Self.anchor(selection, in: text) }.value
            switch result {
            case .tooLong:
                failure = String(localized: "The selected text is longer than \(DocumentComments.maxQuoteLength) characters. Select less text to comment on it.")
            case .notFound:
                failure = String(localized: "The selected text could not be found in the Markdown, so it cannot have a comment.")
            case let .found(anchor, heading):
                draft = Draft(quote: anchor.quote, text: "", anchor: anchor, heading: heading)
            }
        }
    }

    enum Selection: Sendable {
        /// A range of the editor's Markdown.
        case range(NSRange)
        /// Text that the editor could not place exactly, and the range of
        /// the Markdown that its paragraph is in.
        case quote(String, near: NSRange)
    }

    enum Anchored: Sendable {
        case found(Anchor, heading: String)
        case tooLong
        case notFound
    }

    /// The anchor of a selection and the heading of its section.
    nonisolated static func anchor(_ selection: Selection, in text: String) -> Anchored {
        let found: (anchor: Anchor, range: NSRange)?
        switch selection {
        case .range(let range):
            guard range.location >= 0, range.length >= 0, NSMaxRange(range) <= (text as NSString).length else { return .notFound }
            if (text as NSString).substring(with: range).count > DocumentComments.maxQuoteLength { return .tooLong }
            found = CommentAnchoring.anchor(text: text, range: range).map { ($0, range) }
        case let .quote(quote, near):
            if quote.count > DocumentComments.maxQuoteLength { return .tooLong }
            found = CommentAnchoring.anchor(quote: quote, near: near, text: text)
        }
        guard let found else { return .notFound }
        return .found(found.anchor, heading: CommentAnchoring.heading(at: found.range.location, in: text))
    }

    func edit(_ comment: DocumentComment) {
        draft = Draft(quote: comment.quote, text: comment.text, editing: comment.id)
    }

    /// Saves the sheet's text as a new comment or as the edited one.
    func commit(_ draft: Draft) {
        self.draft = nil
        let text = String(draft.text.trimmingCharacters(in: .whitespacesAndNewlines).prefix(DocumentComments.maxLength))
        guard !text.isEmpty else { return }
        if let id = draft.editing, let index = comments.comments.firstIndex(where: { $0.id == id }) {
            comments.comments[index].text = text
            comments.comments[index].modified = Date()
        } else if draft.editing == nil, let anchor = draft.anchor {
            comments.comments.append(DocumentComment(text: text, heading: draft.heading, anchor: anchor))
            AccessibilityAnnouncer.announce(String(localized: "Comment added."), about: "comments", in: window())
        }
        save()
        textChanged(after: .zero)
    }

    func setResolved(_ resolved: Bool, of id: UUID) {
        guard let index = comments.comments.firstIndex(where: { $0.id == id }) else { return }
        comments.comments[index].isResolved = resolved
        comments.comments[index].modified = Date()
        save()
        Task { await highlight() }
    }

    func delete(_ id: UUID) {
        comments.comments.removeAll { $0.id == id }
        deleted.insert(id)
        save()
        Task { await highlight() }
    }

    /// Removes every comment of the document, and their file.
    func deleteAll() {
        deleted.formUnion(comments.comments.map(\.id))
        comments.comments = []
        save()
        Task { await highlight() }
    }

    // MARK: Showing

    static func findingID(_ id: UUID) -> String { "\(checkerID)#\(id.uuidString)" }

    /// Selects a comment's text in the editor.
    func reveal(_ comment: DocumentComment) {
        guard locations[comment.id] != nil, !comment.isResolved else { return }
        Task {
            await highlight()
            _ = await checkerSession?.reveal(id: Self.findingID(comment.id), focus: true)
        }
    }

    /// The text changed: the comments' places are resolved again after a
    /// pause in typing, off the main thread. A newer change cancels the work.
    func textChanged(after delay: Duration = .milliseconds(600)) {
        relocation?.cancel()
        relocation = Task {
            if delay > .zero { try? await Task.sleep(for: delay) }
            guard !Task.isCancelled, let snapshot = await checkerSession?.currentSnapshot() ?? model.map({ CheckerSnapshot(text: $0.source, revision: -1) }) else { return }
            let comments = comments.comments
            let text = snapshot.text
            let work = Task.detached(priority: .utility) {
                let locations = CommentAnchoring.locate(comments, in: text)
                return (locations, CommentAnchoring.lineColumns(of: locations, in: text))
            }
            let (locations, positions) = await withTaskCancellationHandler { await work.value } onCancel: { work.cancel() }
            guard !Task.isCancelled else { return }
            self.locations = locations
            self.positions = positions
            revision = snapshot.revision
            await highlight()
        }
    }

    /// Highlights the text of the open comments in the editor, at the
    /// places found for the text of `revision`. An editor whose text
    /// changed since ignores them until the next relocation.
    private func highlight() async {
        guard let checker = checkerSession, let editor = checker.editor else { return }
        var findings: [[String: Any]] = []
        for comment in comments.comments where !comment.isResolved {
            guard let position = positions[comment.id] else { continue }
            findings.append(["id": Self.findingID(comment.id), "line": position.line, "column": position.column,
                             "endLine": position.endLine, "endColumn": position.endColumn, "severity": "comment", "message": comment.text])
        }
        let payload: [String: Any] = ["checker": Self.checkerID, "name": String(localized: "Comment"), "revision": revision, "findings": findings]
        _ = try? await editor.callAsyncJavaScript("return window.diagramStudio?.setFindings?.(payload) ?? null", arguments: ["payload": payload], contentWorld: .page)
    }

    // MARK: Storage

    private func save() {
        guard let file else { return }
        do {
            comments = try CommentStore.save(comments, deleted: deleted, to: file, document: loadedURL)
        } catch {
            failure = String(localized: "The comments could not be saved. \(error.localizedDescription)")
        }
    }
}
