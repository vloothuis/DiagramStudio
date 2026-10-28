import AppKit
import CryptoKit
import WebKit

/// Turns a Mermaid error into a short message that starts with the failing
/// line, as PlantUML's messages do, so the editors can mark the line.
package enum MermaidDiagnostics {
    package static let fallback = String(localized: "Mermaid could not render this diagram.")

    /// Mermaid's parse errors repeat the failing line with a `---^` marker
    /// below it. The marker only makes sense in a monospaced font, so it is
    /// left out, as is the heading that names the line. Line numbers are
    /// changed to lines of `source`.
    package static func summary(message: String, line: Int?, source: String) -> String {
        var lines = message.components(separatedBy: .newlines)
        if let marker = lines.firstIndex(where: { $0.range(of: #"^\s*-*\^\s*$"#, options: .regularExpression) != nil }) {
            lines.removeSubrange(max(0, marker - 1)...marker)
        }
        let heading = #"(?i)^\s*(?:parse|lexical|lexer|parser)?\s*error on line \d+(?:, column \d+)?\s*[:.]?\s*"#
        var text = lines.joined(separator: " ")
            .replacingOccurrences(of: #"^\s*(?i)parsing failed:\s*"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: heading, with: "", options: .regularExpression)
            .components(separatedBy: .whitespaces).filter { !$0.isEmpty }.joined(separator: " ")
        let parsedLines = parsedLineNumbers(source)
        let original = { (line: Int) in parsedLines.indices.contains(line - 1) ? parsedLines[line - 1] : line }
        for match in text.matches(of: #/(?i)\bline\s+(\d+)/#).reversed() {
            guard let number = Int(match.output.1) else { continue }
            text.replaceSubrange(match.output.1.startIndex..<match.output.1.endIndex, with: String(original(number)))
        }
        let number = (line ?? PlantUMLDiagnostics.lineNumber(in: message)).map(original)
        let body = text.isEmpty ? fallback : (text.last.map { ".!?".contains($0) } == true ? text : text + ".")
        return number.map { PlantUMLDiagnostics.linePrefix(line: $0) + body } ?? body
    }

    /// For each line that Mermaid's parser sees, the line of the source it
    /// came from, counted from 1. Before parsing, Mermaid removes the front
    /// matter, `%%` comment lines with the blank lines before them, and the
    /// blank lines at the start. A `%%{init}%%` directive leaves a blank line.
    package static func parsedLineNumbers(_ source: String) -> [Int] {
        let lines = source.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
            .components(separatedBy: "\n")
        var start = 0
        if lines.first?.range(of: #"^-{3}\s*$"#, options: .regularExpression) != nil,
           let end = lines.dropFirst().firstIndex(where: { $0.range(of: #"^-{3}\s*$"#, options: .regularExpression) != nil }) {
            start = end + 1
        }
        let isBlank = { (line: String) in line.allSatisfy(\.isWhitespace) || line.range(of: #"^\s*%%\{.*\}%%\s*$"#, options: .regularExpression) != nil }
        var kept: [Int] = []
        for index in lines.indices.dropFirst(start) {
            if lines[index].range(of: #"^\s*%%(?!\{)."#, options: .regularExpression) != nil {
                while let last = kept.last, isBlank(lines[last - 1]) { kept.removeLast() }
                continue
            }
            if kept.isEmpty, isBlank(lines[index]) { continue }
            kept.append(index + 1)
        }
        return kept
    }
}

/// Holds one hidden web view with mermaid.js for the lifetime of the app.
/// The page renders one diagram at a time, in the order they were asked
/// for. A render that takes longer than `timeout` from its start fails, and
/// the page loads again for the next one.
@MainActor
package final class MermaidEngine: NSObject, WKNavigationDelegate {
    package static let shared = MermaidEngine()
    let timeout: Duration

    /// Identifies the bundled scripts, so a new mermaid.js does not use old results.
    package nonisolated static let identity: String = {
        let files = ["mermaid.min", "purify.min", "renderer"].compactMap { Bundle.module.url(forResource: $0, withExtension: "js", subdirectory: "Mermaid") }
        var hash = SHA256()
        for file in files { hash.update(data: (try? Data(contentsOf: file)) ?? Data()) }
        return "mermaid:" + hash.finalize().prefix(12).map { String(format: "%02x", $0) }.joined()
    }()

    /// The key of a render in `RenderCache`. The Quick Look preview reads
    /// the app's results with it.
    package nonisolated static func cacheKey(_ source: String, format: String, appearance: DiagramAppearance, theme: DiagramTheme) -> RenderCache.Key {
        RenderCache.Key(renderer: "mermaid", format: format, engine: identity, appearance: appearance, theme: theme.identity, source: source)
    }

    private var webView: WKWebView?
    private var isLoaded = false
    private var loadWaiters: [CheckedContinuation<WKWebView, any Error>] = []
    private var lastOperation: Task<Void, Never>?

    /// The Quick Look preview has less time than the app.
    package init(timeout: Duration = .seconds(15)) {
        self.timeout = timeout
    }

    /// Renders source to SVG. The page passes the theme's configuration to
    /// `mermaid.initialize`, and the diagram's own configuration applies
    /// over it. A source error throws `RendererError.renderFailed`; a render
    /// that does not finish in time throws `RendererError.engineUnavailable`.
    package func svg(for source: String, appearance: DiagramAppearance, theme: DiagramTheme = .classic) async throws -> String {
        let arguments: [String: Any] = ["source": source, "theme": appearance == .dark ? "dark" : "default", "config": theme.mermaidConfiguration(appearance) ?? ""]
        return try await serially {
            let webView = try await self.loadedWebView()
            let result = try await webView.callAsyncJavaScript("return await renderDiagram(source, theme, config)", arguments: arguments, contentWorld: .page)
            guard let result = result as? [String: Any] else { throw RendererError.renderFailed(MermaidDiagnostics.fallback) }
            if let svg = result["svg"] as? String { return svg }
            throw RendererError.renderFailed(MermaidDiagnostics.summary(message: result["error"] as? String ?? "", line: result["line"] as? Int, source: source))
        }
    }

    /// A PDF of a rendered diagram at its natural size. WebKit draws the
    /// labels, which Mermaid writes as HTML, so they look as in the preview.
    package func pdf(for svg: String) async throws -> Data {
        try await serially {
            let webView = try await self.loadedWebView()
            let size = try await webView.callAsyncJavaScript("return showForExport(svg)", arguments: ["svg": svg], contentWorld: .page) as? [String: Any]
            guard let width = size?["width"] as? Double, let height = size?["height"] as? Double, width > 0, height > 0 else {
                throw RendererError.renderFailed(String(localized: "The Mermaid diagram has no size to export."))
            }
            webView.frame.size = CGSize(width: max(width, 1024), height: max(height, 768))
            let configuration = WKPDFConfiguration()
            configuration.rect = CGRect(x: 0, y: 0, width: width, height: height)
            return try await webView.pdf(configuration: configuration)
        }
    }

    /// Runs an operation after the ones before it, within `timeout`. The time
    /// starts when the operation starts, not while it waits for the others.
    /// An operation that is cancelled while it waits, such as the render of
    /// text that the user typed over, does not run.
    private func serially<T>(_ operation: @escaping @MainActor () async throws -> T) async throws -> T {
        let previous = lastOperation
        let task = Task { @MainActor in
            await previous?.value
            try Task.checkCancellation()
            return try await self.withTimeout(operation)
        }
        lastOperation = Task { _ = await task.result }
        return try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
    }

    /// A render that runs out of time is not a source error: a slow or busy
    /// computer can render the same source in time later, so it is tried again.
    private var timeoutError: RendererError {
        .engineUnavailable(String(localized: "Mermaid did not finish rendering within \(timeout.components.seconds) seconds. Simplify the diagram and try again."))
    }

    /// Runs an operation, or fails after `timeout`. A page that did not answer
    /// in time is dropped, so a diagram that hangs mermaid.js does not block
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
                let error = self.timeoutError
                self.reset(error)
                finish(.failure(error))
            }
            Task { @MainActor in
                do { finish(.success(try await operation())) } catch { finish(.failure(error)) }
            }
        }
    }

    private func loadedWebView() async throws -> WKWebView {
        if let webView, isLoaded { return webView }
        if webView == nil { try load() }
        return try await withCheckedThrowingContinuation { loadWaiters.append($0) }
    }

    private func load() throws {
        guard let page = WebPagePolicy.bundledPage("Mermaid") else {
            throw RendererError.engineUnavailable(String(localized: "The bundled Mermaid renderer could not be found."))
        }
        let webView = WKWebView(frame: CGRect(x: 0, y: 0, width: 1024, height: 768), configuration: WKWebViewConfiguration())
        webView.navigationDelegate = self
        self.webView = webView
        isLoaded = false
        webView.loadFileURL(page, allowingReadAccessTo: page.deletingLastPathComponent())
    }

    /// Drops the page, and fails the renders that wait for it to load.
    private func reset(_ error: any Error) {
        webView?.navigationDelegate = nil
        webView?.stopLoading()
        webView = nil
        isLoaded = false
        let waiters = loadWaiters
        loadWaiters = []
        for waiter in waiters { waiter.resume(throwing: error) }
    }

    package func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        WebPagePolicy.decide(navigationAction, page: WebPagePolicy.bundledPage("Mermaid"), decisionHandler: decisionHandler)
    }

    package func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        guard webView === self.webView else { return }
        isLoaded = true
        let waiters = loadWaiters
        loadWaiters = []
        for waiter in waiters { waiter.resume(returning: webView) }
    }

    package func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: any Error) {
        guard webView === self.webView else { return }
        reset(RendererError.engineUnavailable(String(localized: "Could not load the Mermaid renderer: \(error.localizedDescription)")))
    }

    package func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: any Error) {
        guard webView === self.webView else { return }
        reset(RendererError.engineUnavailable(String(localized: "Could not load the Mermaid renderer: \(error.localizedDescription)")))
    }

    package func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        guard webView === self.webView else { return }
        reset(RendererError.engineUnavailable(String(localized: "The Mermaid renderer stopped. Try again.")))
    }
}
