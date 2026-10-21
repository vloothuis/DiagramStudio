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

/// Removes what earlier versions kept for the native PlantUML engine, which
/// they downloaded: the engine, the records of its server processes and the
/// settings for its location. The app now bundles PlantUML.
enum LegacyPlantUMLEngine {
    static let settingsKeys = ["plantumlNativePath", "plantumlJarPath"]
    /// Folders in Application Support that only the old engine used. Pandoc
    /// is in `DiagramStudio/engines/pandoc` and stays.
    static let folders = ["DiagramStudio/engines/plantuml", "DiagramStudio/servers"]

    static func remove(defaults: UserDefaults = .standard,
                       applicationSupport: URL? = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first) {
        for key in settingsKeys { defaults.removeObject(forKey: key) }
        guard let applicationSupport else { return }
        for folder in folders {
            try? FileManager.default.removeItem(at: applicationSupport.appendingPathComponent(folder, isDirectory: true))
        }
    }
}
