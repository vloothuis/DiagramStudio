import Foundation
import os

/// File > Share Live View: shows the window's diagram in a web browser through
/// a Tin Can share link, and keeps it up to date while the diagram changes.
///
/// The diagram travels end to end from this Mac to the viewer; the Tin Can
/// server only relays encrypted traffic. The viewer page shows the SVG as an
/// image, so scripts in the SVG never run. A share serves:
///
/// - `diagram` (call): the current `LiveViewSnapshot` as JSON.
/// - `updates` (topic): a `LiveViewSnapshot` each time the diagram changes.
///
/// The share stops when the user stops it or closes the window. Shares left
/// over from an earlier run are revoked when the next one starts.
enum LiveView {
    /// The viewer protocol (ALPN). The viewer kit uses `<app>/view/1` by default.
    static let appID = "diagramstudio"
    static let protocolName = "diagramstudio/view/1"
    static let diagramMethod = "diagram"
    static let updatesTopic = "updates"
    /// The Tin Can server, as set in the Share Live View sheet.
    static let serverDefaultsKey = "LiveViewServer"
    /// How long the diagram must stay unchanged before an update goes out.
    static let updateDelay = Duration.milliseconds(300)

    /// Whether this build includes the Tin Can SDK.
    static var isAvailable: Bool {
        #if canImport(TinCan)
        true
        #else
        false
        #endif
    }

    /// Checks a server address from the sheet. Returns the URL without a
    /// trailing slash, or nil when it is not an https URL with a host. Plain
    /// http is accepted only for a development server on this Mac.
    static func serverURL(_ text: String) -> String? {
        var text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        while text.hasSuffix("/") { text.removeLast() }
        guard let url = URL(string: text), let scheme = url.scheme?.lowercased(),
              let host = url.host?.lowercased(), !host.isEmpty,
              url.query == nil, url.fragment == nil else { return nil }
        switch scheme {
        case "https": return text
        case "http": return ["localhost", "127.0.0.1", "::1"].contains(host) ? text : nil
        default: return nil
        }
    }
}

/// What a viewer sees: the document title and the diagram as SVG. `revision`
/// counts the changes since the share started.
struct LiveViewSnapshot: Codable, Sendable, Equatable {
    var title: String
    var svg: String
    var revision: Int
}

/// The current snapshot, read by the share's handler on another thread.
final class LiveViewSnapshotBox: Sendable {
    private let lock = OSAllocatedUnfairLock(initialState: LiveViewSnapshot(title: "", svg: "", revision: 0))

    var value: LiveViewSnapshot { lock.withLock { $0 } }

    func set(_ snapshot: LiveViewSnapshot) { lock.withLock { $0 = snapshot } }
}

/// A device link the user must approve in the Tin Can portal.
struct LiveViewLinkRequest: Equatable, Sendable {
    var code: String
    var approvalURL: URL
}

/// A running share.
protocol LiveViewShare: Sendable {
    /// The link to give out.
    var url: URL { get }
    func publish(_ snapshot: LiveViewSnapshot)
    func stop() async
}

/// Starts shares on a Tin Can server. `TinCanLiveViewBackend` is the real one;
/// tests use a fake.
protocol LiveViewBackend: Sendable {
    /// Starts the device if needed, links it to the user's account first if it
    /// is not linked (calling `approve` with the code), and creates a read share
    /// that serves `snapshots`.
    func startShare(server: String, snapshots: LiveViewSnapshotBox,
                    approve: @escaping @MainActor @Sendable (LiveViewLinkRequest) -> Void) async throws -> any LiveViewShare
}

/// The live view of one document window.
@MainActor
final class LiveViewSession: ObservableObject {
    enum State: Equatable {
        case off
        case starting
        /// Waiting for the user to approve this Mac in the portal.
        case linking(LiveViewLinkRequest)
        case sharing(URL)
        case failed(String)
    }

    @Published private(set) var state = State.off
    @Published var isSheetPresented = false
    /// The server address in the sheet.
    @Published var server: String

    private let backend: (any LiveViewBackend)?
    private let defaults: UserDefaults
    private let snapshots = LiveViewSnapshotBox()
    private var share: (any LiveViewShare)?
    private var startTask: Task<Void, Never>?
    private var updateTask: Task<Void, Never>?
    private var pending: (title: String, svg: String)?
    private let delay: Duration

    init(backend: (any LiveViewBackend)? = LiveViewSession.defaultBackend, defaults: UserDefaults = .standard,
         delay: Duration = LiveView.updateDelay) {
        self.backend = backend
        self.defaults = defaults
        self.delay = delay
        server = defaults.string(forKey: LiveView.serverDefaultsKey) ?? ""
    }

    nonisolated static var defaultBackend: (any LiveViewBackend)? {
        #if canImport(TinCan)
        TinCanLiveViewBackend.shared
        #else
        nil
        #endif
    }

    var isAvailable: Bool { backend != nil }
    var isSharing: Bool { if case .sharing = state { true } else { false } }
    var isActive: Bool { state != .off && !isFailed }
    private var isFailed: Bool { if case .failed = state { true } else { false } }
    var canStart: Bool { backend != nil && !isActive && LiveView.serverURL(server) != nil }

    /// Starts sharing with the current diagram.
    func start(title: String, svg: String) {
        guard let backend, !isActive, let server = LiveView.serverURL(server) else { return }
        defaults.set(server, forKey: LiveView.serverDefaultsKey)
        self.server = server
        snapshots.set(LiveViewSnapshot(title: title, svg: svg, revision: 0))
        // A change reported before now is older than this diagram.
        pending = nil
        state = .starting
        startTask = Task { [weak self, snapshots] in
            do {
                let share = try await backend.startShare(server: server, snapshots: snapshots) { request in
                    guard let self, self.state == .starting || self.isLinking else { return }
                    self.state = .linking(request)
                }
                guard let self, !Task.isCancelled else {
                    await share.stop()
                    return
                }
                self.share = share
                self.state = .sharing(share.url)
                self.flush()
            } catch {
                guard let self, !Task.isCancelled else { return }
                self.state = .failed(Self.message(for: error))
            }
        }
    }

    private var isLinking: Bool { if case .linking = state { true } else { false } }

    /// Reports the window's diagram. While sharing, viewers get it after a
    /// short pause in the changes.
    func update(title: String, svg: String) {
        let current = snapshots.value
        guard title != current.title || svg != current.svg else { pending = nil; return }
        pending = (title, svg)
        guard isActive else { return }
        updateTask?.cancel()
        updateTask = Task { [weak self, delay] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else { return }
            self?.flush()
        }
    }

    private func flush() {
        guard let share, let next = pending else { return }
        pending = nil
        var snapshot = snapshots.value
        guard next.title != snapshot.title || next.svg != snapshot.svg else { return }
        snapshot.title = next.title
        snapshot.svg = next.svg
        snapshot.revision += 1
        snapshots.set(snapshot)
        share.publish(snapshot)
    }

    /// Stops the share, or stops starting one. Viewers see that it stopped.
    func stop() {
        startTask?.cancel()
        startTask = nil
        updateTask?.cancel()
        updateTask = nil
        pending = nil
        if let share {
            self.share = nil
            Task { await share.stop() }
        }
        state = .off
    }

    /// Clears a failure so the sheet offers to start again.
    func reset() {
        if isFailed { state = .off }
    }

    static func message(for error: any Error) -> String {
        if let error = error as? LocalizedError, let description = error.errorDescription { return description }
        return error.localizedDescription
    }
}

#if canImport(TinCan)
import TinCan

/// Shares through the Tin Can SDK. One device per server, started on first use.
final class TinCanLiveViewBackend: LiveViewBackend {
    static let shared = TinCanLiveViewBackend()

    private let devices = DeviceCache()

    func startShare(server: String, snapshots: LiveViewSnapshotBox,
                    approve: @escaping @MainActor @Sendable (LiveViewLinkRequest) -> Void) async throws -> any LiveViewShare {
        let tincan = try await devices.device(for: server)
        if !tincan.isLinked { try await link(tincan, approve: approve) }
        let share: TinCan.Share
        do {
            share = try await tincan.share(scope: .read)
        } catch TinCanError.notLinked {
            // Unlinked in the portal since the last start.
            try await link(tincan, approve: approve)
            share = try await tincan.share(scope: .read)
        }
        guard let url = share.url else {
            // Only in builds with the SDK, whose errors are in English too.
            throw TinCanError.invalid("The server returned no link.") // Not localised
        }
        share.handle(LiveView.diagramMethod) { _ in try .json(snapshots.value) }
        share.topic(LiveView.updatesTopic)
        return HostedLiveView(tincan: tincan, share: share, url: url)
    }

    private func link(_ tincan: TinCan, approve: @escaping @MainActor @Sendable (LiveViewLinkRequest) -> Void) async throws {
        let link = try await tincan.linkDevice()
        await approve(LiveViewLinkRequest(code: link.code, approvalURL: link.approvalURL))
        await link.openApprovalPage()
        _ = try await link.wait()
    }

    /// Starts each server's device once, and revokes the shares an earlier run
    /// left behind: a live view ends with its window, so none of them is served.
    private actor DeviceCache {
        private var devices: [String: Task<TinCan, any Error>] = [:]

        func device(for server: String) async throws -> TinCan {
            if let task = devices[server] {
                do { return try await task.value } catch { devices[server] = nil; throw error }
            }
            let task = Task {
                var options = TinCan.Options()
                options.protocolName = LiveView.protocolName
                let tincan = try await TinCan.start(app: LiveView.appID, server: .url(server), options: options)
                if tincan.isLinked, let shares = try? await tincan.shares() {
                    for share in shares where share.status == .active {
                        _ = try? await tincan.revokeShare(id: share.id)
                    }
                }
                return tincan
            }
            devices[server] = task
            do { return try await task.value } catch { devices[server] = nil; throw error }
        }
    }
}

private struct HostedLiveView: LiveViewShare {
    let tincan: TinCan
    let share: TinCan.Share
    let url: URL

    func publish(_ snapshot: LiveViewSnapshot) {
        guard let payload = try? Payload.json(snapshot) else { return }
        share.publish(LiveView.updatesTopic, payload)
    }

    func stop() async {
        _ = try? await tincan.revoke(share)
    }
}
#endif
