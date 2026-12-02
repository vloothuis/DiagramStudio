import AppKit
import SwiftUI

/// What the app knows of a finding that the editor shows. See CheckerSession.
struct DeliveredFinding {
    var checkerID: String
    /// The checker's name, such as Vale.
    var checker: String
    var finding: CheckerFinding
    /// The key that Ignore Once and Ignore in This Document keep.
    var key: IgnoredFinding
}

/// A row of the findings panel.
struct PanelFinding: Identifiable, Equatable {
    /// The id that the editor's decoration has.
    var id: String
    var checker: String
    /// The Vale rule, such as `DiagramStudio.LongSentences`, or nil for a script.
    var rule: String?
    var severity: FindingSeverity
    var message: String
    /// The text that the editor underlines.
    var text: String
    /// The text that the checker reported, which a fix replaces.
    var match: String?
    /// The line in the Markdown when the checker ran.
    var line: Int
    /// The column in that line, from 1, in characters.
    var column: Int = 1
    var fixes: [String]

    /// The rule or, for a script, the checker.
    var source: String { rule ?? checker }

    /// The fixes as they replace this finding's text, with its capitals.
    var replacements: [String] { fixes.map { FindingFix.replacement($0, for: match ?? text) } }

    func matches(_ search: String) -> Bool {
        let search = search.trimmingCharacters(in: .whitespaces)
        guard !search.isEmpty else { return true }
        return [message, text, source].contains { $0.localizedCaseInsensitiveContains(search) }
    }

    /// What VoiceOver reads for the row.
    var accessibilityLabel: String {
        let words = text.isEmpty ? "" : String(localized: "Text: \(text).")
        return String(localized: "\(severity.title): \(message) \(words) Line \(line). \(source).")
    }
}

extension FindingSeverity {
    var title: String {
        switch self {
        case .error: String(localized: "Error")
        case .warning: String(localized: "Warning")
        case .note: String(localized: "Suggestion")
        }
    }

    /// A symbol with its own shape, so the severity does not depend on colour.
    var symbol: String {
        switch self {
        case .error: "xmark.octagon.fill"
        case .warning: "exclamationmark.triangle.fill"
        case .note: "lightbulb.fill"
        }
    }

    var color: Color {
        switch self {
        case .error: .red
        case .warning: .orange
        case .note: .blue
        }
    }

    var order: Int {
        switch self {
        case .error: 0
        case .warning: 1
        case .note: 2
        }
    }
}

/// Which configuration checks a document with Vale.
enum ChecksStatus: Equatable {
    enum Source: Equatable {
        case appDefault
        case frontMatter
        /// The front matter names a profile that does not exist.
        case unknown(String)
    }

    /// Vale has not run yet.
    case waiting
    /// Vale reads Markdown only.
    case notMarkdown
    case project(URL)
    case profile(String, name: String, source: Source)

    var text: String? {
        switch self {
        case .waiting: nil
        case .notMarkdown: String(localized: "Vale checks Markdown documents only. Checker scripts still run.")
        case .project(let url): String(localized: "Using project configuration at \((url.path as NSString).abbreviatingWithTildeInPath)")
        case .profile(_, let name, .appDefault): String(localized: "Profile: \(name), the default")
        case .profile(_, let name, .frontMatter): String(localized: "Profile: \(name), from the front matter")
        case .profile(_, let name, .unknown(let unknown)): String(localized: "No profile is named “\(unknown)”, so the default profile \(name) checks this document.")
        }
    }
}

/// The tabs of a Markdown document's inspector.
enum InspectorTab: String, CaseIterable, Identifiable {
    case diagram, findings, plan, review, comments

    var id: String { rawValue }

    var title: String {
        switch self {
        case .diagram: String(localized: "Diagram")
        case .findings: String(localized: "Findings")
        case .plan: String(localized: "Plan")
        case .review: String(localized: "Review")
        case .comments: String(localized: "Comments")
        }
    }

    var symbol: String {
        switch self {
        case .diagram: "point.3.connected.trianglepath.dotted"
        case .findings: DocumentToolbarItem.findings.symbol
        case .plan: "list.bullet.clipboard"
        case .review: "text.bubble"
        case .comments: "bubble.left"
        }
    }
}

/// How the findings panel groups its rows.
enum FindingsGrouping: String, CaseIterable, Identifiable {
    case rule, severity

    var id: String { rawValue }

    var title: String {
        switch self {
        case .rule: String(localized: "Rule")
        case .severity: String(localized: "Severity")
        }
    }
}

/// The findings of a document's checks in the inspector: grouped by rule
/// or by severity, with a filter and the count. A click or an arrow key
/// selects the finding in the editor, scrolls to it and marks it, while the
/// panel keeps the keyboard focus; Return or a double-click also moves the
/// keyboard focus there. See `CheckerSession.selectFinding`. The context
/// menu and VoiceOver's actions fix and ignore findings.
struct FindingsPanel: View {
    @ObservedObject var session: CheckerSession
    /// The window's assistant, for Explain with Assistant and Suggest Rewrites.
    var assistant: AssistantSession? = nil
    @ObservedObject private var checks = ChecksLibrary.shared
    @AppStorage("findingsGrouping") private var grouping = FindingsGrouping.rule
    @State private var search = ""
    @State private var failure: String?
    @Environment(\.openSettings) private var openSettings

    /// The list's identifier, by which `clicked` and the debug server find
    /// its table.
    static let listIdentifier = "FindingsList"

    /// Whether a table is the one of a findings panel's list. SwiftUI does
    /// not pass the list's identifier on to its table, so each row marks
    /// the table it is in; see `FindingsTableMarker`.
    static func isFindingsTable(_ table: NSTableView) -> Bool {
        FindingsTableMarker.tables.contains(table)
            || [table.accessibilityIdentifier(), table.enclosingScrollView?.accessibilityIdentifier(), table.identifier?.rawValue].contains(listIdentifier)
    }

    private static var clickMonitor: Any?

    /// Starts to watch the mouse downs of the app for `clicked`, once.
    static func watchClicks() {
        guard clickMonitor == nil else { return }
        clickMonitor = NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown) { event in
            MainActor.assumeIsolated { _ = clicked(event) }
            return event
        }
    }

    /// A click on the row that the list already selects changes no
    /// selection, so the list does not tell the session. Xcode's issue
    /// navigator reveals the issue again then, and so does this: when
    /// `event` is a plain click on the selected row of a findings panel,
    /// the session reveals its finding again. Arrow keys do not come here,
    /// so an arrow key at the first or last row still reveals nothing.
    /// The event monitor of `watchClicks` calls this, also for the
    /// debug server's click-finding. Returns true when it reveals the
    /// finding.
    static func clicked(_ event: NSEvent) -> Bool {
        guard event.type == .leftMouseDown, event.clickCount == 1,
              event.modifierFlags.isDisjoint(with: [.command, .shift, .control, .option]),
              let window = event.window, let root = window.contentView?.superview ?? window.contentView,
              var view = root.hitTest(event.locationInWindow) else { return false }
        // A click on the Fix button of the row fixes the finding instead.
        while !(view is NSTableView) {
            if view is NSControl { return false }
            guard let parent = view.superview else { return false }
            view = parent
        }
        guard let table = view as? NSTableView, isFindingsTable(table), table.numberOfSelectedRows == 1,
              table.row(at: table.convert(event.locationInWindow, from: nil)) == table.selectedRow,
              let session = CheckerSession.session(for: window), session.selectedFindingID != nil else { return false }
        session.revealSelectedFinding()
        return true
    }

    private var shown: [PanelFinding] { session.panelFindings.filter { $0.matches(search) } }

    struct Group: Identifiable, Equatable {
        var id: String
        var title: String
        var findings: [PanelFinding]
        /// The rule that Fix All fixes, or nil.
        var fixAllRule: String?
    }

    private var groups: [Group] { Self.groups(of: shown, by: grouping) }

    /// The sections of the list: by rule, in the order of the rules' names,
    /// or by severity, errors first. Each keeps its findings in text order.
    static func groups(of findings: [PanelFinding], by grouping: FindingsGrouping) -> [Group] {
        switch grouping {
        case .rule:
            var order: [String] = []
            var byRule: [String: [PanelFinding]] = [:]
            for finding in findings {
                if byRule[finding.source] == nil { order.append(finding.source) }
                byRule[finding.source, default: []].append(finding)
            }
            return order.sorted { $0.localizedStandardCompare($1) == .orderedAscending }.map { source in
                let list = byRule[source] ?? []
                let fixable = list.filter { $0.fixes.count == 1 }.count
                return Group(id: source, title: source, findings: list, fixAllRule: fixable > 1 ? list.first?.rule : nil)
            }
        case .severity:
            return [FindingSeverity.error, .warning, .note].compactMap { severity in
                let list = findings.filter { $0.severity == severity }
                return list.isEmpty ? nil : Group(id: severity.rawValue, title: severity.title, findings: list, fixAllRule: nil)
            }
        }
    }

    /// The findings in the order that the list shows them, which the arrow
    /// keys follow.
    static func order(of findings: [PanelFinding], by grouping: FindingsGrouping) -> [PanelFinding] {
        groups(of: findings, by: grouping).flatMap(\.findings)
    }

    /// The rows of the list's table: nil for a section header, else the
    /// finding's id. The debug server selects a row through the table.
    static func tableRows(of findings: [PanelFinding], by grouping: FindingsGrouping) -> [PanelFinding.ID?] {
        groups(of: findings, by: grouping).flatMap { [nil] + $0.findings.map(\.id) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            if let readability = session.readability {
                Divider()
                ReadabilitySection(summary: readability)
            }
            Divider()
            if !checks.checkDocument {
                ContentUnavailableView {
                    Label("Check Document Is Off", systemImage: "text.badge.checkmark")
                } description: {
                    Text("Turn it on to check documents with Vale and checker scripts.")
                } actions: {
                    Button("Turn On") { checks.setCheckDocument(true) }
                }
            } else if session.panelFindings.isEmpty {
                ContentUnavailableView("No Findings", systemImage: "checkmark.circle", description: Text("The checks found nothing in this document."))
            } else if shown.isEmpty {
                ContentUnavailableView.search(text: search)
            } else {
                list
            }
            footer
        }
        // The inspector passes its content's minimum height on to the
        // window, which then grew to the height of all the panel's parts
        // when the panel opened. The list shrinks to fit the window instead.
        .frame(minHeight: 0, maxHeight: .infinity, alignment: .top)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Findings")
        .alert("Findings", isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })) {
            Button("OK") { failure = nil }
        } message: { Text(failure ?? "") }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Findings: \(session.panelFindings.count)")
                    .font(.headline)
                Spacer()
                Picker("Group By", selection: $grouping) {
                    ForEach(FindingsGrouping.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.menu)
                .fixedSize()
                .help("Group the findings by rule or by severity")
                Button("Export Report\u{2026}", systemImage: "square.and.arrow.up") { FindingsReportExporter.run(session) }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.borderless)
                    .help("Save the findings and the readability summary as a Markdown or CSV file")
            }
            TextField("Filter", text: $search, prompt: Text("Filter"))
                .textFieldStyle(.roundedBorder)
                .accessibilityLabel("Filter findings")
            if let text = session.status.text {
                Label(text, systemImage: statusSymbol)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let failure = session.valeFailure {
                Label(String(localized: "Vale could not check the document: \(failure)"), systemImage: "exclamationmark.triangle")
                    .font(.caption)
                    .foregroundStyle(.red)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(12)
    }

    private var statusSymbol: String {
        switch session.status {
        case .project: "folder"
        case .profile(_, _, .unknown): "questionmark.circle"
        default: "slider.horizontal.3"
        }
    }

    @ViewBuilder
    private var footer: some View {
        let ignored = session.ignoredInDocument.count
        Divider()
        HStack {
            if ignored > 0 {
                Text("Ignored in this document: \(ignored)")
                    .font(.caption).foregroundStyle(.secondary)
                Button("Show Again") { session.clearIgnores() }
                    .controlSize(.small)
                    .help("Show the findings that Ignore in This Document hid")
            }
            Spacer()
            Button("Checks Settings\u{2026}") { SettingsNavigation.shared.showChecks { openSettings() } }
                .controlSize(.small)
                .help("Open the Checks tab of Settings")
        }
        .padding(.horizontal, 12).padding(.vertical, 6)
    }

    private var list: some View {
        // The session reveals each finding that the list selects.
        List(selection: session.panelSelection) {
            ForEach(groups) { group in
                Section {
                    ForEach(group.findings) { finding in
                        FindingRow(finding: finding, fix: { fix in perform { await session.fix(finding, with: fix) } })
                            .tag(finding.id)
                            .accessibilityActions { actions(for: finding) }
                    }
                } header: {
                    HStack {
                        HStack {
                            Text(group.title)
                            Text("\(group.findings.count)").foregroundStyle(.secondary)
                        }
                        .accessibilityElement(children: .combine)
                        .accessibilityAddTraits(.isHeader)
                        Spacer()
                        if let rule = group.fixAllRule {
                            Button("Fix All") { perform { await session.fixAll(rule: rule) > 0 } }
                                .buttonStyle(.borderless)
                                .controlSize(.small)
                                .help(String(localized: "Fix each finding of \(rule) as one step"))
                                .accessibilityLabel(String(localized: "Fix All for \(rule)"))
                        }
                    }
                    // The sidebar list leaves no room after a header's last view.
                    .padding(.trailing, 8)
                    .accessibilityElement(children: .contain)
                }
            }
        }
        .listStyle(.sidebar)
        .accessibilityIdentifier(Self.listIdentifier)
        // A click on the selected row reveals its finding again.
        .onAppear { Self.watchClicks() }
        .contextMenu(forSelectionType: PanelFinding.ID.self) { ids in
            if let id = ids.first, let finding = session.panelFindings.first(where: { $0.id == id }) { actions(for: finding) }
        } primaryAction: { ids in
            // A double-click or Return.
            if let id = ids.first { session.openFinding(id) }
        }
    }

    /// The commands for a finding, in its context menu and as VoiceOver actions.
    @ViewBuilder
    private func actions(for finding: PanelFinding) -> some View {
        ForEach(Array(finding.replacements.enumerated()), id: \.offset) { index, replacement in
            Button(replacement.isEmpty ? String(localized: "Fix: Remove “\(finding.text)”") : String(localized: "Fix: Replace with “\(replacement)”")) {
                perform { await session.fix(finding, with: finding.fixes[index]) }
            }
        }
        if let rule = finding.rule, session.panelFindings.filter({ $0.rule == rule && $0.fixes.count == 1 }).count > 1 {
            Button(String(localized: "Fix All for \(rule)")) { perform { await session.fixAll(rule: rule) > 0 } }
        }
        if !finding.fixes.isEmpty { Divider() }
        if let assistant, assistant.helpsWithFindings {
            Button("Explain with Assistant") { assistant.help(with: finding, rewrites: false) }
            Button("Suggest Rewrites") { assistant.help(with: finding, rewrites: true) }
            Divider()
        }
        Button("Ignore Once") { Task { await session.ignoreOnce(finding) } }
        Button("Ignore in This Document") { Task { await session.ignoreInDocument(finding) } }
        if let rule = finding.rule {
            Button(String(localized: "Turn Off \(rule)")) { session.turnOff(rule: rule) }
                .disabled(!session.canTurnOffRules)
            let word = finding.match ?? finding.text
            if ValeVocabulary.isValidWord(word) {
                Divider()
                Button(String(localized: "Add “\(word)” to Accepted Words")) { addToVocabulary(word, .accept) }
                    .help("Spelling checks and the rules of other styles accept the word. The built-in rules still flag it.")
                Button(String(localized: "Add “\(word)” to Rejected Words")) { addToVocabulary(word, .reject) }
            }
        }
        Divider()
        Button("Copy Message") {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(finding.message, forType: .string)
        }
    }

    /// Runs a fix; a fix that the editor refused says why.
    private func perform(_ action: @escaping @MainActor () async -> Bool) {
        Task {
            if !(await action()) {
                failure = String(localized: "The text changed since the check, so it was not fixed. The checks run again after a pause in typing.")
            }
        }
    }

    /// Adds a word to the app's vocabulary, or, after asking, to the
    /// vocabulary of the project configuration that checks the document.
    private func addToVocabulary(_ word: String, _ list: ValeVocabulary.List) {
        let (vocabulary, isProject) = session.vocabulary
        do {
            if isProject {
                guard let vocabulary else {
                    failure = String(localized: "The project configuration has no Vocab setting, so Diagram Studio cannot add words to it. Add a Vocab to the project’s .vale.ini, or remove the project configuration to use the app’s vocabulary.")
                    return
                }
                guard vocabulary.isWritable else {
                    failure = ValeVocabulary.Failure.notWritable(vocabulary.folder.path).localizedDescription
                    return
                }
                let alert = NSAlert()
                alert.messageText = list == .accept ? String(localized: "Add “\(word)” to the project’s accepted words?") : String(localized: "Add “\(word)” to the project’s rejected words?")
                alert.informativeText = String(localized: "Diagram Studio will change a file in the project: \((vocabulary.folder.appendingPathComponent(list.fileName).path as NSString).abbreviatingWithTildeInPath)")
                alert.addButton(withTitle: String(localized: "Add"))
                alert.addButton(withTitle: String(localized: "Cancel"))
                guard alert.runModal() == .alertFirstButtonReturn else { return }
                try vocabulary.add(word, to: list)
                CheckerSession.checkersChanged()
            } else {
                try checks.addToVocabulary(word, list: list)
            }
        } catch {
            failure = error.localizedDescription
        }
    }
}

/// An empty view in each row of the findings panel that remembers the
/// table it is in, so `FindingsPanel.clicked` can tell that table from
/// other lists, such as the outline.
private struct FindingsTableMarker: NSViewRepresentable {
    /// The tables of the findings panels; they go when they close.
    @MainActor static let tables = NSHashTable<NSTableView>.weakObjects()

    final class MarkerView: NSView {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            var view = superview
            while let current = view, !(current is NSTableView) { view = current.superview }
            if let table = view as? NSTableView { FindingsTableMarker.tables.add(table) }
        }

        // Clicks go to the row, as without the marker.
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }

    func makeNSView(context: Context) -> MarkerView { MarkerView() }
    func updateNSView(_ view: MarkerView, context: Context) {}
}

/// A row: the severity, the message, the text and the line, and Fix when
/// the rule gives one.
private struct FindingRow: View {
    let finding: PanelFinding
    let fix: (String) -> Void

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Image(systemName: finding.severity.symbol)
                .foregroundStyle(finding.severity.color)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(finding.message)
                    .lineLimit(3)
                HStack(spacing: 4) {
                    if !finding.text.isEmpty { Text("“\(finding.text)”").lineLimit(1).truncationMode(.middle) }
                    Text("Line \(finding.line)")
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
            Spacer(minLength: 4)
            fixButton
        }
        .padding(.vertical, 2)
        .background(FindingsTableMarker())
        .accessibilityElement(children: .combine)
        .accessibilityLabel(finding.accessibilityLabel)
        .help(finding.rule.map { "\(finding.message) (\($0))" } ?? finding.message)
    }

    @ViewBuilder
    private var fixButton: some View {
        let replacements = finding.replacements
        if replacements.count == 1 {
            Button("Fix") { fix(finding.fixes[0]) }
                .controlSize(.small)
                .help(replacements[0].isEmpty ? String(localized: "Remove “\(finding.text)”") : String(localized: "Replace with “\(replacements[0])”"))
        } else if replacements.count > 1 {
            Menu("Fix") {
                ForEach(Array(replacements.enumerated()), id: \.offset) { index, replacement in
                    Button(replacement.isEmpty ? String(localized: "Remove") : replacement) { fix(finding.fixes[index]) }
                }
            }
            .controlSize(.small)
            .fixedSize()
            .help("Choose a replacement")
        }
    }
}

/// The readability of the document: its reading level, sentence lengths,
/// passive voice and word count. Computed from the text that the checks
/// read; see Readability.swift.
struct ReadabilitySection: View {
    let summary: ReadabilitySummary
    @AppStorage("readabilityExpanded") private var expanded = true

    var body: some View {
        DisclosureGroup(isExpanded: $expanded) {
            VStack(alignment: .leading, spacing: 6) {
                if let score = summary.scoreText {
                    Text(score)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 8, verticalSpacing: 2) {
                    row("Words", String(summary.words))
                    row("Sentences", String(summary.sentences))
                    row("Average sentence", String(localized: "\(summary.averageSentenceLength.formatted(.number.precision(.fractionLength(1)))) words"))
                    row("Longest sentence", String(localized: "\(summary.longestSentence) words"))
                    if let passive = summary.passiveSentences, let share = summary.passiveShare {
                        row("Passive voice", String(localized: "\(passive) of \(summary.sentences) sentences (\(share.formatted(.percent.precision(.fractionLength(0)))))"))
                    }
                }
                .font(.caption)
                distribution
            }
            .padding(.top, 4)
        } label: {
            HStack {
                Text("Readability").font(.subheadline.weight(.semibold))
                if let level = summary.levelText {
                    Text(level)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            }
            .accessibilityElement(children: .combine)
        }
        .padding(.horizontal, 12).padding(.vertical, 8)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Readability")
    }

    private func row(_ label: LocalizedStringKey, _ value: String) -> some View {
        GridRow {
            Text(label).foregroundStyle(.secondary)
            Text(value)
        }
        .accessibilityElement(children: .combine)
    }

    /// A bar per range of sentence lengths, as long as its share.
    private var distribution: some View {
        let largest = max(1, summary.distribution.max() ?? 1)
        return VStack(alignment: .leading, spacing: 2) {
            Text("Sentence lengths")
                .font(.caption)
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            ForEach(Array(summary.distribution.enumerated()), id: \.offset) { index, count in
                HStack(spacing: 6) {
                    Text(Readability.bucketTitle(index))
                        .frame(width: 130, alignment: .leading)
                    GeometryReader { proxy in
                        RoundedRectangle(cornerRadius: 2)
                            .fill(index == summary.distribution.count - 1 ? Color.orange : Color.accentColor)
                            .frame(width: max(count > 0 ? 2 : 0, proxy.size.width * CGFloat(count) / CGFloat(largest)))
                    }
                    .frame(height: 8)
                    Text(String(count))
                        .monospacedDigit()
                        .frame(width: 28, alignment: .trailing)
                }
                .font(.caption2)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(String(localized: "Sentence lengths \(Readability.bucketTitle(index)): \(count) sentences"))
            }
        }
    }
}
