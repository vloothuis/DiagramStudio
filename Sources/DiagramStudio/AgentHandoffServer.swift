import AppKit
import DiagramStudioHandoff
import Foundation

/// Answers the `diagramstudio` tool over a Unix domain socket in the user's
/// private temporary folder: open a file, show the text of an open document,
/// or wait until the user hands a document back. It has no other commands.
/// See docs/agent-handoff-design.md.
@MainActor
final class AgentHandoffServer: ObservableObject {
    static let shared = AgentHandoffServer()

    /// The most waits the app holds at once.
    static let maximumWaits = 32

    private struct Entry {
        weak var model: DiagramDocumentModel?
        weak var window: WeakWindow?
    }

    private struct Wait {
        let id: Int
        let model: ObjectIdentifier
        let reply: (Handoff.Reply) -> Void
    }

    private var entries: [ObjectIdentifier: Entry] = [:]
    private var waits: [Wait] = []
    private var nextWaitID = 0
    /// The documents that a `wait` waits for, so the menu item can follow.
    @Published private(set) var waitingModels: Set<ObjectIdentifier> = []
    private var listener: Int32 = -1

    /// Starts listening, once. An app without a bundle identifier, such as
    /// `swift run`, does not listen.
    func start() {
        guard listener < 0, let identifier = Bundle.main.bundleIdentifier else { return }
        let url = Handoff.socketURL(bundleIdentifier: identifier)
        do {
            listener = try Handoff.listen(at: url)
        } catch {
            NSLog("Agent hand-off is off: \(error)")
            return
        }
        let listener = listener
        Thread.detachNewThread { Self.accept(on: listener) }
        NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: nil, queue: .main) { notification in
            let window = notification.object as? NSWindow
            MainActor.assumeIsolated { AgentHandoffServer.shared.windowWillClose(window) }
        }
    }

    /// A document window reports its model, so the server can find it by file.
    func register(_ model: DiagramDocumentModel, window: WeakWindow) {
        entries = entries.filter { $0.value.model != nil }
        entries[ObjectIdentifier(model)] = Entry(model: model, window: window)
    }

    func isWaiting(for model: DiagramDocumentModel) -> Bool { waitingModels.contains(ObjectIdentifier(model)) }

    /// File > Done, Hand Back to Agent: saves an edited document and replies
    /// to every wait for it.
    func handBack(_ model: DiagramDocumentModel) {
        let key = ObjectIdentifier(model)
        if let document = entries[key]?.window?.document, document.isDocumentEdited, document.fileURL != nil { document.save(nil) }
        let text = model.document.text
        finishWaits(for: key, with: Handoff.Reply(text: text))
    }

    private func finishWaits(for key: ObjectIdentifier, with reply: Handoff.Reply) {
        let finished = waits.filter { $0.model == key }
        waits.removeAll { $0.model == key }
        waitingModels = Set(waits.map(\.model))
        for wait in finished { wait.reply(reply) }
    }

    private func windowWillClose(_ window: NSWindow?) {
        guard let window else { return }
        for (key, entry) in entries where entry.window?.window === window {
            finishWaits(for: key, with: Handoff.Reply(error: "The document was closed before it was handed back.")) // Not localised
        }
    }

    private func model(for url: URL) -> DiagramDocumentModel? {
        entries.values.compactMap(\.model).first { $0.fileURL?.standardizedFileURL.resolvingSymlinksInPath() == url }
    }

    // MARK: Requests

    func handle(_ request: Handoff.Request, reply: @escaping (Handoff.Reply) -> Void) {
        let url: URL
        do { url = try Handoff.checkedFile(request.path) } catch {
            reply(Handoff.Reply(error: "\(error)"))
            return
        }
        switch request.command {
        case .open:
            Task {
                do {
                    let (document, _) = try await NSDocumentController.shared.openDocument(withContentsOf: url, display: true)
                    AgentDrafts.shared.add(url)
                    if request.activate == true {
                        NSApp.activate()
                        document.showWindows()
                    }
                    reply(Handoff.Reply())
                } catch {
                    reply(Handoff.Reply(error: error.localizedDescription))
                }
            }
        case .show:
            guard let model = model(for: url) else { return reply(Self.notOpen(url)) }
            reply(Handoff.Reply(text: model.document.text))
        case .wait:
            guard let model = model(for: url) else { return reply(Self.notOpen(url)) }
            guard waits.count < Self.maximumWaits else { return reply(Handoff.Reply(error: "Too many waits.")) } // Not localised
            nextWaitID += 1
            waits.append(Wait(id: nextWaitID, model: ObjectIdentifier(model), reply: reply))
            waitingModels.insert(ObjectIdentifier(model))
        }
    }

    private static func notOpen(_ url: URL) -> Handoff.Reply {
        Handoff.Reply(error: "\(url.path) is not open in Diagram Studio. Run diagramstudio open first.") // Not localised
    }

    // MARK: Connections

    private nonisolated static func accept(on listener: Int32) {
        while true {
            let connection = Darwin.accept(listener, nil, nil)
            if connection < 0 {
                if errno == EINTR || errno == ECONNABORTED { continue }
                return
            }
            guard Handoff.peerIsCurrentUser(connection) else {
                close(connection)
                continue
            }
            Handoff.ignoreBrokenPipe(connection)
            DispatchQueue.global().async { serve(connection) }
        }
    }

    private nonisolated static func serve(_ connection: Int32) {
        // A client must send its request within 10 seconds.
        var timeout = timeval(tv_sec: 10, tv_usec: 0)
        setsockopt(connection, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        guard let line = Handoff.readLine(connection, limit: Handoff.maximumRequestLength),
              let request = try? Handoff.decode(Handoff.Request.self, from: line) else {
            if let data = try? Handoff.encode(Handoff.Reply(error: "The request is not valid.")) { _ = Handoff.writeAll(connection, data) } // Not localised
            close(connection)
            return
        }
        let respond: (Handoff.Reply) -> Void = { reply in
            if let data = try? Handoff.encode(reply) { _ = Handoff.writeAll(connection, data) }
            close(connection)
        }
        DispatchQueue.main.async {
            var answered = false
            AgentHandoffServer.shared.handle(request) { reply in
                guard !answered else { return }
                answered = true
                DispatchQueue.global().async { respond(reply) }
            }
        }
    }
}
