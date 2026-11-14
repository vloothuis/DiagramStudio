import AppKit
import DiagramStudioCore
import SwiftUI

/// Settings > Reviews: the review provider and the reviewers. Starters
/// cannot change; Duplicate makes an editable copy in the user's folder.
/// A project's reviewers are in its `.diagramstudio/reviewers/` folder.
struct ReviewerSettings: View {
    @ObservedObject var service = AssistantService.shared
    @StateObject private var consent = AssistantConsentPrompt()
    @State private var reviewers: [Reviewer] = []
    @State private var selectedID: Reviewer.ID?
    @State private var draft = Reviewer(name: "")
    @State private var failure: String?
    @State private var tryState = TryState.idle
    @State private var tryTask: Task<Void, Never>?

    enum TryState: Equatable {
        case idle, running
        case result(String)
        case failed(String)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Picker("Review provider:", selection: Binding(get: { service.reviewKind }, set: { service.reviewKind = $0 })) {
                Text("Same as Assistant").tag(AssistantProviderKind?.none)
                Divider()
                ForEach(AssistantProviderKind.allCases) { Text($0.displayName).tag(AssistantProviderKind?.some($0)) }
            }
            .fixedSize()
            Text("Reviews can use a strong cloud model while the rest of the assistant uses a model on this Mac. Set up each provider in the Assistant tab.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Divider()
            HStack(alignment: .top, spacing: 12) {
                VStack(alignment: .leading, spacing: 6) {
                    List(selection: $selectedID) {
                        ForEach([Reviewer.Source.user, .starter], id: \.self) { source in
                            let items = reviewers.filter { $0.source == source }
                            if !items.isEmpty {
                                Section(ReviewSheet.title(of: source)) {
                                    ForEach(items) { Text($0.name).tag($0.id) }
                                }
                            }
                        }
                    }
                    .frame(width: 190, height: 330)
                    HStack {
                        Button("New", systemImage: "plus", action: newReviewer).labelStyle(.iconOnly).help("New Reviewer")
                        Button("Duplicate", action: duplicate).disabled(selected == nil)
                        Button("Delete", systemImage: "minus", action: delete).labelStyle(.iconOnly)
                            .disabled(selected?.source != .user).help("Move the reviewer to the Trash")
                    }
                    .controlSize(.small)
                }
                editor
            }
            Text("A project's own reviewers go in “.diagramstudio/reviewers” in the project folder. They win over yours with the same name.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        .frame(width: 680, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
        .padding(22)
        .assistantConsent(consent)
        .onAppear(perform: reload)
        .onChange(of: selectedID) { _, _ in
            draft = selected ?? Reviewer(name: "")
            tryTask?.cancel()
            tryState = .idle
        }
        .alert("The reviewer could not be saved.", isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })) {
            Button("OK", role: .cancel) { failure = nil }
        } message: { Text(failure ?? "") }
    }

    private var selected: Reviewer? { reviewers.first { $0.id == selectedID } }
    private var isEditable: Bool { selected?.source == .user }

    @ViewBuilder private var editor: some View {
        if selected == nil {
            ContentUnavailableView("No Reviewer", systemImage: "person.crop.rectangle",
                                   description: Text("Select a reviewer, or duplicate a starter to make your own."))
                .frame(maxWidth: .infinity, minHeight: 330)
        } else {
            VStack(alignment: .leading, spacing: 8) {
                if selected?.source == .starter {
                    Text("This is a starter. Duplicate it to change it.").font(.caption).foregroundStyle(.secondary)
                }
                VStack(alignment: .leading, spacing: 8) {
                Form {
                    TextField("Name:", text: $draft.name)
                    TextField("Reader:", text: $draft.audience, prompt: Text("Who reads the document"))
                    TextField("Goal:", text: $draft.goal, prompt: Text("What the reader must be able to do"))
                    Picker("Strictness:", selection: $draft.strictness) {
                        Text("Gentle").tag(Reviewer.Strictness.gentle)
                        Text("Normal").tag(Reviewer.Strictness.normal)
                        Text("Strict").tag(Reviewer.Strictness.strict)
                    }
                    Picker("Model:", selection: $draft.model) {
                        Text("Any").tag(Reviewer.Model.any)
                        Text("Strong").tag(Reviewer.Model.strong)
                    }
                }
                Text("Look for:").font(.caption)
                TextEditor(text: $draft.focus).font(.body).foregroundStyle(isEditable ? .primary : .secondary).frame(height: 80).border(.quaternary)
                    .accessibilityLabel("Look for")
                Text("Reference text, such as a glossary (at most \(Reviewer.referenceLimit) characters):").font(.caption)
                TextEditor(text: $draft.reference).font(.body).foregroundStyle(isEditable ? .primary : .secondary).frame(height: 50).border(.quaternary)
                    .accessibilityLabel("Reference text")
                }
                .disabled(!isEditable)
                HStack {
                    Button("Try") { runTry() }
                        .disabled(tryState == .running || service.effectiveReviewKind == nil)
                        .help("Review a short sample document with this reviewer.")
                    if tryState == .running {
                        ProgressView().controlSize(.small)
                    }
                    if let url = selected?.url, selected?.source == .user {
                        Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([url]) }
                    }
                    Spacer()
                    if isEditable {
                        Button("Revert") { draft = selected ?? draft }.disabled(draft == selected)
                        Button("Save", action: save).keyboardShortcut("s").disabled(draft == selected || draft.name.trimmingCharacters(in: .whitespaces).isEmpty)
                    }
                }
                switch tryState {
                case .result(let text), .failed(let text):
                    ScrollView { Text(text).font(.caption).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading) }
                        .frame(height: 90)
                default: EmptyView()
                }
            }
            .textFieldStyle(.roundedBorder)
        }
    }

    private func reload() {
        reviewers = ReviewerLibrary.reviewers(in: ReviewerLibrary.userFolder, source: .user)
            + ReviewerLibrary.reviewers(in: ReviewerLibrary.startersFolder, source: .starter)
        if selected == nil { selectedID = reviewers.first?.id }
    }

    private func write(_ reviewer: Reviewer, replacing old: URL?) -> Reviewer? {
        var reviewer = reviewer
        reviewer.name = reviewer.name.trimmingCharacters(in: .whitespacesAndNewlines)
        let folder = ReviewerLibrary.userFolder
        var url = folder.appendingPathComponent(Reviewer.fileName(for: reviewer.name))
        var number = 2
        while url != old, FileManager.default.fileExists(atPath: url.path) {
            url = folder.appendingPathComponent(Reviewer.fileName(for: "\(reviewer.name) \(number)"))
            number += 1
        }
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            reviewer.source = .user
            reviewer.url = url
            try reviewer.text.write(to: url, atomically: true, encoding: .utf8)
            if let old, old != url { try? FileManager.default.removeItem(at: old) }
            return reviewer
        } catch {
            failure = error.localizedDescription
            return nil
        }
    }

    private func save() {
        guard let saved = write(draft, replacing: selected?.url) else { return }
        reload()
        selectedID = saved.id
        draft = saved
    }

    private func duplicate() {
        guard var copy = selected else { return }
        let names = Set(reviewers.filter { $0.source == .user }.map { $0.name.lowercased() })
        if copy.source == .user || names.contains(copy.name.lowercased()) { copy.name = String(localized: "\(copy.name) Copy") }
        copy.url = nil
        guard let saved = write(copy, replacing: nil) else { return }
        reload()
        selectedID = saved.id
    }

    private func newReviewer() {
        let reviewer = Reviewer(name: String(localized: "New Reviewer"), audience: "", goal: "", focus: "- ")
        guard let saved = write(reviewer, replacing: nil) else { return }
        reload()
        selectedID = saved.id
    }

    private func delete() {
        guard let reviewer = selected, reviewer.source == .user, let url = reviewer.url else { return }
        do {
            try FileManager.default.trashItem(at: url, resultingItemURL: nil)
        } catch {
            failure = error.localizedDescription
        }
        selectedID = nil
        reload()
    }

    /// Try: reviews a short sample document and shows the comments.
    private func runTry() {
        guard let kind = service.effectiveReviewKind else { return }
        let reviewer = draft
        tryState = .running
        tryTask?.cancel()
        tryTask = Task {
            let text = Self.sample
            let outline = ReviewOutline(text)
            let request = ReviewSession.request(.full, reviewer: reviewer, earlier: [], outline: outline, text: text, language: nil)
            do {
                let reply = try await service.send(try request.get(), for: .reviewTry, to: kind) { await consent.ask($0) }
                guard !Task.isCancelled else { return }
                guard let object = AssistantReplies.json(in: reply.text) as? [String: Any],
                      let answer = ReviewAnswer.read(object, reviewer: reviewer.name, round: 1, outline: outline, text: text) else {
                    tryState = .failed(String(localized: "The answer was not a review."))
                    return
                }
                var lines = ["\(ReviewPanel.title(of: answer.verdict.verdict)): \(answer.verdict.summary)"]
                lines += answer.comments.map { comment in
                    let place = comment.heading.isEmpty ? "" : "[\(comment.heading)] "
                    return "• \(place)\(comment.message)"
                }
                tryState = .result(lines.joined(separator: "\n"))
            } catch {
                guard !Task.isCancelled else { return }
                tryState = .failed(error.localizedDescription)
            }
        }
    }

    /// A short design note with problems that most reviewers find.
    static let sample = """
    # Sign-in with passkeys

    ## Why

    Users forget passwords. Passkeys fix this and are always more secure.

    ## How it works

    The app asks the platform for a passkey. It sends the assertion to the API, which checks it against the stored key. The session lasts 90 days.

    ## Rollout

    We turn it on for everyone next week. Old passwords keep working.

    ## Open questions

    - What happens when a user loses their device?
    """ // Not localised: sample document for the prompt
}
