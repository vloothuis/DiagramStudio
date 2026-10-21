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

    static func find(defaults: UserDefaults = .standard, environment: [String: String] = ProcessInfo.processInfo.environment) -> PandocExecutable? {
        let fileManager = FileManager.default
        if let path = defaults.string(forKey: downloadedPathKey), fileManager.isExecutableFile(atPath: path) {
            return PandocExecutable(path: path, isDownloaded: true)
        }
        // An app opened from the Finder has a short PATH, so Homebrew's folders are added.
        let folders = (environment["PATH"] ?? "").split(separator: ":").map(String.init) + ["/opt/homebrew/bin", "/usr/local/bin", "/usr/bin"]
        return folders.map { URL(fileURLWithPath: $0).appendingPathComponent("pandoc").path }
            .first(where: fileManager.isExecutableFile(atPath:))
            .map { PandocExecutable(path: $0, isDownloaded: false) }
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
