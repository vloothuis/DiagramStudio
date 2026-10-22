import AppKit
import WebKit

/// Converts documents with pandoc, the official WebAssembly build of the
/// pandoc-wasm package, in a Web Worker of a hidden web view. pandoc sees
/// only the input and the files that a conversion passes to it, in a file
/// system in memory, and it has no network access.
///
/// Nothing loads until the first conversion. The page then starts the worker,
/// which loads pandoc in about a second. Conversions run one at a time. A
/// conversion that takes longer than `timeout` fails, and the page stops the
/// worker. After `idleTime` without conversions the page closes, so pandoc
/// takes no memory between exports.
///
/// The App Store build leaves the `Pandoc` folder out, so `isBundled` is
/// false there.
@MainActor
package final class PandocEngine: NSObject, WKNavigationDelegate {
    package static let shared = PandocEngine()
    package nonisolated static let scheme = "diagramstudio-pandoc"
    package nonisolated static let pageURL = URL(string: "\(scheme)://app/index.html")!

    /// What a conversion returns: pandoc's standard output and error, and the
    /// output file, if the options name one and pandoc wrote it.
    package struct Result: Sendable {
        package let stdout: String
        package let stderr: String
        package let output: Data?
    }

    let timeout: Duration
    let idleTime: Duration
    let folder: URL?
    /// Loading pandoc takes about a second, and longer on a busy Mac.
    static let startTime = Duration.seconds(30)

    /// The bundled page, worker and pandoc.wasm.
    package nonisolated static var bundledFolder: URL? { WebPagePolicy.bundledPage("Pandoc")?.deletingLastPathComponent() }

    /// Whether this build contains pandoc.
    package nonisolated static var isBundled: Bool {
        bundledFolder.map { FileManager.default.fileExists(atPath: $0.appendingPathComponent("pandoc.wasm").path) } ?? false
    }

    private var webView: WKWebView?
    private var isReady = false
    private var readyWaiters: [CheckedContinuation<WKWebView, any Error>] = []
    /// The last operation in line. Each operation waits for the one before it.
    private var lastOperation: Task<Void, Never>?
    private var idleTimer: Task<Void, Never>?

    package init(timeout: Duration = .seconds(60), idleTime: Duration = .seconds(45), folder: URL? = PandocEngine.bundledFolder) {
        self.timeout = timeout
        self.idleTime = idleTime
        self.folder = folder
    }

    /// Whether the page is open, so pandoc holds memory.
    package var isLoaded: Bool { webView != nil }

    /// Converts `input` with pandoc's `options`, the keys of a pandoc
    /// defaults file such as `from`, `to` and `output-file`. `files` are the
    /// only files that pandoc can read. Fails with pandoc's message when
    /// pandoc reports an error.
    package func convert(_ options: [String: Any], input: String, files: [String: Data] = [:]) async throws -> Result {
        try await serially {
            #if DEBUG
            let clock = ContinuousClock()
            let start = clock.now
            #endif
            let webView = try await self.readyWebView()
            #if DEBUG
            let ready = clock.now
            defer { self.timings.append(["to": options["to"] as? String ?? "", "start": (ready - start) / .milliseconds(1), "conversion": (clock.now - ready) / .milliseconds(1)]) }
            #endif
            let milliseconds = self.timeout.components.seconds * 1000 + self.timeout.components.attoseconds / 1_000_000_000_000_000
            let encoded = files.mapValues { $0.base64EncodedString() }
            let result = try await self.withTimeout {
                try await webView.callAsyncJavaScript("return await convertDocument(options, input, files, timeout)",
                                                      arguments: ["options": options, "input": input, "files": encoded, "timeout": milliseconds],
                                                      contentWorld: .page) as? [String: Any]
            }
            if result?["timedOut"] as? Bool == true { throw self.timeoutError }
            if let error = result?["error"] as? String { throw RendererError.renderFailed(String(localized: "pandoc stopped: \(error)")) }
            let stderr = (result?["stderr"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if stderr.hasPrefix("ERROR") || stderr.contains("\nERROR") { throw RendererError.renderFailed(stderr) }
            return Result(stdout: result?["stdout"] as? String ?? "", stderr: stderr,
                          output: (result?["output"] as? String).flatMap { Data(base64Encoded: $0) })
        }
    }

    /// Runs an operation after the ones before it. An operation that is
    /// cancelled while it waits does not run.
    private func serially<T>(_ operation: @escaping @MainActor () async throws -> T) async throws -> T {
        let previous = lastOperation
        let task = Task { @MainActor in
            await previous?.value
            try Task.checkCancellation()
            self.idleTimer?.cancel()
            // App Nap would slow the page and its worker down while the app
            // is in the background, so conversions would time out.
            let activity = ProcessInfo.processInfo.beginActivity(options: .userInitiated, reason: "Converting a document with pandoc")
            defer {
                ProcessInfo.processInfo.endActivity(activity)
                self.scheduleClose()
            }
            return try await operation()
        }
        lastOperation = Task { _ = await task.result }
        return try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
    }

    /// Closes the page after a while without conversions.
    private func scheduleClose() {
        idleTimer?.cancel()
        idleTimer = Task { @MainActor [idleTime] in
            try? await Task.sleep(for: idleTime)
            guard !Task.isCancelled else { return }
            self.close()
        }
    }

    /// Runs an operation, or fails a while after `timeout`. The page stops a
    /// worker that does not finish in time itself, and a new worker can take
    /// a few seconds to load pandoc. A page that does not answer is dropped,
    /// so it does not block the next conversion.
    private func withTimeout<T>(_ operation: @escaping @MainActor () async throws -> T) async throws -> T {
        var finished = false
        var timer: Task<Void, Never>?
        return try await withCheckedThrowingContinuation { continuation in
            let finish = { (result: Swift.Result<T, any Error>) in
                guard !finished else { return }
                finished = true
                timer?.cancel()
                continuation.resume(with: result)
            }
            timer = Task { @MainActor in
                try? await Task.sleep(for: self.timeout + Self.startTime)
                guard !Task.isCancelled, !finished else { return }
                let error = self.timeoutError
                self.reset(error)
                finish(.failure(error))
            }
            Task { @MainActor in
                do { finish(.success(try await operation())) } catch { finish(.failure(error)) }
            }
        }
    }

    private var timeoutError: RendererError {
        .renderFailed(String(localized: "pandoc did not finish converting the document within \(timeout.components.seconds) seconds."))
    }

    /// The page, once its worker has loaded pandoc. A page that is not ready
    /// within `startTime` is dropped.
    private func readyWebView() async throws -> WKWebView {
        if let webView, isReady { return webView }
        if webView == nil {
            try load()
            Task { @MainActor [weak self, weak webView = self.webView] in
                try? await Task.sleep(for: Self.startTime)
                guard let self, let webView, webView === self.webView, !self.isReady else { return }
                self.reset(RendererError.engineUnavailable(String(localized: "pandoc did not start within \(Self.startTime.components.seconds) seconds.")))
            }
        }
        return try await withCheckedThrowingContinuation { readyWaiters.append($0) }
    }

    private func load() throws {
        guard let folder, FileManager.default.fileExists(atPath: folder.appendingPathComponent("pandoc.wasm").path) else {
            throw RendererError.engineUnavailable(String(localized: "This copy of Diagram Studio does not include pandoc."))
        }
        let configuration = WKWebViewConfiguration()
        // The web view is never on screen. WebKit would otherwise suspend it
        // while the app is in the background, and conversions would time out.
        configuration.preferences.inactiveSchedulingPolicy = .none
        configuration.setURLSchemeHandler(PandocPageSchemeHandler(folder: folder), forURLScheme: Self.scheme)
        configuration.userContentController.add(PandocMessageHandler(engine: self), name: "pandocReady")
        let webView = WKWebView(frame: CGRect(x: 0, y: 0, width: 100, height: 100), configuration: configuration)
        webView.navigationDelegate = self
        self.webView = webView
        isReady = false
        webView.load(URLRequest(url: Self.pageURL))
    }

    /// Closes the page when no conversion waits for it. The next conversion loads it again.
    package func close() {
        guard readyWaiters.isEmpty else { return }
        reset(RendererError.engineUnavailable(String(localized: "pandoc was closed.")))
    }

    /// Drops the page, and fails the conversions that wait for it to load.
    private func reset(_ error: any Error) {
        idleTimer?.cancel()
        webView?.navigationDelegate = nil
        webView?.configuration.userContentController.removeAllScriptMessageHandlers()
        webView?.stopLoading()
        webView = nil
        isReady = false
        let waiters = readyWaiters
        readyWaiters = []
        for waiter in waiters { waiter.resume(throwing: error) }
    }

    /// The page's worker has loaded pandoc, or could not.
    fileprivate func pageReady(_ webView: WKWebView?, body: Any) {
        guard let webView, webView === self.webView, !isReady else { return }
        if let message = body as? String {
            reset(RendererError.engineUnavailable(String(localized: "pandoc could not start: \(message)")))
            return
        }
        isReady = true
        let waiters = readyWaiters
        readyWaiters = []
        for waiter in waiters { waiter.resume(returning: webView) }
    }

    package func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        WebPagePolicy.decide(navigationAction, page: Self.pageURL, decisionHandler: decisionHandler)
    }

    package func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: any Error) {
        guard webView === self.webView else { return }
        reset(RendererError.engineUnavailable(String(localized: "Could not load pandoc: \(error.localizedDescription)")))
    }

    package func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: any Error) {
        guard webView === self.webView else { return }
        reset(RendererError.engineUnavailable(String(localized: "Could not load pandoc: \(error.localizedDescription)")))
    }

    package func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        guard webView === self.webView else { return }
        reset(RendererError.engineUnavailable(String(localized: "pandoc stopped. Try again.")))
    }

    #if DEBUG
    /// For the debug server: the milliseconds that each conversion waited
    /// for pandoc to load and then took.
    package var timings: [[String: Any]] = []

    /// The process ID of the page's web content process, for the debug server.
    package var webProcessIdentifier: Int? { (webView?.value(forKey: "_webProcessIdentifier") as? NSNumber)?.intValue }
    #endif
}

/// Receives the page's ready message. It holds the engine weakly, because
/// the web view's configuration holds the handler.
private final class PandocMessageHandler: NSObject, WKScriptMessageHandler {
    weak var engine: PandocEngine?

    init(engine: PandocEngine) { self.engine = engine }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        MainActor.assumeIsolated { engine?.pageReady(message.webView, body: message.body) }
    }
}

/// Serves the files of the bundled `Pandoc` folder to the pandoc page. Only
/// files directly in that folder are served, so the page cannot read
/// anything else.
final class PandocPageSchemeHandler: NSObject, WKURLSchemeHandler {
    let folder: URL

    init(folder: URL) { self.folder = folder }

    /// The page's policy. A worker gets its policy from this header, not
    /// from the page, so every response carries it.
    static let policy = "default-src 'none'; script-src 'self' 'wasm-unsafe-eval'; worker-src 'self'; connect-src 'self'; base-uri 'none'; form-action 'none'"

    /// The bundled file for a request URL, or nil.
    static func file(for url: URL?, in folder: URL) -> URL? {
        guard let url, url.scheme == PandocEngine.scheme, url.host == "app" else { return nil }
        let name = String(url.path.dropFirst())
        guard url.path.hasPrefix("/"), name.range(of: #"^[A-Za-z0-9][A-Za-z0-9._-]*$"#, options: .regularExpression) != nil else { return nil }
        let file = folder.appendingPathComponent(name)
        return (try? file.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true ? file : nil
    }

    static func contentType(of file: URL) -> String {
        switch file.pathExtension {
        case "html": "text/html; charset=utf-8"
        case "wasm": "application/wasm"
        default: "text/javascript; charset=utf-8"
        }
    }

    func webView(_ webView: WKWebView, start urlSchemeTask: any WKURLSchemeTask) {
        guard let url = urlSchemeTask.request.url, let file = Self.file(for: url, in: folder),
              let data = try? Data(contentsOf: file, options: .mappedIfSafe) else {
            urlSchemeTask.didFailWithError(URLError(.fileDoesNotExist))
            return
        }
        let headers = ["Content-Type": Self.contentType(of: file), "Content-Length": "\(data.count)", "Content-Security-Policy": Self.policy]
        let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: headers)!
        urlSchemeTask.didReceive(response)
        urlSchemeTask.didReceive(data)
        urlSchemeTask.didFinish()
    }

    func webView(_ webView: WKWebView, stop urlSchemeTask: any WKURLSchemeTask) {}
}
