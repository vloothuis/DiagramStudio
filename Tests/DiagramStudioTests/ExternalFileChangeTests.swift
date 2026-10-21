import Foundation
import Testing
@testable import DiagramStudio
@testable import DiagramStudioCore

struct ExternalFileChangeTests {
    private let known = Date(timeIntervalSince1970: 1_000)
    private let later = Date(timeIntervalSince1970: 2_000)

    private func change(exists: Bool = true, date: Date?, unsaved: Bool = false, contentsMatch: Bool = false) -> ExternalFileChange {
        ExternalFileChange(fileExists: exists, modificationDate: date, knownModificationDate: known, hasUnsavedChanges: unsaved) { contentsMatch }
    }

    @Test func ignoresAnUnchangedFile() {
        #expect(change(date: known) == .none)
        #expect(change(date: known, unsaved: true) == .none)
    }

    @Test func readsContentsOnlyWhenTheDateChanged() {
        var reads = 0
        _ = ExternalFileChange(fileExists: true, modificationDate: known, knownModificationDate: known, hasUnsavedChanges: false) { reads += 1; return false }
        #expect(reads == 0)
        _ = ExternalFileChange(fileExists: true, modificationDate: later, knownModificationDate: known, hasUnsavedChanges: false) { reads += 1; return false }
        #expect(reads == 1)
    }

    @Test func onlyUpdatesTheDateWhenContentsMatch() {
        #expect(change(date: later, contentsMatch: true) == .touched)
        #expect(change(date: later, unsaved: true, contentsMatch: true) == .touched)
    }

    @Test func reloadsWithoutUnsavedChanges() {
        #expect(change(date: later) == .reload)
        #expect(change(date: nil) == .reload)
    }

    @Test func asksWhenBothVersionsChanged() {
        #expect(change(date: later, unsaved: true) == .conflict)
    }

    @Test func reportsAMissingFile() {
        #expect(change(exists: false, date: nil) == .deleted)
        #expect(change(exists: false, date: nil, unsaved: true) == .deleted)
    }

    @Test func recognizesTrashFolders() {
        #expect(ExternalFileChange.isInTrash(URL(fileURLWithPath: "/Users/me/.Trash/a.puml")))
        #expect(ExternalFileChange.isInTrash(URL(fileURLWithPath: "/Volumes/Disk/.Trashes/501/a.md")))
        #expect(!ExternalFileChange.isInTrash(URL(fileURLWithPath: "/Users/me/Trash/a.md")))
    }
}
