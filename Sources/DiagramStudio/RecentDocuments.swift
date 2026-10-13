import Foundation
import Combine

@MainActor
final class RecentDocuments: ObservableObject {
    @Published private(set) var urls: [URL]
    private let defaultsKey = "DiagramStudio.recentDocuments"

    init() {
        urls = (UserDefaults.standard.stringArray(forKey: defaultsKey) ?? [])
            .map(URL.init(fileURLWithPath:))
            .filter { FileManager.default.fileExists(atPath: $0.path) }
    }

    func add(_ url: URL) {
        let normalized = url.standardizedFileURL
        urls.removeAll { $0.standardizedFileURL == normalized }
        urls.insert(normalized, at: 0)
        urls = Array(urls.prefix(10))
        UserDefaults.standard.set(urls.map(\.path), forKey: defaultsKey)
    }

    func clear() {
        urls.removeAll()
        UserDefaults.standard.removeObject(forKey: defaultsKey)
    }
}
