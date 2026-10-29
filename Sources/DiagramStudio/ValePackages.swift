import CryptoKit
import DiagramStudioCore
import Foundation
import os

// Get Styles in the Checks window: Vale packages from GitHub. The app ships
// a catalogue (Resources/Vale/Packages.json) and downloads a package only
// when the user asks. It takes the latest release of the package's GitHub
// repository and checks the zip file against the SHA-256 digest that
// GitHub's release API publishes; a catalogue package without a digest is
// refused. Add from URL takes any GitHub repository or zip URL, and asks
// before it installs a zip that no digest checks. The zip goes through the
// same checks as Import (ZipArchive and ValeStyleImport): nothing runs, no
// links, no paths that leave the archive, size limits, valid names.
// Updates are only looked for when the user asks, or weekly when the user
// turned that on, and are never installed without the user.

/// The catalogue of Vale packages that the app offers.
struct ValePackageCatalog: Decodable, Equatable {
    struct Entry: Decodable, Equatable, Identifiable {
        /// The style's name: the folder in the package's zip.
        var id: String
        var name: String
        var description: String
        /// ISO 639 codes, such as `en`.
        var languages: [String]
        /// An SPDX identifier, such as `MIT`.
        var licence: String
        var homepage: URL
        /// `owner/repository` on GitHub.
        var repository: String
        /// The name of the release's zip file.
        var asset: String

        var repositoryURL: URL { URL(string: "https://github.com/\(repository)")! } // Not localised: URL
    }

    var version: Int
    var packages: [Entry]

    enum Failure: LocalizedError, Equatable {
        case invalid(String)

        var errorDescription: String? {
            switch self {
            case .invalid(let detail): String(localized: "The catalogue of styles is damaged: \(detail)")
            }
        }
    }

    /// Reads a catalogue and checks each entry: a valid style name, a GitHub
    /// repository, a zip file and HTTPS pages.
    static func read(_ data: Data) throws -> ValePackageCatalog {
        let catalogue: ValePackageCatalog
        do { catalogue = try JSONDecoder().decode(ValePackageCatalog.self, from: data) } catch { throw Failure.invalid(error.localizedDescription) }
        var seen: Set<String> = []
        for entry in catalogue.packages {
            guard ValeStyle.isValidName(entry.id), !ValeStyle.reservedNames.contains(entry.id.lowercased()) else { throw Failure.invalid(entry.id) }
            guard seen.insert(entry.id.lowercased()).inserted else { throw Failure.invalid(entry.id) }
            guard GitHubRepository(entry.repository) != nil else { throw Failure.invalid(entry.repository) }
            guard ValePackageSource.isAssetName(entry.asset) else { throw Failure.invalid(entry.asset) }
            guard entry.homepage.scheme == "https" else { throw Failure.invalid(entry.homepage.absoluteString) }
            guard !entry.licence.isEmpty, !entry.name.isEmpty else { throw Failure.invalid(entry.id) }
        }
        return catalogue
    }

    /// The catalogue in the app.
    static let bundled: ValePackageCatalog = {
        guard let url = BuiltInVale.packageCatalogue, let data = try? Data(contentsOf: url), let catalogue = try? read(data) else {
            return ValePackageCatalog(version: 1, packages: [])
        }
        return catalogue
    }()
}

/// `owner/repository` on GitHub, checked so it can go into an API path.
struct GitHubRepository: Codable, Hashable, CustomStringConvertible {
    var owner: String
    var name: String

    init?(_ text: String) {
        let parts = text.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard parts.count == 2, parts.allSatisfy(Self.isValidPart) else { return nil }
        owner = parts[0]
        name = parts[1]
    }

    /// GitHub's names: ASCII letters, digits, `-`, `_` and `.`, not `.` or `..`.
    static func isValidPart(_ part: String) -> Bool {
        guard !part.isEmpty, part.count <= 100, part != ".", part != ".." else { return false }
        return part.unicodeScalars.allSatisfy { $0.isASCII && (CharacterSet.alphanumerics.contains($0) || "-_.".unicodeScalars.contains($0)) }
    }

    var description: String { "\(owner)/\(name)" }
}

/// A release of a GitHub repository, as GitHub's REST API gives it.
struct GitHubRelease: Decodable, Equatable {
    struct Asset: Decodable, Equatable {
        var name: String
        var url: URL
        var size: Int
        /// `sha256:` and the hex digest, which GitHub publishes for files
        /// uploaded since June 2025. Older files have none.
        var digest: String?

        private enum CodingKeys: String, CodingKey { case name, url = "browser_download_url", size, digest } // Not localised: JSON keys

        init(name: String, url: URL, size: Int, digest: String?) {
            self.name = name
            self.url = url
            self.size = size
            self.digest = digest
        }

        /// The SHA-256 digest in lower-case hex, or nil without a valid one.
        var sha256: String? {
            guard let digest, digest.lowercased().hasPrefix("sha256:") else { return nil }
            let hex = digest.dropFirst("sha256:".count).lowercased()
            return hex.count == 64 && hex.allSatisfy(\.isHexDigit) ? hex : nil
        }
    }

    var tag: String
    var assets: [Asset]

    private enum CodingKeys: String, CodingKey { case tag = "tag_name", assets } // Not localised: JSON keys

    init(tag: String, assets: [Asset]) {
        self.tag = tag
        self.assets = assets
    }

    /// The zip files of the release.
    var zipAssets: [Asset] { assets.filter { ValePackageSource.isAssetName($0.name) } }
}

/// Where a package comes from: a GitHub release's zip file, or a zip URL.
enum ValePackageSource: Codable, Hashable {
    /// The latest release's asset, or the asset of a tag.
    case github(GitHubRepository, asset: String?, tag: String?)
    case zip(URL)

    enum Failure: LocalizedError, Equatable {
        case invalidURL
        case insecureURL

        var errorDescription: String? {
            switch self {
            case .invalidURL: String(localized: "Enter the address of a GitHub repository, such as https://github.com/vale-cli/Microsoft, or of a zip file.")
            case .insecureURL: String(localized: "The address must start with https://, so nobody can change the file on its way.")
            }
        }
    }

    static func isAssetName(_ name: String) -> Bool {
        name.lowercased().hasSuffix(".zip") && !name.contains("/") && !name.contains("\\") && name.count <= 200
    }

    /// Reads what the user typed in Add from URL: a GitHub repository, a
    /// release or a release's file on github.com, `owner/repository`, or
    /// the HTTPS address of a zip file. `allowsLoopback` lets plain HTTP
    /// reach this Mac, for the debug build's checks.
    static func parse(_ text: String, allowsLoopback: Bool = false) throws -> ValePackageSource {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if !text.contains(":"), let repository = GitHubRepository(text.hasSuffix(".git") ? String(text.dropLast(4)) : text) {
            return .github(repository, asset: nil, tag: nil)
        }
        guard let url = URL(string: text), let scheme = url.scheme?.lowercased(), let host = url.host?.lowercased(), !host.isEmpty, url.user == nil, url.password == nil else {
            throw Failure.invalidURL
        }
        guard scheme == "https" || (scheme == "http" && allowsLoopback && isLoopback(host)) else {
            throw scheme == "http" ? Failure.insecureURL : Failure.invalidURL
        }
        if host == "github.com" || host == "www.github.com" {
            var parts = url.path.split(separator: "/").map(String.init)
            if parts.count >= 2, parts[1].hasSuffix(".git") { parts[1] = String(parts[1].dropLast(4)) }
            guard parts.count >= 2, let repository = GitHubRepository("\(parts[0])/\(parts[1])") else { throw Failure.invalidURL }
            let rest = Array(parts.dropFirst(2))
            // releases/download/<tag>/<file>.zip, releases/tag/<tag>, or the repository.
            if rest.count == 4, rest[0] == "releases", rest[1] == "download", isAssetName(rest[3]) {
                return .github(repository, asset: rest[3], tag: rest[2])
            }
            if rest.count == 3, rest[0] == "releases", rest[1] == "tag" {
                return .github(repository, asset: nil, tag: rest[2])
            }
            if rest.isEmpty || rest == ["releases"] || rest == ["releases", "latest"] {
                return .github(repository, asset: nil, tag: nil)
            }
            if rest.first == "archive" { throw Failure.invalidURL }
            throw Failure.invalidURL
        }
        return .zip(url)
    }

    static func isLoopback(_ host: String) -> Bool {
        ["127.0.0.1", "localhost", "::1", "[::1]"].contains(host.lowercased())
    }

    /// The text that the sheet shows for the source.
    var title: String {
        switch self {
        case .github(let repository, let asset, let tag):
            var text = repository.description
            if let tag { text += " " + tag }
            if let asset { text += " (\(asset))" }
            return text
        case .zip(let url):
            return url.absoluteString
        }
    }
}

/// What can go wrong with a download.
enum ValePackageError: LocalizedError, Equatable {
    case http(Int)
    case rateLimited
    case notFound
    case tooLarge
    case noZip
    case severalZips([String])
    case assetMissing(String)
    case noDigest(String)
    case digestMismatch
    case insecureRedirect
    case network(String)
    case unreadable

    var errorDescription: String? {
        switch self {
        case .http(let status): String(localized: "The server answered with status \(status).")
        case .rateLimited: String(localized: "GitHub allows only a few requests per hour without an account. Try again later.")
        case .notFound: String(localized: "GitHub has no release for this repository.")
        case .tooLarge: String(localized: "The download is too large. A style can be at most 50 MB.")
        case .noZip: String(localized: "The release has no zip file.")
        case .severalZips(let names): String(localized: "The release has several zip files: \(ListFormatter.localizedString(byJoining: names)). Choose one.")
        case .assetMissing(let name): String(localized: "The latest release has no file named \(name).")
        case .noDigest(let name): String(localized: "GitHub publishes no SHA-256 checksum for \(name), so Diagram Studio cannot check that the download is the file that was published. It does not install it from the catalogue. You can still add it with Add from URL, which warns you first.")
        case .digestMismatch: String(localized: "The download did not pass its SHA-256 check, so it was not installed.")
        case .insecureRedirect: String(localized: "The server sent the download to an address without https://, so it was stopped.")
        case .network(let message): String(localized: "The download failed: \(message)")
        case .unreadable: String(localized: "GitHub’s answer could not be read.")
        }
    }
}

/// Talks to GitHub and downloads zip files: URLSession with an ephemeral
/// configuration, no cookies, no cache and time limits. Tests give it a
/// session with a URLProtocol of their own, so they need no network.
struct ValePackageClient: Sendable {
    /// GitHub's REST API. The debug server can point it at a local server.
    var apiBase = URL(string: "https://api.github.com")! // Not localised: URL
    /// Lets plain HTTP reach this Mac, for the debug build's checks.
    var allowsLoopback = false
    var session: URLSession = Self.makeSession()

    /// The largest answer of the API.
    static let apiLimit = 5_000_000
    /// The largest download: the largest zip that Import reads.
    var downloadLimit = ZipArchive.Limits().archiveSize

    static func makeSession(protocolClasses: [AnyClass]? = nil) -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieAcceptPolicy = .never
        configuration.httpShouldSetCookies = false
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.timeoutIntervalForRequest = 30
        configuration.timeoutIntervalForResource = 120
        configuration.waitsForConnectivity = false
        if let protocolClasses { configuration.protocolClasses = protocolClasses + (configuration.protocolClasses ?? []) }
        return URLSession(configuration: configuration)
    }

    /// The latest release, or the release of a tag.
    func release(of repository: GitHubRepository, tag: String? = nil) async throws -> GitHubRelease {
        var url = apiBase.appendingPathComponent("repos").appendingPathComponent(repository.owner).appendingPathComponent(repository.name).appendingPathComponent("releases")
        if let tag {
            guard GitHubRepository.isValidPart(tag) else { throw ValePackageError.notFound }
            url = url.appendingPathComponent("tags").appendingPathComponent(tag)
        } else {
            url = url.appendingPathComponent("latest")
        }
        let data = try await get(url, limit: Self.apiLimit, accept: "application/vnd.github+json") // Not localised: media type
        guard let release = try? JSONDecoder().decode(GitHubRelease.self, from: data) else { throw ValePackageError.unreadable }
        return release
    }

    /// The SPDX identifier of a repository's licence, or nil.
    func licence(of repository: GitHubRepository) async -> String? {
        let url = apiBase.appendingPathComponent("repos").appendingPathComponent(repository.owner).appendingPathComponent(repository.name)
        struct Repository: Decodable {
            struct Licence: Decodable { var spdx_id: String? }
            var license: Licence?
        }
        guard let data = try? await get(url, limit: Self.apiLimit, accept: "application/vnd.github+json"), // Not localised: media type
              let id = (try? JSONDecoder().decode(Repository.self, from: data))?.license?.spdx_id, id != "NOASSERTION" else { return nil }
        return id
    }

    /// Downloads a file of at most `limit` bytes.
    func download(_ url: URL) async throws -> Data {
        try await get(url, limit: downloadLimit, accept: "application/octet-stream") // Not localised: media type
    }

    private func get(_ url: URL, limit: Int, accept: String) async throws -> Data {
        guard isAllowed(url) else { throw ValePackageError.insecureRedirect }
        var request = URLRequest(url: url)
        request.setValue(accept, forHTTPHeaderField: "Accept") // Not localised: header
        request.setValue("DiagramStudio", forHTTPHeaderField: "User-Agent") // Not localised: header
        request.httpShouldHandleCookies = false
        let guardian = RedirectGuard(allowsLoopback: allowsLoopback)
        let bytes: URLSession.AsyncBytes
        let response: URLResponse
        do {
            (bytes, response) = try await session.bytes(for: request, delegate: guardian)
        } catch {
            if guardian.refused { throw ValePackageError.insecureRedirect }
            throw ValePackageError.network(error.localizedDescription)
        }
        // A refused redirect ends with the redirect's own answer.
        if guardian.refused { throw ValePackageError.insecureRedirect }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        if status == 403 || status == 429, (response as? HTTPURLResponse)?.value(forHTTPHeaderField: "X-RateLimit-Remaining") == "0" || status == 429 {
            throw ValePackageError.rateLimited
        }
        if status == 404 { throw ValePackageError.notFound }
        guard status == 200 else { throw ValePackageError.http(status) }
        if response.expectedContentLength > Int64(limit) { throw ValePackageError.tooLarge }
        var data = Data()
        data.reserveCapacity(min(max(Int(response.expectedContentLength), 0), limit))
        do {
            for try await byte in bytes {
                data.append(byte)
                if data.count > limit { throw ValePackageError.tooLarge }
            }
        } catch let error as ValePackageError {
            throw error
        } catch {
            throw ValePackageError.network(error.localizedDescription)
        }
        return data
    }

    private func isAllowed(_ url: URL) -> Bool {
        RedirectGuard.isAllowed(url, allowsLoopback: allowsLoopback)
    }

    /// Stops a redirect to an address without HTTPS.
    private final class RedirectGuard: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
        let allowsLoopback: Bool
        private let lock = NSLock()
        private var _refused = false
        var refused: Bool { lock.withLock { _refused } }

        init(allowsLoopback: Bool) { self.allowsLoopback = allowsLoopback }

        static func isAllowed(_ url: URL, allowsLoopback: Bool) -> Bool {
            let scheme = url.scheme?.lowercased()
            return scheme == "https" || (scheme == "http" && allowsLoopback && ValePackageSource.isLoopback(url.host ?? ""))
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest) async -> URLRequest? {
            guard let url = request.url, Self.isAllowed(url, allowsLoopback: allowsLoopback) else {
                lock.withLock { _refused = true }
                return nil
            }
            return request
        }
    }
}

/// A downloaded package, checked and read, that waits for the user to
/// read its licence and install it.
struct ValePackageDownload: Identifiable {
    let id = UUID()
    var source: ValePackageSource
    /// The release's tag, or nil for a zip URL.
    var version: String?
    /// The SHA-256 digest that the download matched, or nil when nothing
    /// published one.
    var verifiedDigest: String?
    /// The download's own digest.
    var digest: String
    var styles: [ValeStyleImport.Style]
    /// An SPDX identifier from the catalogue or GitHub, or nil.
    var licence: String?
    /// The text of a licence file in the zip, or nil.
    var licenceText: String?
    var catalogueID: String?

    var isVerified: Bool { verifiedDigest != nil }
    var styleNames: [String] { styles.map(\.name) }
    var ruleCount: Int { styles.reduce(0) { $0 + $1.ruleCount } }
}

/// The steps between a download and its installation, without a window.
enum ValePackageInstaller {
    /// The SHA-256 digest of data in lower-case hex.
    static func sha256(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    /// Checks a download against a published digest.
    static func verify(_ data: Data, digest: String) throws {
        guard sha256(data) == digest.lowercased() else { throw ValePackageError.digestMismatch }
    }

    /// Reads the styles of a zip with Import's checks. A package's profiles
    /// and settings are left out: a download only adds styles.
    static func read(_ data: Data, name: String) throws -> (styles: [ValeStyleImport.Style], licenceText: String?) {
        let files = try ZipArchive.read(data)
        let result = try ValeStyleImport.styles(in: files, name: name)
        guard !result.styles.isEmpty else { throw ValeStyleImport.Failure.noStyle }
        return (result.styles, licenceText(in: files, styles: result.styles))
    }

    /// The text of a licence file: in a style's folder, or else the one
    /// nearest to the top of the zip.
    static func licenceText(in files: [String: Data], styles: [ValeStyleImport.Style]) -> String? {
        let names = ["LICENSE", "LICENCE", "COPYING"]
        func isLicence(_ file: String) -> Bool {
            let base = ((file as NSString).lastPathComponent as NSString).deletingPathExtension.uppercased()
            return names.contains(base)
        }
        for style in styles {
            if let (_, data) = style.files.first(where: { isLicence($0.key) }) { return text(data) }
        }
        let candidates = files.keys.filter(isLicence).sorted { ($0.split(separator: "/").count, $0) < ($1.split(separator: "/").count, $1) }
        return candidates.first.flatMap { files[$0] }.flatMap(text)
    }

    private static func text(_ data: Data) -> String? {
        guard data.count <= 200_000, let text = String(data: data, encoding: .utf8) else { return nil }
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// The name for styles at the top of a zip: the file's name.
    static func archiveName(_ fileName: String) -> String {
        (fileName as NSString).deletingPathExtension
    }

    /// Whether `latest` is a newer version than `installed`. Tags such as
    /// `v0.15.1` compare by their numbers; other tags count as newer when
    /// they differ.
    static func isNewer(_ latest: String, than installed: String) -> Bool {
        guard latest != installed else { return false }
        let a = numbers(latest), b = numbers(installed)
        guard !a.isEmpty, !b.isEmpty else { return true }
        for index in 0..<max(a.count, b.count) {
            let x = index < a.count ? a[index] : 0, y = index < b.count ? b[index] : 0
            if x != y { return x > y }
        }
        return false
    }

    private static func numbers(_ tag: String) -> [Int] {
        var text = Substring(tag)
        if text.first == "v" || text.first == "V" { text = text.dropFirst() }
        let parts = text.split(separator: ".")
        let values = parts.map { part in Int(part.prefix(while: \.isNumber)) }
        guard !values.isEmpty, values.allSatisfy({ $0 != nil }) else { return [] }
        return values.compactMap { $0 }
    }
}

/// A package that the user installed: where it came from and which
/// version. ChecksLibrary keeps them in Packages.json.
struct InstalledPackage: Codable, Equatable {
    var style: String
    var source: ValePackageSource
    var version: String?
    /// The SHA-256 digest of the zip file.
    var digest: String
    /// Whether a published digest checked the zip.
    var verified: Bool
    var licence: String?
    var catalogueID: String?
    var installed: Date
}

/// The package part of the Checks window: the catalogue, downloads, the
/// installed packages and their updates.
@MainActor
final class ValePackageStore: ObservableObject {
    static let shared = ValePackageStore(library: .shared, defaults: .standard)

    /// Check for style updates weekly; off until the user turns it on.
    static let weeklyKey = "checkStyleUpdatesWeekly"
    static let lastCheckKey = "lastStyleUpdateCheck"
    static let week: TimeInterval = 7 * 24 * 60 * 60

    private static let log = Logger(subsystem: "com.adaptiveconstant.diagramstudio", category: "Checkers") // Not localised: log

    let library: ChecksLibrary
    private let defaults: UserDefaults
    var client = ValePackageClient()
    @Published var catalogue = ValePackageCatalog.bundled
    /// The latest release of installed packages that have a newer one, by style.
    @Published private(set) var updates: [String: String] = [:]
    @Published private(set) var isCheckingForUpdates = false
    @Published private(set) var updateFailure: String?
    @Published private(set) var lastCheck: Date?

    init(library: ChecksLibrary, defaults: UserDefaults) {
        self.library = library
        self.defaults = defaults
        lastCheck = defaults.object(forKey: Self.lastCheckKey) as? Date
    }

    var checksWeekly: Bool {
        get { defaults.bool(forKey: Self.weeklyKey) }
        set { objectWillChange.send(); defaults.set(newValue, forKey: Self.weeklyKey) }
    }

    /// The installed package of a style, if it came from a download.
    func installed(_ style: String) -> InstalledPackage? {
        library.packages.first { $0.style == style }
    }

    // MARK: Downloads

    /// Downloads a catalogue package's latest release and checks it. It
    /// refuses a release whose file has no published digest.
    func download(_ entry: ValePackageCatalog.Entry) async throws -> ValePackageDownload {
        guard let repository = GitHubRepository(entry.repository) else { throw ValePackageSource.Failure.invalidURL }
        var download = try await download(.github(repository, asset: entry.asset, tag: nil), requiresDigest: true)
        download.licence = entry.licence
        download.catalogueID = entry.id
        return download
    }

    /// Finds the zip files of a source. A GitHub release with several zip
    /// files gives them all, so the user can choose.
    func assets(of source: ValePackageSource) async throws -> (release: GitHubRelease, assets: [GitHubRelease.Asset])? {
        guard case .github(let repository, let asset, let tag) = source else { return nil }
        let release = try await client.release(of: repository, tag: tag)
        if let asset {
            guard let found = release.assets.first(where: { $0.name == asset }) else { throw ValePackageError.assetMissing(asset) }
            return (release, [found])
        }
        let zips = release.zipAssets
        guard !zips.isEmpty else { throw ValePackageError.noZip }
        return (release, zips)
    }

    /// Downloads and checks a package. From GitHub, the file's published
    /// digest must match; without one, `requiresDigest` refuses it, and
    /// otherwise the download is marked as not verified. A zip URL has no
    /// digest.
    func download(_ source: ValePackageSource, requiresDigest: Bool) async throws -> ValePackageDownload {
        switch source {
        case .github(let repository, _, _):
            guard let (release, assets) = try await assets(of: source), let asset = assets.first else { throw ValePackageError.noZip }
            guard assets.count == 1 || source.asset != nil else { throw ValePackageError.severalZips(assets.map(\.name)) }
            if requiresDigest, asset.sha256 == nil { throw ValePackageError.noDigest(asset.name) }
            guard asset.size <= client.downloadLimit else { throw ValePackageError.tooLarge }
            let data = try await client.download(asset.url)
            if let digest = asset.sha256 { try ValePackageInstaller.verify(data, digest: digest) }
            let (styles, licenceText) = try ValePackageInstaller.read(data, name: ValePackageInstaller.archiveName(asset.name))
            let licence = await client.licence(of: repository)
            return ValePackageDownload(source: .github(repository, asset: asset.name, tag: nil), version: release.tag, verifiedDigest: asset.sha256,
                                       digest: ValePackageInstaller.sha256(data), styles: styles, licence: licence, licenceText: licenceText)
        case .zip(let url):
            if requiresDigest { throw ValePackageError.noDigest(url.lastPathComponent) }
            let data = try await client.download(url)
            let name = ValePackageInstaller.archiveName(url.lastPathComponent.isEmpty ? "Style" : url.lastPathComponent) // Not localised: fallback name
            let (styles, licenceText) = try ValePackageInstaller.read(data, name: name)
            return ValePackageDownload(source: source, version: nil, verifiedDigest: nil, digest: ValePackageInstaller.sha256(data),
                                       styles: styles, licence: nil, licenceText: licenceText)
        }
    }

    /// Installs a checked download, after `confirm` agreed to replace
    /// styles of the same name, and records where it came from.
    @discardableResult
    func install(_ download: ValePackageDownload, confirm: ([String]) -> Bool = { _ in true }) throws -> [String] {
        // Whole seconds, as Packages.json keeps them.
        let date = Date(timeIntervalSince1970: Date().timeIntervalSince1970.rounded(.down))
        let names = try library.installStyles(download.styles, confirm: confirm) { style in
            InstalledPackage(style: style, source: download.source, version: download.version, digest: download.digest,
                             verified: download.isVerified, licence: download.licence, catalogueID: download.catalogueID, installed: date)
        }
        for name in names { updates[name] = nil }
        return names
    }

    /// Moves an installed package's styles to the Trash.
    func uninstall(_ style: String) throws {
        guard let found = library.userStyles.first(where: { $0.name == style }) else { return }
        try library.remove(found)
        updates[style] = nil
    }

    // MARK: Updates

    /// Asks GitHub for the latest release of each installed package from
    /// GitHub, and keeps those that are newer. It installs nothing.
    func checkForUpdates() async {
        guard !isCheckingForUpdates else { return }
        isCheckingForUpdates = true
        updateFailure = nil
        defer { isCheckingForUpdates = false }
        var found: [String: String] = [:]
        var failures: [String] = []
        var releases: [GitHubRepository: GitHubRelease] = [:]
        for package in library.packages {
            guard case .github(let repository, _, _) = package.source, let version = package.version else { continue }
            do {
                let release: GitHubRelease
                if let known = releases[repository] { release = known } else {
                    release = try await client.release(of: repository)
                    releases[repository] = release
                }
                if ValePackageInstaller.isNewer(release.tag, than: version) { found[package.style] = release.tag }
            } catch {
                failures.append("\(repository): \(error.localizedDescription)")
                if error as? ValePackageError == .rateLimited { break }
            }
        }
        updates = found
        updateFailure = failures.isEmpty ? nil : failures.joined(separator: "\n")
        let now = Date()
        lastCheck = now
        defaults.set(now, forKey: Self.lastCheckKey)
    }

    /// Looks for updates when the user turned on the weekly check and the
    /// last check is a week old. Called when the app starts.
    func checkWeeklyIfDue(now: Date = Date()) {
        guard checksWeekly, !library.packages.isEmpty else { return }
        if let lastCheck, now.timeIntervalSince(lastCheck) < Self.week { return }
        Task { await checkForUpdates() }
    }

    /// An installed package's update: the same source, downloaded and checked
    /// as it was installed. A package that a digest checked must have one again.
    func downloadUpdate(_ package: InstalledPackage) async throws -> ValePackageDownload {
        guard case .github(let repository, let asset, _) = package.source else { throw ValePackageError.noZip }
        var download = try await download(.github(repository, asset: asset, tag: nil), requiresDigest: package.verified)
        download.catalogueID = package.catalogueID
        if let licence = package.licence, package.catalogueID != nil { download.licence = licence }
        return download
    }
}

private extension ValePackageSource {
    var asset: String? {
        if case .github(_, let asset, _) = self { return asset }
        return nil
    }
}
