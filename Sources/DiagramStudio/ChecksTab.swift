import AppKit
import DiagramStudioCore
import SwiftUI
import UniformTypeIdentifiers

/// Settings > Checks: the sources of findings and their settings. The
/// sidebar lists the built-in style, the user's Vale styles and the checker
/// scripts, each with a switch. A style shows its rules, each with a switch
/// and a severity. The switches and severities belong to the profile that
/// the profile menu picks; built-in profiles are read-only. New Style and
/// New Rule make a user style and its rules with the rule form
/// (RuleEditor.swift); built-in rules can be duplicated into a user style.
/// The bar at the top also turns Check Document on and off, imports and
/// exports styles and profiles and opens the Help page. Other parts of the
/// app open the tab with a selection through `SettingsNavigation`. See
/// ChecksLibrary.swift.
struct ChecksTab: View {
    /// Opens Get Styles, or closes it with false under "show".
    static let getStylesNotification = Notification.Name("DiagramStudioChecksTabGetStyles")
    /// Opens New Rule in the user's style under "style", or closes the
    /// rule form with false under "show".
    static let ruleFormNotification = Notification.Name("DiagramStudioChecksTabRuleForm")

    /// A row of the sidebar.
    enum Source: Hashable {
        case style(String)
        case script(URL)
    }

    @ObservedObject private var checks = ChecksLibrary.shared
    @ObservedObject private var scripts = ScriptLibrary.shared
    @ObservedObject private var navigation = SettingsNavigation.shared
    @State private var selection: Source? = .style(BuiltInVale.styleName)
    /// The selected rule in the table of the selected style, by `Style.Rule`.
    @State private var selectedRule: ValeRule.ID?
    @State private var problem: String?
    /// The rule that the rule editor shows.
    @State private var editing: RuleEditing?
    /// The name that a sheet asks for: of a new style or a profile.
    @State private var naming: NameRequest?
    @State private var gettingStyles = false
    /// The width of the sidebar when the tab opens; the split view keeps
    /// it after that.
    @State private var sidebarWidth = ChecksSidebarWidth.stored()
    /// The size of the tab, which the sheets stay within.
    @State private var tabSize = CGSize.zero

    var body: some View {
        VStack(spacing: 0) {
            topBar
            Divider()
            // A split view, so the sidebar can be made wider for long
            // names. The detail keeps room for the rule table.
            HSplitView {
                sidebar
                    .frame(minWidth: ChecksSidebarWidth.minimum, idealWidth: sidebarWidth, maxWidth: ChecksSidebarWidth.maximum)
                    .background(SidebarPane(width: sidebarWidth) { ChecksSidebarWidth.store($0) })
                VStack(spacing: 0) {
                    if !checks.checkDocument { offNotice }
                    if !checks.canEdit { builtInProfileNotice }
                    detail
                }
                .frame(minWidth: ChecksSidebarWidth.detailMinimum, maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        // The window can be resized on this tab; see SettingsWindowSize.
        .frame(minWidth: SettingsWindowSize.checksMinimum.width, idealWidth: SettingsWindowSize.checksDefault.width, maxWidth: .infinity,
               minHeight: SettingsWindowSize.checksMinimum.height, idealHeight: SettingsWindowSize.checksDefault.height, maxHeight: .infinity)
        .onGeometryChange(for: CGSize.self) { $0.size } action: { tabSize = $0 }
        .sheet(item: $editing) { editing in
            RuleEditor(editing: editing) { draft in
                try checks.saveRule(draft, in: editing.style, replacing: editing.rule?.name)
            }
            .sheetSize(RuleEditor.idealSize, within: tabSize)
        }
        .sheet(item: $naming) { request in
            NameSheet(request: request)
        }
        .sheet(isPresented: $gettingStyles) {
            GetStylesSheet(store: ValePackageStore.shared, checks: checks) { selection = .style($0) }
                .sheetSize(GetStylesSheet.idealSize, within: tabSize)
        }
        .onReceive(NotificationCenter.default.publisher(for: Self.getStylesNotification)) { notification in
            gettingStyles = notification.userInfo?["show"] as? Bool ?? true
        }
        .onReceive(NotificationCenter.default.publisher(for: Self.ruleFormNotification)) { notification in
            if notification.userInfo?["show"] as? Bool == false {
                editing = nil
            } else if let name = notification.userInfo?["style"] as? String, let style = checks.userStyles.first(where: { $0.name == name }) {
                newRule(in: style)
            }
        }
        .alert("The checks could not change", isPresented: Binding(get: { problem != nil }, set: { if !$0 { problem = nil } })) {
            Button("OK") { problem = nil }
        } message: {
            Text(problem ?? "")
        }
        .onAppear {
            checks.reload()
            scripts.reload()
            takeRequest()
        }
        .onChange(of: navigation.checksRequest) { takeRequest() }
        .onChange(of: selection) { old, new in
            // A rule stays selected only in its own style.
            if case .style(let name) = new, selectedRule?.hasPrefix(name + ".") == true { return }
            if old != new { selectedRule = nil }
        }
    }

    /// Shows what another part of the app asked for: a style, a script or a rule.
    private func takeRequest() {
        guard let request = navigation.takeChecksRequest() else { return }
        selection = request.source
        selectedRule = request.rule
    }

    // MARK: Top bar

    /// Check Document, the profile, and the commands for styles and Help.
    private var topBar: some View {
        HStack(spacing: 12) {
            Toggle("Check Document", isOn: Binding(get: { checks.checkDocument }, set: { checks.setCheckDocument($0) }))
                .toggleStyle(.switch)
                .help("Check the text of documents as you type. The same as Edit > Writing Checks > Check Document.")
            profileMenu
                .fixedSize()
            Spacer()
            Button("Get Styles\u{2026}") { gettingStyles = true }
                .help("Download Vale styles that others publish, such as Microsoft, Google and Red Hat.")
            Button("Import\u{2026}") { importStyle() }
                .help("Add a Vale style from a folder or a zip file.")
            Button("Export\u{2026}") { export() }
                .help("Save your styles and settings as a zip file.")
            HelpLink { ChecksHelp.open() }
                .help("Open the Help page about checks.")
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }

    // MARK: Sidebar

    private var sidebar: some View {
        List(selection: $selection) {
            Section("Built-in") {
                if let style = checks.builtInStyle {
                    SourceRow(title: ChecksText.builtInTitle, subtitle: ChecksText.details(of: style, settings: checks.settings),
                              isOn: Binding(get: { checks.settings.isEnabled(style) }, set: { checks.setEnabled(style, $0) }), isEditable: checks.canEdit)
                        .tag(Source.style(style.name))
                }
            }
            Section("Vale Styles") {
                ForEach(checks.userStyles) { style in
                    SourceRow(title: style.name, subtitle: ChecksText.details(of: style, settings: checks.settings),
                              isOn: Binding(get: { checks.settings.isEnabled(style) }, set: { checks.setEnabled(style, $0) }), isEditable: checks.canEdit)
                        .tag(Source.style(style.name))
                        .contextMenu {
                            Button("New Rule\u{2026}") { newRule(in: style) }
                            Divider()
                            Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([style.folder]) }
                            Button("Move to Trash") { remove(style) }
                        }
                }
                if checks.userStyles.isEmpty {
                    Text("Make a new style or import a Vale style to add it here.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
            }
            Section("Checker Scripts") {
                ForEach(scripts.allCheckers) { script in
                    SourceRow(title: script.name, subtitle: String(localized: "Script"),
                              isOn: Binding(get: { scripts.isEnabled(script) }, set: { scripts.setEnabled(script, $0) }))
                        .tag(Source.script(script.url))
                        .contextMenu {
                            Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([script.url]) }
                        }
                }
                if scripts.allCheckers.isEmpty {
                    Text("New Script makes a checker script from a template.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .listStyle(.sidebar)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            HStack(spacing: 8) {
                Menu {
                    Button("New Style\u{2026}") { newStyle() }
                    Button("New Rule\u{2026}") { if let style = selectedUserStyle { newRule(in: style) } }
                        .disabled(selectedUserStyle == nil)
                    Divider()
                    Button("New Script") { newScript() }
                    Button("Get Styles\u{2026}") { gettingStyles = true }
                    Button("Import Style\u{2026}") { importStyle() }
                    Divider()
                    Button("Open Checkers Folder") { scripts.openCheckersFolder() }
                } label: {
                    Label("Add", systemImage: "plus")
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .help("Add a style, a rule, a checker script or a Vale style from a file.")
                Button("Remove", systemImage: "minus") {
                    if let style = selectedUserStyle { remove(style) }
                }
                .labelStyle(.iconOnly)
                .buttonStyle(.borderless)
                .disabled(selectedUserStyle == nil)
                .help("Move the selected style to the Trash.")
                Spacer()
            }
            .padding(8)
            .background(.bar)
        }
    }

    private var selectedUserStyle: ValeStyle? {
        guard case .style(let name) = selection else { return nil }
        return checks.userStyles.first { $0.name == name }
    }

    // MARK: Detail

    @ViewBuilder private var detail: some View {
        switch selection {
        case .style(let name):
            if let style = checks.allStyles.first(where: { $0.name == name }) {
                StyleDetail(style: style, checks: checks, actions: ruleActions, selectedRule: $selectedRule)
            } else {
                ContentUnavailableView("No Selection", systemImage: "checklist")
            }
        case .script(let url):
            if let script = scripts.allCheckers.first(where: { $0.url == url }) {
                ScriptDetail(script: script, scripts: scripts)
            } else {
                ContentUnavailableView("No Selection", systemImage: "checklist")
            }
        case nil:
            ContentUnavailableView("No Selection", systemImage: "checklist",
                                   description: Text("Select a style or a script in the sidebar."))
        }
    }

    private var offNotice: some View {
        HStack {
            Image(systemName: "info.circle")
                .accessibilityHidden(true)
            Text("Check Document is off, so no checks run.")
            Spacer()
            Button("Turn On") { checks.setCheckDocument(true) }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background(.quaternary.opacity(0.5))
    }

    /// A profile that comes with the app cannot change.
    private var builtInProfileNotice: some View {
        HStack {
            Image(systemName: "lock")
                .accessibilityHidden(true)
            Text("The profile \(checks.editedProfile.name) comes with Diagram Studio and cannot change. Duplicate it to change its settings.")
                .fixedSize(horizontal: false, vertical: true)
            Spacer()
            Button("Duplicate") { duplicateProfile() }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background(.quaternary.opacity(0.5))
        .accessibilityElement(children: .contain)
    }

    // MARK: Profiles

    /// The profile that the tab shows and changes, and the commands for
    /// profiles.
    private var profileMenu: some View {
        Menu {
            Picker("Profile", selection: $checks.editedProfileID) {
                ForEach(checks.profiles) { profile in
                    Text(profile.id == checks.defaultProfile.id ? String(localized: "\(profile.name) (Default)") : profile.name).tag(profile.id)
                }
            }
            .pickerStyle(.inline)
            Divider()
            Button("New Profile\u{2026}") {
                ask(String(localized: "New Profile"), initial: checks.unusedProfileName(String(localized: "Profile"))) { name in
                    try checks.newProfile(named: name)
                }
            }
            Button("Duplicate Profile") { duplicateProfile() }
            Button("Rename Profile\u{2026}") {
                let profile = checks.editedProfile
                ask(String(localized: "Rename Profile"), initial: profile.name) { name in try checks.rename(profile, to: name) }
            }
            .disabled(!checks.canEdit)
            Button("Use for All Documents") { checks.setDefault(checks.editedProfile) }
                .disabled(checks.editedProfile.id == checks.defaultProfile.id)
            Divider()
            Button("Delete Profile\u{2026}") { deleteProfile() }
                .disabled(!checks.canEdit)
        } label: {
            Label(String(localized: "Profile: \(checks.editedProfile.name)"), systemImage: "slider.horizontal.3")
                .labelStyle(.titleAndIcon)
        }
        .help("The profile that this tab shows. The default profile checks all documents, unless a document names another in its front matter with checks: and the profile’s name.")
        .accessibilityLabel(String(localized: "Profile: \(checks.editedProfile.name)"))
    }

    private func duplicateProfile() {
        do { _ = try checks.duplicate(checks.editedProfile) } catch { problem = error.localizedDescription }
    }

    private func deleteProfile() {
        let profile = checks.editedProfile
        let alert = NSAlert()
        alert.messageText = String(localized: "Delete the profile \(profile.name)?")
        alert.informativeText = String(localized: "Documents that name it in their front matter use the default profile instead.")
        alert.addButton(withTitle: String(localized: "Delete"))
        alert.addButton(withTitle: String(localized: "Cancel"))
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        checks.delete(profile)
    }

    private func ask(_ title: String, message: String = "", initial: String = "", commit: @escaping (String) throws -> Void) {
        naming = NameRequest(title: title, message: message, initial: initial, commit: commit)
    }

    // MARK: Styles and rules

    private var ruleActions: StyleDetail.Actions {
        StyleDetail.Actions(
            newRule: { newRule(in: $0) },
            edit: { edit($0) },
            duplicate: { rule, style in
                if let style { duplicate(rule, into: style) } else {
                    ask(String(localized: "New Style"), message: String(localized: "The copy of \(rule.name) goes into a new style of yours.")) { name in
                        try checks.newStyle(named: name)
                        if let style = checks.userStyles.first(where: { $0.name == name }) { duplicate(rule, into: style) }
                    }
                }
            },
            delete: { delete($0) })
    }

    private func newStyle() {
        ask(String(localized: "New Style"), message: String(localized: "A style holds rules. Its name has only letters, digits, “-” and “_”.")) { name in
            try checks.newStyle(named: name)
            selection = .style(name)
        }
    }

    private func newRule(in style: ValeStyle) {
        selection = .style(style.name)
        editing = RuleEditing(style: style, rule: nil, draft: ValeRuleDraft())
    }

    /// Opens a user's rule in the form, or in a text editor when the form
    /// cannot read it.
    private func edit(_ rule: ValeRule) {
        guard let style = checks.userStyles.first(where: { $0.name == rule.style }) else { return }
        if let text = try? String(contentsOf: rule.file, encoding: .utf8), let draft = ValeRuleDraft.read(text, name: rule.name) {
            editing = RuleEditing(style: style, rule: rule, draft: draft)
        } else {
            RuleFiles.openInTextEditor(rule.file)
        }
    }

    private func duplicate(_ rule: ValeRule, into style: ValeStyle) {
        do {
            try checks.duplicate(rule, into: style)
            selection = .style(style.name)
        } catch {
            problem = error.localizedDescription
        }
    }

    private func delete(_ rule: ValeRule) {
        let alert = NSAlert()
        alert.messageText = String(localized: "Move the rule \(rule.name) to the Trash?")
        alert.informativeText = String(localized: "Its settings go too. You can put the file back from the Trash.")
        alert.addButton(withTitle: String(localized: "Move to Trash"))
        alert.addButton(withTitle: String(localized: "Cancel"))
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        do { try checks.deleteRule(rule) } catch { problem = error.localizedDescription }
    }

    // MARK: Actions

    private func newScript() {
        do {
            let url = try checks.newScript()
            selection = .script(url)
            NSWorkspace.shared.activateFileViewerSelecting([url])
        } catch {
            problem = error.localizedDescription
        }
    }

    private func importStyle() {
        let panel = NSOpenPanel()
        panel.title = String(localized: "Import a Vale Style")
        panel.message = String(localized: "Choose a style folder or a zip file. Diagram Studio copies the rules and does not run anything in them.")
        panel.prompt = String(localized: "Import")
        panel.canChooseDirectories = true
        panel.canChooseFiles = true
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [.zip, .folder]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let names = try checks.importStyles(from: url) { existing in
                let alert = NSAlert()
                alert.messageText = String(localized: "Replace \(ListFormatter.localizedString(byJoining: existing))?")
                alert.informativeText = String(localized: "You already have a style of this name. Its rules and settings are replaced.")
                alert.addButton(withTitle: String(localized: "Replace"))
                alert.addButton(withTitle: String(localized: "Cancel"))
                return alert.runModal() == .alertFirstButtonReturn
            }
            if let first = names.first { selection = .style(first) }
        } catch {
            problem = error.localizedDescription
        }
    }

    private func export() {
        let panel = NSSavePanel()
        panel.title = String(localized: "Export Checks")
        panel.nameFieldStringValue = String(localized: "Checks.zip")
        panel.allowedContentTypes = [.zip]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try checks.exportArchive().write(to: url, options: .atomic)
        } catch {
            problem = error.localizedDescription
        }
    }

    private func remove(_ style: ValeStyle) {
        let alert = NSAlert()
        alert.messageText = String(localized: "Move the style \(style.name) to the Trash?")
        alert.informativeText = String(localized: "Its settings go too. You can put the folder back from the Trash and import it again.")
        alert.addButton(withTitle: String(localized: "Move to Trash"))
        alert.addButton(withTitle: String(localized: "Cancel"))
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        do {
            try checks.remove(style)
            if selection == .style(style.name) { selection = .style(BuiltInVale.styleName) }
        } catch {
            problem = error.localizedDescription
        }
    }
}

/// Opens the Help book's page about checks.
enum ChecksHelp {
    static let anchor = "checks"

    static func open() {
        let book = Bundle.main.object(forInfoDictionaryKey: "CFBundleHelpBookName") as? String
        NSHelpManager.shared.openHelpAnchor(anchor, inBook: book)
    }
}

/// The texts that the tab and the debug server share.
enum ChecksText {
    static var builtInTitle: String { String(localized: "Plain Language") }

    static func languages(_ codes: [String]) -> String {
        guard !codes.isEmpty else { return String(localized: "All languages") }
        return ListFormatter.localizedString(byJoining: codes.map { ValeLanguage(rawValue: $0)?.title ?? Locale.current.localizedString(forLanguageCode: $0) ?? $0 })
    }

    /// The short codes of languages, such as "EN, NL", for a narrow column.
    static func languageCodes(_ codes: [String]) -> String {
        guard !codes.isEmpty else { return String(localized: "All") }
        return codes.map { $0.uppercased() }.joined(separator: ", ")
    }

    /// The languages, the number of rules and the version of a style.
    static func details(of style: ValeStyle, settings: ChecksSettings) -> String {
        var parts = [languages(settings.languages(of: style)), String(localized: "\(style.rules.count) rules")]
        if style.isBuiltIn {
            parts.append(String(localized: "Vale \(BuiltInVale.version)"))
        } else if let version = style.version {
            parts.append(String(localized: "version \(version)"))
        }
        return parts.joined(separator: " \u{00B7} ")
    }
}

/// The size of a sheet on the Checks tab: its ideal size, but no larger
/// than the tab with a margin, so that the sheet stays inside a small
/// window. Its content then scrolls.
enum SheetSize {
    static let margin = CGSize(width: 40, height: 20)

    static func fitting(_ ideal: CGSize, within room: CGSize) -> CGSize {
        guard room.width > 0, room.height > 0 else { return ideal }
        return CGSize(width: min(ideal.width, room.width - margin.width), height: min(ideal.height, room.height - margin.height))
    }
}

extension View {
    /// The ideal size of a sheet that stays within `room`; see SheetSize.
    /// The sheet's own frame sets its smallest size.
    func sheetSize(_ ideal: CGSize, within room: CGSize) -> some View {
        let size = SheetSize.fitting(ideal, within: room)
        return frame(idealWidth: size.width, idealHeight: size.height)
    }
}

/// The width of the sidebar of the Checks tab: its limits, and the width
/// that the user gave it last.
enum ChecksSidebarWidth {
    static let key = "checksSidebarWidth"
    static let minimum: CGFloat = 180
    static let maximum: CGFloat = 360
    static let standard: CGFloat = 210
    /// The room that the rule table needs without scrolling sideways. With
    /// the standard sidebar it fits the smallest window.
    static let detailMinimum = RuleTableLayout.minimumWidth

    /// The stored width, within the limits, or the standard width.
    static func stored(in defaults: UserDefaults = .standard) -> CGFloat {
        let width = defaults.double(forKey: key)
        guard width.isFinite, width > 0 else { return standard }
        return min(max(width, minimum), maximum)
    }

    static func store(_ width: CGFloat, in defaults: UserDefaults = .standard) {
        guard width.isFinite, width >= minimum, width <= maximum else { return }
        defaults.set(Double(width), forKey: key)
    }
}

/// Sets up the pane of a SwiftUI split view that holds this view as a
/// sidebar: it starts at `width`, keeps its width when the window resizes,
/// so the other panes get the extra room, and reports the width that the
/// user drags it to. SwiftUI's HSplitView starts a pane at its smallest
/// width and has no settings for the rest.
struct SidebarPane: NSViewRepresentable {
    let width: CGFloat
    let resized: (CGFloat) -> Void

    func makeNSView(context: Context) -> PaneView { PaneView(width: width, resized: resized) }
    func updateNSView(_ view: PaneView, context: Context) {}

    final class PaneView: NSView {
        private let width: CGFloat
        private let resized: (CGFloat) -> Void
        private var observer: NSObjectProtocol?

        init(width: CGFloat, resized: @escaping (CGFloat) -> Void) {
            self.width = width
            self.resized = resized
            super.init(frame: .zero)
        }

        required init?(coder: NSCoder) { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let observer { NotificationCenter.default.removeObserver(observer) }
            observer = nil
            guard window != nil else { return }
            // The split view lays out its panes after this view enters the window.
            DispatchQueue.main.async { [weak self] in self?.setUp() }
        }

        private func setUp() {
            var pane: NSView = self
            while let parent = pane.superview, !(parent is NSSplitView) { pane = parent }
            guard let split = pane.superview as? NSSplitView, let index = split.arrangedSubviews.firstIndex(where: { $0 === pane }) else { return }
            // SwiftUI's split view has a controller, which owns the priorities.
            let items = (split.delegate as? NSSplitViewController)?.splitViewItems ?? []
            for (item, view) in zip(items, split.arrangedSubviews) {
                item.holdingPriority = view === pane ? .defaultLow + 10 : .defaultLow
            }
            if index == 0 { split.setPosition(width, ofDividerAt: 0) }
            // A drag of a divider names it in the notification; a window resize does not.
            observer = NotificationCenter.default.addObserver(forName: NSSplitView.didResizeSubviewsNotification, object: split, queue: .main) { [weak self, weak pane] notification in
                MainActor.assumeIsolated {
                    guard notification.userInfo?["NSSplitViewDividerIndex"] != nil, let pane else { return }
                    self?.resized(pane.frame.width)
                }
            }
        }

        deinit {
            if let observer { NotificationCenter.default.removeObserver(observer) }
        }
    }
}

/// The widths of the columns of the rule table. The table fits the detail
/// at its smallest width without scrolling sideways. A SwiftUI table starts
/// each column at its ideal width and only then fits them to the table, so
/// the flexible columns start at their smallest width. On, Severity,
/// Language and Link have a fixed width; Rule and Example take the extra
/// room of a wider window, and Rule all of it once Example is at its
/// largest.
enum RuleTableLayout {
    static let on: CGFloat = 28
    static let ruleMinimum: CGFloat = 116
    /// A small pop-up menu fits "Suggestion".
    static let severity: CGFloat = 92
    /// Fits the header, and short codes such as "EN, NL".
    static let language: CGFloat = 68
    static let exampleMinimum: CGFloat = 76
    static let exampleMaximum: CGFloat = 260
    static let link: CGFloat = 34
    /// The table's insets and the spaces between its six columns, as
    /// measured on macOS 26.
    static let spacing: CGFloat = 117
    /// A vertical scroll bar that takes room, when scroll bars always show.
    static let scrollBar: CGFloat = 15

    static var minimumWidth: CGFloat {
        on + ruleMinimum + severity + language + exampleMinimum + link + spacing + scrollBar
    }
}

/// A row of the sidebar: a title and details, with a switch.
private struct SourceRow: View {
    let title: String
    let subtitle: String
    @Binding var isOn: Bool
    /// False in a profile that comes with the app.
    var isEditable = true

    var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Toggle(title, isOn: $isOn)
                .toggleStyle(.switch)
                .controlSize(.mini)
                .labelsHidden()
                .disabled(!isEditable)
        }
        .accessibilityElement(children: .combine)
    }
}

/// A name that a sheet asks for, with what to do with it. The action
/// throws when the name cannot be used; the sheet shows why and stays.
struct NameRequest: Identifiable {
    let id = UUID()
    var title: String
    var message: String = ""
    var initial: String = ""
    var commit: (String) throws -> Void
}

/// Asks for a name: of a new style or a profile.
struct NameSheet: View {
    let request: NameRequest
    @State private var name = ""
    @State private var failure: String?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(request.title).font(.headline)
            if !request.message.isEmpty {
                Text(request.message)
                    .fixedSize(horizontal: false, vertical: true)
            }
            TextField("Name", text: $name)
                .textFieldStyle(.roundedBorder)
                .onSubmit(commit)
            if let failure {
                Label(failure, systemImage: "exclamationmark.circle")
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("OK", action: commit)
                    .keyboardShortcut(.defaultAction)
                    .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(20)
        .frame(width: 380)
        .onAppear { name = request.initial }
    }

    private func commit() {
        do {
            try request.commit(name)
            dismiss()
        } catch {
            failure = error.localizedDescription
        }
    }
}

/// A style: its details and a table of its rules. A user's rules can be
/// edited and deleted; any rule can be duplicated into a user's style.
private struct StyleDetail: View {
    struct Actions {
        var newRule: (ValeStyle) -> Void
        var edit: (ValeRule) -> Void
        /// Into a user's style, or into a new style when nil.
        var duplicate: (ValeRule, ValeStyle?) -> Void
        var delete: (ValeRule) -> Void
    }

    let style: ValeStyle
    @ObservedObject var checks: ChecksLibrary
    let actions: Actions
    @Binding var selectedRule: ValeRule.ID?

    /// Whether the switches and severities can change: in a user's profile, with the style on.
    private var canChange: Bool { checks.canEdit && checks.settings.isEnabled(style) }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
                .padding(16)
            Divider()
            // See RuleTableLayout.
            Table(style.rules, selection: $selectedRule) {
                TableColumn("On") { rule in
                    Toggle(rule.name, isOn: Binding(get: { checks.settings.isEnabled(rule) }, set: { checks.setEnabled(rule, $0) }))
                        .labelsHidden()
                        .disabled(!canChange)
                }
                .width(RuleTableLayout.on)
                TableColumn("Rule") { rule in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(rule.name)
                            .bold()
                        if !rule.summary.isEmpty {
                            Text(rule.summary)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(2)
                        }
                    }
                    .help(rule.summary)
                }
                .width(min: RuleTableLayout.ruleMinimum, ideal: RuleTableLayout.ruleMinimum)
                TableColumn("Severity") { rule in
                    Picker(rule.name, selection: Binding(get: { checks.settings.level(of: rule) }, set: { checks.setLevel($0, of: rule) })) {
                        ForEach(ValeLevel.allCases) { level in Text(level.title).tag(level) }
                    }
                    .labelsHidden()
                    .controlSize(.small)
                    .disabled(!canChange || !checks.settings.isEnabled(rule))
                }
                .width(RuleTableLayout.severity)
                TableColumn("Language") { rule in
                    Text(ChecksText.languageCodes(rule.languages))
                        .foregroundStyle(.secondary)
                        .help(ChecksText.languages(rule.languages))
                        .accessibilityLabel(ChecksText.languages(rule.languages))
                }
                .width(RuleTableLayout.language)
                TableColumn("Example") { rule in
                    Text(rule.example)
                        .lineLimit(2)
                        .help(rule.example)
                }
                .width(min: RuleTableLayout.exampleMinimum, ideal: RuleTableLayout.exampleMinimum, max: RuleTableLayout.exampleMaximum)
                TableColumn("Link") { rule in
                    if let link = rule.link {
                        Link(destination: link) {
                            Image(systemName: "info.circle")
                                .accessibilityLabel(Text("About \(rule.name)"))
                        }
                        .help(link.absoluteString)
                    }
                }
                .width(RuleTableLayout.link)
            }
            .contextMenu(forSelectionType: ValeRule.ID.self) { ids in
                if let rule = style.rules.first(where: { ids.contains($0.id) }) { menu(for: rule) }
            } primaryAction: { ids in
                if !style.isBuiltIn, let rule = style.rules.first(where: { ids.contains($0.id) }) { actions.edit(rule) }
            }
        }
    }

    @ViewBuilder
    private func menu(for rule: ValeRule) -> some View {
        if !style.isBuiltIn {
            Button("Edit Rule\u{2026}") { actions.edit(rule) }
            Button("Edit in Text Editor") { RuleFiles.openInTextEditor(rule.file) }
        }
        Menu("Duplicate to Style") {
            ForEach(checks.userStyles) { target in
                Button(target.name) { actions.duplicate(rule, target) }
            }
            if !checks.userStyles.isEmpty { Divider() }
            Button("New Style\u{2026}") { actions.duplicate(rule, nil) }
        }
        Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([rule.file]) }
        if !style.isBuiltIn {
            Divider()
            Button("Move to Trash") { actions.delete(rule) }
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(style.isBuiltIn ? ChecksText.builtInTitle : style.name)
                .font(.title2)
            if style.isBuiltIn {
                Text("Rules for plain language in English and Dutch: long sentences, passive voice, em dashes, abbreviations without their full term and difficult words. Diagram Studio runs them with Vale \(BuiltInVale.version). A .vale.ini in the document's folder or a folder above it is used instead.")
                    .fixedSize(horizontal: false, vertical: true)
            } else if let summary = style.summary {
                Text(summary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let package = checks.packages.first(where: { $0.style == style.name }) {
                PackageNote(package: package)
            }
            if !style.skippedFiles.isEmpty {
                Label("Left out, because a rule name can have only letters, digits, “-” and “_”: \(style.skippedFiles.formatted(.list(type: .and)))",
                      systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 16) {
                if style.isBuiltIn {
                    Text(ChecksText.details(of: style, settings: checks.settings))
                        .foregroundStyle(.secondary)
                } else {
                    languageMenu
                        .disabled(!checks.canEdit)
                    Text(String(localized: "\(style.rules.count) rules") + (style.version.map { " \u{00B7} " + String(localized: "version \($0)") } ?? ""))
                        .foregroundStyle(.secondary)
                }
                Spacer()
                if !style.isBuiltIn {
                    Button("New Rule\u{2026}") { actions.newRule(style) }
                    Button("Edit Rule\u{2026}") {
                        if let rule = style.rules.first(where: { $0.id == selectedRule }) { actions.edit(rule) }
                    }
                    .disabled(selectedRule == nil)
                }
                if let homepage = style.homepage {
                    Link("Website", destination: homepage)
                }
                if style.isBuiltIn {
                    Button("Help") { ChecksHelp.open() }
                        .buttonStyle(.link)
                }
                Button(style.isBuiltIn ? "Show Rules in Finder" : "Show in Finder") {
                    NSWorkspace.shared.activateFileViewerSelecting([style.folder])
                }
                .buttonStyle(.link)
            }
        }
    }

    /// The languages that a user's style applies to.
    private var languageMenu: some View {
        let chosen = checks.settings.languages(of: style)
        return Menu {
            Toggle("All Languages", isOn: Binding(get: { chosen.isEmpty }, set: { if $0 { checks.setLanguages([], of: style) } }))
            Divider()
            ForEach(ValeLanguage.allCases, id: \.self) { language in
                Toggle(language.title, isOn: Binding(get: { chosen.contains(language.rawValue) }, set: { on in
                    var codes = chosen.filter { $0 != language.rawValue }
                    if on { codes.append(language.rawValue) }
                    checks.setLanguages(ValeLanguage.allCases.map(\.rawValue).filter(codes.contains), of: style)
                }))
            }
        } label: {
            Text("Languages: \(ChecksText.languages(chosen))")
        }
        .fixedSize()
        .help("The languages of the documents that this style checks.")
    }
}

/// Where a downloaded style came from.
private struct PackageNote: View {
    let package: InstalledPackage

    var body: some View {
        let date = package.installed.formatted(date: .abbreviated, time: .omitted)
        let version = package.version ?? String(localized: "unknown version")
        let licence = package.licence.map(LicenceName.title) ?? String(localized: "licence unknown")
        VStack(alignment: .leading, spacing: 2) {
            Text("Downloaded \(version) from \(package.source.title) on \(date). \(licence).")
                .textSelection(.enabled)
            if package.verified {
                Text("The download matched the SHA-256 checksum that GitHub publishes.")
            } else {
                Label("Installed without a checksum, so the download was not verified.", systemImage: "exclamationmark.shield")
            }
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .fixedSize(horizontal: false, vertical: true)
    }
}

/// A checker script: what its comment says, and where it is.
private struct ScriptDetail: View {
    let script: TextScript
    @ObservedObject var scripts: ScriptLibrary

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(script.name)
                .font(.title2)
            Toggle("Run this script on documents", isOn: Binding(get: { scripts.isEnabled(script) }, set: { scripts.setEnabled(script, $0) }))
            Text("A checker script reads the document and prints its findings. It runs with your rights, so turn on only scripts that you trust.")
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            let comment = Self.comment(of: script.url)
            if !comment.isEmpty {
                GroupBox {
                    ScrollView {
                        Text(comment)
                            .font(.system(.body, design: .monospaced))
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .frame(maxHeight: 260)
                }
            }
            HStack {
                Text(script.url.path)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .textSelection(.enabled)
                Spacer()
                Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([script.url]) }
                    .buttonStyle(.link)
            }
            Spacer()
        }
        .padding(16)
    }

    /// The comment at the top of a script, without the `#!` line.
    static func comment(of url: URL) -> String {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return "" }
        defer { try? handle.close() }
        let data = (try? handle.read(upToCount: 8192)) ?? Data()
        var lines: [String] = []
        for line in String(decoding: data, as: UTF8.self).split(separator: "\n", omittingEmptySubsequences: false) {
            if line.hasPrefix("#!") { continue }
            guard line.hasPrefix("#") || line.hasPrefix("//") || line.hasPrefix("--") else { break }
            var text = line.drop { $0 == "#" || $0 == "/" || $0 == "-" }
            if text.first == " " { text = text.dropFirst() }
            lines.append(String(text))
        }
        return lines.joined(separator: "\n").trimmingCharacters(in: .newlines)
    }
}
