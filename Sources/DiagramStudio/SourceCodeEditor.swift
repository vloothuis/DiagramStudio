import AppKit
import SwiftUI
import WebKit

/// The PlantUML source editor: CodeMirror 6 from the bundled editor assets.
/// Standalone diagrams and the Markdown diagram inspector both use it.
struct SourceCodeEditor: NSViewRepresentable {
    let text: String
    /// Identifies the text that the editor shows, such as a diagram in a
    /// Markdown document. A new ID starts a new undo history and focuses the editor.
    var textID = 0
    let highlightedLine: Int?
    /// Called with the edited text, and whether the edit was an undo or redo.
    let onChange: (_ text: String, _ isUndoOrRedo: Bool) -> Void

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> SourceEditorWebView {
        let configuration = WKWebViewConfiguration()
        configuration.userContentController.add(context.coordinator, name: "diagramSourceChanged")
        configuration.userContentController.add(context.coordinator, name: "milkdownReady")
        let webView = SourceEditorWebView(frame: .zero, configuration: configuration)
        webView.setValue(false, forKey: "drawsBackground")
        context.coordinator.webView = webView
        if let page = Bundle.module.url(forResource: "index", withExtension: "html", subdirectory: "Milkdown") {
            var components = URLComponents(url: page, resolvingAgainstBaseURL: false)
            components?.queryItems = [URLQueryItem(name: "sourceEditor", value: "1")]
            webView.loadFileURL(components?.url ?? page, allowingReadAccessTo: page.deletingLastPathComponent())
        }
        return webView
    }

    func updateNSView(_ webView: SourceEditorWebView, context: Context) {
        context.coordinator.onChange = onChange
        context.coordinator.update(text: text, id: textID, line: highlightedLine)
    }

    final class Coordinator: NSObject, WKScriptMessageHandler {
        weak var webView: SourceEditorWebView?
        var onChange: (String, Bool) -> Void = { _, _ in }
        private var ready = false
        private var desired: (text: String, id: Int, line: Int?) = ("", 0, nil)
        /// What the editor shows, so the text it reported is not sent back to it.
        private var shown: (text: String, id: Int, line: Int?)?

        func update(text: String, id: Int, line: Int?) {
            desired = (text, id, line)
            guard ready else { return }
            let replacesText = shown.map { $0.text != text || $0.id != id } ?? true
            guard replacesText || shown?.line != line else { return }
            shown = desired
            var payload = "index: \(id), line: \(line.map(String.init) ?? "null")"
            if replacesText {
                guard let data = try? JSONEncoder().encode(text), let source = String(data: data, encoding: .utf8) else { return }
                payload += ", source: \(source)"
                webView?.canUndo = false
                webView?.canRedo = false
            }
            webView?.evaluateJavaScript("window.diagramStudio?.setSourceEditor({\(payload)})")
        }

        func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
            if message.name == "milkdownReady" {
                ready = true
                update(text: desired.text, id: desired.id, line: desired.line)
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
