import AppKit
import CryptoKit
import WebKit

/// Renders PlantUML with `@plantuml/core`, the official in-browser build of
/// PlantUML, in one hidden web view. The engine runs no other program and
/// has no network access. It cannot read files itself; `PlantUMLFileLoader`
/// gives it the files that a diagram includes, only from the document's
/// folder.
///
/// Renders and exports run one at a time, so the file loader knows the
/// document of each include. A render that takes longer than `timeout`
/// fails, and the page loads again for the next one. The page uses several
/// hundred MB after large diagrams, so it is closed after `rendersPerPage`
/// renders and after `idleTime` without renders. The next render loads it
/// again, which takes less than half a second.
@MainActor
package final class PlantUMLEngine: NSObject, WKNavigationDelegate {
    package static let shared = PlantUMLEngine()
    /// ES modules do not load from file URLs, so the page has its own scheme.
    package nonisolated static let scheme = "diagramstudio-plantuml"
    package nonisolated static let pageURL = URL(string: "\(scheme)://app/index.html")!

    let timeout: Duration
    let rendersPerPage: Int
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
    /// the app's results with it.
    package nonisolated static func cacheKey(_ source: String, format: String, appearance: DiagramAppearance) -> RenderCache.Key {
        RenderCache.Key(renderer: "plantuml", format: format, engine: identity, appearance: appearance, source: source)
    }

    /// Sources that read files, the clock, chance or the environment can
    /// render differently from the same text, so their results are not
    /// cached. Includes from the bundled standard library, such as
    /// `!include <C4/C4_Container>`, and bundled themes are part of the
    /// engine, so they are cached.
    package nonisolated static func isCacheable(_ source: String) -> Bool {
        source.range(of: #"(?i)!include\w*[ \t]+(?!<)|!import\b|!theme\s+\S+\s+from\b|<img[:\s]|%(date|now|random|load_json|getenv|file_exists|dirpath|filename)\b"#, options: .regularExpression) == nil
    }

    private var webView: WKWebView?
    private var isReady = false
    private var readyWaiters: [CheckedContinuation<WKWebView, any Error>] = []
    /// The last operation in line. Each operation waits for the one before it.
    private var lastOperation: Task<Void, Never>?
    private var rendersOnPage = 0
    private var idleTimer: Task<Void, Never>?
    /// Reads the includes of the render in progress.
    private var fileLoader: PlantUMLFileLoader?

    /// The Quick Look preview has less time than the app.
    package init(timeout: Duration = .seconds(20), rendersPerPage: Int = 50, idleTime: Duration = .seconds(90)) {
        self.timeout = timeout
        self.rendersPerPage = rendersPerPage
        self.idleTime = idleTime
    }

    /// Renders source to SVG. Includes are read from `folder` and below it;
    /// without a folder, a diagram cannot include files. A source error
    /// throws `RendererError.renderFailed` with the failing line.
    package func svg(for source: String, appearance: DiagramAppearance, folder: URL?) async throws -> String {
        try await serially {
            let webView = try await self.readyWebView()
            self.fileLoader = PlantUMLFileLoader(folder: folder)
            defer { self.fileLoader = nil }
            self.rendersOnPage += 1
            let result = try await webView.callAsyncJavaScript("return await renderDiagram(source, dark)", arguments: ["source": source, "dark": appearance == .dark], contentWorld: .page) as? [String: Any]
            if let svg = result?["svg"] as? String, svg.contains("<svg") {
                if let error = PlantUMLDiagnostics.errorImageSummary(svg) { throw RendererError.renderFailed(error) }
                return svg
            }
            let message = (result?["error"] as? String).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) } ?? ""
            throw RendererError.renderFailed(message.isEmpty ? "PlantUML could not render this diagram." : message)
        }
    }

    /// A PDF of a rendered diagram at its natural size. WebKit draws the SVG
    /// as an image, so it looks as in the preview and nothing in it runs.
    package func pdf(for svg: String) async throws -> Data {
        try await serially {
            let webView = try await self.readyWebView()
            let size = try await webView.callAsyncJavaScript("return await showForExport(svg)", arguments: ["svg": svg], contentWorld: .page) as? [String: Any]
            guard let width = size?["width"] as? Double, let height = size?["height"] as? Double, width > 0, height > 0 else {
                throw RendererError.renderFailed("The PlantUML diagram has no size to export.")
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
        let previous = lastOperation
        let task = Task { @MainActor in
            await previous?.value
            try Task.checkCancellation()
            self.idleTimer?.cancel()
            defer { self.operationFinished() }
            return try await self.withTimeout(operation)
        }
        lastOperation = Task { _ = await task.result }
        return try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
    }

    /// Closes a page that rendered many diagrams, and closes the page after
    /// a while without renders, to give its memory back.
    private func operationFinished() {
        if rendersOnPage >= rendersPerPage { close() }
        idleTimer?.cancel()
        idleTimer = Task { @MainActor [idleTime] in
            try? await Task.sleep(for: idleTime)
            guard !Task.isCancelled else { return }
            self.close()
        }
    }

    /// Runs an operation, or fails after `timeout`. A page that did not answer
    /// in time is dropped, so a diagram that hangs the engine does not block
    /// the next render.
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
                try? await Task.sleep(for: self.timeout)
                guard !Task.isCancelled, !finished else { return }
                let error = RendererError.renderFailed("PlantUML did not finish rendering within \(self.timeout.components.seconds) seconds. Simplify the diagram and try again.")
                self.reset(error)
                finish(.failure(error))
            }
            Task { @MainActor in
                do { finish(.success(try await operation())) } catch { finish(.failure(error)) }
            }
        }
    }

    private func readyWebView() async throws -> WKWebView {
        if let webView, isReady { return webView }
        if webView == nil { try load() }
        return try await withCheckedThrowingContinuation { readyWaiters.append($0) }
    }

    private func load() throws {
        guard let folder = Self.folder else {
            throw RendererError.engineUnavailable("The bundled PlantUML renderer could not be found.")
        }
        let configuration = WKWebViewConfiguration()
        configuration.setURLSchemeHandler(PlantUMLPageSchemeHandler(folder: folder), forURLScheme: Self.scheme)
        let messages = PlantUMLMessageHandler(engine: self)
        configuration.userContentController.add(messages, name: "plantumlReady")
        configuration.userContentController.addScriptMessageHandler(messages, contentWorld: .page, name: "plantumlFile")
        let webView = WKWebView(frame: CGRect(x: 0, y: 0, width: 1024, height: 768), configuration: configuration)
        webView.navigationDelegate = self
        self.webView = webView
        isReady = false
        rendersOnPage = 0
        webView.load(URLRequest(url: Self.pageURL))
    }

    /// Closes the page when no render waits for it. The next render loads it again.
    private func close() {
        guard readyWaiters.isEmpty else { return }
        reset(RendererError.engineUnavailable("The PlantUML renderer was closed."))
    }

    /// Drops the page, and fails the renders that wait for it to load.
    private func reset(_ error: any Error) {
        idleTimer?.cancel()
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

    /// The page's module has loaded the engine.
    fileprivate func pageReady(_ webView: WKWebView?) {
        guard let webView, webView === self.webView, !isReady else { return }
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
        // The module posts `plantumlReady` before the page finishes loading,
        // but the message can arrive later. The page answers this script
        // after it.
        guard webView === self.webView, !isReady else { return }
        webView.evaluateJavaScript("typeof window.renderDiagram === 'function'") { [weak self] ready, _ in
            MainActor.assumeIsolated {
                guard let self, webView === self.webView, !self.isReady else { return }
                if ready as? Bool == true { self.pageReady(webView) } else { self.reset(RendererError.engineUnavailable("The PlantUML renderer did not start.")) }
            }
        }
    }

    package func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: any Error) {
        guard webView === self.webView else { return }
        reset(RendererError.engineUnavailable("Could not load the PlantUML renderer: \(error.localizedDescription)"))
    }

    package func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: any Error) {
        guard webView === self.webView else { return }
        reset(RendererError.engineUnavailable("Could not load the PlantUML renderer: \(error.localizedDescription)"))
    }

    package func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        guard webView === self.webView else { return }
        reset(RendererError.engineUnavailable("The PlantUML renderer stopped. Try again."))
    }
}

/// Receives the page's messages. It holds the engine weakly, because the
/// web view's configuration holds the handler.
private final class PlantUMLMessageHandler: NSObject, WKScriptMessageHandler, WKScriptMessageHandlerWithReply {
    weak var engine: PlantUMLEngine?

    init(engine: PlantUMLEngine) { self.engine = engine }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        MainActor.assumeIsolated { engine?.pageReady(message.webView) }
    }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage, replyHandler: @escaping @MainActor @Sendable (Any?, String?) -> Void) {
        MainActor.assumeIsolated {
            do {
                guard let engine else { throw PlantUMLFileLoader.Refusal.noFolder }
                let file = try engine.file(message.body, from: message.webView)
                replyHandler(["id": file.id, "text": file.text], nil)
            } catch {
                replyHandler(nil, "cannot include")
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
        let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": type, "Content-Length": "\(data.count)"])!
        urlSchemeTask.didReceive(response)
        urlSchemeTask.didReceive(data)
        urlSchemeTask.didFinish()
    }

    func webView(_ webView: WKWebView, stop urlSchemeTask: any WKURLSchemeTask) {}
}
