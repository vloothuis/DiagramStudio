import AppKit
import CryptoKit
import WebKit

/// Renders Mermaid diagrams with the bundled mermaid.js, without network
/// access. Results are cached like PlantUML's, under the bundled scripts.
struct MermaidRenderer: DiagramRenderer {
    let id = "mermaid"
    let displayName = "Mermaid"
    var cache = RenderCache.shared
    /// PNG exports have two pixels per CSS pixel, which is 192 dpi.
    static let pngScale: CGFloat = 2

    func render(_ source: String, appearance: DiagramAppearance) async throws -> String {
        let data = try await cache.data(for: key(source, format: "svg", appearance: appearance)) {
            Data(try await MermaidEngine.shared.svg(for: source, appearance: appearance).utf8)
        }
        return try SVGSanitizer.sanitize(String(decoding: data, as: UTF8.self))
    }

    func cachedRender(_ source: String, appearance: DiagramAppearance) -> String? {
        cache.data(for: key(source, format: "svg", appearance: appearance)).flatMap { try? SVGSanitizer.sanitize(String(decoding: $0, as: UTF8.self)) }
    }

    func renderPNG(_ source: String) async throws -> Data {
        try await cache.data(for: key(source, format: "png", appearance: .light)) {
            try MermaidEngine.png(fromPDF: try await renderPDF(source), scale: Self.pngScale)
        }
    }

    func renderPDF(_ source: String) async throws -> Data {
        try await cache.data(for: key(source, format: "pdf", appearance: .light)) {
            try await MermaidEngine.shared.pdf(for: try await render(source, appearance: .light))
        }
    }

    private func key(_ source: String, format: String, appearance: DiagramAppearance) -> RenderCache.Key {
        RenderCache.Key(renderer: id, format: format, engine: MermaidEngine.identity, appearance: appearance, source: source)
    }
}

/// Turns a Mermaid error into a short message that starts with the failing
/// line, as PlantUML's messages do, so the editors can mark the line.
enum MermaidDiagnostics {
    static let fallback = "Mermaid could not render this diagram."

    /// Mermaid's parse errors repeat the failing line with a `---^` marker
    /// below it. The marker only makes sense in a monospaced font, so it is
    /// left out, as is the heading that names the line. Line numbers are
    /// changed to lines of `source`.
    static func summary(message: String, line: Int?, source: String) -> String {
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
        return number.map { "Line \($0): \(body)" } ?? body
    }

    /// For each line that Mermaid's parser sees, the line of the source it
    /// came from, counted from 1. Before parsing, Mermaid removes the front
    /// matter, `%%` comment lines with the blank lines before them, and the
    /// blank lines at the start. A `%%{init}%%` directive leaves a blank line.
    static func parsedLineNumbers(_ source: String) -> [Int] {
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
/// The page renders one diagram at a time; a render that takes longer than
/// `timeout` fails, and the page loads again for the next one.
@MainActor
final class MermaidEngine: NSObject, WKNavigationDelegate {
    static let shared = MermaidEngine()
    static let timeout: Duration = .seconds(15)

    /// Identifies the bundled scripts, so a new mermaid.js does not use old results.
    nonisolated static let identity: String = {
        let files = ["mermaid.min", "purify.min", "renderer"].compactMap { Bundle.module.url(forResource: $0, withExtension: "js", subdirectory: "Mermaid") }
        var hash = SHA256()
        for file in files { hash.update(data: (try? Data(contentsOf: file)) ?? Data()) }
        return "mermaid:" + hash.finalize().prefix(12).map { String(format: "%02x", $0) }.joined()
    }()

    private var webView: WKWebView?
    private var isLoaded = false
    private var loadWaiters: [CheckedContinuation<WKWebView, any Error>] = []

    func svg(for source: String, appearance: DiagramAppearance) async throws -> String {
        try await withTimeout {
            let webView = try await self.loadedWebView()
            let result = try await webView.callAsyncJavaScript("return await renderDiagram(source, theme)", arguments: ["source": source, "theme": appearance == .dark ? "dark" : "default"], contentWorld: .page)
            guard let result = result as? [String: Any] else { throw RendererError.renderFailed(MermaidDiagnostics.fallback) }
            if let svg = result["svg"] as? String { return svg }
            throw RendererError.renderFailed(MermaidDiagnostics.summary(message: result["error"] as? String ?? "", line: result["line"] as? Int, source: source))
        }
    }

    /// A PDF of a rendered diagram at its natural size. WebKit draws the
    /// labels, which Mermaid writes as HTML, so they look as in the preview.
    func pdf(for svg: String) async throws -> Data {
        try await withTimeout {
            let webView = try await self.loadedWebView()
            let size = try await webView.callAsyncJavaScript("return showForExport(svg)", arguments: ["svg": svg], contentWorld: .page) as? [String: Any]
            guard let width = size?["width"] as? Double, let height = size?["height"] as? Double, width > 0, height > 0 else {
                throw RendererError.renderFailed("The Mermaid diagram has no size to export.")
            }
            webView.frame.size = CGSize(width: max(width, 1024), height: max(height, 768))
            let configuration = WKPDFConfiguration()
            configuration.rect = CGRect(x: 0, y: 0, width: width, height: height)
            return try await webView.pdf(configuration: configuration)
        }
    }

    /// Draws the first page of a PDF on white at a scale.
    nonisolated static func png(fromPDF data: Data, scale: CGFloat) throws -> Data {
        guard let provider = CGDataProvider(data: data as CFData), let page = CGPDFDocument(provider)?.page(at: 1) else {
            throw RendererError.renderFailed("The Mermaid diagram could not be converted to PNG.")
        }
        let box = page.getBoxRect(.mediaBox)
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: Int((box.width * scale).rounded(.up)), height: Int((box.height * scale).rounded(.up)), bitsPerComponent: 8, bytesPerRow: 0, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
            throw RendererError.renderFailed("The Mermaid diagram is too large to export as PNG.")
        }
        context.setFillColor(.white)
        context.fill(CGRect(x: 0, y: 0, width: context.width, height: context.height))
        context.scaleBy(x: scale, y: scale)
        context.translateBy(x: -box.minX, y: -box.minY)
        context.drawPDFPage(page)
        guard let image = context.makeImage(), let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else {
            throw RendererError.renderFailed("The Mermaid diagram could not be converted to PNG.")
        }
        return png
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
                try? await Task.sleep(for: Self.timeout)
                guard !Task.isCancelled, !finished else { return }
                let error = RendererError.renderFailed("Mermaid did not finish rendering within \(Self.timeout.components.seconds) seconds. Simplify the diagram and try again.")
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
            throw RendererError.mermaidUnavailable("The bundled Mermaid renderer could not be found.")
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

    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        WebPagePolicy.decide(navigationAction, page: WebPagePolicy.bundledPage("Mermaid"), decisionHandler: decisionHandler)
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        guard webView === self.webView else { return }
        isLoaded = true
        let waiters = loadWaiters
        loadWaiters = []
        for waiter in waiters { waiter.resume(returning: webView) }
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: any Error) {
        guard webView === self.webView else { return }
        reset(RendererError.mermaidUnavailable("Could not load the Mermaid renderer: \(error.localizedDescription)"))
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: any Error) {
        guard webView === self.webView else { return }
        reset(RendererError.mermaidUnavailable("Could not load the Mermaid renderer: \(error.localizedDescription)"))
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        guard webView === self.webView else { return }
        reset(RendererError.mermaidUnavailable("The Mermaid renderer stopped. Try again."))
    }
}
