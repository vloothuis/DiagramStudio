import AppKit
import JavaScriptCore
import WebKit

/// Exports a Markdown document as one self-contained HTML file, or as a PDF
/// that WebKit prints from that HTML. Neither needs pandoc. The Markdown is
/// rendered by the bundled `document-html.js`, which parses it as Milkdown
/// does. Diagrams are inlined as light SVG, and images follow
/// `ExportImagePolicy`.
struct HTMLDocumentExporter {
    var registry = RendererRegistry()

    func exportHTML(markdown: String, baseDirectory: URL?, title: String, to destination: URL) async throws {
        let html = try await html(markdown: markdown, baseDirectory: baseDirectory, title: title)
        try Data(html.utf8).write(to: destination, options: .atomic)
    }

    func exportPDF(markdown: String, baseDirectory: URL?, title: String, to destination: URL) async throws {
        let html = try await html(markdown: markdown, baseDirectory: baseDirectory, title: title)
        try await HTMLPrinter().print(html, to: destination)
    }

    func html(markdown: String, baseDirectory: URL?, title: String) async throws -> String {
        var diagrams: [String: String] = [:]
        let nsMarkdown = markdown as NSString
        let document = await DocumentExporter.replacingDiagrams(in: markdown) { block in
            // Each diagram becomes a paragraph of its own that holds a key,
            // indented as the fence was, so it stays in a list item.
            let indent = nsMarkdown.substring(with: block.blockRange).prefix { $0 == " " || $0 == "\t" }
            do {
                guard let renderer = registry.renderer(for: block.renderer) else { throw RendererError.renderFailed("The \(block.renderer) renderer is not available.") }
                let key = "DIAGRAMSTUDIO-DIAGRAM-\(block.id + 1)"
                diagrams[key] = Self.inlineSVG(try await renderer.render(block.code, appearance: .light))
                return "\n\(indent)\(key)\n"
            } catch {
                let message = error.localizedDescription.replacingOccurrences(of: "\n", with: " ")
                return "\n\(indent)Diagram \(block.id + 1) could not be rendered: \(message)\n"
            }
        }
        let body = try Self.bodyHTML(markdown: document, policy: ExportImagePolicy(baseDirectory: baseDirectory), diagrams: diagrams)
        return Self.page(title: title, body: body)
    }

    /// Runs the bundled renderer in JavaScriptCore. It has no DOM, network or
    /// file access.
    static func bodyHTML(markdown: String, policy: ExportImagePolicy, diagrams: [String: String] = [:]) throws -> String {
        guard let url = Bundle.module.url(forResource: "document-html", withExtension: "js", subdirectory: "Document"),
              let script = try? String(contentsOf: url, encoding: .utf8), let context = JSContext() else {
            throw RendererError.renderFailed("The bundled Markdown renderer could not be found.")
        }
        var failure: String?
        context.exceptionHandler = { _, exception in failure = exception?.toString() }
        context.evaluateScript(script)
        let renderer = context.objectForKeyedSubscript("DiagramStudioDocument")
        let sources = renderer?.invokeMethod("imageSources", withArguments: [markdown])?.toArray() as? [String] ?? []
        var images: [String: Any] = [:]
        for source in sources {
            switch policy.decision(for: source) {
            case .keep: images[source] = source
            case .embed(let dataURL): images[source] = dataURL
            case .link: images[source] = ["link": true]
            case .drop: break
            }
        }
        let html = renderer?.invokeMethod("documentHTML", withArguments: [markdown, ["images": images, "diagrams": diagrams]])?.toString()
        guard failure == nil, let html else {
            throw RendererError.renderFailed("The Markdown could not be converted to HTML. \(failure ?? "")")
        }
        return html
    }

    /// The SVG element alone, without an XML declaration or doctype, which
    /// are not allowed inside HTML.
    static func inlineSVG(_ svg: String) -> String {
        guard let start = svg.range(of: "<svg", options: .caseInsensitive) else { return svg }
        return String(svg[start.lowerBound...])
    }

    static func page(title: String, body: String) -> String {
        let escapedTitle = title.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;")
        // The policy blocks scripts and every resource that is not embedded,
        // also when the file is opened in a browser.
        return """
        <!doctype html>
        <html>
        <head>
        <meta charset="utf-8">
        <meta http-equiv="Content-Security-Policy" content="default-src 'none'; img-src data:; style-src 'unsafe-inline'; font-src data:; base-uri 'none'; form-action 'none'">
        <meta name="viewport" content="width=device-width, initial-scale=1">
        <meta name="color-scheme" content="light">
        <title>\(escapedTitle)</title>
        <style>
        \(stylesheet)
        </style>
        </head>
        <body>
        <main>
        \(body)
        </main>
        </body>
        </html>

        """
    }

    static let stylesheet = """
    :root { color-scheme: light; }
    body { margin: 0; background: #fff; color: #1f2328; font: 16px/1.6 -apple-system, BlinkMacSystemFont, "Helvetica Neue", Helvetica, Arial, sans-serif; }
    main { max-width: 48rem; margin: 0 auto; padding: 2.5rem 1.5rem; }
    h1, h2, h3, h4, h5, h6 { line-height: 1.25; margin: 1.5em 0 0.6em; }
    h1 { font-size: 2em; } h2 { font-size: 1.5em; } h3 { font-size: 1.25em; } h4 { font-size: 1em; } h5 { font-size: 0.875em; } h6 { font-size: 0.85em; color: #59636e; }
    h1, h2 { padding-bottom: 0.3em; border-bottom: 1px solid #d1d9e0; }
    main > :first-child { margin-top: 0; }
    p, ul, ol, blockquote, table, pre, figure { margin: 0 0 1em; }
    a { color: #0969da; }
    img { max-width: 100%; }
    hr { border: 0; border-top: 1px solid #d1d9e0; margin: 2em 0; }
    blockquote { margin-left: 0; padding: 0 1em; color: #59636e; border-left: 0.25em solid #d1d9e0; }
    code { font: 0.875em/1.5 ui-monospace, SFMono-Regular, Menlo, monospace; background: #eff1f3; padding: 0.15em 0.35em; border-radius: 4px; }
    pre { background: #f6f8fa; padding: 0.9em 1em; border-radius: 6px; overflow-x: auto; }
    pre code { background: none; padding: 0; white-space: pre; }
    table { border-collapse: collapse; display: block; max-width: 100%; overflow-x: auto; }
    th, td { border: 1px solid #d1d9e0; padding: 0.4em 0.8em; }
    th { background: #f6f8fa; font-weight: 600; }
    .contains-task-list { padding-left: 1.4em; }
    .task-list-item { list-style: none; }
    .task-list-item input { margin: 0 0.5em 0 -1.4em; vertical-align: middle; }
    figure.diagram { margin: 1.5em 0; text-align: center; }
    figure.diagram svg { max-width: 100% !important; height: auto !important; }
    @media print {
      body { font-size: 11pt; -webkit-print-color-adjust: exact; print-color-adjust: exact; }
      main { max-width: none; margin: 0; padding: 0; }
      a { color: inherit; }
      pre code { white-space: pre-wrap; overflow-wrap: anywhere; }
      table { display: table; }
      pre, blockquote, tr, img, figure { break-inside: avoid; }
      h1, h2, h3, h4, h5, h6 { break-after: avoid; }
    }
    """
}

/// Prints HTML with WebKit. PDF export uses the paper size the user's region
/// uses: Letter in the United States and Canada, A4 elsewhere. File > Print
/// uses the document window's page setup.
@MainActor
final class HTMLPrinter: NSObject, WKNavigationDelegate {
    /// About 2 cm, a common margin for documents.
    static let margin: CGFloat = 56
    private var loaded: CheckedContinuation<Void, any Error>?

    static var paperSize: NSSize {
        ["US", "CA"].contains(Locale.current.region?.identifier ?? "") || Locale.current.measurementSystem == .us
            ? NSSize(width: 612, height: 792) : NSSize(width: 595.28, height: 841.89)
    }

    func print(_ html: String, to destination: URL) async throws {
        let info = NSPrintInfo(dictionary: [.jobDisposition: NSPrintInfo.JobDisposition.save, .jobSavingURL: destination])
        info.paperSize = Self.paperSize
        info.topMargin = Self.margin; info.bottomMargin = Self.margin
        info.leftMargin = Self.margin; info.rightMargin = Self.margin
        guard try await print(html, info: info) else { throw RendererError.renderFailed("WebKit could not print the document to PDF.") }
    }

    /// Prints the HTML with the paper, margins and scale of `info`. The
    /// operation shows no panels unless `configure` turns them on; they show
    /// as sheets on `window`. Returns false when the user cancels.
    func print(_ html: String, info: NSPrintInfo, window: NSWindow? = nil, configure: (NSPrintOperation) -> Void = { _ in }) async throws -> Bool {
        let configuration = WKWebViewConfiguration()
        // The page needs no scripts, and the HTML loads nothing from outside.
        configuration.defaultWebpagePreferences.allowsContentJavaScript = false
        let frame = NSRect(x: 0, y: 0, width: max(info.paperSize.width - info.leftMargin - info.rightMargin, 1), height: max(info.paperSize.height - info.topMargin - info.bottomMargin, 1))
        let webView = WKWebView(frame: frame, configuration: configuration)
        webView.navigationDelegate = self
        try await withCheckedThrowingContinuation { continuation in
            loaded = continuation
            webView.loadHTMLString(html, baseURL: nil)
        }

        info.horizontalPagination = .fit
        info.verticalPagination = .automatic
        let operation = webView.printOperation(with: info)
        operation.showsPrintPanel = false
        operation.showsProgressPanel = false
        operation.view?.frame = webView.bounds
        configure(operation)
        // WebKit prints asynchronously, so the operation runs for a window;
        // NSPrintOperation.run() would not return. The web view stays in a
        // window that is never shown.
        let hostWindow = NSWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: true)
        hostWindow.isReleasedWhenClosed = false
        hostWindow.contentView = webView
        return await PrintOperationRunner.run(operation, for: window ?? hostWindow)
    }

    /// The page is loaded from a string, so its URL is `about:blank`.
    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        WebPagePolicy.decide(navigationAction, page: URL(string: "about:blank"), decisionHandler: decisionHandler)
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        loaded?.resume()
        loaded = nil
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: any Error) {
        loaded?.resume(throwing: error)
        loaded = nil
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: any Error) {
        loaded?.resume(throwing: error)
        loaded = nil
    }
}
