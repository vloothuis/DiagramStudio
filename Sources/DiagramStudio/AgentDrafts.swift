import AppKit
import SwiftUI

/// The files that `diagramstudio open` opened, newest first, kept in user
/// defaults. Archive hides a finished one; the file stays as it is.
@MainActor
final class AgentDrafts: ObservableObject {
    struct Draft: Equatable, Identifiable {
        var path: String
        var archived: Bool
        var id: String { path }
        var name: String { (path as NSString).lastPathComponent }
    }

    static let shared = AgentDrafts()
    static let key = "agentDrafts"
    /// The most drafts the list keeps; the oldest go first.
    static let limit = 30

    private let defaults: UserDefaults
    @Published private(set) var drafts: [Draft]

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        let stored = defaults.array(forKey: Self.key) as? [[String]] ?? []
        drafts = stored.compactMap { $0.count == 2 ? Draft(path: $0[0], archived: $0[1] == "1") : nil }
    }

    /// The drafts that are not archived.
    var active: [Draft] { drafts.filter { !$0.archived } }

    /// Puts a file at the top of the list, not archived.
    func add(_ url: URL) {
        let path = url.standardizedFileURL.path
        drafts.removeAll { $0.path == path }
        drafts.insert(Draft(path: path, archived: false), at: 0)
        save()
    }

    func archive(_ path: String) {
        guard let index = drafts.firstIndex(where: { $0.path == path }) else { return }
        drafts[index].archived = true
        save()
    }

    /// Empties the list.
    func archiveAll() {
        drafts.removeAll()
        save()
    }

    private func save() {
        drafts = Array(drafts.prefix(Self.limit))
        defaults.set(drafts.map { [$0.path, $0.archived ? "1" : "0"] }, forKey: Self.key)
    }
}

/// File > Agent Drafts.
struct AgentDraftsMenu: View {
    @ObservedObject var drafts = AgentDrafts.shared

    var body: some View {
        Menu("Agent Drafts") {
            ForEach(drafts.active) { draft in
                Menu(draft.name) {
                    Button("Open") {
                        NSDocumentController.shared.openDocument(withContentsOf: URL(fileURLWithPath: draft.path), display: true) { _, _, error in
                            if let error { NSApp.presentError(error) }
                        }
                    }
                    Button("Archive") { drafts.archive(draft.path) }
                }
                .help(draft.path)
            }
            if drafts.active.isEmpty { Text("No Agent Drafts") }
            Divider()
            Button("Archive All") { drafts.archiveAll() }
                .disabled(drafts.drafts.isEmpty)
        }
    }
}
