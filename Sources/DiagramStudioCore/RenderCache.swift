import Foundation
import CryptoKit

/// Keeps successful renders, so a diagram that was rendered before shows again
/// without running the engine. Recent results stay in memory, shared by all
/// windows. Every result is also written to disk, so it survives a restart.
/// The key holds everything a result depends on, so a different engine,
/// appearance, theme or source text simply finds nothing.
package final class RenderCache: @unchecked Sendable {
    package struct Key: Hashable {
        package let renderer: String
        package let format: String
        /// Identifies the engine build, for example `PlantUMLEngine.identity`.
        package let engine: String
        /// A dark result differs from a light one of the same source.
        package let appearance: DiagramAppearance
        /// The diagram theme, `DiagramTheme.identity`.
        package let theme: String
        /// The SHA-256 digest of the source text.
        package let sourceHash: String

        package init(renderer: String, format: String, engine: String, appearance: DiagramAppearance = .light, theme: String = DiagramTheme.classic.identity, source: String) {
            self.renderer = renderer
            self.format = format
            self.engine = engine
            self.appearance = appearance
            self.theme = theme
            sourceHash = Self.sha256(source)
        }

        /// A digest of all fields, with the format as the extension.
        package var fileName: String {
            "\(Self.sha256([renderer, format, engine, appearance.rawValue, theme, sourceHash].joined(separator: "\n"))).\(format)"
        }

        private static func sha256(_ text: String) -> String {
            SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
        }
    }

    package static let shared = RenderCache(directory: defaultDirectory)

    package static var defaultDirectory: URL? {
        (try? FileManager.default.url(for: .cachesDirectory, in: .userDomainMask, appropriateFor: nil, create: true))
            .map { directory(inCaches: $0, bundleIdentifier: Bundle.main.bundleIdentifier ?? "DiagramStudio") }
    }

    /// The app's cache folder. The Quick Look extension reads it too.
    package static func directory(inCaches caches: URL, bundleIdentifier: String) -> URL {
        caches.appendingPathComponent(bundleIdentifier, isDirectory: true).appendingPathComponent("renders", isDirectory: true)
    }

    /// The folder for cached files, or nil to keep results in memory only.
    package let directory: URL?
    private let memoryLimit: Int
    private let entryLimit: Int
    private let diskLimit: Int
    private let lock = NSLock()
    private var memory: [Key: Data] = [:]
    /// Keys in memory, from least to most recently used.
    private var order: [Key] = []
    private var memoryBytes = 0

    package init(directory: URL?, memoryLimit: Int = 32 << 20, entryLimit: Int = 256, diskLimit: Int = 100 << 20) {
        self.directory = directory
        self.memoryLimit = memoryLimit
        self.entryLimit = entryLimit
        self.diskLimit = diskLimit
    }

    /// Returns the stored result, or renders and stores it. A failed render is
    /// not stored, so the next request tries again.
    package func data(for key: Key, render: () async throws -> Data) async throws -> Data {
        if let data = data(for: key) { return data }
        let data = try await render()
        store(data, for: key)
        return data
    }

    package func data(for key: Key) -> Data? {
        if let data = memoryData(for: key) { return data }
        guard let url = directory?.appendingPathComponent(key.fileName),
              let data = try? Data(contentsOf: url) else { return nil }
        // Marks the file as recently used, so trimming removes older files first.
        try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: url.path)
        storeInMemory(data, for: key)
        return data
    }

    package func store(_ data: Data, for key: Key) {
        storeInMemory(data, for: key)
        guard let directory else { return }
        // Without the file, only the next launch renders again.
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try data.write(to: directory.appendingPathComponent(key.fileName), options: .atomic)
        } catch { return }
        trimDisk()
    }

    /// The size of the cached files in bytes.
    package func diskSize() -> Int {
        diskEntries().reduce(0) { $0 + $1.size }
    }

    package func clear() {
        lock.lock()
        memory = [:]; order = []; memoryBytes = 0
        lock.unlock()
        for entry in diskEntries() { try? FileManager.default.removeItem(at: entry.url) }
    }

    private func memoryData(for key: Key) -> Data? {
        lock.lock(); defer { lock.unlock() }
        guard let data = memory[key] else { return nil }
        markUsed(key)
        return data
    }

    private func storeInMemory(_ data: Data, for key: Key) {
        guard data.count <= memoryLimit else { return }
        lock.lock(); defer { lock.unlock() }
        if let previous = memory.updateValue(data, forKey: key) { memoryBytes -= previous.count }
        memoryBytes += data.count
        markUsed(key)
        while memoryBytes > memoryLimit || memory.count > entryLimit, !order.isEmpty {
            if let removed = memory.removeValue(forKey: order.removeFirst()) { memoryBytes -= removed.count }
        }
    }

    private func markUsed(_ key: Key) {
        if let index = order.firstIndex(of: key) { order.remove(at: index) }
        order.append(key)
    }

    /// Removes the least recently used files until the cache fits its limit.
    private func trimDisk() {
        var entries = diskEntries()
        var total = entries.reduce(0) { $0 + $1.size }
        guard total > diskLimit else { return }
        entries.sort { $0.date < $1.date }
        for entry in entries where total > diskLimit {
            try? FileManager.default.removeItem(at: entry.url)
            total -= entry.size
        }
    }

    private func diskEntries() -> [(url: URL, size: Int, date: Date)] {
        let keys:[URLResourceKey] = [.fileSizeKey, .contentModificationDateKey]
        guard let directory,
              let files = try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: keys, options: .skipsHiddenFiles) else { return [] }
        return files.compactMap { url in
            guard let values = try? url.resourceValues(forKeys: Set(keys)) else { return nil }
            return (url, values.fileSize ?? 0, values.contentModificationDate ?? .distantPast)
        }
    }
}
