import Foundation
import Testing
import DiagramStudioCore
@testable import DiagramStudio

/// A fake server for URLSession: answers from a table of routes by host
/// and path, so the tests need no network. Each test uses a host of its own.
final class StubProtocol: URLProtocol, @unchecked Sendable {
    struct Response {
        var status = 200
        var headers: [String: String] = [:]
        var body = Data()
        /// Sends a redirect to this URL instead.
        var redirect: URL?
    }

    private static let lock = NSLock()
    nonisolated(unsafe) private static var routes: [String: Response] = [:]
    nonisolated(unsafe) private static var requests: [String: Int] = [:]

    static func set(_ url: String, _ response: Response) {
        let url = URL(string: url)!
        lock.withLock { routes[url.host! + url.path] = response }
    }

    static func set(_ url: String, json: Any) {
        set(url, Response(headers: ["Content-Type": "application/json"], body: try! JSONSerialization.data(withJSONObject: json)))
    }

    static func count(_ url: String) -> Int {
        let url = URL(string: url)!
        return lock.withLock { requests[url.host! + url.path] ?? 0 }
    }

    override class func canInit(with request: URLRequest) -> Bool { request.url?.host?.hasSuffix(".test") == true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url else { return }
        let key = url.host! + url.path
        let route = Self.lock.withLock { () -> Response? in
            Self.requests[key, default: 0] += 1
            return Self.routes[key]
        }
        let answer = route ?? Response(status: 404)
        if let target = answer.redirect {
            let response = HTTPURLResponse(url: url, statusCode: 302, httpVersion: "HTTP/1.1", headerFields: ["Location": target.absoluteString])!
            client?.urlProtocol(self, wasRedirectedTo: URLRequest(url: target), redirectResponse: response)
            client?.urlProtocolDidFinishLoading(self)
            return
        }
        var headers = answer.headers
        headers["Content-Length"] = String(answer.body.count)
        let response = HTTPURLResponse(url: url, statusCode: answer.status, httpVersion: "HTTP/1.1", headerFields: headers)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: answer.body)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

private let rule = Data("extends: existence\nmessage: \"Avoid '%s'.\"\nlevel: warning\ntokens:\n  - very\n".utf8)
private let licenceText = "MIT License\n\nCopyright (c) Someone"

/// A package store with a folder, defaults and a fake GitHub of its own.
@MainActor
private struct Fixture {
    let store: ValePackageStore
    let library: ChecksLibrary
    let folder: URL
    let host: String
    var trashed: [URL] { trashBox.urls }
    private let trashBox = TrashBox()

    final class TrashBox { var urls: [URL] = [] }

    init(_ name: String) throws {
        folder = try ValeTestSupport.temporaryFolder(name)
        let defaults = try #require(UserDefaults(suiteName: "\(name)-\(UUID().uuidString)"))
        defaults.set(true, forKey: ChecksLibrary.migratedKey)
        library = ChecksLibrary(root: folder.appendingPathComponent("Vale"), defaults: defaults)
        let box = trashBox
        let trashFolder = folder.appendingPathComponent("Trash", isDirectory: true)
        library.trash = { url in
            try FileManager.default.createDirectory(at: trashFolder, withIntermediateDirectories: true)
            try FileManager.default.moveItem(at: url, to: trashFolder.appendingPathComponent(url.lastPathComponent))
            box.urls.append(url)
        }
        store = ValePackageStore(library: library, defaults: defaults)
        host = "\(name.lowercased())-\(UUID().uuidString.prefix(8).lowercased()).test"
        store.client = ValePackageClient(apiBase: URL(string: "https://\(host)")!, session: ValePackageClient.makeSession(protocolClasses: [StubProtocol.self]))
    }

    /// Publishes a release with one zip file, with or without its digest.
    func publish(_ repository: String, tag: String, asset: String, zip: Data, digest: String?? = .none, size: Int? = nil) {
        let digestValue: Any = digest.map { $0 ?? NSNull() as Any } ?? "sha256:" + ValePackageInstaller.sha256(zip)
        let url = "https://\(host)/download/\(repository)/\(tag)/\(asset)"
        StubProtocol.set("https://\(host)/repos/\(repository)/releases/latest", json: [
            "tag_name": tag,
            "assets": [["name": asset, "browser_download_url": url, "size": size ?? zip.count, "digest": digestValue]],
        ])
        StubProtocol.set("https://\(host)/repos/\(repository)", json: ["license": ["spdx_id": "MIT"]])
        StubProtocol.set(url, StubProtocol.Response(body: zip))
    }

    func entry(_ id: String = "Pkg", repository: String = "owner/pkg") -> ValePackageCatalog.Entry {
        ValePackageCatalog.Entry(id: id, name: id, description: "A test package.", languages: ["en"], licence: "MIT",
                                 homepage: URL(string: "https://example.com")!, repository: repository, asset: "\(id).zip")
    }

    func remove() { try? FileManager.default.removeItem(at: folder) }
}

private func packageZip(_ style: String = "Pkg", extra: [(path: String, data: Data)] = []) -> Data {
    ZipArchive.write([(path: "\(style)/Very.yml", data: rule), (path: "\(style)/meta.json", data: Data("{\"version\": \"1.0\"}".utf8)),
                      (path: "\(style)/LICENSE", data: Data(licenceText.utf8))] + extra)
}

struct ValePackageCatalogTests {
    @Test func readsTheBundledCatalogue() throws {
        let catalogue = ValePackageCatalog.bundled
        #expect(catalogue.packages.map(\.id) == ["Microsoft", "Google", "RedHat", "proselint", "write-good", "alex", "Readability", "Joblint"])
        for entry in catalogue.packages {
            #expect(GitHubRepository(entry.repository) != nil)
            #expect(entry.asset == "\(entry.id).zip")
            #expect(["MIT", "BSD-3-Clause"].contains(entry.licence))
            #expect(entry.homepage.scheme == "https")
            #expect(entry.languages == ["en"])
        }
        // The file in the app reads the same.
        let url = try #require(BuiltInVale.packageCatalogue)
        #expect(try ValePackageCatalog.read(Data(contentsOf: url)) == catalogue)
    }

    @Test func refusesADamagedCatalogue() {
        func catalogue(_ change: (inout [String: Any]) -> Void) -> Data {
            var entry: [String: Any] = ["id": "Pkg", "name": "Pkg", "description": "D", "languages": ["en"], "licence": "MIT",
                                        "homepage": "https://example.com", "repository": "owner/pkg", "asset": "Pkg.zip"]
            change(&entry)
            return try! JSONSerialization.data(withJSONObject: ["version": 1, "packages": [entry]])
        }
        #expect(throws: Never.self) { try ValePackageCatalog.read(catalogue { _ in }) }
        for change: (inout [String: Any]) -> Void in [
            { $0["id"] = "../Evil" }, { $0["id"] = "Vale" }, { $0["id"] = "A=B" },
            { $0["repository"] = "owner/../x" }, { $0["repository"] = "owner" }, { $0["repository"] = "a/b/c" },
            { $0["asset"] = "Pkg.tar.gz" }, { $0["asset"] = "../Pkg.zip" },
            { $0["homepage"] = "http://example.com" }, { $0["licence"] = "" }, { $0["name"] = nil },
        ] {
            #expect(throws: (any Error).self) { try ValePackageCatalog.read(catalogue(change)) }
        }
        #expect(throws: (any Error).self) { try ValePackageCatalog.read(Data("not json".utf8)) }
    }

    @Test func readsAddressesForAddFromURL() throws {
        let repository = try #require(GitHubRepository("vale-cli/Microsoft"))
        #expect(try ValePackageSource.parse("https://github.com/vale-cli/Microsoft") == .github(repository, asset: nil, tag: nil))
        #expect(try ValePackageSource.parse("  https://github.com/vale-cli/Microsoft.git ") == .github(repository, asset: nil, tag: nil))
        #expect(try ValePackageSource.parse("vale-cli/Microsoft") == .github(repository, asset: nil, tag: nil))
        #expect(try ValePackageSource.parse("https://github.com/vale-cli/Microsoft/releases/tag/v0.15.1") == .github(repository, asset: nil, tag: "v0.15.1"))
        #expect(try ValePackageSource.parse("https://github.com/vale-cli/Microsoft/releases/download/v0.15.1/Microsoft.zip")
                == .github(repository, asset: "Microsoft.zip", tag: "v0.15.1"))
        #expect(try ValePackageSource.parse("https://example.com/styles/Mine.zip") == .zip(URL(string: "https://example.com/styles/Mine.zip")!))
        #expect(throws: ValePackageSource.Failure.insecureURL) { try ValePackageSource.parse("http://example.com/Mine.zip") }
        #expect(throws: ValePackageSource.Failure.invalidURL) { try ValePackageSource.parse("file:///etc/Mine.zip") }
        #expect(throws: ValePackageSource.Failure.invalidURL) { try ValePackageSource.parse("https://user:secret@example.com/Mine.zip") }
        #expect(throws: ValePackageSource.Failure.invalidURL) { try ValePackageSource.parse("https://github.com/vale-cli/Microsoft/archive/refs/heads/main.zip") }
        #expect(throws: ValePackageSource.Failure.invalidURL) { try ValePackageSource.parse("not a URL") }
        // Plain HTTP only to this Mac, and only when allowed.
        #expect(throws: ValePackageSource.Failure.insecureURL) { try ValePackageSource.parse("http://127.0.0.1:8000/Mine.zip") }
        #expect(try ValePackageSource.parse("http://127.0.0.1:8000/Mine.zip", allowsLoopback: true) == .zip(URL(string: "http://127.0.0.1:8000/Mine.zip")!))
        #expect(throws: ValePackageSource.Failure.insecureURL) { try ValePackageSource.parse("http://example.com/Mine.zip", allowsLoopback: true) }
    }

    @Test func comparesVersions() {
        #expect(ValePackageInstaller.isNewer("v0.15.2", than: "v0.15.1"))
        #expect(ValePackageInstaller.isNewer("v0.16.0", than: "v0.15.10"))
        #expect(ValePackageInstaller.isNewer("v1.0", than: "0.9.9"))
        #expect(ValePackageInstaller.isNewer("v681", than: "v680"))
        #expect(!ValePackageInstaller.isNewer("v0.15.1", than: "v0.15.1"))
        #expect(!ValePackageInstaller.isNewer("v0.15.0", than: "v0.15.1"))
        #expect(!ValePackageInstaller.isNewer("v1.0.0", than: "v1.0"))
        // Tags without numbers are newer when they differ.
        #expect(ValePackageInstaller.isNewer("latest-2", than: "latest-1"))
        #expect(!ValePackageInstaller.isNewer("same", than: "same"))
    }

    @Test func readsDigests() {
        let asset = { (digest: String?) in GitHubRelease.Asset(name: "A.zip", url: URL(string: "https://x.test/A.zip")!, size: 1, digest: digest) }
        let hex = String(repeating: "ab", count: 32)
        #expect(asset("sha256:" + hex).sha256 == hex)
        #expect(asset("SHA256:" + hex.uppercased()).sha256 == hex)
        #expect(asset(nil).sha256 == nil)
        #expect(asset("sha1:" + hex).sha256 == nil)
        #expect(asset("sha256:abc").sha256 == nil)
    }
}

@MainActor
struct ValePackageDownloadTests {
    @Test func installsAPackageWithAGoodDigest() async throws {
        let fixture = try Fixture("GoodDigest")
        defer { fixture.remove() }
        let zip = packageZip()
        fixture.publish("owner/pkg", tag: "v1.0.0", asset: "Pkg.zip", zip: zip)
        let download = try await fixture.store.download(fixture.entry())
        #expect(download.isVerified)
        #expect(download.version == "v1.0.0")
        #expect(download.styleNames == ["Pkg"])
        #expect(download.licence == "MIT")
        #expect(download.licenceText == licenceText)
        // Nothing is installed before the user agrees.
        #expect(fixture.library.userStyles.isEmpty)
        #expect(try fixture.store.install(download) == ["Pkg"])
        #expect(fixture.library.userStyles.map(\.name) == ["Pkg"])
        #expect(fixture.library.settings.isEnabled(fixture.library.userStyles[0]))
        let package = try #require(fixture.store.installed("Pkg"))
        #expect(package.version == "v1.0.0")
        #expect(package.verified)
        #expect(package.digest == ValePackageInstaller.sha256(zip))
        #expect(package.catalogueID == "Pkg")
        #expect(package.source == .github(GitHubRepository("owner/pkg")!, asset: "Pkg.zip", tag: nil))
        // The record stays with the library's files.
        let again = ChecksLibrary(root: fixture.library.root, defaults: try #require(UserDefaults(suiteName: "again-\(UUID().uuidString)")))
        #expect(again.packages == fixture.library.packages)
        // The files are not executable.
        let rule = fixture.library.userStyles[0].folder.appendingPathComponent("Very.yml")
        #expect(!FileManager.default.isExecutableFile(atPath: rule.path))
    }

    @Test func refusesAWrongDigest() async throws {
        let fixture = try Fixture("WrongDigest")
        defer { fixture.remove() }
        fixture.publish("owner/pkg", tag: "v1.0.0", asset: "Pkg.zip", zip: packageZip(), digest: "sha256:" + String(repeating: "0", count: 64))
        await #expect(throws: ValePackageError.digestMismatch) { try await fixture.store.download(fixture.entry()) }
        #expect(fixture.library.userStyles.isEmpty)
    }

    @Test func refusesACataloguePackageWithoutADigest() async throws {
        let fixture = try Fixture("NoDigest")
        defer { fixture.remove() }
        fixture.publish("owner/pkg", tag: "v1.0.0", asset: "Pkg.zip", zip: packageZip(), digest: .some(nil))
        await #expect(throws: ValePackageError.noDigest("Pkg.zip")) { try await fixture.store.download(fixture.entry()) }
        // The download itself never started.
        #expect(StubProtocol.count("https://\(fixture.host)/download/owner/pkg/v1.0.0/Pkg.zip") == 0)
        // Add from URL may take it, marked as not verified.
        let source = try ValePackageSource.parse("owner/pkg")
        let download = try await fixture.store.download(source, requiresDigest: false)
        #expect(!download.isVerified)
        try fixture.store.install(download)
        #expect(fixture.store.installed("Pkg")?.verified == false)
    }

    @Test func refusesOversizedDownloads() async throws {
        let fixture = try Fixture("Oversized")
        defer { fixture.remove() }
        // Random bytes, which deflate cannot make smaller.
        let zip = packageZip(extra: [(path: "Pkg/Big.txt", data: Data((0..<4000).map { _ in UInt8.random(in: 0...255) }))])
        // The release says the file is too large: no download.
        fixture.publish("owner/pkg", tag: "v1.0.0", asset: "Pkg.zip", zip: zip, size: 60_000_000)
        await #expect(throws: ValePackageError.tooLarge) { try await fixture.store.download(fixture.entry()) }
        // The server sends more than the limit, whatever the release says.
        fixture.publish("owner/pkg", tag: "v1.0.0", asset: "Pkg.zip", zip: zip, size: 10)
        fixture.store.client.downloadLimit = 1000
        await #expect(throws: ValePackageError.tooLarge) { try await fixture.store.download(fixture.entry()) }
    }

    @Test func refusesMaliciousZips() async throws {
        let fixture = try Fixture("Malicious")
        defer { fixture.remove() }
        // A path out of the archive, with a good digest.
        fixture.publish("owner/pkg", tag: "v1", asset: "Pkg.zip", zip: ZipArchive.write([(path: "../Evil/Very.yml", data: rule)]))
        await #expect(throws: ZipArchive.Failure.unsafePath("../Evil/Very.yml")) { try await fixture.store.download(fixture.entry()) }
        // A symbolic link: the mode in the central directory says so.
        var linked = [UInt8](ZipArchive.write([(path: "Pkg/Very.yml", data: rule)]))
        let central = try #require((0..<(linked.count - 4)).first { linked[$0] == 0x50 && linked[$0 + 1] == 0x4B && linked[$0 + 2] == 1 && linked[$0 + 3] == 2 })
        let mode = UInt32(0o120777) << 16
        for index in 0..<4 { linked[central + 38 + index] = UInt8((mode >> (8 * UInt32(index))) & 0xFF) }
        fixture.publish("owner/pkg", tag: "v1", asset: "Pkg.zip", zip: Data(linked))
        await #expect(throws: ZipArchive.Failure.link("Pkg/Very.yml")) { try await fixture.store.download(fixture.entry()) }
        // A style name that could change Vale's configuration.
        fixture.publish("owner/pkg", tag: "v1", asset: "Pkg.zip", zip: ZipArchive.write([(path: "Pkg]\n[*/Very.yml", data: rule)]))
        await #expect(throws: ValeStyleImport.Failure.invalidName("Pkg]\n[*")) { try await fixture.store.download(fixture.entry()) }
        // Not a zip at all, and a zip without rules.
        fixture.publish("owner/pkg", tag: "v1", asset: "Pkg.zip", zip: Data("<html>".utf8))
        await #expect(throws: ZipArchive.Failure.notZip) { try await fixture.store.download(fixture.entry()) }
        fixture.publish("owner/pkg", tag: "v1", asset: "Pkg.zip", zip: ZipArchive.write([(path: "README.md", data: Data("Hi".utf8))]))
        await #expect(throws: ValeStyleImport.Failure.noStyle) { try await fixture.store.download(fixture.entry()) }
        #expect(fixture.library.userStyles.isEmpty)
    }

    @Test func showsServerFailures() async throws {
        let fixture = try Fixture("Failures")
        defer { fixture.remove() }
        // No release.
        await #expect(throws: ValePackageError.notFound) { try await fixture.store.download(fixture.entry()) }
        // GitHub's rate limit.
        StubProtocol.set("https://\(fixture.host)/repos/owner/pkg/releases/latest", StubProtocol.Response(status: 403, headers: ["X-RateLimit-Remaining": "0"]))
        await #expect(throws: ValePackageError.rateLimited) { try await fixture.store.download(fixture.entry()) }
        StubProtocol.set("https://\(fixture.host)/repos/owner/pkg/releases/latest", StubProtocol.Response(status: 500))
        await #expect(throws: ValePackageError.http(500)) { try await fixture.store.download(fixture.entry()) }
        StubProtocol.set("https://\(fixture.host)/repos/owner/pkg/releases/latest", StubProtocol.Response(body: Data("{".utf8)))
        await #expect(throws: ValePackageError.unreadable) { try await fixture.store.download(fixture.entry()) }
        // A release without the catalogue's file.
        fixture.publish("owner/pkg", tag: "v1", asset: "Other.zip", zip: packageZip())
        await #expect(throws: ValePackageError.assetMissing("Pkg.zip")) { try await fixture.store.download(fixture.entry()) }
        // A redirect to plain HTTP.
        fixture.publish("owner/pkg", tag: "v1", asset: "Pkg.zip", zip: packageZip())
        StubProtocol.set("https://\(fixture.host)/download/owner/pkg/v1/Pkg.zip", StubProtocol.Response(redirect: URL(string: "http://\(fixture.host)/Pkg.zip")!))
        await #expect(throws: ValePackageError.insecureRedirect) { try await fixture.store.download(fixture.entry()) }
    }

    @Test func choosesAmongSeveralZips() async throws {
        let fixture = try Fixture("Several")
        defer { fixture.remove() }
        let one = packageZip("One"), two = packageZip("Two")
        let base = "https://\(fixture.host)/download"
        StubProtocol.set("https://\(fixture.host)/repos/owner/many/releases/latest", json: [
            "tag_name": "v2",
            "assets": [["name": "One.zip", "browser_download_url": "\(base)/One.zip", "size": one.count, "digest": "sha256:" + ValePackageInstaller.sha256(one)],
                       ["name": "Two.zip", "browser_download_url": "\(base)/Two.zip", "size": two.count, "digest": "sha256:" + ValePackageInstaller.sha256(two)],
                       ["name": "notes.txt", "browser_download_url": "\(base)/notes.txt", "size": 1, "digest": NSNull()]],
        ])
        StubProtocol.set("\(base)/Two.zip", StubProtocol.Response(body: two))
        let source = try ValePackageSource.parse("https://github.com/owner/many")
        let found = try #require(try await fixture.store.assets(of: source))
        #expect(found.assets.map(\.name) == ["One.zip", "Two.zip"])
        await #expect(throws: ValePackageError.severalZips(["One.zip", "Two.zip"])) { try await fixture.store.download(source, requiresDigest: true) }
        let download = try await fixture.store.download(.github(GitHubRepository("owner/many")!, asset: "Two.zip", tag: nil), requiresDigest: true)
        #expect(download.styleNames == ["Two"])
        #expect(download.isVerified)
    }

    @Test func downloadsAZipURLWithoutADigest() async throws {
        let fixture = try Fixture("ZipURL")
        defer { fixture.remove() }
        StubProtocol.set("https://\(fixture.host)/files/Mine.zip", StubProtocol.Response(body: ZipArchive.write([(path: "Very.yml", data: rule)])))
        let source = try ValePackageSource.parse("https://\(fixture.host)/files/Mine.zip")
        // The catalogue's rule refuses it; Add from URL takes it after a warning.
        await #expect(throws: ValePackageError.noDigest("Mine.zip")) { try await fixture.store.download(source, requiresDigest: true) }
        let download = try await fixture.store.download(source, requiresDigest: false)
        #expect(download.styleNames == ["Mine"])
        #expect(!download.isVerified)
        #expect(download.version == nil)
        try fixture.store.install(download)
        #expect(fixture.store.installed("Mine")?.source == source)
    }

    @Test func findsUpdatesAndInstallsNothing() async throws {
        let fixture = try Fixture("Updates")
        defer { fixture.remove() }
        fixture.publish("owner/pkg", tag: "v1.0.0", asset: "Pkg.zip", zip: packageZip())
        try fixture.store.install(try await fixture.store.download(fixture.entry()))
        await fixture.store.checkForUpdates()
        #expect(fixture.store.updates.isEmpty)
        #expect(fixture.store.lastCheck != nil)
        // A new release: the check reports it and changes nothing.
        let newer = packageZip(extra: [(path: "Pkg/More.yml", data: rule)])
        fixture.publish("owner/pkg", tag: "v1.1.0", asset: "Pkg.zip", zip: newer)
        await fixture.store.checkForUpdates()
        #expect(fixture.store.updates == ["Pkg": "v1.1.0"])
        #expect(fixture.store.installed("Pkg")?.version == "v1.0.0")
        #expect(fixture.library.userStyles[0].rules.count == 1)
        #expect(StubProtocol.count("https://\(fixture.host)/download/owner/pkg/v1.1.0/Pkg.zip") == 0)
        // The user installs it.
        let update = try await fixture.store.downloadUpdate(try #require(fixture.store.installed("Pkg")))
        try fixture.store.install(update)
        #expect(fixture.store.installed("Pkg")?.version == "v1.1.0")
        #expect(fixture.library.userStyles[0].rules.count == 2)
        #expect(fixture.store.updates.isEmpty)
        // A failed check says so.
        StubProtocol.set("https://\(fixture.host)/repos/owner/pkg/releases/latest", StubProtocol.Response(status: 500))
        await fixture.store.checkForUpdates()
        #expect(fixture.store.updateFailure?.contains("owner/pkg") == true)
    }

    @Test func checksWeeklyOnlyWhenTurnedOn() async throws {
        let fixture = try Fixture("Weekly")
        defer { fixture.remove() }
        fixture.publish("owner/pkg", tag: "v1.0.0", asset: "Pkg.zip", zip: packageZip())
        try fixture.store.install(try await fixture.store.download(fixture.entry()))
        let latest = "https://\(fixture.host)/repos/owner/pkg/releases/latest"
        let before = StubProtocol.count(latest)
        #expect(!fixture.store.checksWeekly)
        fixture.store.checkWeeklyIfDue()
        try await Task.sleep(for: .milliseconds(200))
        #expect(StubProtocol.count(latest) == before)
        fixture.store.checksWeekly = true
        fixture.store.checkWeeklyIfDue()
        for _ in 0..<50 where fixture.store.lastCheck == nil { try await Task.sleep(for: .milliseconds(20)) }
        #expect(StubProtocol.count(latest) == before + 1)
        // Not again within the week.
        fixture.store.checkWeeklyIfDue(now: Date().addingTimeInterval(3600))
        try await Task.sleep(for: .milliseconds(200))
        #expect(StubProtocol.count(latest) == before + 1)
    }

    @Test func uninstallMovesToTheTrash() async throws {
        let fixture = try Fixture("Uninstall")
        defer { fixture.remove() }
        fixture.publish("owner/pkg", tag: "v1.0.0", asset: "Pkg.zip", zip: packageZip())
        try fixture.store.install(try await fixture.store.download(fixture.entry()))
        let folder = try #require(fixture.library.userStyles.first?.folder)
        try fixture.store.uninstall("Pkg")
        #expect(fixture.trashed.map(\.standardizedFileURL) == [folder.standardizedFileURL])
        #expect(fixture.library.userStyles.isEmpty)
        #expect(fixture.store.installed("Pkg") == nil)
        #expect(fixture.library.packages.isEmpty)
    }

    @Test func importingAStyleForgetsItsPackage() async throws {
        let fixture = try Fixture("Reimport")
        defer { fixture.remove() }
        fixture.publish("owner/pkg", tag: "v1.0.0", asset: "Pkg.zip", zip: packageZip())
        try fixture.store.install(try await fixture.store.download(fixture.entry()))
        let zip = fixture.folder.appendingPathComponent("Pkg.zip")
        try packageZip().write(to: zip)
        try fixture.library.importStyles(from: zip)
        #expect(fixture.store.installed("Pkg") == nil)
    }
}
