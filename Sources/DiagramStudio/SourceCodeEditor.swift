import AppKit
import DiagramStudioCore
import SwiftUI
import WebKit

/// A render error, with the source that failed to render. The source editor
/// marks the line it names. A new failure in edited source marks its line
/// again, even when the line number and message did not change.
struct SourceDiagnostic: Equatable {
    var message: String
    var line: Int?
    var source: String

    init(message: String, line: Int? = nil, source: String) {
        self.message = message
        self.line = line ?? PlantUMLDiagnostics.lineNumber(in: message)
        self.source = source
    }
}

/// The diagram source editor: CodeMirror 6 from the bundled editor assets.
/// Standalone diagrams and the Markdown diagram inspector both use it.
struct SourceCodeEditor: NSViewRepresentable {
    let text: String
    /// Identifies the text that the editor shows, such as a diagram in a
    /// Markdown document. A new ID starts a new undo history and focuses the editor.
    var textID = 0
    /// The renderer ID, such as `plantuml` or `mermaid`, which chooses the highlighting.
    var language = "plantuml"
    let diagnostic: SourceDiagnostic?
    /// Called with the edited text, and whether the edit was an undo or redo.
    let onChange: (_ text: String, _ isUndoOrRedo: Bool) -> Void

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> SourceEditorWebView {
        let configuration = WKWebViewConfiguration()
        configuration.userContentController.add(context.coordinator, name: "diagramSourceChanged")
        configuration.userContentController.add(context.coordinator, name: "milkdownReady")
        let webView = SourceEditorWebView(frame: .zero, configuration: configuration)
        webView.setValue(false, forKey: "drawsBackground")
        webView.navigationDelegate = context.coordinator
        context.coordinator.webView = webView
        if let page = WebPagePolicy.bundledPage("Milkdown") {
            var components = URLComponents(url: page, resolvingAgainstBaseURL: false)
            components?.queryItems = [URLQueryItem(name: "sourceEditor", value: "1")]
            let url = components?.url ?? page
            context.coordinator.page = url
            webView.loadFileURL(url, allowingReadAccessTo: page.deletingLastPathComponent())
        }
        return webView
    }

    func updateNSView(_ webView: SourceEditorWebView, context: Context) {
        context.coordinator.onChange = onChange
        context.coordinator.update(text: text, id: textID, language: language, diagnostic: diagnostic)
    }

    final class Coordinator: NSObject, WKScriptMessageHandler, WKNavigationDelegate {
        weak var webView: SourceEditorWebView?
        /// The editor page, the only page the web view may show.
        var page: URL?
        var onChange: (String, Bool) -> Void = { _, _ in }
        private var ready = false
        private var desired: (text: String, id: Int, language: String, diagnostic: SourceDiagnostic?) = ("", 0, "plantuml", nil)
        /// What the editor shows, so the text it reported is not sent back to it.
        private var shown: (text: String, id: Int, language: String, diagnostic: SourceDiagnostic?)?

        /// Sends the text when it changed, and the diagnostic when it changed or
        /// the text or language was replaced. CodeMirror moves a diagnostic with the edits
        /// made after it was sent, so an unchanged diagnostic is not sent again.
        func update(text: String, id: Int, language: String, diagnostic: SourceDiagnostic?) {
            desired = (text, id, language, diagnostic)
            guard ready else { return }
            let replacesText = shown.map { $0.text != text || $0.id != id || $0.language != language } ?? true
            guard replacesText || shown?.diagnostic != diagnostic else { return }
            shown = desired
            var payload: [String: Any] = ["index": id, "diagnostic": NSNull()]
            if let diagnostic, let line = diagnostic.line {
                payload["diagnostic"] = ["line": line, "message": PlantUMLDiagnostics.editorMessage(for: diagnostic.message)]
            }
            if replacesText {
                payload["source"] = text
                payload["language"] = language
                webView?.canUndo = false
                webView?.canRedo = false
            }
            guard let data = try? JSONSerialization.data(withJSONObject: payload), let json = String(data: data, encoding: .utf8) else { return }
            webView?.evaluateJavaScript("window.diagramStudio?.setSourceEditor(\(json))")
        }

        func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
            if message.name == "milkdownReady" {
                ready = true
                update(text: desired.text, id: desired.id, language: desired.language, diagnostic: desired.diagnostic)
                return
            }
            guard message.name == "diagramSourceChanged", let value = message.body as? [String: Any],
                  let index = value["index"] as? Int, let source = value["source"] as? String,
                  index == shown?.id else { return }
            webView?.canUndo = value["canUndo"] as? Bool ?? false
            webView?.canRedo = value["canRedo"] as? Bool ?? false
            shown?.text = source
            onChange(source, value["isUndoOrRedo"] as? Bool ?? false)
        }

        func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
            WebPagePolicy.decide(navigationAction, page: page, decisionHandler: decisionHandler)
        }
    }
}

/// Sends the Edit menu's Undo, Redo and Find commands to CodeMirror, which
/// keeps the undo history. WebKit records its own undo steps for the page in a
/// separate undo manager, so they never reach the document's undo manager.
final class SourceEditorWebView: WKWebView {
    var canUndo = false
    var canRedo = false
    private let pageUndoManager = UndoManager()

    override var undoManager: UndoManager? { pageUndoManager }

    @objc func undo(_ sender: Any?) {
        evaluateJavaScript("window.diagramStudio?.undo()")
    }

    @objc func redo(_ sender: Any?) {
        evaluateJavaScript("window.diagramStudio?.redo()")
    }

    override func performTextFinderAction(_ sender: Any?) {
        find(NSTextFinder.Action(rawValue: (sender as? NSValidatedUserInterfaceItem)?.tag ?? 0) ?? .showFindInterface)
    }

    @objc func performFindPanelAction(_ sender: Any?) {
        find(NSTextFinder.Action(rawValue: (sender as? NSValidatedUserInterfaceItem)?.tag ?? 0) ?? .showFindInterface)
    }

    private func find(_ action: NSTextFinder.Action) {
        let name = switch action {
        case .nextMatch: "next"
        case .previousMatch: "previous"
        default: "show"
        }
        evaluateJavaScript("window.diagramStudio?.find('\(name)')")
    }

    override func validateUserInterfaceItem(_ item: NSValidatedUserInterfaceItem) -> Bool {
        switch item.action {
        case #selector(undo(_:)):
            (item as? NSMenuItem)?.title = "Undo"
            return canUndo
        case #selector(redo(_:)):
            (item as? NSMenuItem)?.title = "Redo"
            return canRedo
        case #selector(performTextFinderAction(_:)), #selector(performFindPanelAction(_:)):
            return true
        default:
            return super.validateUserInterfaceItem(item)
        }
    }
}
