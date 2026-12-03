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
        if let old = defaults.persistentDomain(forName: identifier), !old.isEmpty {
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

/// Removes the engines that earlier versions downloaded: the native PlantUML
/// engine with the records of its server processes, and pandoc. It also
/// removes the settings for their locations. The app now bundles PlantUML
/// and pandoc. A pandoc on the PATH or from Homebrew is not touched.
enum LegacyEngines {
    static let settingsKeys = ["plantumlNativePath", "plantumlJarPath", "pandocPath"]
    /// Folders in Application Support that only the old engines used.
    static let folders = ["DiagramStudio/engines/plantuml", "DiagramStudio/servers", "DiagramStudio/engines/pandoc"]

    static func remove(defaults: UserDefaults = .standard,
                       applicationSupport: URL? = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first) {
        for key in settingsKeys { defaults.removeObject(forKey: key) }
        guard let applicationSupport else { return }
        for folder in folders {
            try? FileManager.default.removeItem(at: applicationSupport.appendingPathComponent(folder, isDirectory: true))
        }
    }
}
