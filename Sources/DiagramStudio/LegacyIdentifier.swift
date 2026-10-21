import Foundation

/// Moves what the app kept under its old bundle identifier,
/// com.codex.diagramstudio, to the current one.
enum LegacyIdentifier {
    static let oldIdentifier = "com.codex.diagramstudio"

    /// Copies the old settings into `defaults` when it has none of them yet,
    /// then removes the old settings and the old render cache. The cache is
    /// not moved; the app renders the diagrams again when needed.
    static func migrate(from identifier: String = oldIdentifier, to defaults: UserDefaults = .standard,
                        caches: URL? = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first) {
        if let old = defaults.persistentDomain(forName: identifier) {
            if old.keys.allSatisfy({ defaults.object(forKey: $0) == nil }) {
                for (key, value) in old { defaults.set(value, forKey: key) }
            }
            defaults.removePersistentDomain(forName: identifier)
        }
        if let caches {
            try? FileManager.default.removeItem(at: caches.appendingPathComponent(identifier, isDirectory: true))
        }
    }
}
