import AppKit
import DiagramStudioCore
import SwiftUI

/// Assistant > Review Document…: the reviewers to ask and what goes out.
struct ReviewSheet: View {
    @ObservedObject var session: ReviewSession
    @ObservedObject var service = AssistantService.shared
    @Environment(\.openSettings) private var openSettings

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Review Document").font(.headline)
            Text("Each reviewer reads the whole document for its reader and goal, and gives a verdict and comments.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if session.reviewers.isEmpty {
                ContentUnavailableView("No Reviewers", systemImage: "person.crop.rectangle.stack",
                                       description: Text("Add reviewers in Settings > Reviews."))
            } else {
                List {
                    ForEach(sources, id: \.self) { source in
                        Section(Self.title(of: source)) {
                            ForEach(session.reviewers.filter { $0.source == source }) { reviewer in
                                Toggle(isOn: binding(for: reviewer.name)) {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(reviewer.name)
                                        if !reviewer.audience.isEmpty {
                                            Text(reviewer.audience).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
                .frame(minHeight: 280)
            }
            Toggle(isOn: $session.suggestsEdits) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Suggest edits")
                    Text("Reviewers write the edits where they can. Each edit shows in the text as a change that you accept or reject.")
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            VStack(alignment: .leading, spacing: 4) {
                Text(sendsLine).font(.caption)
                if session.openFindings > 0 {
                    Text("\(session.openFindings) findings remain. Reviewers do not repeat what the checks find.").font(.caption).foregroundStyle(.secondary)
                }
                if session.warnsAboutModel {
                    Label("A reviewer asks for a strong model. Models on this Mac can miss problems in a whole document.", systemImage: "exclamationmark.triangle")
                        .font(.caption).foregroundStyle(.orange)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            HStack {
                if service.effectiveReviewKind == nil {
                    Button("Assistant Settings…") {
                        session.showsSheet = false
                        SettingsNavigation.shared.showAssistant { openSettings() }
                    }
                }
                Spacer()
                Button("Cancel", role: .cancel) { session.showsSheet = false }.keyboardShortcut(.cancelAction)
                Button("Start Review") { session.start() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(session.selection.isEmpty || service.effectiveReviewKind == nil)
            }
        }
        .padding(20)
        .frame(width: 440)
    }

    private var sources: [Reviewer.Source] {
        [.project, .user, .starter].filter { source in session.reviewers.contains { $0.source == source } }
    }

    static func title(of source: Reviewer.Source) -> String {
        switch source {
        case .project: String(localized: "Project")
        case .user: String(localized: "My Reviewers")
        case .starter: String(localized: "Starters")
        }
    }

    private var sendsLine: String {
        guard let kind = service.effectiveReviewKind else { return String(localized: "Choose a provider in Settings > Assistant.") }
        let requests = session.selection.count
        let place = service.host(for: kind).map { String(localized: "to \(kind.displayName) at \($0)") } ?? String(localized: "to \(kind.displayName), on this Mac")
        return String(localized: "Sends \(session.characters) characters \(place), in \(requests) requests.")
    }

    private func binding(for name: String) -> Binding<Bool> {
        Binding(get: { session.selection.contains(name) }, set: { on in
            if on { session.selection.insert(name) } else { session.selection.remove(name) }
        })
    }
}

/// The Review tab of the inspector: verdicts, comments by section, and rounds.
struct ReviewPanel: View {
    enum Filter: String, CaseIterable, Identifiable {
        case open, all
        var id: String { rawValue }
        var title: String {
            switch self {
            case .open: String(localized: "Open")
            case .all: String(localized: "All")
            }
        }
    }

    @ObservedObject var session: ReviewSession
    @ObservedObject var service = AssistantService.shared
    @State private var filter = Filter.open
    @State private var dismissing: ReviewComment?
    @State private var reason = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            controls
            if !session.progress.isEmpty && (session.isRunning || session.progress.contains { if case .failed = $0.state { true } else { false } }) {
                progress
            }
            if session.review.rounds.isEmpty {
                ContentUnavailableView("No Review", systemImage: "text.bubble",
                                       description: Text("Review Document asks reviewers to read the whole document, as an editor does before publishing."))
            } else {
                List {
                    verdicts
                    comments
                    rounds
                }
                .listStyle(.inset)
            }
        }
        .padding(12)
        .frame(minHeight: 0, maxHeight: .infinity, alignment: .top)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Review")
        .onAppear { session.isPanelVisible = true }
        .onDisappear { session.isPanelVisible = false }
        .alert("Dismiss Comment", isPresented: Binding(get: { dismissing != nil }, set: { if !$0 { dismissing = nil } }), presenting: dismissing) { comment in
            TextField("Reason (optional)", text: $reason)
            Button("Dismiss") {
                session.setStatus(.dismissed, of: comment.id, reason: reason)
                dismissing = nil
            }
            Button("Cancel", role: .cancel) { dismissing = nil }
        } message: { _ in
            Text("The next round sends the reason to the reviewer.")
        }
    }

    private var controls: some View {
        HStack {
            Button("Review Document…") { session.showSheet() }
                .disabled(session.isRunning)
            if !session.review.rounds.isEmpty {
                Menu("Again") {
                    Button("Review Again") { session.reviewAgain() }
                        .disabled(session.reviewersToAskAgain.isEmpty)
                    Button("Full Review") { session.reviewFullAgain() }
                    Divider()
                    Button("Clear Review", role: .destructive) { session.clear() }
                }
                .fixedSize()
                .disabled(session.isRunning)
                .help("Review Again checks the active comments against the current text. Full Review reads the whole document again.")
            }
            Spacer()
            if session.isRunning {
                ProgressView().controlSize(.small)
                Button("Stop") { session.stop() }.controlSize(.small)
            }
        }
    }

    private var progress: some View {
        VStack(alignment: .leading, spacing: 2) {
            ForEach(session.progress) { item in
                HStack {
                    switch item.state {
                    case .waiting: Image(systemName: "clock").foregroundStyle(.secondary)
                    case .running: ProgressView().controlSize(.mini)
                    case .done: Image(systemName: "checkmark.circle").foregroundStyle(.green)
                    case .failed: Image(systemName: "exclamationmark.circle").foregroundStyle(.red)
                    }
                    Text(item.reviewer)
                    if case .failed(let message) = item.state {
                        Text(message).foregroundStyle(.secondary).lineLimit(2)
                    }
                }
                .font(.caption)
                .accessibilityElement(children: .combine)
            }
        }
    }

    // MARK: Verdicts

    private var verdicts: some View {
        let latest = session.review.latestVerdicts
        let ready = latest.filter { $0.verdict == .ready }.count
        return Section {
            ForEach(latest, id: \.reviewer) { verdict in
                DisclosureGroup {
                    ForEach(Array(verdict.points.enumerated()), id: \.offset) { offset, point in
                        Text(verbatim: "\(offset + 1). \(point)").font(.callout).fixedSize(horizontal: false, vertical: true)
                    }
                } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        HStack {
                            Image(systemName: Self.symbol(of: verdict.verdict)).foregroundStyle(Self.color(of: verdict.verdict))
                                .accessibilityHidden(true)
                            Text(verdict.reviewer).bold()
                            Text(Self.title(of: verdict.verdict)).foregroundStyle(.secondary)
                        }
                        if !verdict.summary.isEmpty {
                            Text(verdict.summary).font(.callout).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
            }
        } header: {
            Text(session.review.isDone ? String(localized: "Done: every reviewer says the document is ready.")
                 : String(localized: "\(ready) of \(latest.count) reviewers: ready"))
        }
    }

    static func symbol(of verdict: ReviewVerdict.Verdict) -> String {
        switch verdict {
        case .ready: "checkmark.seal"
        case .changes: "pencil.circle"
        case .notReady: "xmark.octagon"
        }
    }

    static func color(of verdict: ReviewVerdict.Verdict) -> Color {
        switch verdict {
        case .ready: .green
        case .changes: .orange
        case .notReady: .red
        }
    }

    static func title(of verdict: ReviewVerdict.Verdict) -> String {
        switch verdict {
        case .ready: String(localized: "Ready")
        case .changes: String(localized: "Ready after changes")
        case .notReady: String(localized: "Not ready")
        }
    }

    // MARK: Comments

    private var shown: [ReviewComment] {
        session.review.comments.filter { filter == .all || $0.status == .open }
    }

    /// The number of comments that the Open filter hides.
    private var hidden: Int { session.review.comments.count { $0.status != .open } }

    /// Threads by section, in the order of the outline; the whole document first.
    private var sections: [(title: String, threads: [[ReviewComment]])] {
        let threads = ReviewAnchoring.threads(shown, locations: session.locations)
        let order = Dictionary(session.outline.sections.map { ($0.title, $0.number) }, uniquingKeysWith: { a, _ in a })
        let byHeading = Dictionary(grouping: threads) { $0[0].heading }
        return byHeading.keys.sorted { (order[$0] ?? ($0.isEmpty ? 0 : .max)) < (order[$1] ?? ($1.isEmpty ? 0 : .max)) }
            .map { ($0, byHeading[$0] ?? []) }
    }

    @ViewBuilder private var comments: some View {
        Section {
            Picker("Show", selection: $filter) {
                ForEach(Filter.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            if !session.pendingSuggestions.isEmpty {
                HStack {
                    Text("\(session.pendingSuggestions.count) suggested edits").font(.caption).foregroundStyle(.secondary)
                    Spacer(minLength: 0)
                    Button("Accept All") { session.acceptAllSuggestions() }
                        .help("Apply every suggested edit, as one undo step")
                    Button("Reject All") { session.rejectAllSuggestions() }
                        .help("Drop every suggested edit and keep the comments")
                }
                .controlSize(.small)
            }
            if shown.isEmpty {
                Text(filter == .open ? "No open comments." : "No comments.").foregroundStyle(.secondary)
            }
            if filter == .open, hidden > 0 {
                HStack {
                    Text("\(hidden) comments that are no longer open are hidden.").font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                    Button("Show") { filter = .all }.buttonStyle(.link).font(.caption)
                }
            }
        } header: {
            Text("Comments")
        }
        ForEach(sections, id: \.title) { section in
            Section {
                ForEach(section.threads, id: \.first?.id) { thread in
                    ReviewThreadView(thread: thread, session: session) { dismissing = $0; reason = "" }
                }
            } header: {
                if section.title.isEmpty {
                    Text("Whole Document")
                } else {
                    Button(section.title) { session.revealHeading(section.title) }
                        .buttonStyle(.link)
                        .help("Scroll to the section.")
                }
            }
        }
    }

    // MARK: Rounds

    private var rounds: some View {
        Section("Rounds") {
            ForEach(session.review.rounds.reversed(), id: \.number) { round in
                VStack(alignment: .leading, spacing: 2) {
                    Text("Round \(round.number): \(round.kind == .full ? String(localized: "Full Review") : String(localized: "Review Again"))")
                    Text(verbatim: "\(round.date.formatted(date: .abbreviated, time: .shortened)), \(round.provider)\(round.model.isEmpty ? "" : " (\(round.model))")")
                        .font(.caption).foregroundStyle(.secondary)
                    Text(round.verdicts.map { "\($0.reviewer): \(Self.title(of: $0.verdict))" }.joined(separator: "; "))
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    let counts = ReviewComment.Status.allCases.compactMap { status -> String? in
                        let count = session.review.comments.filter { $0.round == round.number && $0.status == status }.count
                        return count == 0 ? nil : "\(count) \(Self.title(of: status).lowercased())"
                    }
                    if !counts.isEmpty { Text(counts.joined(separator: ", ")).font(.caption).foregroundStyle(.secondary) }
                }
                .accessibilityElement(children: .combine)
            }
        }
    }

    static func title(of status: ReviewComment.Status) -> String {
        switch status {
        case .open: String(localized: "Open")
        case .addressed: String(localized: "Addressed")
        case .dismissed: String(localized: "Dismissed")
        case .resolved: String(localized: "Resolved")
        case .withdrawn: String(localized: "Withdrawn")
        }
    }
}

/// The comments of one or more reviewers about the same text.
private struct ReviewThreadView: View {
    let thread: [ReviewComment]
    @ObservedObject var session: ReviewSession
    let dismiss: (ReviewComment) -> Void

    /// The quote, the reviewer count and each comment are separate list rows,
    /// so that a right-click selects one comment and not the whole thread.
    var body: some View {
        if let comment = thread.first {
            quote(of: comment)
        }
        if Set(thread.map(\.reviewer)).count > 1 {
            Label("\(Set(thread.map(\.reviewer)).count) reviewers", systemImage: "person.2")
                .font(.caption).foregroundStyle(.secondary)
        }
        ForEach(thread) { comment in
            ReviewCommentRow(comment: comment, session: session, dismiss: dismiss)
                .padding(.vertical, 4)
        }
    }

    @ViewBuilder private func quote(of comment: ReviewComment) -> some View {
        if let quote = comment.quote {
            let location = session.locations[comment.id]
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text("“\(quote)”").italic().lineLimit(3)
                if case .outdated = location {
                    Text("Outdated").font(.caption2).padding(.horizontal, 4).background(.quaternary, in: Capsule())
                } else if comment.quoteNotFound {
                    Text("Quote not found").font(.caption2).padding(.horizontal, 4).background(.quaternary, in: Capsule())
                }
            }
            .foregroundStyle(.secondary)
            .font(.callout)
        }
    }
}

private struct ReviewCommentRow: View {
    let comment: ReviewComment
    @ObservedObject var session: ReviewSession
    let dismiss: (ReviewComment) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 4) {
                Image(systemName: symbol).foregroundStyle(color).accessibilityHidden(true)
                Text(comment.reviewer).font(.caption).bold()
                Text(comment.kind).font(.caption).foregroundStyle(.secondary)
                if comment.status != .open {
                    Text(comment.edit == .addressed ? String(localized: "Addressed by your edit") : ReviewPanel.title(of: comment.status)).font(.caption2).padding(.horizontal, 4).background(.quaternary, in: Capsule())
                }
            }
            Text(comment.message).fixedSize(horizontal: false, vertical: true)
            if let question = comment.question {
                Text(question).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            if let suggestion = comment.suggestion {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text("Suggestion: \(Text("“\(suggestion)”").italic())")
                        .font(.callout).fixedSize(horizontal: false, vertical: true)
                    if comment.status == .open {
                        Spacer(minLength: 0)
                        Button("Accept") { session.applySuggestion(comment) }
                            .controlSize(.small)
                            .disabled(!session.canApplySuggestion(comment))
                            .help("Replace the quote with the suggestion")
                        Button("Reject") { session.rejectSuggestion(comment) }
                            .controlSize(.small)
                            .help("Drop the suggestion and keep the comment")
                    }
                }
                .padding(6)
                .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 5))
            }
            if session.fixing.contains(comment.id) {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.mini)
                    Text("Writing edits…").font(.caption).foregroundStyle(.secondary)
                }
            } else if let note = session.fixNotes[comment.id], comment.status == .open {
                Text("No fix: \(note)").font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            if let reason = comment.reason {
                Text(comment.status == .dismissed ? "Your reason: \(reason)" : "Reviewer: \(reason)")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            if !comment.related.isEmpty {
                HStack(spacing: 6) {
                    Text("See:").font(.caption).foregroundStyle(.secondary)
                    ForEach(comment.related, id: \.self) { title in
                        Button(title) { session.revealHeading(title) }.buttonStyle(.link).font(.caption)
                    }
                }
            }
        }
        // Comments that are no longer open step back, so the open ones stand out.
        .opacity(comment.status == .open ? 1 : 0.55)
        .contentShape(Rectangle())
        .onTapGesture { session.reveal(comment) }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { session.reveal(comment) }
        .contextMenu { actions }
        .accessibilityActions { actions }
    }

    @ViewBuilder private var actions: some View {
        if comment.status == .open {
            if comment.suggestion != nil {
                Button("Accept Suggestion") { session.applySuggestion(comment) }.disabled(!session.canApplySuggestion(comment))
                Button("Reject Suggestion") { session.rejectSuggestion(comment) }
            }
            if comment.suggestion == nil {
                Button("Suggest Fix") { session.suggestFix(for: comment) }.disabled(!session.canSuggestFix(comment))
            }
            Button("Mark as Addressed") { session.setStatus(.addressed, of: comment.id) }
            Button("Dismiss…") { dismiss(comment) }
        } else {
            Button("Reopen") { session.setStatus(.open, of: comment.id) }
        }
        Button("Copy") {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString([comment.quote.map { "“\($0)”" }, comment.message, comment.question, comment.suggestion].compactMap { $0 }.joined(separator: "\n"), forType: .string)
        }
    }

    private var symbol: String {
        switch comment.severity {
        case .major: "exclamationmark.circle.fill"
        case .minor: "circle.fill"
        case .note: "info.circle"
        }
    }

    private var color: Color {
        switch comment.severity {
        case .major: .red
        case .minor: .orange
        case .note: .blue
        }
    }
}
