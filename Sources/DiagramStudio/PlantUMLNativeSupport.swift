import Foundation
import os
import DiagramStudioCore

/// The native PlantUML engine in the app: whether it renders a source, its
/// download, and its state for Settings.
///
/// On Apple Silicon the native engine is the standard. The app downloads
/// the pinned release in the background when a PlantUML diagram first
/// renders, unless the user chose Built-in, and renders with the browser
/// engine until the download is ready. A download that fails, a process
/// that cannot start or stops, and diagrams that read local files all
/// render with the browser engine; Settings shows the reason. After three
/// failed native renders in a row the app stops trying until it restarts.
@MainActor
final class PlantUMLNativeSupport: ObservableObject {
    /// The app's native engine. It exists only in an app bundle, which has
    /// the bundled `dot`, so tests and `swift run` never download.
    nonisolated static let shared: PlantUMLNativeSupport? = Bundle.main.bundleURL.pathExtension == "app" ? PlantUMLNativeSupport() : nil

    enum Status: Equatable {
        /// An Intel Mac or the App Store build.
        case unsupported
        case notDownloaded
        /// The fraction done, or nil before the size is known.
        case downloading(Double?)
        case ready
        /// The download, its check or the first render failed.
        case failed(String)
    }

    /// Downloads a URL to a new temporary file and reports the fraction
    /// done. Tests give a fake one, so they need no network.
    typealias Fetch = @Sendable (URL, @escaping @Sendable (Double?) -> Void) async throws -> URL

    private(set) var status: Status { willSet { objectWillChange.send() } }
    /// Why the last native render fell back to the browser engine.
    @Published private(set) var lastFallback: String?

    nonisolated let root: URL?
    nonisolated let isSupported: Bool
    nonisolated let identity: String
    /// UserDefaults is safe to use from any thread.
    private nonisolated(unsafe) let defaults: UserDefaults
    private nonisolated let dot: URL?
    private let fetch: Fetch
    private let digests: (archive: String, program: String)
    private let checksInstall: Bool
    private var download: Task<Void, Never>?
    private var failuresInARow = 0
    /// Whether the engine is installed and has not failed too often. It is
    /// read from any thread, for the cached render of a preview.
    private nonisolated let ready: OSAllocatedUnfairLock<Bool>
    private lazy var engine = PlantUMLNativeEngine { [weak self] in self?.programs }

    nonisolated init(root: URL? = PlantUMLNativeSupport.defaultRoot, defaults: UserDefaults = .standard, isSupported: Bool = PlantUMLNativeRelease.isSupported,
                     dot: URL? = PlantUMLNativeEngine.bundledDot, fetch: @escaping Fetch = PlantUMLDownload.fetch,
                     digests: (archive: String, program: String) = (PlantUMLNativeRelease.archiveDigest, PlantUMLNativeRelease.programDigest),
                     checksInstall: Bool = true) {
        self.root = root
        self.defaults = defaults
        self.isSupported = isSupported
        self.dot = dot
        self.fetch = fetch
        self.digests = digests
        self.checksInstall = checksInstall
        identity = PlantUMLNativeEngine.identity(version: PlantUMLNativeRelease.version, hasDot: dot != nil)
        let installed = isSupported && root.flatMap(PlantUMLNativeRelease.installedProgram(in:)) != nil
        ready = OSAllocatedUnfairLock(initialState: installed)
        status = !isSupported ? .unsupported : installed ? .ready : .notDownloaded
    }

    /// Application Support/<bundle identifier>/PlantUML, so the debug build
    /// keeps its own download.
    nonisolated static var defaultRoot: URL? {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            .map { PlantUMLNativeRelease.root(applicationSupport: $0, bundleIdentifier: Bundle.main.bundleIdentifier ?? "DiagramStudio") }
    }

    nonisolated var setting: PlantUMLEngineSetting {
        guard isSupported else { return .builtIn }
        return defaults.string(forKey: PlantUMLEngineSetting.key).flatMap(PlantUMLEngineSetting.init(rawValue:)) ?? .native
    }

    /// The cache identity of the native engine when it renders `source`, or
    /// nil when the browser engine does.
    nonisolated func nativeIdentity(for source: String) -> String? {
        PlantUMLEngineKind.choose(setting: setting, nativeReady: ready.withLock { $0 }, source: source) == .native ? identity : nil
    }

    private var programs: PlantUMLNativeEngine.Programs? {
        guard let root, let program = PlantUMLNativeRelease.installedProgram(in: root), let profile = PlantUMLNativeEngine.profile else { return nil }
        return PlantUMLNativeEngine.Programs(plantUML: program, dot: dot, profile: profile)
    }

    /// Renders with the native engine. It throws
    /// `PlantUMLNativeEngine.Unavailable` when the engine cannot render at
    /// all; the caller then uses the browser engine.
    func svg(for source: String, appearance: DiagramAppearance, theme: DiagramTheme) async throws -> String {
        do {
            let svg = try await engine.svg(for: source, appearance: appearance, theme: theme)
            failuresInARow = 0
            return svg
        } catch let error as PlantUMLNativeEngine.Unavailable {
            failuresInARow += 1
            lastFallback = error.message
            if failuresInARow >= 3 {
                ready.withLock { $0 = false }
                status = .failed(error.message)
            }
            throw error
        } catch let error as RendererError {
            failuresInARow = 0
            throw error
        }
    }

    /// Starts the download when the user chose the native engine and it is
    /// not there yet. A failed download waits for Try Again or a restart.
    func prepare() {
        guard setting == .native, status == .notDownloaded else { return }
        startDownload()
    }

    /// Downloads, checks and unpacks the pinned release, then renders a
    /// small class diagram to check that the engine and `dot` run.
    func startDownload() {
        guard isSupported, let root, download == nil else { return }
        if case .ready = status { return }
        status = .downloading(nil)
        let fetch = fetch, digests = digests
        let report: @Sendable (Double?) -> Void = { fraction in
            Task { @MainActor in
                guard case .downloading = self.status else { return }
                self.status = .downloading(fraction)
            }
        }
        download = Task { @MainActor in
            do {
                let file = try await fetch(PlantUMLNativeRelease.url, report)
                defer { try? FileManager.default.removeItem(at: file) }
                try Task.checkCancellation()
                _ = try await Task.detached(priority: .utility) {
                    try PlantUMLNativeRelease.install(archive: file, into: root, archiveDigest: digests.archive, programDigest: digests.program)
                }.value
                try Task.checkCancellation()
                ready.withLock { $0 = true }
                failuresInARow = 0
                lastFallback = nil
                if checksInstall {
                    do {
                        _ = try await engine.svg(for: "@startuml\nclass A\nA --> B\n@enduml", appearance: .light)
                    } catch {
                        ready.withLock { $0 = false }
                        throw error
                    }
                }
                status = .ready
            } catch is CancellationError {
                status = .notDownloaded
            } catch {
                status = .failed(error.localizedDescription)
            }
            download = nil
        }
    }

    /// Removes the download and switches to the built-in engine, which
    /// otherwise would download it again at the next render.
    func remove() {
        download?.cancel()
        download = nil
        engine.stopAll()
        ready.withLock { $0 = false }
        if let root { try? FileManager.default.removeItem(at: root) }
        defaults.set(PlantUMLEngineSetting.builtIn.rawValue, forKey: PlantUMLEngineSetting.key)
        lastFallback = nil
        failuresInARow = 0
        if isSupported { status = .notDownloaded }
    }

    /// The setting changed in Settings.
    func settingChanged() {
        if setting == .native { prepare() } else { engine.stopAll() }
    }

    /// The size of the download on disk, in bytes.
    var installedSize: Int64 { root.map(PlantUMLNativeRelease.size(of:)) ?? 0 }

    /// Waits for a running download. Tests use it.
    func waitForDownload() async { await download?.value }
}

/// Downloads with URLSession and reports progress.
enum PlantUMLDownload {
    static let fetch: PlantUMLNativeSupport.Fetch = { url, progress in
        let delegate = Delegate(progress: progress)
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 60
        let session = URLSession(configuration: configuration, delegate: delegate, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                delegate.start(session.downloadTask(with: url), continuation: continuation)
            }
        } onCancel: {
            session.invalidateAndCancel()
        }
    }

    private final class Delegate: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
        private let progress: @Sendable (Double?) -> Void
        private let lock = NSLock()
        private var continuation: CheckedContinuation<URL, any Error>?
        private var file: Result<URL, any Error>?

        init(progress: @escaping @Sendable (Double?) -> Void) { self.progress = progress }

        func start(_ task: URLSessionDownloadTask, continuation: CheckedContinuation<URL, any Error>) {
            lock.withLock { self.continuation = continuation }
            task.resume()
        }

        func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64, totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
            let total = totalBytesExpectedToWrite > 0 ? totalBytesExpectedToWrite : PlantUMLNativeRelease.downloadSize
            progress(min(Double(totalBytesWritten) / Double(total), 1))
        }

        /// The file goes away when this returns, so it is moved at once.
        func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
            let status = (downloadTask.response as? HTTPURLResponse)?.statusCode ?? 0
            let result: Result<URL, any Error>
            if status == 200 {
                let target = FileManager.default.temporaryDirectory.appendingPathComponent("plantuml-native-\(UUID().uuidString).zip")
                result = Result { try FileManager.default.moveItem(at: location, to: target); return target }
            } else {
                result = .failure(URLError(.badServerResponse, userInfo: [NSLocalizedDescriptionKey: String(localized: "The server answered with status \(status).")]))
            }
            lock.withLock { file = result }
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
            let (continuation, file) = lock.withLock { () -> (CheckedContinuation<URL, any Error>?, Result<URL, any Error>?) in
                defer { self.continuation = nil }
                return (self.continuation, self.file)
            }
            if let error { continuation?.resume(throwing: error) }
            else { continuation?.resume(with: file ?? .failure(URLError(.unknown))) }
        }
    }
}
