import Foundation
import Testing
@testable import DiagramStudio

/// A loopback listener that answers every request with a fixed HTTP response.
/// It stands in for PlantUML or for a foreign program on the same port.
private final class TestListener: @unchecked Sendable {
    let port: Int
    private let descriptor: Int32
    private let lock = NSLock()
    private var stopped = false

    init(headers: [String] = []) throws {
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
                var buffer = [UInt8](repeating: 0, count: 4096)
                _ = read(client, &buffer, buffer.count)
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
        let server = PlantUMLServer(freePort: { try ports.next() }, processes: nil)
        // The first attempt exits at once, as when another program took the port.
        try await server.start(executable: "/bin/sleep", arguments: { port in [port == 1 ? "0" : "30"] })
        #expect(ports.requests == 2)
        #expect(await server.isRunning)
        await server.stop()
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
