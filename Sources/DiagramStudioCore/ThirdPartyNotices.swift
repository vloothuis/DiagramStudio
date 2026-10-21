import Foundation

/// A third-party component of the app or the Quick Look extension, with its
/// licence. `WebEditor/notices/build.js` collects them from the shipped web
/// bundles and writes them to `Resources/Notices/notices.json`.
package struct ThirdPartyNotice: Decodable, Hashable, Identifiable, Sendable {
    package let name: String
    /// One version, or several separated by commas when bundles use different ones.
    package let version: String
    /// An SPDX licence expression, such as `MIT` or `MPL-2.0 OR Apache-2.0`.
    package let license: String
    /// The copyright lines, or an empty string when the licence names none.
    package let copyright: String
    package let url: String
    /// The parts of the app that use the component, such as "Mermaid diagrams".
    package let usedIn: [String]
    /// The resource folders that contain the component, such as "Mermaid".
    package let folders: [String]
    /// What a licence asks to state, such as where to get the source code.
    package let note: String?
    /// False for a program that the app downloads but does not include.
    package let bundled: Bool
    package let licenseText: String

    package var id: String { name }

    /// The project's web page, for a link that opens in the browser.
    package var projectURL: URL? {
        guard let url = URL(string: url), url.scheme == "https" || url.scheme == "http" else { return nil }
        return url
    }
}

package enum ThirdPartyNotices {
    private struct File: Decodable { let components: [ThirdPartyNotice] }

    /// The bundled notices in the order of the file, which sorts them by name.
    /// A notice whose folders are all missing from `resources` is left out,
    /// such as pandoc in the App Store build.
    package static func load(from url: URL? = Bundle.module.url(forResource: "notices", withExtension: "json", subdirectory: "Notices"),
                             resources: URL? = Bundle.module.resourceURL) throws -> [ThirdPartyNotice] {
        guard let url else { throw CocoaError(.fileNoSuchFile) }
        let notices = try JSONDecoder().decode(File.self, from: Data(contentsOf: url)).components
        guard let resources else { return notices }
        return notices.filter { notice in
            notice.folders.isEmpty || notice.folders.contains { FileManager.default.fileExists(atPath: resources.appendingPathComponent($0).path) }
        }
    }

    /// The notices whose name, licence or use contain `query`, ignoring case
    /// and diacritics. An empty query matches all.
    package static func filter(_ notices: [ThirdPartyNotice], query: String) -> [ThirdPartyNotice] {
        let query = query.trimmingCharacters(in: .whitespaces)
        guard !query.isEmpty else { return notices }
        let matches = { (text: String) in text.range(of: query, options: [.caseInsensitive, .diacriticInsensitive]) != nil }
        return notices.filter { matches($0.name) || matches($0.license) || $0.usedIn.contains(where: matches) }
    }
}
