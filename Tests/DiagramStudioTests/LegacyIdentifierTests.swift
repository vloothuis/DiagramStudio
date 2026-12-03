import Foundation
import Testing
@testable import DiagramStudio

struct LegacyIdentifierTests {
    private let old = "DiagramStudioTests-old-\(UUID().uuidString)"
    private let suite = "DiagramStudioTests-\(UUID().uuidString)"
    private let caches = FileManager.default.temporaryDirectory.appendingPathComponent("LegacyIdentifierTests-\(UUID().uuidString)", isDirectory: true)

    // Recent macOS reports a removed persistent domain as empty, not nil.
    private func cleanUp(_ defaults: UserDefaults) {
        defaults.removePersistentDomain(forName: old)
        defaults.removePersistentDomain(forName: suite)
        try? FileManager.default.removeItem(at: caches)
    }

    @Test func movesOldSettingsAndRemovesTheOldCache() throws {
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { cleanUp(defaults) }
        defaults.setPersistentDomain(["pandocPath": "/old/pandoc"], forName: old)
        let oldCache = caches.appendingPathComponent(old).appendingPathComponent("renders", isDirectory: true)
        try FileManager.default.createDirectory(at: oldCache, withIntermediateDirectories: true)

        LegacyIdentifier.migrate(from: old, to: defaults, caches: caches)

        #expect(defaults.string(forKey: "pandocPath") == "/old/pandoc")
        #expect(defaults.persistentDomain(forName: old)?.isEmpty ?? true)
        #expect(!FileManager.default.fileExists(atPath: oldCache.path))
    }

    @Test func keepsSettingsThatAreAlreadySet() throws {
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { cleanUp(defaults) }
        defaults.set("/new/pandoc", forKey: "pandocPath")
        defaults.setPersistentDomain(["pandocPath": "/old/pandoc"], forName: old)

        LegacyIdentifier.migrate(from: old, to: defaults, caches: caches)

        #expect(defaults.string(forKey: "pandocPath") == "/new/pandoc")
        #expect(defaults.persistentDomain(forName: old)?.isEmpty ?? true)
    }
}
