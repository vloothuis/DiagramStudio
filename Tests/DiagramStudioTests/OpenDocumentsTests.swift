import AppKit
import Foundation
import Testing
@testable import DiagramStudio

private func temporaryFile() throws -> URL {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let url = folder.appendingPathComponent("fmt.md")
    try Data("# Fmt\n".utf8).write(to: url)
    return url
}

/// A file is the same through a symbolic link, and other files differ.
@Test func recognisesTheSameFile() throws {
    let url = try temporaryFile()
    defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
    let link = url.deletingLastPathComponent().appendingPathComponent("link.md")
    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: url)
    let other = url.deletingLastPathComponent().appendingPathComponent("other.md")
    try Data("other".utf8).write(to: other)
    #expect(OpenDocuments.isSameFile(url, link))
    #expect(OpenDocuments.isSameFile(url, URL(fileURLWithPath: url.path + "/../fmt.md")))
    #expect(!OpenDocuments.isSameFile(url, other))
}

/// Only a later document for the same file counts as opened twice.
@MainActor @Test func findsTheEarlierDocumentForTheSameFile() throws {
    let url = try temporaryFile()
    defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
    let first = NSDocument(), second = NSDocument(), other = NSDocument()
    first.fileURL = url
    second.fileURL = url
    other.fileURL = url.deletingLastPathComponent().appendingPathComponent("other.md")
    let documents = [other, first, second]
    #expect(OpenDocuments.earlierDocument(showing: url, before: second, in: documents) === first)
    #expect(OpenDocuments.earlierDocument(showing: url, before: first, in: documents) == nil)
    #expect(OpenDocuments.earlierDocument(showing: url, before: other, in: documents) == nil)
}
