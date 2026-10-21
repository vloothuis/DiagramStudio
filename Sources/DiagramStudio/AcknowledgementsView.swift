import SwiftUI
import DiagramStudioCore

/// Diagram Studio > Acknowledgements: the third-party components with their
/// licences. The sidebar lists the components and can be searched; the detail
/// pane shows the selected one with its full licence text.
struct AcknowledgementsView: View {
    static let windowID = "acknowledgements"
    /// The About panel links to this URL; see Credits.rtf.
    static let urlHost = "acknowledgements"

    @State private var notices: [ThirdPartyNotice] = []
    @State private var loadError: String?
    @State private var selection: ThirdPartyNotice.ID?
    @State private var query = ""

    var body: some View {
        let shown = ThirdPartyNotices.filter(notices, query: query)
        NavigationSplitView {
            List(selection: $selection) {
                Section("Included") {
                    ForEach(shown.filter(\.bundled)) { NoticeRow(notice: $0) }
                }
                let downloaded = shown.filter { !$0.bundled }
                if !downloaded.isEmpty {
                    Section("Downloaded When Needed") {
                        ForEach(downloaded) { NoticeRow(notice: $0) }
                    }
                }
            }
            .searchable(text: $query, placement: .sidebar, prompt: "Search")
            .navigationSplitViewColumnWidth(min: 200, ideal: 240, max: 360)
            .overlay {
                if shown.isEmpty && !query.isEmpty { ContentUnavailableView.search(text: query) }
            }
        } detail: {
            if let notice = notices.first(where: { $0.id == selection }) {
                NoticeDetail(notice: notice)
            } else if let loadError {
                ContentUnavailableView("Acknowledgements Unavailable", systemImage: "exclamationmark.triangle", description: Text(loadError))
            } else {
                ContentUnavailableView("No Selection", systemImage: "doc.text", description: Text("Select a component to see its license."))
            }
        }
        .frame(minWidth: 640, minHeight: 400)
        .task {
            guard notices.isEmpty else { return }
            do {
                notices = try ThirdPartyNotices.load()
                selection = notices.first?.id
            } catch {
                loadError = error.localizedDescription
            }
        }
    }
}

private struct NoticeRow: View {
    let notice: ThirdPartyNotice

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(notice.name)
            Text(notice.license).font(.caption).foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .combine)
        .tag(notice.id)
    }
}

private struct NoticeDetail: View {
    let notice: ThirdPartyNotice

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(notice.name).font(.title2.weight(.semibold)).textSelection(.enabled)
                .accessibilityAddTraits(.isHeader)
            Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 10, verticalSpacing: 6) {
                if !notice.version.isEmpty { row("Version", notice.version) }
                row("License", notice.license)
                if !notice.copyright.isEmpty { row("Copyright", notice.copyright) }
                if !notice.usedIn.isEmpty { row("Used For", notice.usedIn.joined(separator: ", ")) }
                if let url = notice.projectURL {
                    GridRow {
                        label("Website")
                        Link(notice.url, destination: url)
                            .help("Open \(notice.url) in your browser")
                            .accessibilityLabel("Website")
                            .accessibilityValue(notice.url)
                    }
                }
            }
            if let note = notice.note {
                Text(note).foregroundStyle(.secondary).textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if !notice.licenseText.isEmpty {
                ScrollView {
                    Text(notice.licenseText)
                        .font(.system(.callout, design: .monospaced))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(10)
                }
                .background(Color(nsColor: .textBackgroundColor))
                .clipShape(RoundedRectangle(cornerRadius: 6))
                .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Color(nsColor: .separatorColor)))
                .accessibilityLabel("License text")
            }
        }
        .padding(20)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        // A new component starts at the top of its licence text.
        .id(notice.id)
    }

    private func row(_ title: String, _ value: String) -> some View {
        GridRow {
            label(title)
            Text(value).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                // VoiceOver reads each row as one item, such as "Version, 3.2.2".
                .accessibilityLabel(title)
                .accessibilityValue(value)
        }
    }

    private func label(_ title: String) -> some View {
        Text(title).foregroundStyle(.secondary).gridColumnAlignment(.trailing)
            .accessibilityHidden(true)
    }
}

/// Diagram Studio > Acknowledgements, after About Diagram Studio.
struct AcknowledgementsButton: View {
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Button("Acknowledgements…") { openWindow(id: AcknowledgementsView.windowID) }
    }
}
