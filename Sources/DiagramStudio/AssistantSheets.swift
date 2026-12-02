import SwiftUI

/// The window's assistant sheet: progress, a fix to accept, a diagram to
/// insert, options to choose from, a question or a hint. See
/// `AssistantSession`.
struct AssistantSheet: View {
    @ObservedObject var session: AssistantSession
    let sheet: AssistantSession.Sheet
    /// Sends a command to the Markdown editor, for Insert.
    let command: (String, String) -> Void

    var body: some View {
        content
            .padding(20)
            .assistantConsent(session.consent)
    }

    @ViewBuilder private var content: some View {
        switch sheet {
        case .working(let title): AssistantWorkingView(title: title, progress: session.progress) { session.dismissSheet() }
        case .fix(let proposal): AssistantFixView(proposal: proposal, cancel: session.dismissSheet) { session.acceptFix(proposal) }
        case .describe(let draft): AssistantDescribeView(session: session, draft: draft, command: command)
        case .options(let proposal): AssistantOptionsView(proposal: proposal, cancel: session.dismissSheet) { session.use($0, of: proposal) }
        case .question(let question): AssistantQuestionView(question: question, cancel: session.dismissSheet) { session.answer($0) }
        case .hint(let hint): AssistantHintView(hint: hint) { session.dismissSheet() }
        case .candidates(let proposal): AssistantCandidatesView(proposal: proposal, cancel: session.dismissSheet) { session.choose($0, of: proposal) }
        }
    }
}

private struct AssistantWorkingView: View {
    let title: String
    let progress: String?
    let stop: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title).font(.headline)
            ProgressView()
                .progressViewStyle(.linear)
                .accessibilityLabel(Text("Waiting for the assistant"))
            Text(progress ?? String(localized: "Waiting for the assistant…"))
                .font(.callout).foregroundStyle(.secondary)
            HStack {
                Spacer()
                Button("Stop", action: stop).keyboardShortcut(.cancelAction)
            }
        }
        .frame(width: 380)
        .interactiveDismissDisabled()
    }
}

/// Suggest Fix: the changed lines and the fixed diagram.
private struct AssistantFixView: View {
    let proposal: AssistantSession.FixProposal
    let cancel: () -> Void
    let accept: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(AssistantFeature.fixDiagram.title).font(.headline)
            Text(proposal.attempts == 1 ? String(localized: "The fixed diagram renders.") : String(localized: "The fixed diagram renders after \(proposal.attempts) tries."))
                .font(.callout).foregroundStyle(.secondary)
            HStack(alignment: .top, spacing: 12) {
                ScrollView([.vertical, .horizontal]) {
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(proposal.diff) { line in
                            Text(verbatim: "\(Self.prefix(line.kind)) \(line.text)")
                                .font(.system(.body, design: .monospaced))
                                .foregroundStyle(line.kind == .kept ? Color.secondary : Color.primary)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(Self.color(line.kind))
                                .accessibilityLabel(Self.label(line))
                        }
                    }
                    .textSelection(.enabled)
                }
                .frame(minWidth: 320, minHeight: 260)
                .border(Color(nsColor: .separatorColor))
                .accessibilityLabel(Text("Changes"))
                SVGPreview(svg: proposal.svg, description: String(localized: "Fixed diagram"), zoom: .constant(0), fitScale: .constant(1))
                    .frame(minWidth: 280, minHeight: 260)
                    .border(Color(nsColor: .separatorColor))
            }
            HStack {
                Spacer()
                Button("Cancel", action: cancel).keyboardShortcut(.cancelAction)
                Button("Accept", action: accept).keyboardShortcut(.defaultAction)
            }
        }
        .frame(minWidth: 640, idealWidth: 760, minHeight: 380)
    }

    private static func prefix(_ kind: LineDiff.Kind) -> String {
        switch kind {
        case .kept: " "
        case .removed: "−"
        case .added: "+"
        }
    }

    private static func color(_ kind: LineDiff.Kind) -> Color {
        switch kind {
        case .kept: .clear
        case .removed: .red.opacity(0.12)
        case .added: .green.opacity(0.14)
        }
    }

    private static func label(_ line: LineDiff.Line) -> Text {
        switch line.kind {
        case .kept: Text(verbatim: line.text)
        case .removed: Text("Removed: \(line.text)")
        case .added: Text("Added: \(line.text)")
        }
    }
}

/// Diagram from Description: the description, and the diagram once drawn.
private struct AssistantDescribeView: View {
    @ObservedObject var session: AssistantSession
    let draft: AssistantSession.DiagramDraft
    let command: (String, String) -> Void
    @State private var description: String
    @State private var renderer: String

    init(session: AssistantSession, draft: AssistantSession.DiagramDraft, command: @escaping (String, String) -> Void) {
        self.session = session
        self.draft = draft
        self.command = command
        _description = State(initialValue: draft.description)
        _renderer = State(initialValue: draft.renderer)
    }

    private var current: AssistantSession.DiagramDraft {
        var value = draft
        value.description = description
        value.renderer = renderer
        // A changed description or language needs a new diagram.
        if description != draft.description || renderer != draft.renderer {
            value.source = nil
            value.svg = nil
        }
        return value
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(AssistantFeature.diagramFromDescription.title).font(.headline)
            Text("Describe the diagram: its parts and how they connect.")
                .font(.callout).foregroundStyle(.secondary)
            TextEditor(text: $description)
                .font(.body)
                .frame(minHeight: 90)
                .border(Color(nsColor: .separatorColor))
                .accessibilityLabel(Text("Description"))
            HStack {
                Picker("Language:", selection: $renderer) {
                    Text(verbatim: "Mermaid").tag("mermaid") // Not localised: names of languages
                    Text(verbatim: "PlantUML").tag("plantuml") // Not localised: names of languages
                }
                .fixedSize()
                Spacer()
                Button(current.svg == nil && draft.svg != nil ? String(localized: "Draw Again") : String(localized: "Draw")) { session.drawDiagram(current) }
                    .disabled(description.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            if let svg = current.svg {
                SVGPreview(svg: svg, description: String(localized: "Drawn diagram"), zoom: .constant(0), fitScale: .constant(1))
                    .frame(minHeight: 260)
                    .border(Color(nsColor: .separatorColor))
            }
            HStack {
                Spacer()
                Button("Cancel", action: session.dismissSheet).keyboardShortcut(.cancelAction)
                if current.source != nil {
                    Button("Open as New Document") { session.openDiagram(current) }
                    if draft.canInsert {
                        Button("Insert") { session.insertDiagram(current, send: command) }.keyboardShortcut(.defaultAction)
                    }
                }
            }
        }
        .frame(minWidth: 520, idealWidth: 620)
    }
}

/// Diagram actions: the candidates that render, as thumbnails. Choosing
/// one replaces the diagram; Cancel and Esc change nothing.
private struct AssistantCandidatesView: View {
    let proposal: AssistantSession.CandidatesProposal
    let cancel: () -> Void
    let choose: (AssistantSession.CandidatesProposal.Candidate) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(proposal.action.title).font(.headline)
            Text(proposal.isSelection ? String(localized: "Choose a version of the selected lines.") : String(localized: "Choose a version of the diagram."))
                .font(.callout).foregroundStyle(.secondary)
            if proposal.dropped > 0 {
                Label(String(localized: "\(proposal.dropped) candidates did not render and are left out."), systemImage: "exclamationmark.triangle")
                    .font(.callout)
            }
            ScrollView(.horizontal) {
                HStack(alignment: .top, spacing: 12) {
                    ForEach(proposal.candidates) { candidate in
                        VStack(alignment: .leading, spacing: 6) {
                            SVGPreview(svg: candidate.svg, description: candidate.title, zoom: .constant(0), fitScale: .constant(1))
                                .frame(width: 260, height: 220)
                                .border(Color(nsColor: .separatorColor))
                            Text(candidate.title)
                                .font(.callout)
                                .lineLimit(2)
                                .frame(width: 260, alignment: .leading)
                            Button("Use") { choose(candidate) }
                                .accessibilityLabel(Text("Use “\(candidate.title)”"))
                        }
                        .accessibilityElement(children: .contain)
                        .accessibilityAction(named: Text("Use")) { choose(candidate) }
                    }
                }
                .padding(.bottom, 4)
            }
            HStack {
                Spacer()
                Button("Cancel", action: cancel).keyboardShortcut(.cancelAction)
            }
        }
        .frame(minWidth: 560, idealWidth: 840)
    }
}

/// Words, rewrites or options for a sentence. The writer picks one or none.
private struct AssistantOptionsView: View {
    let proposal: AssistantSession.OptionsProposal
    let cancel: () -> Void
    let use: (AssistantReplies.Option) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(proposal.title).font(.headline)
            Text("“\(proposal.original)”")
                .font(.callout).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
            if let note = proposal.note {
                Label(note, systemImage: "exclamationmark.triangle")
                    .font(.callout)
                    .fixedSize(horizontal: false, vertical: true)
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(proposal.options) { option in
                        HStack(alignment: .firstTextBaseline) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(option.text)
                                    .fixedSize(horizontal: false, vertical: true)
                                    .textSelection(.enabled)
                                if !option.note.isEmpty {
                                    Text(option.note).font(.caption).foregroundStyle(.secondary)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                            }
                            Spacer()
                            Button("Use") { use(option) }
                                .accessibilityLabel(Text("Use “\(option.text)”"))
                        }
                        .padding(8)
                        .background(RoundedRectangle(cornerRadius: 6).fill(Color(nsColor: .controlBackgroundColor)))
                        .accessibilityElement(children: .combine)
                        .accessibilityAction(named: Text("Use")) { use(option) }
                    }
                }
            }
            .frame(minHeight: 120, maxHeight: 360)
            Text("Pick one as a start, or write the text in your own words.")
                .font(.caption).foregroundStyle(.secondary)
            HStack {
                Spacer()
                Button("Cancel", action: cancel).keyboardShortcut(.cancelAction)
            }
        }
        .frame(width: 480)
    }
}

/// Help with Sentence asks what the writer wants to say.
private struct AssistantQuestionView: View {
    @State var question: AssistantSession.SentenceQuestion
    let cancel: () -> Void
    let answer: (AssistantSession.SentenceQuestion) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(AssistantFeature.sentenceHelp.title).font(.headline)
            Text("“\(question.sentence)”")
                .font(.callout).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Text(question.question)
                .fixedSize(horizontal: false, vertical: true)
            TextField("Your answer", text: $question.answer, axis: .vertical)
                .lineLimit(2...5)
                .onSubmit { answer(question) }
            HStack {
                Spacer()
                Button("Cancel", action: cancel).keyboardShortcut(.cancelAction)
                Button("Continue") { answer(question) }
                    .keyboardShortcut(.defaultAction)
                    .disabled(question.answer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .frame(width: 440)
    }
}

/// Explain with Assistant: what the problem is and what to try.
private struct AssistantHintView: View {
    let hint: AssistantSession.Hint
    let done: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(hint.title).font(.headline)
                .fixedSize(horizontal: false, vertical: true)
            Text(hint.text)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
            HStack {
                Spacer()
                Button("OK", action: done).keyboardShortcut(.defaultAction)
            }
        }
        .frame(width: 420)
    }
}

/// The Plan tab of a Markdown document's inspector: a goal, the points to
/// cover and the questions to answer, as notes to the writer. Check
/// Coverage marks the points that the text covers.
struct PlanPanel: View {
    @ObservedObject var session: AssistantSession
    @ObservedObject var service = AssistantService.shared
    @State private var newPoint = ""
    @Environment(\.openSettings) private var openSettings

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Goal").font(.headline)
            TextField("What should the text do, for whom?", text: $session.planGoal, axis: .vertical)
                .lineLimit(2...5)
                .accessibilityLabel(Text("Goal"))
            HStack {
                Button("Suggest Points") { session.suggestPoints() }
                    .disabled(!session.isConfigured || session.planWorking || session.planGoal.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                Button("Check Coverage") { session.checkCoverage() }
                    .disabled(!session.isConfigured || session.planWorking || !session.planPoints.contains { $0.kind == .cover })
                if session.planWorking {
                    ProgressView().controlSize(.small)
                    Button("Stop") { session.stopPlan() }.controlSize(.small)
                }
            }
            if !session.isConfigured {
                HStack {
                    Text("Choose a provider to get points.").font(.caption).foregroundStyle(.secondary)
                    Button("Assistant Settings…") { SettingsNavigation.shared.showAssistant { openSettings() } }.controlSize(.small)
                }
            }
            if let status = session.planStatus {
                Text(status).font(.caption).foregroundStyle(.secondary)
            }
            Divider()
            if session.planPoints.isEmpty {
                ContentUnavailableView("No Points", systemImage: "list.bullet",
                                       description: Text("Write a goal and use Suggest Points, or add your own. Points are notes for you, not text for the document."))
            } else {
                List {
                    ForEach($session.planPoints) { $point in
                        PlanPointRow(point: $point) { session.planPoints.removeAll { $0.id == point.id } }
                    }
                    .onMove { session.planPoints.move(fromOffsets: $0, toOffset: $1) }
                }
                .listStyle(.inset)
            }
            HStack {
                TextField("Add a point", text: $newPoint)
                    .accessibilityLabel("Add a point")
                    .onSubmit(addPoint)
                Button("Add", action: addPoint).disabled(newPoint.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(12)
        .frame(minHeight: 0, maxHeight: .infinity, alignment: .top)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Plan")
    }

    private func addPoint() {
        let text = newPoint.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        session.planPoints.append(.init(text: text, kind: .cover))
        newPoint = ""
    }
}

private struct PlanPointRow: View {
    @Binding var point: AssistantSession.PlanPoint
    let remove: () -> Void

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Image(systemName: symbol).foregroundStyle(color)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(point.text).fixedSize(horizontal: false, vertical: true)
                if !point.note.isEmpty {
                    Text(point.note).font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityValue(Text(state))
        .contextMenu {
            Button("Delete Point", action: remove)
        }
        .accessibilityAction(named: Text("Delete Point"), remove)
    }

    private var symbol: String {
        if point.kind == .question { return "questionmark.circle" }
        switch point.covered {
        case true?: return "checkmark.circle.fill"
        case false?: return "circle.dashed"
        default: return "circle"
        }
    }

    private var color: Color {
        switch (point.kind, point.covered) {
        case (.question, _): .orange
        case (_, true?): .green
        default: .secondary
        }
    }

    private var state: String {
        if point.kind == .question { return String(localized: "Question") }
        switch point.covered {
        case true?: return String(localized: "Covered")
        case false?: return String(localized: "Not covered")
        default: return String(localized: "Not checked")
        }
    }
}
