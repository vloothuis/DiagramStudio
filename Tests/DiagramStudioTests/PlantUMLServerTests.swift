import Foundation
import Testing
@testable import DiagramStudio
@testable import DiagramStudioCore

/// A loopback listener that answers every request with a fixed HTTP response.
/// It stands in for PlantUML or for a foreign program on the same port.
private final class TestListener: @unchecked Sendable {
    let port: Int
    private let descriptor: Int32
    private let lock = NSLock()
    private var stopped = false

    /// `slowDiagrams` delays answers to diagram requests by a second, so a
    /// test can keep a request in progress.
    init(headers: [String] = [], slowDiagrams: Bool = false) throws {
        let descriptor = socket(AF_INET, SOCK_STREAM, 0)
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        let listening = withUnsafeMutablePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(descriptor, $0, length) == 0 && getsockname(descriptor, $0, &length) == 0 && listen(descriptor, 8) == 0
            }
        }
        self.descriptor = descriptor
        port = Int(UInt16(bigEndian: address.sin_port))
        try #require(descriptor >= 0 && listening)
        let response = (["HTTP/1.1 200 OK", "Content-Length: 2", "Connection: close"] + headers).joined(separator: "\r\n") + "\r\n\r\nok"
        Thread.detachNewThread { [self] in
            while !isStopped {
                var poller = pollfd(fd: descriptor, events: Int16(POLLIN), revents: 0)
                guard poll(&poller, 1, 50) > 0 else { continue }
                let client = accept(descriptor, nil, nil)
                guard client >= 0 else { continue }
                // A cancelled request closes its connection; writing to it must not raise SIGPIPE.
                var on: Int32 = 1
                setsockopt(client, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
                var buffer = [UInt8](repeating: 0, count: 4096)
                let count = read(client, &buffer, buffer.count)
                if slowDiagrams, String(decoding: buffer.prefix(max(0, count)), as: UTF8.self).contains("/svg/") { sleep(1) }
                _ = response.withCString { write(client, $0, strlen($0)) }
                close(client)
            }
            close(descriptor)
        }
    }

    private var isStopped: Bool { lock.lock(); defer { lock.unlock() }; return stopped }

    func stop() { lock.lock(); stopped = true; lock.unlock() }
}

/// Hands out a fixed list of ports and counts the requests.
private final class PortSequence: @unchecked Sendable {
    private let lock = NSLock()
    private var ports: [Int]
    private(set) var requests = 0

    init(_ ports: [Int]) { self.ports = ports }

    func next() throws -> Int {
        lock.lock(); defer { lock.unlock() }
        requests += 1
        return ports.count > 1 ? ports.removeFirst() : ports[0]
    }
}

struct LoopbackPortTests {
    @Test func returnsAPortThatCanBeBound() throws {
        let port = try LoopbackPort.available()
        #expect((1...65535).contains(port))
        let descriptor = socket(AF_INET, SOCK_STREAM, 0)
        defer { close(descriptor) }
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        address.sin_port = UInt16(port).bigEndian
        let result = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(descriptor, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
        }
        #expect(result == 0)
    }

    @Test func avoidsAnOccupiedPort() throws {
        let listener = try TestListener()
        defer { listener.stop() }
        for _ in 0..<50 { #expect(try LoopbackPort.available() != listener.port) }
    }
}

struct PlantUMLServerStartTests {
    @Test func retriesWithANewPortWhenTheProcessExits() async throws {
        let ports = PortSequence([50001, 50002, 50003])
        let server = PlantUMLServer(freePort: { try ports.next() }, processes: nil)
        let started = ContinuousClock.now
        await #expect {
            try await server.start(executable: "/bin/sh", arguments: { _ in ["-c", "exit 3"] })
        } throws: { error in
            if case RendererError.serverStopped(3) = error { return true }
            return false
        }
        #expect(ports.requests == 3)
        #expect(ContinuousClock.now - started < .seconds(3))
        #expect(await !server.isRunning)
    }

    @Test func usesTheServerOnceItAnswersAsPlantUML() async throws {
        let plantUML = try TestListener(headers: ["Server: PlantUML PicoWebServer"])
        defer { plantUML.stop() }
        let ports = PortSequence([1, plantUML.port])
        // The test process owns the listener, so the ownership check is replaced.
        let server = PlantUMLServer(freePort: { try ports.next() }, processes: nil, ownsPort: { _, _ in true })
        // The first attempt exits at once, as when another program took the port.
        try await server.start(executable: "/bin/sleep", arguments: { port in [port == 1 ? "0" : "30"] })
        #expect(ports.requests == 2)
        #expect(await server.isRunning)
        await server.stop()
    }

    @Test func rejectsAForeignListenerThatAnswersAsPlantUML() async throws {
        let foreign = try TestListener(headers: ["Server: PlantUML PicoWebServer"])
        defer { foreign.stop() }
        let ports = PortSequence([foreign.port])
        let server = PlantUMLServer(freePort: { try ports.next() }, processes: nil)
        await #expect {
            try await server.start(executable: "/bin/sleep", arguments: { _ in ["30"] })
        } throws: { error in
            if case RendererError.renderFailed(let message) = error { return message.contains("Another program") }
            return false
        }
        #expect(ports.requests == 3)
        #expect(await !server.isRunning)
    }

    @Test func ignoresAForeignListener() async throws {
        let foreign = try TestListener()
        defer { foreign.stop() }
        let server = PlantUMLServer(freePort: { foreign.port }, readinessTimeout: .milliseconds(600), processes: nil)
        await #expect(throws: RendererError.self) {
            try await server.start(executable: "/bin/sleep", arguments: { _ in ["30"] })
        }
        #expect(await !server.isRunning)
    }

    @Test func recognisesPlantUMLResponses() throws {
        let url = try #require(URL(string: "http://127.0.0.1:1/"))
        func response(_ status: Int, _ headers: [String: String]) -> HTTPURLResponse {
            HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers)!
        }
        #expect(PlantUMLServer.isPlantUML(response(200, ["Server": "PlantUML PicoWebServer 1.2026.8"])))
        #expect(PlantUMLServer.isPlantUML(response(200, ["X-PlantUML-Diagram-Description": "(2 participants)"])))
        #expect(!PlantUMLServer.isPlantUML(response(200, ["Server": "nginx"])))
        #expect(!PlantUMLServer.isPlantUML(response(500, ["Server": "PlantUML PicoWebServer"])))
    }
}

struct ListeningSocketTests {
    @Test func findsTheProcessThatListensOnAPort() throws {
        let listener = try TestListener()
        defer { listener.stop() }
        let other = try LoopbackPort.available()
        #expect(ListeningSocket.isOwned(by: getpid(), port: listener.port))
        #expect(!ListeningSocket.isOwned(by: getpid(), port: other))

        let child = Process()
        child.executableURL = URL(fileURLWithPath: "/bin/sleep")
        child.arguments = ["30"]
        try child.run()
        defer { child.terminate() }
        #expect(!ListeningSocket.isOwned(by: child.processIdentifier, port: listener.port))
    }
}

struct PlantUMLServerConcurrencyTests {
    /// Starts a server whose requests go to a test listener that answers
    /// diagram requests after a second.
    private func slowServer(limit: Int) async throws -> (PlantUMLServer, TestListener) {
        let listener = try TestListener(headers: ["Server: PlantUML PicoWebServer"], slowDiagrams: true)
        let server = PlantUMLServer(freePort: { listener.port }, processes: nil, ownsPort: { _, _ in true }, maxConcurrentRequests: limit)
        try await server.start(executable: "/bin/sleep", arguments: { _ in ["30"] })
        return (server, listener)
    }

    private func render(_ server: PlantUMLServer) async throws -> Data {
        try await server.renderData("@startuml\nA -> B\n@enduml", format: "svg", executable: "/bin/sleep", arguments: { _ in ["30"] })
    }

    @Test func aCancelledWaitingRequestLeavesTheQueueAtOnce() async throws {
        let (server, listener) = try await slowServer(limit: 1)
        defer { listener.stop() }
        let first = Task { try await render(server) }
        try await Task.sleep(for: .milliseconds(200))
        let waiting = Task { try await render(server) }
        try await Task.sleep(for: .milliseconds(100))
        let cancelled = ContinuousClock.now
        waiting.cancel()
        await #expect(throws: CancellationError.self) { try await waiting.value }
        #expect(ContinuousClock.now - cancelled < .milliseconds(500))

        // The slot is still usable after the first request ends.
        #expect(try await first.value == Data("ok".utf8))
        #expect(try await render(server) == Data("ok".utf8))
        await server.stop()
    }

    @Test func aCancelledRunningRequestReleasesItsSlot() async throws {
        let (server, listener) = try await slowServer(limit: 1)
        defer { listener.stop() }
        let running = Task { try await render(server) }
        try await Task.sleep(for: .milliseconds(200))
        running.cancel()
        await #expect(throws: (any Error).self) { try await running.value }
        #expect(try await render(server) == Data("ok".utf8))
        await server.stop()
    }
}
