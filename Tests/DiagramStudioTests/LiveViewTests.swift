import Foundation
import Testing
@testable import DiagramStudio

/// A share that records what it publishes.
private final class FakeShare: LiveViewShare, @unchecked Sendable {
    let url = URL(string: "https://tincan.test/s/token#secret")!
    private let lock = NSLock()
    private var _published: [LiveViewSnapshot] = []
    private var _stopped = false

    var published: [LiveViewSnapshot] { lock.withLock { _published } }
    var stopped: Bool { lock.withLock { _stopped } }

    func publish(_ snapshot: LiveViewSnapshot) { lock.withLock { _published.append(snapshot) } }
    func stop() async { lock.withLock { _stopped = true } }
}

/// Starts `FakeShare`s. With `linkFirst` it asks for an approval first and
/// waits until `approve()` is called.
private final class FakeBackend: LiveViewBackend, @unchecked Sendable {
    let share = FakeShare()
    var linkFirst = false
    var failure: (any Error)?
    private(set) var servers: [String] = []
    private(set) var snapshots: LiveViewSnapshotBox?
    private var approval: CheckedContinuation<Void, Never>?

    func startShare(server: String, snapshots: LiveViewSnapshotBox,
                    approve: @escaping @MainActor @Sendable (LiveViewLinkRequest) -> Void) async throws -> any LiveViewShare {
        servers.append(server)
        self.snapshots = snapshots
        if let failure { throw failure }
        if linkFirst {
            await approve(LiveViewLinkRequest(code: "ABCD-EFGH", approvalURL: URL(string: "https://tincan.test/link?code=ABCD-EFGH")!))
            await withCheckedContinuation { approval = $0 }
        }
        return share
    }

    func approve() { approval?.resume(); approval = nil }
}

private struct Failure: LocalizedError {
    var errorDescription: String? { "The server cannot be reached." }
}

@MainActor
private func waitUntil(_ condition: () -> Bool) async {
    for _ in 0..<200 where !condition() { try? await Task.sleep(for: .milliseconds(5)) }
}

@MainActor
private func session(_ backend: FakeBackend) -> LiveViewSession {
    let defaults = UserDefaults(suiteName: "LiveViewTests-\(UUID())")!
    return LiveViewSession(backend: backend, defaults: defaults, delay: .milliseconds(10))
}

@MainActor
struct LiveViewTests {
    @Test func serverAddresses() {
        #expect(LiveView.serverURL(" https://tincan.example.com/ ") == "https://tincan.example.com")
        #expect(LiveView.serverURL("http://localhost:3340") == "http://localhost:3340")
        #expect(LiveView.serverURL("http://127.0.0.1:3340") == "http://127.0.0.1:3340")
        #expect(LiveView.serverURL("http://tincan.example.com") == nil)
        #expect(LiveView.serverURL("tincan.example.com") == nil)
        #expect(LiveView.serverURL("ftp://tincan.example.com") == nil)
        #expect(LiveView.serverURL("https://tincan.example.com/?x=1") == nil)
        #expect(LiveView.serverURL("") == nil)
    }

    @Test func sharesAndPublishesChanges() async {
        let backend = FakeBackend()
        let live = session(backend)
        #expect(!live.canStart)
        live.server = "https://tincan.test/"
        #expect(live.canStart)
        live.start(title: "Flow", svg: "<svg>1</svg>")
        #expect(live.state == .starting)
        await waitUntil { live.isSharing }
        #expect(live.state == .sharing(backend.share.url))
        #expect(backend.servers == ["https://tincan.test"])
        #expect(live.server == "https://tincan.test")
        // The handler serves the diagram the share started with.
        #expect(backend.snapshots?.value == LiveViewSnapshot(title: "Flow", svg: "<svg>1</svg>", revision: 0))

        // Quick changes go out once, after a pause.
        live.update(title: "Flow", svg: "<svg>2</svg>")
        live.update(title: "Flow", svg: "<svg>3</svg>")
        await waitUntil { !backend.share.published.isEmpty }
        try? await Task.sleep(for: .milliseconds(30))
        #expect(backend.share.published == [LiveViewSnapshot(title: "Flow", svg: "<svg>3</svg>", revision: 1)])
        #expect(backend.snapshots?.value.revision == 1)
        // The same diagram again is not an update.
        live.update(title: "Flow", svg: "<svg>3</svg>")
        try? await Task.sleep(for: .milliseconds(30))
        #expect(backend.share.published.count == 1)

        live.stop()
        #expect(live.state == .off)
        await waitUntil { backend.share.stopped }
        #expect(backend.share.stopped)
        live.update(title: "Flow", svg: "<svg>4</svg>")
        try? await Task.sleep(for: .milliseconds(30))
        #expect(backend.share.published.count == 1)
    }

    @Test func changesBeforeStartAreNotPublished() async {
        let backend = FakeBackend()
        let live = session(backend)
        live.server = "https://tincan.test"
        live.update(title: "Flow", svg: "<svg>old</svg>")
        live.start(title: "Flow", svg: "<svg>new</svg>")
        await waitUntil { live.isSharing }
        try? await Task.sleep(for: .milliseconds(30))
        #expect(backend.share.published.isEmpty)
        #expect(backend.snapshots?.value.svg == "<svg>new</svg>")
        live.stop()
    }

    @Test func linksTheMacFirst() async {
        let backend = FakeBackend()
        backend.linkFirst = true
        let live = session(backend)
        live.server = "https://tincan.test"
        live.start(title: "Flow", svg: "<svg/>")
        await waitUntil { if case .linking = live.state { true } else { false } }
        guard case .linking(let request) = live.state else {
            Issue.record("expected linking, got \(live.state)")
            return
        }
        #expect(request.code == "ABCD-EFGH")
        backend.approve()
        await waitUntil { live.isSharing }
        #expect(live.isSharing)
        live.stop()
    }

    @Test func stoppingWhileLinkingEndsTheShare() async {
        let backend = FakeBackend()
        backend.linkFirst = true
        let live = session(backend)
        live.server = "https://tincan.test"
        live.start(title: "Flow", svg: "<svg/>")
        await waitUntil { live.state != .starting }
        live.stop()
        #expect(live.state == .off)
        backend.approve()
        await waitUntil { backend.share.stopped }
        #expect(backend.share.stopped)
        #expect(live.state == .off)
    }

    @Test func reportsFailures() async {
        let backend = FakeBackend()
        backend.failure = Failure()
        let live = session(backend)
        live.server = "https://tincan.test"
        live.start(title: "Flow", svg: "<svg/>")
        await waitUntil { live.state != .starting }
        #expect(live.state == .failed("The server cannot be reached."))
        #expect(!live.isActive)
        #expect(live.canStart)
        live.reset()
        #expect(live.state == .off)
    }

    @Test func remembersTheServer() {
        let defaults = UserDefaults(suiteName: "LiveViewTests-\(UUID())")!
        defaults.set("https://saved.test", forKey: LiveView.serverDefaultsKey)
        #expect(LiveViewSession(backend: FakeBackend(), defaults: defaults).server == "https://saved.test")
        #expect(LiveViewSession(backend: nil, defaults: defaults).isAvailable == false)
    }
}
