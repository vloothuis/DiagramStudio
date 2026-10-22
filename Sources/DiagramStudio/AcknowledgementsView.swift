import AppKit
import SwiftUI
import DiagramStudioCore

/// Diagram Studio > Acknowledgements: the third-party components with their
/// licences. The sidebar lists the groups of components that ship together,
/// such as Mermaid with the packages in its bundle, and can be searched. A
/// group shows a summary and each of its licence texts once; a component
/// shows its own licence.
struct AcknowledgementsView: View {
    static let windowID = "acknowledgements"
    /// The About panel links to this URL; see Credits.rtf.
    static let urlHost = "acknowledgements"

    /// A row of the sidebar.
    enum Item: Hashable {
        case group(String)
        case component(String)
    }

    @State private var catalog: ThirdPartyCatalog?
    @State private var loadError: String?
    @State private var selection: Item?
    @State private var query = ""
    @State private var expanded: Set<String> = []
    /// The row that is selected when the window opens; the first group
    /// when nil.
    private let initialSelection: Item?

    init(initialSelection: Item? = nil) {
        self.initialSelection = initialSelection
    }

    var body: some View {
        let shown = catalog?.filtered(query) ?? []
        NavigationSplitView {
            // The rows are flat, with a chevron on each group, because the
            // disclosure triangles of a SwiftUI outline have no name for
            // VoiceOver. The arrow keys open and close groups as in Finder.
            ScrollViewReader { list in
                List(selection: $selection) {
                    ForEach(shown, id: \.group.id) { entry in
                        let open = isOpen(entry.group.name)
                        GroupRow(group: entry.group, count: entry.group.components.count, isOpen: open) { setOpen(entry.group.name, !open) }
                            .id(Item.group(entry.group.name))
                        if open {
                            ForEach(entry.notices) { NoticeRow(notice: $0).id(Item.component($0.name)) }
                        }
                    }
                }
                .onKeyPress(.rightArrow) { openSelection(true) }
                .onKeyPress(.leftArrow) {
                    let result = openSelection(false)
                    // Left Arrow on a component selects its group, which may be far up.
                    if let selection { list.scrollTo(selection) }
                    return result
                }
            }
            .searchable(text: $query, placement: .sidebar, prompt: "Search")
            .navigationSplitViewColumnWidth(min: 220, ideal: 260, max: 380)
            .overlay {
                if shown.isEmpty && !query.isEmpty { ContentUnavailableView.search(text: query) }
            }
        } detail: {
            detail
        }
        .frame(minWidth: 680, minHeight: 420)
        .task {
            guard catalog == nil else { return }
            do {
                let catalog = try ThirdPartyNotices.catalog()
                self.catalog = catalog
                selection = initialSelection ?? catalog.groups.first.map { .group($0.name) }
                if case .component(let name) = selection, let group = catalog.notice(named: name)?.group { expanded.insert(group) }
            } catch {
                loadError = error.localizedDescription
            }
        }
    }

    @ViewBuilder private var detail: some View {
        if let catalog, case .group(let name) = selection, let group = catalog.groups.first(where: { $0.name == name }) {
            GroupDetail(group: group, catalog: catalog)
        } else if let catalog, case .component(let name) = selection, let notice = catalog.notice(named: name) {
            NoticeDetail(notice: notice) { selection = .group(notice.group) }
        } else if let loadError {
            ContentUnavailableView("Acknowledgements Unavailable", systemImage: "exclamationmark.triangle", description: Text(loadError))
        } else {
            ContentUnavailableView("No Selection", systemImage: "doc.text", description: Text("Select a component to see its license."))
        }
    }

    /// A search shows every group open, so the matches can be seen.
    private func isOpen(_ group: String) -> Bool {
        !query.trimmingCharacters(in: .whitespaces).isEmpty || expanded.contains(group)
    }

    private func setOpen(_ group: String, _ open: Bool) {
        if open { expanded.insert(group) } else { expanded.remove(group) }
    }

    /// Right Arrow opens the selected group. Left Arrow closes it, or on a
    /// component selects its group.
    private func openSelection(_ open: Bool) -> KeyPress.Result {
        switch selection {
        case .group(let name):
            guard isOpen(name) != open else { return .ignored }
            setOpen(name, open)
        case .component(let name):
            guard !open, let group = catalog?.notice(named: name)?.group else { return .ignored }
            selection = .group(group)
        case nil:
            return .ignored
        }
        return .handled
    }
}

private struct GroupRow: View {
    let group: ThirdPartyNoticeGroup
    let count: Int
    let isOpen: Bool
    let toggle: () -> Void

    var body: some View {
        HStack(spacing: 4) {
            // VoiceOver and the keyboard use the row's action and the arrow
            // keys instead, so the chevron is not a control of its own.
            Image(systemName: "chevron.right")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
                .rotationEffect(.degrees(isOpen ? 90 : 0))
                .frame(width: 14, height: 14)
                .contentShape(Rectangle())
                .onTapGesture(perform: toggle)
                .help(isOpen ? "Hide the components" : "Show the components")
                .accessibilityHidden(true)
            Text(group.name).fontWeight(.medium)
            Spacer()
            Text("\(count)").foregroundStyle(.secondary).monospacedDigit()
        }
        .tag(AcknowledgementsView.Item.group(group.name))
        .accessibilityElement(children: .combine)
        .accessibilityLabel(group.name)
        .accessibilityValue(isOpen ? "\(count) components, expanded" : "\(count) components, collapsed")
        .accessibilityAction(named: isOpen ? "Hide Components" : "Show Components", toggle)
    }
}

private struct NoticeRow: View {
    let notice: ThirdPartyNotice

    var body: some View {
        Text(notice.name)
            .lineLimit(1)
            .padding(.leading, 18)
            .tag(AcknowledgementsView.Item.component(notice.name))
            .accessibilityLabel(notice.name)
            .accessibilityValue(notice.license)
    }
}

private struct GroupDetail: View {
    let group: ThirdPartyNoticeGroup
    let catalog: ThirdPartyCatalog

    var body: some View {
        let version = catalog.version(of: group)
        VStack(alignment: .leading, spacing: 0) {
            DetailHeader(title: group.name, note: group.summary) {
                if !version.isEmpty { DetailRow(title: "Version", value: version) }
                DetailRow(title: "Licenses", value: catalog.licenses(of: group).joined(separator: ", "))
                DetailRow(title: "Components", value: "\(group.components.count)")
                if let url = group.projectURL { WebsiteRow(url: url) }
            }
            Divider()
            LicenseTextView(key: "group \(group.name)") { LicenseDocument.group(group, catalog: catalog) }
        }
    }
}

private struct NoticeDetail: View {
    let notice: ThirdPartyNotice
    let showGroup: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            DetailHeader(title: notice.name, note: notice.note) {
                if !notice.version.isEmpty { DetailRow(title: "Version", value: notice.version) }
                DetailRow(title: "License", value: notice.license)
                if !notice.usedIn.isEmpty { DetailRow(title: "Used For", value: notice.usedIn.joined(separator: ", ")) }
                if !notice.bundled { DetailRow(title: "Included", value: String(localized: "No, downloaded when needed")) }
                GridRow {
                    DetailLabel(title: "Part Of")
                    Button(notice.group, action: showGroup)
                        .buttonStyle(.link)
                        .help("Show \(notice.group)")
                        .accessibilityLabel("Part of \(notice.group)")
                        .accessibilityHint("Shows the group")
                }
                if let url = notice.projectURL { WebsiteRow(url: url) }
            }
            Divider()
            LicenseTextView(key: "component \(notice.name)") { LicenseDocument.component(notice) }
        }
    }
}

/// The top of the detail pane: the title, the facts and a note. It stays in
/// place while the licence text below it scrolls.
private struct DetailHeader<Rows: View>: View {
    let title: String
    let note: String?
    @ViewBuilder let rows: Rows

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title).font(.title2.weight(.semibold)).textSelection(.enabled)
                .accessibilityAddTraits(.isHeader)
            Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 10, verticalSpacing: 4) {
                rows
            }
            if let note, !note.isEmpty {
                Text(note).font(.callout).foregroundStyle(.secondary).textSelection(.enabled)
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 16)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct DetailRow: View {
    let title: LocalizedStringKey
    let value: String

    var body: some View {
        GridRow {
            DetailLabel(title: title)
            Text(value).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                // VoiceOver reads each row as one item, such as "Version, 3.2.2".
                .accessibilityLabel(title)
                .accessibilityValue(value)
        }
    }
}

private struct WebsiteRow: View {
    let url: URL

    var body: some View {
        GridRow {
            DetailLabel(title: "Website")
            Link(url.absoluteString, destination: url)
                .lineLimit(1).truncationMode(.middle)
                .help("Open \(url.absoluteString) in your browser")
                .accessibilityLabel("Website")
                .accessibilityValue(url.absoluteString)
        }
    }
}

private struct DetailLabel: View {
    let title: LocalizedStringKey

    var body: some View {
        Text(title).foregroundStyle(.secondary).gridColumnAlignment(.trailing)
            .accessibilityHidden(true)
    }
}

/// The licence text in a text view, which lays out only what is visible, so
/// long texts scroll smoothly. The text can be selected and copied, not edited.
private struct LicenseTextView: NSViewRepresentable {
    /// What the view shows; it builds the text again only when this changes.
    let key: String
    let text: () -> NSAttributedString

    final class Coordinator {
        var key: String?
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSScrollView {
        let scrollView = NSTextView.scrollableTextView()
        scrollView.drawsBackground = false
        scrollView.hasHorizontalScroller = false
        if let textView = scrollView.documentView as? NSTextView {
            textView.isEditable = false
            textView.isSelectable = true
            textView.isRichText = true
            textView.drawsBackground = false
            textView.textContainerInset = NSSize(width: 16, height: 14)
            textView.setAccessibilityLabel(String(localized: "License text"))
        }
        return scrollView
    }

    /// The view takes the space it is offered, whatever the length of the
    /// text, so a long licence does not push the header out of the window.
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSScrollView, context: Context) -> CGSize? {
        CGSize(width: proposal.width ?? 400, height: proposal.height ?? 200)
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        guard context.coordinator.key != key, let textView = scrollView.documentView as? NSTextView else { return }
        context.coordinator.key = key
        textView.textStorage?.setAttributedString(text())
        // A new selection starts at the top of its text.
        textView.setSelectedRange(NSRange(location: 0, length: 0))
        textView.scroll(.zero)
    }
}

/// The text of the licence pane, in the body font, with licence texts
/// reflowed by `LicenseText`. It uses the system's text colours, so it
/// follows the appearance.
enum LicenseDocument {
    static let body = NSFont.systemFont(ofSize: NSFont.systemFontSize)
    static let small = NSFont.systemFont(ofSize: NSFont.smallSystemFontSize)
    static let heading = NSFont.boldSystemFont(ofSize: NSFont.systemFontSize + 2)
    static let code = NSFont.monospacedSystemFont(ofSize: NSFont.smallSystemFontSize, weight: .regular)

    static func component(_ notice: ThirdPartyNotice) -> NSAttributedString {
        let text = NSMutableAttributedString()
        // Copyright lines that the licence text has already show there.
        let copyright = notice.copyright.split(separator: "\n").map(String.init).filter { !notice.licenseText.contains($0) }
        append(copyright, to: text)
        if !notice.licenseText.isEmpty {
            appendLicense(notice.licenseText, to: text)
        } else if text.length == 0 {
            text.append(NSAttributedString(string: String(localized: "No license text."), attributes: [.font: body, .foregroundColor: NSColor.secondaryLabelColor]))
        }
        return text
    }

    /// Each different licence text of the group once, with the components
    /// that use it and their copyright lines.
    static func group(_ group: ThirdPartyNoticeGroup, catalog: ThirdPartyCatalog) -> NSAttributedString {
        let text = NSMutableAttributedString()
        for license in group.licenses {
            if text.length > 0 { text.append(NSAttributedString(string: "\n")) }
            let heading = license.components.count == 1 ? String(localized: "\(license.license), used by \(license.components[0])")
                : String(localized: "\(license.license), used by \(license.components.count) components")
            text.append(NSAttributedString(string: heading + "\n", attributes: [.font: Self.heading, .foregroundColor: NSColor.labelColor, .paragraphStyle: style(spacingBefore: text.length > 0 ? 18 : 0)]))
            if license.components.count > 1 {
                text.append(NSAttributedString(string: license.components.joined(separator: ", ") + "\n",
                                               attributes: [.font: small, .foregroundColor: NSColor.secondaryLabelColor, .paragraphStyle: style(spacingBefore: 4)]))
            }
            append(catalog.copyright(of: license.components), to: text)
            appendLicense(license.text, to: text)
        }
        if text.length > 0, text.string.hasSuffix("\n") { text.deleteCharacters(in: NSRange(location: text.length - 1, length: 1)) }
        return text
    }

    private static func append(_ copyright: [String], to text: NSMutableAttributedString) {
        guard !copyright.isEmpty else { return }
        text.append(NSAttributedString(string: copyright.joined(separator: "\u{2028}") + "\n",
                                       attributes: [.font: small, .foregroundColor: NSColor.secondaryLabelColor, .paragraphStyle: style(spacingBefore: 8)]))
    }

    private static func appendLicense(_ license: String, to text: NSMutableAttributedString) {
        for paragraph in LicenseText.paragraphs(license) {
            let spacing: CGFloat = paragraph.startsBlock ? 10 : (paragraph.kind == .listItem ? 4 : 0)
            let indent = CGFloat(min(paragraph.indent, 12)) * 3
            let style = style(spacingBefore: text.length > 0 ? spacing : 0)
            style.firstLineHeadIndent = indent
            style.headIndent = indent + (paragraph.kind == .listItem ? 16 : 0)
            var font = body
            switch paragraph.kind {
            case .title:
                style.alignment = .center
                font = NSFont.boldSystemFont(ofSize: NSFont.systemFontSize)
            case .preformatted:
                font = code
                style.lineBreakMode = .byCharWrapping
            case .text, .listItem:
                break
            }
            text.append(NSAttributedString(string: paragraph.lines.joined(separator: "\u{2028}") + "\n",
                                           attributes: [.font: font, .foregroundColor: NSColor.labelColor, .paragraphStyle: style]))
        }
    }

    private static func style(spacingBefore: CGFloat) -> NSMutableParagraphStyle {
        let style = NSMutableParagraphStyle()
        style.paragraphSpacingBefore = spacingBefore
        style.lineHeightMultiple = 1.1
        return style
    }
}

/// Diagram Studio > Acknowledgements, after About Diagram Studio.
struct AcknowledgementsButton: View {
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Button("Acknowledgements…", systemImage: "text.book.closed") { openWindow(id: AcknowledgementsView.windowID) }
    }
}
