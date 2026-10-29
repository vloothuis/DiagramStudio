import Foundation
import Testing
import WebKit
@testable import DiagramStudio
@testable import DiagramStudioCore

struct ContentSecurityPolicyTests {
    /// The policy's directives, by name.
    static func policy(in html: String) throws -> [String: String] {
        let content = try #require(html.firstMatch(of: #/<meta http-equiv="Content-Security-Policy" content="([^"]+)"/#)?.output.1)
        var directives: [String: String] = [:]
        for directive in content.split(separator: ";") {
            let parts = directive.trimmingCharacters(in: .whitespaces).split(separator: " ", maxSplits: 1)
            directives[String(parts[0])] = parts.count > 1 ? String(parts[1]) : ""
        }
        return directives
    }

    @Test(arguments: ["Milkdown", "Mermaid", "Preview"])
    func appPagesAllowOnlyTheirOwnScripts(folder: String) throws {
        let page = try #require(WebPagePolicy.bundledPage(folder))
        let html = try String(contentsOf: page, encoding: .utf8)
        let policy = try Self.policy(in: html)
        #expect(policy["default-src"] == "'none'")
        #expect(policy["script-src"] == "'self'")
        #expect(policy["connect-src"] == "'none'")
        #expect(policy["base-uri"] == "'none'")
        #expect(policy["form-action"] == "'none'")
        #expect(policy["img-src"]?.contains("http") == false)
        // Inline scripts and event handlers would be blocked, so the pages have none.
        #expect(html.range(of: #"<script(?![^>]*\bsrc=)"#, options: .regularExpression) == nil)
        #expect(html.range(of: #"\son[a-z]+="#, options: .regularExpression) == nil)
    }

    @Test func exportedDocumentsAllowNoScripts() throws {
        let policy = try Self.policy(in: DocumentHTML.page(title: "T", body: ""))
        #expect(policy["default-src"] == "'none'")
        #expect(policy["script-src"] == nil)
        #expect(policy["img-src"] == "data:")
        #expect(policy["base-uri"] == "'none'" && policy["form-action"] == "'none'")
    }
}

struct WebPagePolicyTests {
    let page = URL(fileURLWithPath: "/Applications/Diagram Studio.app/Contents/Resources/Milkdown/index.html")

    @Test func allowsOnlyThePageItself() {
        #expect(WebPagePolicy.decision(for: page, page: page, isLinkClick: false) == .allow)
        #expect(WebPagePolicy.decision(for: URL(string: page.absoluteString + "#heading"), page: page, isLinkClick: true) == .allow)
        #expect(WebPagePolicy.decision(for: URL(fileURLWithPath: "/Applications/Diagram Studio.app/Contents/Resources/Milkdown/../Milkdown/index.html"), page: page, isLinkClick: false) == .allow)
        #expect(WebPagePolicy.decision(for: URL(string: "about:blank"), page: URL(string: "about:blank"), isLinkClick: false) == .allow)
    }

    @Test func keepsTheQueryOfThePage() throws {
        let sourceEditor = try #require(URL(string: page.absoluteString + "?sourceEditor=1"))
        #expect(WebPagePolicy.decision(for: sourceEditor, page: sourceEditor, isLinkClick: false) == .allow)
        #expect(WebPagePolicy.decision(for: page, page: sourceEditor, isLinkClick: false) == .cancel)
        #expect(WebPagePolicy.decision(for: sourceEditor, page: page, isLinkClick: true) == .cancel)
    }

    @Test func opensClickedWebLinksInTheDefaultApp() throws {
        for link in ["https://example.com/a", "http://example.com", "mailto:someone@example.com"] {
            let url = try #require(URL(string: link))
            #expect(WebPagePolicy.decision(for: url, page: page, isLinkClick: true) == .openInDefaultApp(url))
            // A script or a redirect does not open them.
            #expect(WebPagePolicy.decision(for: url, page: page, isLinkClick: false) == .cancel)
        }
    }

    @Test func cancelsEverythingElse() {
        let others = [
            URL(fileURLWithPath: "/etc/passwd"),
            URL(fileURLWithPath: "/Users/someone/Documents/notes.md"),
            URL(fileURLWithPath: "/Applications/Diagram Studio.app/Contents/Resources/Mermaid/index.html"),
            URL(string: "javascript:alert(1)"),
            URL(string: "data:text/html,<script>alert(1)</script>"),
            URL(string: "diagramstudio://render/plantuml/QQ"),
            URL(string: "ftp://example.com/file"),
            URL(string: "about:blank"),
            nil,
        ]
        for url in others {
            #expect(WebPagePolicy.decision(for: url, page: page, isLinkClick: true) == .cancel, "\(String(describing: url))")
            #expect(WebPagePolicy.decision(for: url, page: page, isLinkClick: false) == .cancel, "\(String(describing: url))")
        }
        #expect(WebPagePolicy.decision(for: URL(string: "https://example.com"), page: nil, isLinkClick: false) == .cancel)
    }
}

/// Loads the preview page in a real web view, as the app does.
@MainActor
struct PreviewPageTests {
    final class Loader: NSObject, WKNavigationDelegate {
        var continuation: CheckedContinuation<Void, any Error>?
        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { continuation?.resume(); continuation = nil }
        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: any Error) { continuation?.resume(throwing: error); continuation = nil }
        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: any Error) { continuation?.resume(throwing: error); continuation = nil }
    }

    @Test func showsTheDiagramAsAnImageWithoutRunningIt() async throws {
        let page = try #require(WebPagePolicy.bundledPage("Preview"))
        let webView = WKWebView(frame: CGRect(x: 0, y: 0, width: 800, height: 600))
        let loader = Loader()
        webView.navigationDelegate = loader
        try await withCheckedThrowingContinuation { continuation in
            loader.continuation = continuation
            webView.loadFileURL(page, allowingReadAccessTo: page.deletingLastPathComponent())
        }
        // Even unchecked SVG cannot run scripts in the preview.
        let svg = #"<svg xmlns="http://www.w3.org/2000/svg" width="200" height="100" onload="window.ran = 1"><script>window.ran = 2</script><rect width="200" height="100" fill="red"/></svg>"#
        _ = try await webView.callAsyncJavaScript("showDiagram(svg, 1)", arguments: ["svg": svg], contentWorld: .page)
        var state: [String: Any] = [:]
        for _ in 0..<50 {
            state = try await webView.callAsyncJavaScript("const image = document.getElementById('diagram'); return { hidden: image.hidden, width: image.style.width, source: image.src.slice(0, 5), ran: window.ran ?? 0, svgElements: document.querySelectorAll('svg').length }", contentWorld: .page) as? [String: Any] ?? [:]
            if state["hidden"] as? Bool == false { break }
            try await Task.sleep(for: .milliseconds(100))
        }
        #expect(state["hidden"] as? Bool == false)
        #expect(state["width"] as? String == "200px")
        #expect(state["source"] as? String == "blob:")
        #expect(state["ran"] as? Int == 0)
        #expect(state["svgElements"] as? Int == 0)
    }

    // MARK: Zoom and scrolling

    /// A loaded preview page of 800 × 600 points.
    private func loadedPage() async throws -> (WKWebView, Loader) {
        let page = try #require(WebPagePolicy.bundledPage("Preview"))
        let webView = WKWebView(frame: CGRect(x: 0, y: 0, width: 800, height: 600))
        let loader = Loader()
        webView.navigationDelegate = loader
        try await withCheckedThrowingContinuation { continuation in
            loader.continuation = continuation
            webView.loadFileURL(page, allowingReadAccessTo: page.deletingLastPathComponent())
        }
        return (webView, loader)
    }

    private func diagram(width: Int, height: Int) -> String {
        #"<svg xmlns="http://www.w3.org/2000/svg" width="\#(width)" height="\#(height)" viewBox="0 0 \#(width) \#(height)"><rect width="\#(width)" height="\#(height)" fill="teal"/></svg>"#
    }

    /// The page's zoom and scroll state once the image shows and no zoom glides.
    private func state(_ webView: WKWebView) async throws -> [String: Double] {
        var state: [String: Any] = [:]
        for _ in 0..<50 {
            state = try await webView.callAsyncJavaScript("return { ...window.previewState(), hidden: document.getElementById('diagram').hidden }", contentWorld: .page) as? [String: Any] ?? [:]
            if state["hidden"] as? Bool == false, state["animating"] as? Bool == false { break }
            try await Task.sleep(for: .milliseconds(50))
        }
        return state.compactMapValues { ($0 as? NSNumber)?.doubleValue }
    }

    private func run(_ webView: WKWebView, _ script: String) async throws {
        _ = try await webView.callAsyncJavaScript(script, contentWorld: .page)
    }

    /// The fraction of the diagram under a point of the pane.
    private func diagramPoint(_ state: [String: Double], x: Double, y: Double) -> (Double, Double) {
        ((x - state["imageX"]!) / state["imageWidth"]!, (y - state["imageY"]!) / state["imageHeight"]!)
    }

    /// A diagram smaller than the pane is centred and does not scroll.
    @Test func centresASmallDiagram() async throws {
        let (webView, _) = try await loadedPage()
        try await run(webView, "showDiagram(\(jsString(diagram(width: 200, height: 100))), 1)")
        let shown = try await state(webView)
        #expect(shown["imageWidth"] == 200 && shown["imageHeight"] == 100)
        #expect(abs(shown["imageX"]! - (shown["viewportWidth"]! - 200) / 2) < 1)
        #expect(abs(shown["imageY"]! - (shown["viewportHeight"]! - 100) / 2) < 1)
        #expect(shown["maxScrollX"] == 0 && shown["maxScrollY"] == 0 && shown["canPan"] == 0)
    }

    /// Fit shows the whole diagram with a margin, also above 100% and below 5%.
    @Test func fitsTheDiagramToThePane() async throws {
        let (webView, _) = try await loadedPage()
        try await run(webView, "showDiagram(\(jsString(diagram(width: 400, height: 100))), 0)")
        var shown = try await state(webView)
        #expect(abs(shown["fitScale"]! - (800 - 28) / 400.0) < 0.001)
        #expect(shown["scale"] == shown["fitScale"] && shown["fit"] == 1 && shown["canPan"] == 0)
        try await run(webView, "showDiagram(\(jsString(diagram(width: 30000, height: 1000))), 0)")
        shown = try await state(webView)
        #expect(abs(shown["fitScale"]! - (800 - 28) / 30000.0) < 0.0001)
        #expect(shown["maxScrollX"] == 0)
    }

    /// A zoomed diagram larger than the pane scrolls both ways, and a zoom
    /// from the View menu keeps the middle of the pane in place.
    @Test func zoomKeepsTheMiddleOfThePane() async throws {
        let (webView, _) = try await loadedPage()
        try await run(webView, "showDiagram(\(jsString(diagram(width: 400, height: 300))), 2)")
        var shown = try await state(webView)
        #expect(shown["imageWidth"] == 800 && shown["imageHeight"] == 600)
        #expect(shown["maxScrollX"]! > 0 && shown["maxScrollY"]! > 0 && shown["canPan"] == 1)
        try await run(webView, "document.getElementById('viewport').scrollTo(30, 40)")
        shown = try await state(webView)
        let middle = (shown["viewportWidth"]! / 2, shown["viewportHeight"]! / 2)
        let before = diagramPoint(shown, x: middle.0, y: middle.1)
        try await run(webView, "setZoom(4)")
        shown = try await state(webView)
        #expect(shown["scale"] == 4 && shown["imageWidth"] == 1600)
        let after = diagramPoint(shown, x: middle.0, y: middle.1)
        #expect(abs(after.0 - before.0) < 0.002 && abs(after.1 - before.1) < 0.002)
    }

    /// A pinch keeps the point under the pointer in place and stays within
    /// 800%.
    @Test func pinchZoomsAroundThePointer() async throws {
        let (webView, _) = try await loadedPage()
        try await run(webView, "showDiagram(\(jsString(diagram(width: 400, height: 300))), 1)")
        var shown = try await state(webView)
        let before = diagramPoint(shown, x: 500, y: 300)
        try await run(webView, "zoomAt(3, 500, 300)")
        shown = try await state(webView)
        #expect(shown["scale"] == 3 && shown["fit"] == 0)
        let after = diagramPoint(shown, x: 500, y: 300)
        #expect(abs(after.0 - before.0) < 0.002 && abs(after.1 - before.1) < 0.002)
        try await run(webView, "zoomAt(100, 500, 200)")
        #expect(try await state(webView)["scale"] == 8)
        try await run(webView, "zoomAt(0.0001, 500, 200)")
        #expect(try await state(webView)["scale"] == 0.05)
    }

    /// Smart zoom goes from Fit to actual size at the pointer, and back.
    @Test func smartZoomTogglesFitAndActualSize() async throws {
        let (webView, _) = try await loadedPage()
        try await run(webView, "showDiagram(\(jsString(diagram(width: 2000, height: 1500))), 0)")
        var shown = try await state(webView)
        let before = diagramPoint(shown, x: 300, y: 250)
        try await run(webView, "smartZoom(300, 250)")
        shown = try await state(webView)
        #expect(shown["scale"] == 1 && shown["fit"] == 0)
        let after = diagramPoint(shown, x: 300, y: 250)
        #expect(abs(after.0 - before.0) < 0.002 && abs(after.1 - before.1) < 0.002)
        try await run(webView, "smartZoom(300, 250)")
        shown = try await state(webView)
        #expect(shown["fit"] == 1 && shown["scale"] == shown["fitScale"] && shown["maxScrollX"] == 0, "\(shown)")
    }

    /// A new render of the diagram, as after an edit, keeps the zoom and the
    /// scroll position. A new pane starts at a given scroll position.
    @Test func renderKeepsZoomAndScrollPosition() async throws {
        let (webView, _) = try await loadedPage()
        try await run(webView, "showDiagram(\(jsString(diagram(width: 400, height: 300))), 3)")
        _ = try await state(webView)
        try await run(webView, "document.getElementById('viewport').scrollTo(150, 120)")
        try await run(webView, "showDiagram(\(jsString(diagram(width: 420, height: 320))), 3)")
        var shown = try await state(webView)
        #expect(shown["scale"] == 3 && shown["imageWidth"] == 1260)
        #expect(shown["scrollX"] == 150 && shown["scrollY"] == 120)

        let (newPane, _) = try await loadedPage()
        try await run(newPane, "showDiagram(\(jsString(diagram(width: 400, height: 300))), 3, 'Diagram', { x: 150, y: 120 })")
        shown = try await state(newPane)
        #expect(shown["scrollX"] == 150 && shown["scrollY"] == 120)
    }

    private func jsString(_ value: String) -> String {
        let data = try! JSONSerialization.data(withJSONObject: [value])
        return String(String(decoding: data, as: UTF8.self).dropFirst().dropLast())
    }
}
