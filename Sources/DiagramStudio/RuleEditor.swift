import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// What the rule editor edits: a new rule, or a rule of a user's style.
struct RuleEditing: Identifiable {
    let id = UUID()
    var style: ValeStyle
    /// The rule that is edited, or nil for New Rule.
    var rule: ValeRule?
    var draft: ValeRuleDraft
}

/// New Rule and Edit Rule: a form per rule type that writes the rule's
/// YAML, shows that YAML, and shows the findings of the rule in a sample
/// text as you type. See ValeRuleDraft and ValeRulePreview.
struct RuleEditor: View {
    let editing: RuleEditing
    let save: (ValeRuleDraft) throws -> Void
    @Environment(\.dismiss) private var dismiss

    @State private var draft: ValeRuleDraft
    @State private var wordsText: String
    @State private var pairsText: String
    @State private var sample: String
    @State private var preview: ValeRulePreview.Outcome?
    @State private var failure: String?

    /// The size of the form when the window has room for it. It can be
    /// smaller, down to the size in `body`; the form then scrolls.
    static let idealSize = CGSize(width: 680, height: 760)

    /// How long typing must pause before the sample is checked again.
    static let previewDelay: Duration = .milliseconds(400)

    init(editing: RuleEditing, save: @escaping (ValeRuleDraft) throws -> Void) {
        self.editing = editing
        self.save = save
        _draft = State(initialValue: editing.draft)
        _wordsText = State(initialValue: editing.draft.words.joined(separator: "\n"))
        _pairsText = State(initialValue: editing.draft.pairs.map { "\($0.from): \($0.to)" }.joined(separator: "\n"))
        _sample = State(initialValue: Self.sample(for: editing.draft))
    }

    var body: some View {
        VStack(spacing: 0) {
            Form {
                ruleSection
                kindSection
                sampleSection
                yamlSection
            }
            .formStyle(.grouped)
            Divider()
            buttons
                .padding(12)
        }
        .frame(minWidth: 620, idealWidth: Self.idealSize.width, minHeight: 440, idealHeight: Self.idealSize.height)
        .task(id: previewKey) {
            try? await Task.sleep(for: Self.previewDelay)
            guard !Task.isCancelled else { return }
            let name = ValeStyle.isValidName(draft.name) ? draft.name : "Rule" // Not localised: a file name
            let outcome = await ValeRulePreview.run(yaml: draft.yaml, ruleName: name, sample: sample)
            guard !Task.isCancelled else { return }
            preview = outcome
        }
        .onChange(of: wordsText) { _, text in draft.words = text.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty } }
        .onChange(of: pairsText) { _, text in draft.pairs = Self.pairs(text) }
        .alert("The rule could not be saved", isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })) {
            Button("OK") { failure = nil }
        } message: { Text(failure ?? "") }
    }

    private var previewKey: String { draft.yaml + "\u{0}" + sample }

    private var title: String {
        editing.rule == nil ? String(localized: "New Rule in \(editing.style.name)") : String(localized: "Edit \(editing.style.name).\(editing.rule?.name ?? "")")
    }

    // MARK: Sections

    private var ruleSection: some View {
        Section(title) {
            Picker("Type", selection: Binding(get: { draft.kind }, set: { kind in
                // A message that the user did not change follows the type.
                if draft.message == draft.kind.defaultMessage { draft.message = kind.defaultMessage }
                draft.kind = kind
            })) {
                ForEach(ValeRuleDraft.Kind.allCases) { Text($0.title).tag($0) }
            }
            TextField("Name", text: $draft.name, prompt: Text("For example: AvoidJargon"))
                .help("Letters, digits, “-” and “_”. Vale names the rule \(editing.style.name).Name.")
            problem(.name)
            TextField("Message", text: $draft.message)
                .help("Vale puts the text it found in place of %s.")
            problem(.message)
            Picker("Severity", selection: $draft.level) {
                ForEach(ValeLevel.allCases) { Text($0.title).tag($0) }
            }
            Picker("Language", selection: $draft.language) {
                Text("All Languages").tag("")
                Text(ValeLanguage.english.title).tag(ValeLanguage.english.rawValue)
                Text(ValeLanguage.dutch.title).tag(ValeLanguage.dutch.rawValue)
            }
            TextField("Link", text: $draft.link, prompt: Text("https://"))
            problem(.link)
            TextField("Description", text: $draft.summary, prompt: Text("Shown in Settings > Checks"), axis: .vertical)
                .lineLimit(1...3)
        }
    }

    @ViewBuilder
    private var kindSection: some View {
        switch draft.kind {
        case .existence:
            Section("Words to Flag") {
                wordsEditor(label: String(localized: "Words, one per line"))
                problem(.words)
                patternToggles
            }
        case .substitution:
            Section("Words to Replace") {
                pairsEditor(label: String(localized: "One per line: word: replacement"))
                problem(.pairs)
                patternToggles
                Text("The findings panel offers the replacement as a fix.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        case .occurrence:
            Section("Phrase Used Too Often") {
                TextField("Phrase", text: $draft.phrase)
                problem(.phrase)
                Stepper(value: $draft.maximum, in: 1...999) {
                    Text("At most \(draft.maximum) times")
                }
                Picker("Count", selection: $draft.scope) {
                    ForEach(ValeRuleDraft.Scope.allCases) { Text($0.title).tag($0) }
                }
                patternToggles
            }
        case .consistency:
            Section("Consistent Spelling") {
                pairsEditor(label: String(localized: "One per line: spelling: other spelling"))
                problem(.pairs)
                Toggle("Ignore capitals", isOn: $draft.ignoreCase)
                Text("A document that uses both spellings gets a finding.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        case .capitalization:
            Section("Capitalisation") {
                Picker("Capitals", selection: $draft.capitals) {
                    ForEach(ValeRuleDraft.Capitals.allCases) { Text($0.title).tag($0) }
                }
                Picker("Check", selection: $draft.headings) {
                    ForEach(ValeRuleDraft.Headings.allCases) { Text($0.title).tag($0) }
                }
                wordsEditor(label: String(localized: "Exceptions, one per line"))
            }
        case .metric:
            Section("Readability Limit") {
                Picker("Formula", selection: Binding(get: { draft.formula }, set: { formula in
                    if draft.limit == draft.formula.defaultLimit { draft.limit = formula.defaultLimit }
                    draft.formula = formula
                })) {
                    ForEach(ValeRuleDraft.Formula.allCases) { Text($0.title).tag($0) }
                }
                TextField(draft.formula.higherIsEasier ? "Lowest score" : "Highest score", value: $draft.limit, format: .number)
                Text(draft.formula.higherIsEasier ? "A document with a lower score gets one finding." : "A document with a higher score gets one finding.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private var patternToggles: some View {
        Group {
            Toggle("Ignore capitals", isOn: $draft.ignoreCase)
            Toggle("Words are regular expressions", isOn: $draft.usesPatterns)
                .help("Off: the words match as you type them. On: Vale reads them as regular expressions.")
        }
    }

    private func wordsEditor(label: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label)
            TextEditor(text: $wordsText)
                .font(.body.monospaced())
                .frame(minHeight: 70, maxHeight: 140)
                .accessibilityLabel(label)
        }
    }

    private func pairsEditor(label: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label)
            TextEditor(text: $pairsText)
                .font(.body.monospaced())
                .frame(minHeight: 70, maxHeight: 140)
                .accessibilityLabel(label)
        }
    }

    @ViewBuilder
    private func problem(_ problem: ValeRuleDraft.Problem) -> some View {
        if draft.problems.contains(problem), !isUntouched(problem) {
            Label(problem.text, systemImage: "exclamationmark.circle")
                .font(.caption)
                .foregroundStyle(.red)
        }
    }

    /// An empty name or list in a new rule is not an error yet.
    private func isUntouched(_ problem: ValeRuleDraft.Problem) -> Bool {
        switch problem {
        case .name: draft.name.isEmpty
        case .words: wordsText.isEmpty
        case .pairs: pairsText.isEmpty
        case .phrase: draft.phrase.isEmpty
        default: false
        }
    }

    private var sampleSection: some View {
        Section("Sample") {
            TextEditor(text: $sample)
                .frame(minHeight: 80, maxHeight: 160)
                .accessibilityLabel("Sample text")
            previewResult
        }
    }

    @ViewBuilder
    private var previewResult: some View {
        switch preview {
        case nil:
            Text("Checking\u{2026}").foregroundStyle(.secondary)
        case .unavailable:
            Text("This build of Diagram Studio has no Vale, so the sample is not checked.").foregroundStyle(.secondary)
        case .invalid(let message):
            Label(String(localized: "Vale refused the rule: \(message)"), systemImage: "exclamationmark.triangle")
                .foregroundStyle(.red)
                .textSelection(.enabled)
        case .findings(let findings) where findings.isEmpty:
            Label("No findings in the sample", systemImage: "checkmark.circle")
                .foregroundStyle(.secondary)
        case .findings(let findings):
            VStack(alignment: .leading, spacing: 4) {
                Text("Findings: \(findings.count)").font(.headline)
                ForEach(Array(findings.prefix(20).enumerated()), id: \.offset) { _, finding in
                    HStack(alignment: .firstTextBaseline) {
                        Image(systemName: finding.severity.symbol)
                            .foregroundStyle(finding.severity.color)
                            .accessibilityHidden(true)
                        Text(finding.message)
                        if let match = finding.match { Text("“\(match)”").foregroundStyle(.secondary) }
                        Spacer()
                        Text("Line \(finding.line)").foregroundStyle(.secondary).font(.caption)
                    }
                    .accessibilityElement(children: .combine)
                }
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Findings in the sample")
        }
    }

    private var yamlSection: some View {
        Section("YAML") {
            ScrollView {
                Text(draft.yaml)
                    .font(.body.monospaced())
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(minHeight: 80, maxHeight: 180)
            .accessibilityLabel("YAML of the rule")
            HStack {
                Text("The form writes this file. To change what the form does not offer, edit the file in a text editor.")
                    .font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("Edit in Text Editor") { if let file = editing.rule?.file { RuleFiles.openInTextEditor(file) } }
                    .disabled(editing.rule == nil)
                    .help(editing.rule == nil ? String(localized: "Save the rule first.") : String(localized: "Open the rule’s file in your default text editor."))
            }
        }
    }

    private var buttons: some View {
        HStack {
            Button("Help") { ChecksHelp.open() }
            Spacer()
            Button("Cancel", role: .cancel) { dismiss() }
                .keyboardShortcut(.cancelAction)
            Button("Save") {
                do {
                    try save(draft)
                    dismiss()
                } catch {
                    failure = error.localizedDescription
                }
            }
            .keyboardShortcut(.defaultAction)
            .disabled(!draft.problems.isEmpty)
        }
    }

    // MARK: Helpers

    /// "word: other word" per line. A line without a colon is left out.
    static func pairs(_ text: String) -> [ValeRuleDraft.Pair] {
        text.components(separatedBy: .newlines).compactMap { line in
            guard let colon = line.firstIndex(of: ":") else { return nil }
            let from = line[..<colon].trimmingCharacters(in: .whitespaces)
            let to = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            return from.isEmpty || to.isEmpty ? nil : ValeRuleDraft.Pair(from: from, to: to)
        }
    }

    /// A first sample with the words of the rule.
    static func sample(for draft: ValeRuleDraft) -> String {
        if let word = draft.words.first, draft.kind == .existence { return String(localized: "Write a sentence with \(word) here.") }
        if let pair = draft.pairs.first { return String(localized: "Write a sentence with \(pair.from) here.") }
        return String(localized: "# A heading for the sample\n\nWrite a few sentences here to see what the rule finds.")
    }
}

enum RuleFiles {
    /// Opens a rule's file in the user's text editor: the app for YAML
    /// files, or else the app for plain text. This opens another app on
    /// the user's click.
    static func openInTextEditor(_ url: URL) {
        let workspace = NSWorkspace.shared
        let editor = workspace.urlForApplication(toOpen: url) ?? workspace.urlForApplication(toOpen: .plainText)
        if let editor {
            workspace.open([url], withApplicationAt: editor, configuration: NSWorkspace.OpenConfiguration())
        } else {
            workspace.activateFileViewerSelecting([url])
        }
    }
}
