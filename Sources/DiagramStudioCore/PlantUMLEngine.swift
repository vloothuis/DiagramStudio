import AppKit
import CryptoKit
import WebKit

/// Renders PlantUML with `@plantuml/core`, the official in-browser build of
/// PlantUML, in a Web Worker of one hidden web view. The engine runs no
/// other program and has no network access. It cannot read files itself;
/// `PlantUMLFileLoader` gives it the files that a diagram includes, only
/// from the document's folder.
///
/// Renders and exports run one at a time, so the file loader knows the
/// document of each include. A render that takes longer than `timeout`
/// fails, and the page stops its worker. The worker uses several hundred MB
/// after large diagrams, so it is replaced after `rendersPerWorker` renders.
/// A new worker makes the next render slow, so the swap waits until the
/// engine is idle: no render runs or waits for `swapDelay`. The page then
/// starts the new worker at once. A worker that is never idle is replaced
/// after `maximumRendersPerWorker` renders, twice `rendersPerWorker`, even
/// when renders wait; they wait for the new worker. A few diagrams need a
/// larger stack than a worker has; the page renders those itself, and then
/// the whole page closes at the swap instead. After `idleTime` without
/// renders the page closes too. The next render loads it again, which takes
/// about a second.
@MainActor
package final class PlantUMLEngine: NSObject, WKNavigationDelegate {
    package static let shared = PlantUMLEngine()
    /// ES modules do not load from file URLs, so the page has its own scheme.
    package nonisolated static let scheme = "diagramstudio-plantuml"
    package nonisolated static let pageURL = URL(string: "\(scheme)://app/index.html")!

    let timeout: Duration
    let rendersPerWorker: Int
    /// The hard limit for a worker that is never idle.
    let maximumRendersPerWorker: Int
    let swapDelay: Duration
    let idleTime: Duration

    /// The bundled page, engine and standard library.
    package nonisolated static var folder: URL? { WebPagePolicy.bundledPage("PlantUML")?.deletingLastPathComponent() }

    /// Identifies the bundled files, so a new engine or library does not use old results.
    package nonisolated static let identity: String = {
        var hash = SHA256()
        let files = folder.flatMap { try? FileManager.default.contentsOfDirectory(at: $0, includingPropertiesForKeys: nil) } ?? []
        for file in files.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
            hash.update(data: Data(file.lastPathComponent.utf8))
            hash.update(data: (try? Data(contentsOf: file)) ?? Data())
        }
        return "plantuml-web:" + hash.finalize().prefix(12).map { String(format: "%02x", $0) }.joined()
    }()

    /// The key of a render in `RenderCache`. The Quick Look preview reads
    /// the app's results with it. `engine` identifies the engine that
    /// renders: this one by default, or `PlantUMLNativeEngine.identity`,
    /// whose results differ a little.
    package nonisolated static func cacheKey(_ source: String, format: String, appearance: DiagramAppearance, theme: DiagramTheme, engine: String = identity) -> RenderCache.Key {
        RenderCache.Key(renderer: "plantuml", format: format, engine: engine, appearance: appearance, theme: theme.identity, source: source)
    }

    /// Sources that read files, the clock, chance or the environment can
    /// render differently from the same text, so their results are not
    /// cached. Includes from the bundled standard library, such as
    /// `!include <C4/C4_Container>`, and bundled themes are part of the
    /// engine, so they are cached.
    package nonisolated static func isCacheable(_ source: String) -> Bool {
        !uncacheable.occurs(in: source)
    }

    /// Sources that include files, other than the bundled standard library
    /// and themes, or read a JSON file. The Quick Look preview cannot give
    /// them their files.
    package nonisolated static func readsFiles(_ source: String) -> Bool {
        fileReading.occurs(in: source)
    }

    // A compiled `Pattern` reads a long source many times faster than
    // `String.range(of:options:)`.
    private nonisolated static let uncacheable = Pattern(#"(?i)!include\w*[ \t]+(?!<)|!import\b|!theme\s+\S+\s+from\b|<img[:\s]|%(date|now|random|load_json|getenv|file_exists|dirpath|filename)\b"#)
    private nonisolated static let fileReading = Pattern(#"(?i)!include\w*[ \t]+(?!<)|!import\b|!theme\s+\S+\s+from\b|<img[:\s]|%load_json\b"#)

    private var webView: WKWebView?
    private var isReady = false
    private var readyWaiters: [CheckedContinuation<WKWebView, any Error>] = []
    /// The last operation in line. Each operation waits for the one before it.
    private var lastOperation: Task<Void, Never>?
    private var rendersOnWorker = 0
    /// Operations that run or wait.
    private var pendingOperations = 0
    /// Replaces a worn worker after `swapDelay` without operations.
    private var swapTimer: Task<Void, Never>?
    /// How often the engine replaced a worn worker. Tests read it.
    package private(set) var workerReplacements = 0
    /// The page loaded its own copy of the engine.
    private var pageHasEngine = false
    private var idleTimer: Task<Void, Never>?
    /// Reads the includes of the render in progress.
    private var fileLoader: PlantUMLFileLoader?

    /// The Quick Look preview has less time than the app.
    package init(timeout: Duration = .seconds(20), rendersPerWorker: Int = 50, swapDelay: Duration = .seconds(2), idleTime: Duration = .seconds(90)) {
        self.timeout = timeout
        self.rendersPerWorker = rendersPerWorker
        self.maximumRendersPerWorker = 2 * rendersPerWorker
        self.swapDelay = swapDelay
        self.idleTime = idleTime
    }

    /// Renders source to SVG. Includes are read from `folder` and below it;
    /// without a folder, a diagram cannot include files. The theme goes
    /// after `@startuml`, before the diagram's own lines. A source error
    /// throws `RendererError.renderFailed` with the failing line of the
    /// source without the theme. A render that does not finish in time
    /// throws `RendererError.engineUnavailable`.
    package func svg(for source: String, appearance: DiagramAppearance, theme: DiagramTheme = .classic, folder: URL?) async throws -> String {
        let themed = theme.applied(toPlantUML: source)
        return try await serially {
            let webView = try await self.readyWebView()
            self.fileLoader = PlantUMLFileLoader(folder: folder)
            defer { self.fileLoader = nil }
            self.rendersOnWorker += 1
            let milliseconds = self.timeout.components.seconds * 1000 + self.timeout.components.attoseconds / 1_000_000_000_000_000
            let result = try await webView.callAsyncJavaScript("return await renderDiagram(source, dark, timeout)", arguments: ["source": themed.text, "dark": appearance == .dark, "timeout": milliseconds], contentWorld: .page) as? [String: Any]
            if result?["timedOut"] as? Bool == true {
                self.rendersOnWorker = 0
                throw self.timeoutError
            }
            if result?["onPage"] as? Bool == true { self.pageHasEngine = true }
            if let svg = result?["svg"] as? String, svg.contains("<svg") {
                if let error = PlantUMLDiagnostics.errorImageSummary(svg, sourceLine: themed.sourceLine) { throw RendererError.renderFailed(error) }
                return svg
            }
            let message = (result?["error"] as? String).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) } ?? ""
            throw RendererError.renderFailed(message.isEmpty ? String(localized: "PlantUML could not render this diagram.") : message)
        }
    }

    /// A PDF of a rendered diagram at its natural size. WebKit draws the SVG
    /// as an image, so it looks as in the preview and nothing in it runs.
    package func pdf(for svg: String) async throws -> Data {
        try await serially {
            let webView = try await self.readyWebView()
            let size = try await webView.callAsyncJavaScript("return await showForExport(svg)", arguments: ["svg": svg], contentWorld: .page) as? [String: Any]
            guard let width = size?["width"] as? Double, let height = size?["height"] as? Double, width > 0, height > 0 else {
                throw RendererError.renderFailed(String(localized: "The PlantUML diagram has no size to export."))
            }
            webView.frame.size = CGSize(width: max(width, 1024), height: max(height, 768))
            let configuration = WKPDFConfiguration()
            configuration.rect = CGRect(x: 0, y: 0, width: width, height: height)
            return try await webView.pdf(configuration: configuration)
        }
    }

    /// Runs an operation after the ones before it, within `timeout`. An
    /// operation that is cancelled while it waits does not run.
    private func serially<T>(_ operation: @escaping @MainActor () async throws -> T) async throws -> T {
        pendingOperations += 1
        swapTimer?.cancel()
        let previous = lastOperation
        let task = Task { @MainActor in
            await previous?.value
            try Task.checkCancellation()
            self.idleTimer?.cancel()
            // App Nap would slow the page and its worker down while the app
            // is in the background, so renders would time out.
            let activity = ProcessInfo.processInfo.beginActivity(options: .userInitiated, reason: "Rendering a PlantUML diagram")
            defer {
                ProcessInfo.processInfo.endActivity(activity)
                self.operationFinished()
            }
            return try await self.withTimeout(operation)
        }
        lastOperation = Task { @MainActor in
            _ = await task.result
            self.pendingOperations -= 1
            self.scheduleSwap()
        }
        return try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
    }

    /// Replaces a worker that reached the hard limit, and closes the page
    /// after a while without renders, to give their memory back.
    private func operationFinished() {
        if rendersOnWorker >= maximumRendersPerWorker { replaceWorker() }
        idleTimer?.cancel()
        idleTimer = Task { @MainActor [idleTime] in
            try? await Task.sleep(for: idleTime)
            guard !Task.isCancelled else { return }
            self.close()
        }
    }

    /// Replaces a worn worker after `swapDelay` when no operation runs or
    /// waits. A new operation cancels the timer.
    private func scheduleSwap() {
        swapTimer?.cancel()
        guard pendingOperations == 0, rendersOnWorker >= rendersPerWorker else { return }
        swapTimer = Task { @MainActor [swapDelay] in
            try? await Task.sleep(for: swapDelay)
            guard !Task.isCancelled, self.pendingOperations == 0, self.rendersOnWorker >= self.rendersPerWorker else { return }
            self.replaceWorker()
        }
    }

    /// Replaces the worker, or closes the page when the page rendered a
    /// diagram itself. A render that comes during the swap waits for the
    /// new worker, or loads a new page.
    private func replaceWorker() {
        swapTimer?.cancel()
        guard let webView, isReady else { return }
        rendersOnWorker = 0
        workerReplacements += 1
        if pageHasEngine { close() } else { webView.evaluateJavaScript("replaceEngine()", in: nil, in: .page, completionHandler: nil) }
    }

    /// Runs an operation, or fails a while after `timeout`. The page stops a
    /// worker that does not finish in time itself. A page that does not
    /// answer is dropped, so it does not block the next render.
    private func withTimeout<T>(_ operation: @escaping @MainActor () async throws -> T) async throws -> T {
        var finished = false
        var timer: Task<Void, Never>?
        return try await withCheckedThrowingContinuation { continuation in
            let finish = { (result: Result<T, any Error>) in
                guard !finished else { return }
                finished = true
                timer?.cancel()
                continuation.resume(with: result)
            }
            timer = Task { @MainActor in
                try? await Task.sleep(for: self.timeout + min(self.timeout, .seconds(10)))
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

    /// A render that runs out of time is not a source error: a slow or busy
    /// engine can render the same source in time later, so it is tried again.
    private var timeoutError: RendererError {
        .engineUnavailable(String(localized: "PlantUML did not finish rendering within \(timeout.components.seconds) seconds. Simplify the diagram and try again."))
    }

    private func readyWebView() async throws -> WKWebView {
        if let webView, isReady { return webView }
        if webView == nil { try load() }
        return try await withCheckedThrowingContinuation { readyWaiters.append($0) }
    }

    private func load() throws {
        guard let folder = Self.folder else {
            throw RendererError.engineUnavailable(String(localized: "The bundled PlantUML renderer could not be found."))
        }
        let configuration = WKWebViewConfiguration()
        // The web view is never on screen. WebKit would otherwise suspend it
        // while the app is in the background, and renders would time out.
        configuration.preferences.inactiveSchedulingPolicy = .none
        configuration.setURLSchemeHandler(PlantUMLPageSchemeHandler(folder: folder), forURLScheme: Self.scheme)
        let messages = PlantUMLMessageHandler(engine: self)
        configuration.userContentController.add(messages, name: "plantumlReady")
        configuration.userContentController.addScriptMessageHandler(messages, contentWorld: .page, name: "plantumlFile")
        let webView = WKWebView(frame: CGRect(x: 0, y: 0, width: 1024, height: 768), configuration: configuration)
        webView.navigationDelegate = self
        self.webView = webView
        isReady = false
        rendersOnWorker = 0
        pageHasEngine = false
        webView.load(URLRequest(url: Self.pageURL))
    }

    /// Closes the page when no render waits for it. The next render loads it again.
    private func close() {
        guard readyWaiters.isEmpty else { return }
        reset(RendererError.engineUnavailable(String(localized: "The PlantUML renderer was closed.")))
    }

    /// Drops the page, and fails the renders that wait for it to load.
    private func reset(_ error: any Error) {
        idleTimer?.cancel()
        swapTimer?.cancel()
        webView?.navigationDelegate = nil
        webView?.configuration.userContentController.removeAllScriptMessageHandlers()
        webView?.stopLoading()
        webView = nil
        isReady = false
        fileLoader = nil
        let waiters = readyWaiters
        readyWaiters = []
        for waiter in waiters { waiter.resume(throwing: error) }
    }

    /// The page's worker has loaded the engine, or could not.
    fileprivate func pageReady(_ webView: WKWebView?, body: Any) {
        guard let webView, webView === self.webView, !isReady else { return }
        if let message = body as? String {
            reset(RendererError.engineUnavailable(message))
            return
        }
        isReady = true
        let waiters = readyWaiters
        readyWaiters = []
        for waiter in waiters { waiter.resume(returning: webView) }
    }

    /// Answers the engine's request for an included file.
    fileprivate func file(_ body: Any, from webView: WKWebView?) throws -> PlantUMLFileLoader.File {
        guard let webView, webView === self.webView, let fileLoader,
              let request = body as? [String: Any], let path = request["path"] as? String else {
            throw PlantUMLFileLoader.Refusal.noFolder
        }
        return try fileLoader.file(path, from: request["from"] as? String)
    }

    package func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        WebPagePolicy.decide(navigationAction, page: Self.pageURL, decisionHandler: decisionHandler)
    }

    package func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        // The page finishes loading before its worker has loaded the engine.
        // A page that is not ready soon after could not start the worker.
        guard webView === self.webView, !isReady else { return }
        Task { @MainActor [weak self, weak webView] in
            try? await Task.sleep(for: .seconds(10))
            guard let self, let webView, webView === self.webView, !self.isReady else { return }
            self.reset(RendererError.engineUnavailable(String(localized: "The PlantUML renderer did not start.")))
        }
    }

    package func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: any Error) {
        guard webView === self.webView else { return }
        reset(RendererError.engineUnavailable(String(localized: "Could not load the PlantUML renderer: \(error.localizedDescription)")))
    }

    package func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: any Error) {
        guard webView === self.webView else { return }
        reset(RendererError.engineUnavailable(String(localized: "Could not load the PlantUML renderer: \(error.localizedDescription)")))
    }

    package func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        guard webView === self.webView else { return }
        reset(RendererError.engineUnavailable(String(localized: "The PlantUML renderer stopped. Try again.")))
    }
}

/// Receives the page's messages. It holds the engine weakly, because the
/// web view's configuration holds the handler.
private final class PlantUMLMessageHandler: NSObject, WKScriptMessageHandler, WKScriptMessageHandlerWithReply {
    weak var engine: PlantUMLEngine?

    init(engine: PlantUMLEngine) { self.engine = engine }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        MainActor.assumeIsolated { engine?.pageReady(message.webView, body: message.body) }
    }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage, replyHandler: @escaping @MainActor @Sendable (Any?, String?) -> Void) {
        MainActor.assumeIsolated {
            do {
                guard let engine else { throw PlantUMLFileLoader.Refusal.noFolder }
                let file = try engine.file(message.body, from: message.webView)
                replyHandler(["id": file.id, "text": file.text], nil)
            } catch {
                replyHandler(nil, "cannot include") // Not localised: the page reads it
            }
        }
    }
}

/// Serves the files of the bundled `PlantUML` folder to the renderer page.
/// Only files directly in that folder are served, so the page cannot read
/// anything else.
final class PlantUMLPageSchemeHandler: NSObject, WKURLSchemeHandler {
    let folder: URL

    init(folder: URL) { self.folder = folder }

    /// The page's policy. A worker gets its policy from this header, not
    /// from the page, so every response carries it.
    static let policy = "default-src 'none'; script-src 'self' 'wasm-unsafe-eval'; worker-src 'self'; style-src 'unsafe-inline'; img-src data:; font-src data:; connect-src 'none'; base-uri 'none'; form-action 'none'"

    /// The bundled file for a request URL, or nil.
    static func file(for url: URL?, in folder: URL) -> URL? {
        guard let url, url.scheme == PlantUMLEngine.scheme, url.host == "app" else { return nil }
        let name = String(url.path.dropFirst())
        guard url.path.hasPrefix("/"), name.range(of: #"^[A-Za-z0-9][A-Za-z0-9._-]*$"#, options: .regularExpression) != nil else { return nil }
        let file = folder.appendingPathComponent(name)
        return (try? file.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true ? file : nil
    }

    func webView(_ webView: WKWebView, start urlSchemeTask: any WKURLSchemeTask) {
        guard let url = urlSchemeTask.request.url, let file = Self.file(for: url, in: folder), let data = try? Data(contentsOf: file) else {
            urlSchemeTask.didFailWithError(URLError(.fileDoesNotExist))
            return
        }
        let type = file.pathExtension == "html" ? "text/html; charset=utf-8" : "text/javascript; charset=utf-8"
        let headers = ["Content-Type": type, "Content-Length": "\(data.count)", "Content-Security-Policy": Self.policy]
        let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: headers)!
        urlSchemeTask.didReceive(response)
        urlSchemeTask.didReceive(data)
        urlSchemeTask.didFinish()
    }

    func webView(_ webView: WKWebView, stop urlSchemeTask: any WKURLSchemeTask) {}
}
