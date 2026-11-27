import AppKit
import DiagramStudioCore
import WebKit

/// Exports a Markdown document as one self-contained HTML file, or as a PDF
/// that WebKit prints from that HTML. Neither needs pandoc. `DocumentHTML`
/// renders the Markdown. Diagrams are inlined as light SVG.
struct HTMLDocumentExporter {
    var registry = RendererRegistry()

    /// `comments` are the writer's comments to include: their text is
    /// marked, and a list of them ends the page. See docs/comments-design.md.
    func exportHTML(markdown: String, baseDirectory: URL?, title: String, to destination: URL, comments: [DocumentComment] = []) async throws {
        let html = try await html(markdown: markdown, baseDirectory: baseDirectory, title: title, comments: comments)
        try Data(html.utf8).write(to: destination, options: .atomic)
    }

    func exportPDF(markdown: String, baseDirectory: URL?, title: String, to destination: URL, comments: [DocumentComment] = []) async throws {
        let html = try await html(markdown: markdown, baseDirectory: baseDirectory, title: title, comments: comments)
        try await HTMLPrinter().print(html, to: destination)
    }

    func html(markdown: String, baseDirectory: URL?, title: String, comments: [DocumentComment] = []) async throws -> String {
        let located = ExportComment.prepare(comments, in: markdown)
        var body = try await DocumentHTML.body(markdown: markdown, policy: ExportImagePolicy(baseDirectory: baseDirectory), comments: located) { block in
            do {
                guard let renderer = registry.renderer(for: block.renderer) else { throw RendererError.renderFailed(String(localized: "The \(block.renderer) renderer is not available.")) }
                return .figure(DocumentHTML.inlineSVG(try await renderer.exportSVG(block.code, folder: baseDirectory)))
            } catch {
                let message = error.localizedDescription.replacingOccurrences(of: "\n", with: " ")
                return .text(String(localized: "Diagram \(block.id + 1) could not be rendered: \(message)"))
            }
        }
        body += ExportComment.htmlSection(located, title: String(localized: "Comments"), notFound: String(localized: "Text not found"))
        // The title of the front matter names the page, as in pandoc.
        return DocumentHTML.page(title: MarkdownFrontMatter(markdown)?.title ?? title, body: body)
    }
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
