import AppKit
import DiagramStudioCore
import SwiftUI
import UniformTypeIdentifiers

/// Scripts > Checks: the sources of findings and their settings. The sidebar
/// lists the built-in style, the user's Vale styles and the checker
/// scripts, each with a switch. A style shows its rules, each with a switch
/// and a severity. The toolbar turns Check Document on and off, imports and
/// exports styles and opens the Help page. See ChecksLibrary.swift.
struct ChecksWindow: View {
    static let id = "checks"
    /// Selects a row: a style by its name under "style", or a checker
    /// script by its path under "script".
    static let selectNotification = Notification.Name("DiagramStudioChecksWindowSelect")

    /// A row of the sidebar.
    enum Source: Hashable {
        case style(String)
        case script(URL)
    }

    @ObservedObject private var checks = ChecksLibrary.shared
    @ObservedObject private var scripts = ScriptLibrary.shared
    @State private var selection: Source? = .style(BuiltInVale.styleName)
    @State private var problem: String?


    var body: some View {
        NavigationSplitView {
            sidebar
                .navigationSplitViewColumnWidth(min: 220, ideal: 260, max: 360)
        } detail: {
            VStack(spacing: 0) {
                if !checks.checkDocument { offNotice }
                detail
            }
        }
        .toolbar {
            ToolbarItem(placement: .navigation) {
                Toggle("Check Document", isOn: Binding(get: { checks.checkDocument }, set: { checks.setCheckDocument($0) }))
                    .toggleStyle(.switch)
                    .help("Check the text of documents as you type. The same as Scripts > Check Document.")
            }
            ToolbarItemGroup(placement: .primaryAction) {
                Button("Import\u{2026}", systemImage: "square.and.arrow.down") { importStyle() }
                    .help("Add a Vale style from a folder or a zip file.")
                Button("Export\u{2026}", systemImage: "square.and.arrow.up") { export() }
                    .help("Save your styles and settings as a zip file.")
                Button("Help", systemImage: "questionmark.circle") { ChecksHelp.open() }
                    .help("Open the Help page about checks.")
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
        }
        .onReceive(NotificationCenter.default.publisher(for: Self.selectNotification)) { notification in
            if let style = notification.userInfo?["style"] as? String {
                selection = .style(style)
            } else if let path = notification.userInfo?["script"] as? String {
                selection = .script(URL(fileURLWithPath: path))
            }
        }
        .frame(minWidth: 760, minHeight: 420)
    }

    // MARK: Sidebar

    private var sidebar: some View {
        List(selection: $selection) {
            Section("Built-in") {
                if let style = checks.builtInStyle {
                    SourceRow(title: ChecksText.builtInTitle, subtitle: ChecksText.details(of: style, settings: checks.settings),
                              isOn: Binding(get: { checks.settings.isEnabled(style) }, set: { checks.setEnabled(style, $0) }))
                        .tag(Source.style(style.name))
                }
            }
            Section("Vale Styles") {
                ForEach(checks.userStyles) { style in
                    SourceRow(title: style.name, subtitle: ChecksText.details(of: style, settings: checks.settings),
                              isOn: Binding(get: { checks.settings.isEnabled(style) }, set: { checks.setEnabled(style, $0) }))
                        .tag(Source.style(style.name))
                        .contextMenu {
                            Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([style.folder]) }
                            Button("Move to Trash") { remove(style) }
                        }
                }
                if checks.userStyles.isEmpty {
                    Text("Import a Vale style to add it here.")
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
                    Button("New Script") { newScript() }
                    Button("Import Style\u{2026}") { importStyle() }
                    Divider()
                    Button("Open Checkers Folder") { scripts.openCheckersFolder() }
                } label: {
                    Label("Add", systemImage: "plus")
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .help("Add a checker script or a Vale style.")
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
                StyleDetail(style: style, checks: checks)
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

/// The texts that the window and the debug server share.
enum ChecksText {
    static var builtInTitle: String { String(localized: "Plain Language") }

    static func languages(_ codes: [String]) -> String {
        guard !codes.isEmpty else { return String(localized: "All languages") }
        return ListFormatter.localizedString(byJoining: codes.map { ValeLanguage(rawValue: $0)?.title ?? Locale.current.localizedString(forLanguageCode: $0) ?? $0 })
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

/// A row of the sidebar: a title and details, with a switch.
private struct SourceRow: View {
    let title: String
    let subtitle: String
    @Binding var isOn: Bool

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
        }
        .accessibilityElement(children: .combine)
    }
}

/// A style: its details and a table of its rules.
private struct StyleDetail: View {
    let style: ValeStyle
    @ObservedObject var checks: ChecksLibrary
    @State private var selectedRule: ValeRule.ID?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
                .padding(16)
            Divider()
            Table(style.rules, selection: $selectedRule) {
                TableColumn("On") { rule in
                    Toggle(rule.name, isOn: Binding(get: { checks.settings.isEnabled(rule) }, set: { checks.setEnabled(rule, $0) }))
                        .labelsHidden()
                }
                .width(32)
                TableColumn("Rule") { rule in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(rule.name)
                        if !rule.summary.isEmpty {
                            Text(rule.summary)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(2)
                        }
                    }
                    .help(rule.summary)
                }
                .width(min: 180, ideal: 260)
                TableColumn("Severity") { rule in
                    Picker(rule.name, selection: Binding(get: { checks.settings.level(of: rule) }, set: { checks.setLevel($0, of: rule) })) {
                        ForEach(ValeLevel.allCases) { level in Text(level.title).tag(level) }
                    }
                    .labelsHidden()
                    .disabled(!checks.settings.isEnabled(rule))
                }
                .width(min: 100, ideal: 110)
                TableColumn("Language") { rule in
                    Text(ChecksText.languages(rule.languages))
                        .foregroundStyle(.secondary)
                }
                .width(min: 70, ideal: 90)
                TableColumn("Example") { rule in
                    Text(rule.example)
                        .lineLimit(2)
                        .help(rule.example)
                }
                .width(min: 120, ideal: 220)
                TableColumn("Link") { rule in
                    if let link = rule.link {
                        Link(destination: link) {
                            Image(systemName: "info.circle")
                                .accessibilityLabel(Text("About \(rule.name)"))
                        }
                        .help(link.absoluteString)
                    }
                }
                .width(24)
            }
            .disabled(!checks.settings.isEnabled(style))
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
                    Text(String(localized: "\(style.rules.count) rules") + (style.version.map { " \u{00B7} " + String(localized: "version \($0)") } ?? ""))
                        .foregroundStyle(.secondary)
                }
                Spacer()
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
