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

    @Test func onlyTheUserCanUseTheSocket() throws {
        let folder = URL(fileURLWithPath: "/tmp/dsm-\(getpid())-\(UUID().uuidString.prefix(4))")
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("m.sock")
        let listener = try Handoff.listen(at: url)
        defer { close(listener) }
        var info = stat()
        #expect(lstat(url.path, &info) == 0 && info.st_mode & 0o777 == 0o600)
    }

    @Test func codesRequestsAsLinesOfJSON() throws {
        let request = Handoff.Request(command: .wait, path: "/tmp/a.md")
        let data = try Handoff.encode(request)
        #expect(data.last == 0x0A)
        #expect(try Handoff.decode(Handoff.Request.self, from: data.dropLast()) == request)
        #expect(throws: (any Error).self) { try Handoff.decode(Handoff.Request.self, from: Data(#"{"command":"save","path":"/a.md"}"#.utf8)) }
    }

    @Test func refusesValuesOfTheWrongType() {
        #expect(throws: (any Error).self) { try Handoff.decode(Handoff.Request.self, from: Data(#"{"command":"show","path":42}"#.utf8)) }
        #expect(throws: (any Error).self) { try Handoff.decode(Handoff.Request.self, from: Data(#"{"command":"open","path":"/a.md","activate":"yes"}"#.utf8)) }
        #expect(throws: (any Error).self) { try Handoff.decode(Handoff.Request.self, from: Data("[]".utf8)) }
    }

    @Test func refusesPathsWithNulAndLineSeparators() throws {
        #expect(throws: Handoff.Failure.self) { try Handoff.checkedFile("/tmp/a\0.md") }
        let folder = try temporaryFolder()
        let file = folder.appendingPathComponent("a\u{2028}b;$(rm).md")
        try Data("# x".utf8).write(to: file)
        // An odd name is fine when the file is real; it is never run.
        #expect(try Handoff.checkedFile(file.path).lastPathComponent == file.lastPathComponent)
        #expect(throws: Handoff.Failure.self) { try Handoff.checkedFile(folder.appendingPathComponent("x\u{0085}.md").path) }
    }

    @Test func escapesControlCharactersForATerminal() {
        #expect(Handoff.terminalSafe("a\u{1B}[2Jb\u{7}\u{0085}\u{2028}\u{9B}c\n\td") == "a\\u{1b}[2Jb\\u{7}\\u{85}\\u{2028}\\u{9b}c\n\td")
        #expect(Handoff.terminalSafe("Plain é ✓") == "Plain é ✓")
    }

    @Test func boundsTheLargestRequest() throws {
        let folder = URL(fileURLWithPath: "/tmp/dsb-\(getpid())-\(UUID().uuidString.prefix(4))")
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("b.sock")
        let listener = try Handoff.listen(at: url)
        defer { close(listener) }
        let client = try Handoff.connect(to: url)
        let server = accept(listener, nil, nil)
        defer { close(client); close(server) }
        // A worst-case request: a line without a line break that keeps going.
        let writer = Thread { _ = Handoff.writeAll(client, Data(repeating: 0x41, count: 4 * Handoff.maximumRequestLength)) }
        writer.start()
        let start = Date()
        #expect(Handoff.readLine(server, limit: Handoff.maximumRequestLength) == nil)
        #expect(Date().timeIntervalSince(start) < 1)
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
