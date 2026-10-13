import SwiftUI
import WebKit

/// CodeMirror 6 source editor embedded from the bundled Markdown editor assets.
struct MilkdownSourceEditor: NSViewRepresentable {
    @Binding var code: String
    let diagramIndex: Int
    let highlightedLine: Int?

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.userContentController.add(context.coordinator, name: "diagramSourceChanged")
        configuration.userContentController.add(context.coordinator, name: "milkdownReady")
        let webView = WKWebView(frame: .zero, configuration: configuration)
        webView.setValue(false, forKey: "drawsBackground")
        webView.navigationDelegate = context.coordinator
        context.coordinator.webView = webView
        if let page = Bundle.module.url(forResource: "index", withExtension: "html", subdirectory: "Milkdown") {
            var components = URLComponents(url: page, resolvingAgainstBaseURL: false)
            components?.queryItems = [URLQueryItem(name: "sourceEditor", value: "1")]
            webView.loadFileURL(components?.url ?? page, allowingReadAccessTo: page.deletingLastPathComponent())
        }
        return webView
    }

    func updateNSView(_ webView: WKWebView, context: Context) {
        context.coordinator.code = $code
        context.coordinator.currentIndex = diagramIndex
        context.coordinator.highlightedLine = highlightedLine
        if context.coordinator.ready {
            context.coordinator.setEditor(code: code, index: diagramIndex, line: highlightedLine)
        }
    }

    final class Coordinator: NSObject, WKScriptMessageHandler, WKNavigationDelegate {
        weak var webView: WKWebView?
        var code: Binding<String> = .constant("")
        var ready = false
        var currentIndex: Int?
        var highlightedLine: Int?

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            // The source-only page sends milkdownReady after its editor API is installed.
        }

        func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
            if message.name == "milkdownReady" {
                ready = true
                setEditor(code: code.wrappedValue, index: currentIndex ?? 0, line: highlightedLine)
                return
            }
            guard message.name == "diagramSourceChanged", let value = message.body as? [String: Any],
                  let index = value["index"] as? Int, let source = value["source"] as? String else { return }
            currentIndex = index
            code.wrappedValue = source
        }

        func setEditor(code: String, index: Int, line: Int?) {
            guard let source = try? JSONEncoder().encode(code), let sourceJSON = String(data: source, encoding: .utf8) else { return }
            let lineJSON = line.map(String.init) ?? "null"
            currentIndex = index
            webView?.evaluateJavaScript("window.diagramStudio?.setSourceEditor({index: \(index), source: \(sourceJSON), line: \(lineJSON)})") { [weak self] _, _ in
                self?.ready = true
            }
        }
    }
}
