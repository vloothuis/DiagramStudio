import Combine
import CryptoKit
import Foundation

/// The pandoc that exports Word and OpenDocument files: the copy Diagram
/// Studio downloaded, or else one on the PATH or from Homebrew.
struct PandocExecutable: Equatable {
    let path: String
    let isDownloaded: Bool

    /// The downloaded copy's version, from its folder name.
    var version: String? { isDownloaded ? URL(fileURLWithPath: path).deletingLastPathComponent().lastPathComponent : nil }

    static let downloadedPathKey = "pandocPath"
    /// The first version with `--sandbox`, which exports rely on.
    static let minimumVersion = [2, 15]

    /// The downloaded pandoc, or else the first one on the PATH or from
    /// Homebrew that is new enough. A pandoc whose version cannot be read is
    /// used, and reports its own errors.
    static func find(defaults: UserDefaults = .standard, environment: [String: String] = ProcessInfo.processInfo.environment) -> PandocExecutable? {
        if let path = defaults.string(forKey: downloadedPathKey), FileManager.default.isExecutableFile(atPath: path) {
            return PandocExecutable(path: path, isDownloaded: true)
        }
        return installed(environment: environment).first { isSupported(version(ofExecutable: $0)) }
            .map { PandocExecutable(path: $0, isDownloaded: false) }
    }

    /// A pandoc on the PATH or from Homebrew that is too old to use, with its
    /// version, so the app can say why it offers a download.
    static func outdated(environment: [String: String] = ProcessInfo.processInfo.environment) -> (path: String, version: String)? {
        for path in installed(environment: environment) {
            if let version = version(ofExecutable: path), !isSupported(version) {
                return (path, version.map(String.init).joined(separator: "."))
            }
        }
        return nil
    }

    /// Explains that an installed pandoc is too old, or is nil.
    static func outdatedNote(environment: [String: String] = ProcessInfo.processInfo.environment) -> String? {
        outdated(environment: environment).map {
            "The pandoc at \($0.path) is version \($0.version). Exports need pandoc \(minimumVersion.map(String.init).joined(separator: ".")) or later, so Diagram Studio does not use it."
        }
    }

    /// The pandoc executables on the PATH and in Homebrew's folders. An app
    /// opened from the Finder has a short PATH, so Homebrew's folders are added.
    private static func installed(environment: [String: String]) -> [String] {
        let folders = (environment["PATH"] ?? "").split(separator: ":").map(String.init) + ["/opt/homebrew/bin", "/usr/local/bin", "/usr/bin"]
        var seen = Set<String>()
        return folders.map { URL(fileURLWithPath: $0).appendingPathComponent("pandoc").path }
            .filter { seen.insert($0).inserted && FileManager.default.isExecutableFile(atPath: $0) }
    }

    static func isSupported(_ version: [Int]?) -> Bool {
        guard let version else { return true }
        return version.lexicographicallyPrecedes(minimumVersion) == false
    }

    /// The version in the first line of `pandoc --version`, such as `pandoc 3.1.2`.
    static func parseVersion(_ output: String) -> [Int]? {
        guard let match = output.firstMatch(of: #/^\S*pandoc\S*\s+(\d+(?:\.\d+)*)/#) else { return nil }
        return match.output.1.split(separator: ".").compactMap { Int($0) }
    }

    private static let versions = VersionCache()

    /// Runs `pandoc --version` once for each file and modification date.
    static func version(ofExecutable path: String) -> [Int]? {
        let modified = (try? FileManager.default.attributesOfItem(atPath: path))?[.modificationDate] as? Date
        let key = "\(path)|\(modified?.timeIntervalSince1970 ?? 0)"
        if let cached = versions.value(for: key) { return cached }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = ["--version"]
        let output = Pipe()
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return nil }
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        let version = parseVersion(String(decoding: data, as: UTF8.self))
        versions.set(version, for: key)
        return version
    }

    private final class VersionCache: @unchecked Sendable {
        private let lock = NSLock()
        private var values: [String: [Int]?] = [:]
        func value(for key: String) -> [Int]?? { lock.withLock { values[key] } }
        func set(_ value: [Int]?, for key: String) { lock.withLock { values[key] = value } }
    }
}

/// Downloads the latest stable pandoc release for this Mac from GitHub, checks
/// its published SHA-256 digest and stores the executable in Application Support.
enum PandocInstaller {
    private struct Release: Decodable { let tag_name: String; let assets: [Asset] }
    private struct Asset: Decodable { let name: String; let browser_download_url: URL; let digest: String?; let size: Int }

    #if arch(arm64)
    static let architecture = "arm64"
    #else
    static let architecture = "x86_64"
    #endif

    /// Installs pandoc and returns its version. `progress` receives the part
    /// of the download that has arrived, from 0 to 1.
    static func installLatest(progress: @escaping @Sendable (Double) -> Void = { _ in }) async throws -> String {
        let api = URL(string: "https://api.github.com/repos/jgm/pandoc/releases/latest")!
        var request = URLRequest(url: api)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        let (metadata, _) = try await URLSession.shared.data(for: request)
        let release = try JSONDecoder().decode(Release.self, from: metadata)
        let version = release.tag_name
        guard let asset = release.assets.first(where: { $0.name == "pandoc-\(version)-\(architecture)-macOS.zip" }),
              let digest = asset.digest, digest.hasPrefix("sha256:") else {
            throw installError(3, "GitHub's latest stable pandoc release did not include a verifiable macOS \(architecture) download.")
        }
        let archiveData = try await download(asset.browser_download_url, progress: progress)
        let actual = SHA256.hash(data: archiveData).map { String(format: "%02x", $0) }.joined()
        guard actual == String(digest.dropFirst("sha256:".count)) else {
            throw installError(4, "The downloaded pandoc file did not pass its SHA-256 check.")
        }

        let engines = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
            .appendingPathComponent("DiagramStudio/engines/pandoc", isDirectory: true)
        let root = engines.appendingPathComponent(version, isDirectory: true)
        let unpacked = engines.appendingPathComponent("download-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: unpacked, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: unpacked) }
        let zip = unpacked.appendingPathComponent("pandoc.zip")
        try archiveData.write(to: zip)
        // Only the executable is needed; the archive also holds manual pages.
        let unzip = Process(); unzip.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
        unzip.arguments = ["-oq", zip.path, "*/bin/pandoc", "-d", unpacked.path]
        let errors = Pipe(); unzip.standardError = errors
        try unzip.run()
        let unzipMessage = String(decoding: errors.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        unzip.waitUntilExit()
        let extracted = unpacked.appendingPathComponent("pandoc-\(version)-\(architecture)/bin/pandoc")
        guard unzip.terminationStatus == 0, FileManager.default.fileExists(atPath: extracted.path) else {
            let detail = unzipMessage.isEmpty ? "" : " \(unzipMessage)"
            throw installError(5, "Could not unpack the pandoc download.\(detail)")
        }
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: extracted.path)
        try? FileManager.default.removeItem(at: root)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let executable = root.appendingPathComponent("pandoc")
        try FileManager.default.moveItem(at: extracted, to: executable)
        // pandoc is about 190 MB unpacked, so older versions are removed.
        for old in (try? FileManager.default.contentsOfDirectory(at: engines, includingPropertiesForKeys: nil)) ?? [] where old.lastPathComponent != version && old != unpacked {
            try? FileManager.default.removeItem(at: old)
        }
        UserDefaults.standard.set(executable.path, forKey: PandocExecutable.downloadedPathKey)
        return version
    }

    /// Downloads a file and reports progress, since pandoc is a large download.
    private static func download(_ url: URL, progress: @escaping @Sendable (Double) -> Void) async throws -> Data {
        final class TaskBox: @unchecked Sendable { var task: URLSessionDownloadTask?; var observation: NSKeyValueObservation? }
        let box = TaskBox()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Data, Error>) in
                let task = URLSession.shared.downloadTask(with: url) { location, response, error in
                    box.observation?.invalidate()
                    if let error { return continuation.resume(throwing: error) }
                    guard let location, (response as? HTTPURLResponse)?.statusCode == 200 else {
                        return continuation.resume(throwing: installError(6, "GitHub did not send the pandoc download."))
                    }
                    // The file is removed when this handler returns.
                    continuation.resume(with: Result { try Data(contentsOf: location) })
                }
                box.task = task
                box.observation = task.progress.observe(\.fractionCompleted) { value, _ in progress(value.fractionCompleted) }
                task.resume()
            }
        } onCancel: {
            box.task?.cancel()
        }
    }

    private static func installError(_ code: Int, _ message: String) -> NSError {
        NSError(domain: "DiagramStudio", code: code, userInfo: [NSLocalizedDescriptionKey: message])
    }
}

/// The state of a pandoc download, shared by the export flow and Settings so
/// both show the same progress.
@MainActor
final class PandocSetup: ObservableObject {
    static let shared = PandocSetup()

    /// The part of the download that has arrived, or nil when none is running.
    @Published private(set) var progress: Double?
    @Published private(set) var status = ""
    @Published private(set) var executable = PandocExecutable.find()
    private var task: Task<Void, Never>?

    var isDownloading: Bool { progress != nil }

    /// Downloads pandoc, or joins a download that is running. Returns whether
    /// pandoc is ready.
    @discardableResult
    func install() async -> Bool {
        if task == nil {
            progress = 0
            status = "Downloading the latest pandoc release from GitHub…"
            task = Task {
                do {
                    let version = try await PandocInstaller.installLatest { value in
                        Task { @MainActor in if self.progress != nil { self.progress = value } }
                    }
                    status = "pandoc \(version) is installed and ready."
                } catch is CancellationError {
                    status = "The download was cancelled."
                } catch let error as URLError where error.code == .cancelled {
                    status = "The download was cancelled."
                } catch {
                    status = error.localizedDescription
                }
                executable = PandocExecutable.find()
                progress = nil
                task = nil
            }
        }
        await task?.value
        return executable != nil
    }

    func cancel() { task?.cancel() }

    func refresh() { executable = PandocExecutable.find() }
}
