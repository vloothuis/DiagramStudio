import Darwin
import DiagramStudioHandoff
import Foundation
import Testing

/// The checks and the protocol of the agent hand-off socket.
struct HandoffTests {
    private func temporaryFolder() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("handoff-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    @Test func acceptsAnAbsoluteDiagramFile() throws {
        let folder = try temporaryFolder()
        let file = folder.appendingPathComponent("a.puml")
        try Data("@startuml\n@enduml\n".utf8).write(to: file)
        #expect(try Handoff.checkedFile(file.path) == file.resolvingSymlinksInPath())
    }

    @Test func refusesRelativePathsOtherExtensionsFoldersAndMissingFiles() throws {
        let folder = try temporaryFolder()
        #expect(throws: Handoff.Failure.self) { try Handoff.checkedFile("a.puml") }
        let secret = folder.appendingPathComponent("id_rsa")
        try Data("x".utf8).write(to: secret)
        #expect(throws: Handoff.Failure.self) { try Handoff.checkedFile(secret.path) }
        let directory = folder.appendingPathComponent("d.md")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        #expect(throws: Handoff.Failure.self) { try Handoff.checkedFile(directory.path) }
        #expect(throws: Handoff.Failure.self) { try Handoff.checkedFile(folder.appendingPathComponent("missing.md").path) }
    }

    @Test func checksTheRealFileBehindALink() throws {
        let folder = try temporaryFolder()
        let secret = folder.appendingPathComponent("secret.txt")
        try Data("x".utf8).write(to: secret)
        let link = folder.appendingPathComponent("link.md")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: secret)
        #expect(throws: Handoff.Failure.self) { try Handoff.checkedFile(link.path) }
        let parent = folder.appendingPathComponent("sub/../x.mmd")
        try Data("graph TD".utf8).write(to: folder.appendingPathComponent("x.mmd"))
        #expect(try Handoff.checkedFile(parent.path).lastPathComponent == "x.mmd")
    }

    @Test func refusesAFolderThatOthersCanOpen() throws {
        let folder = try temporaryFolder().appendingPathComponent("socket")
        try Handoff.prepareFolder(folder)
        var info = stat()
        #expect(lstat(folder.path, &info) == 0 && info.st_mode & 0o777 == 0o700)
        chmod(folder.path, 0o755)
        #expect(throws: Handoff.Failure.self) { try Handoff.prepareFolder(folder) }
    }

    @Test func codesRequestsAsLinesOfJSON() throws {
        let request = Handoff.Request(command: .wait, path: "/tmp/a.md")
        let data = try Handoff.encode(request)
        #expect(data.last == 0x0A)
        #expect(try Handoff.decode(Handoff.Request.self, from: data.dropLast()) == request)
        #expect(throws: (any Error).self) { try Handoff.decode(Handoff.Request.self, from: Data(#"{"command":"save","path":"/a.md"}"#.utf8)) }
    }

    @Test func talksOverASocketWithAMaximumLineLength() throws {
        // Unix socket paths are short, so use /tmp.
        let folder = URL(fileURLWithPath: "/tmp/dsh-\(getpid())-\(UUID().uuidString.prefix(4))")
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("agent.sock")
        let listener = try Handoff.listen(at: url)
        defer { close(listener) }
        var info = stat()
        #expect(lstat(url.path, &info) == 0 && info.st_mode & 0o077 == 0)

        let client = try Handoff.connect(to: url)
        let server = accept(listener, nil, nil)
        #expect(Handoff.peerIsCurrentUser(server))
        #expect(Handoff.writeAll(client, try Handoff.encode(Handoff.Request(command: .show, path: "/a.md"))))
        let line = try #require(Handoff.readLine(server, limit: Handoff.maximumRequestLength))
        #expect(try Handoff.decode(Handoff.Request.self, from: line).command == .show)
        #expect(Handoff.writeAll(client, Data(repeating: 0x41, count: 100) + Data([0x0A])))
        #expect(Handoff.readLine(server, limit: 50) == nil)
        close(client)
        close(server)
    }
}
