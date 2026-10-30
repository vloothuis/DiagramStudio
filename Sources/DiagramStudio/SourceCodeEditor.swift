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

/// A request to select a line of the source editor and scroll it into view,
/// as after a click on a diagram element. A new `id` repeats the request for
/// the same line. `textID` names the text that the line belongs to, so a
/// request for another diagram's text does nothing.
struct SourceReveal: Equatable {
    var line: Int
    var textID = 0
    var id: Int
    /// Whether the editor takes the keyboard focus.
    var focus = false
}

/// The diagram source editor: CodeMirror 6 from the bundled editor assets.
/// Standalone diagrams and the Markdown diagram inspector both use it.
struct SourceCodeEditor: NSViewRepresentable {
    let text: String
    /// Identifies the text that the editor shows, such as a diagram in a
    /// Markdown document. A new ID starts a new undo history and focuses the editor.
    var textID = 0
    /// Changes when Revert or a reload replaced the document. A new value
    /// starts a new undo history, even when the text is the same.
    var historyID = 0
    /// The renderer ID, such as `plantuml` or `mermaid`, which chooses the highlighting.
    var language = "plantuml"
    let diagnostic: SourceDiagnostic?
    /// The scroll position and selection to show with the first text, as
    /// `onViewState` reported them before the app quit.
    var viewState = ""
    /// Called with the scroll position and selection when they change. See `EditorViewState`.
    var onViewState: ((String) -> Void)? = nil
    /// The editor's text size, as a factor of the page's size; see `EditorTextSize`.
    var textScale = 1.0
    /// Whether the text cannot be edited, as while a script runs on the document.
    var isReadOnly = false
    /// The line to select and show, as after a click on a diagram element.
    var reveal: SourceReveal? = nil
    /// Gets the editor's web view, for the scripts of the Scripts menu.
    var onWebView: (WKWebView) -> Void = { _ in }
    /// Called with the edited text, and whether the edit was an undo or redo.
    let onChange: (_ text: String, _ isUndoOrRedo: Bool) -> Void

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> SourceEditorWebView {
        let configuration = WKWebViewConfiguration()
        EditorTextServices.configure(configuration, for: .code)
        configuration.userContentController.add(context.coordinator, name: "diagramSourceChanged")
        configuration.userContentController.add(context.coordinator, name: "milkdownReady")
        configuration.userContentController.add(context.coordinator, name: "undoState")
        configuration.userContentController.add(context.coordinator, name: "viewState")
        configuration.userContentController.add(context.coordinator, name: "findString")
        let webView = SourceEditorWebView(frame: .zero, configuration: configuration)
        webView.setValue(false, forKey: "drawsBackground")
        if textScale != 1 { webView.pageZoom = textScale }
        webView.navigationDelegate = context.coordinator
        context.coordinator.webView = webView
        onWebView(webView)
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
        context.coordinator.onViewState = onViewState
        if webView.pageZoom != textScale { webView.pageZoom = textScale }
        context.coordinator.offerViewState(viewState)
        context.coordinator.update(text: text, id: textID, historyID: historyID, language: language, diagnostic: diagnostic)
        context.coordinator.setReadOnly(isReadOnly)
        context.coordinator.show(reveal)
    }

    final class Coordinator: NSObject, WKScriptMessageHandler, WKNavigationDelegate {
        weak var webView: SourceEditorWebView?
        /// The editor page, the only page the web view may show.
        var page: URL?
        var onChange: (String, Bool) -> Void = { _, _ in }
        var onViewState: ((String) -> Void)?
        /// The view state that goes with the first text.
        private var restoredViewState: [String: Any]?
        private var ready = false
        private var desired: (text: String, id: Int, historyID: Int, language: String, diagnostic: SourceDiagnostic?) = ("", 0, 0, "plantuml", nil)
        /// What the editor shows, so the text it reported is not sent back to it.
        private var shown: (text: String, id: Int, historyID: Int, language: String, diagnostic: SourceDiagnostic?)?

        /// Whether the editor got its first text, which comes with the view state.
        private var hasShownText = false

        /// Keeps the view state to show with the first text. SwiftUI fills in
        /// the scene storage of a restored window only after the view first appears.
        func offerViewState(_ json: String) {
            guard !hasShownText else { return }
            restoredViewState = EditorViewState.object(from: json)
        }

        /// Sends the text when it changed, and the diagnostic when it changed or
        /// the text or language was replaced. CodeMirror moves a diagnostic with the edits
        /// made after it was sent, so an unchanged diagnostic is not sent again.
        /// Text that is sent starts a new undo history in the editor.
        func update(text: String, id: Int, historyID: Int, language: String, diagnostic: SourceDiagnostic?) {
            desired = (text, id, historyID, language, diagnostic)
            guard ready else { return }
            let replacesText = shown.map { $0.text != text || $0.id != id || $0.historyID != historyID || $0.language != language } ?? true
            guard replacesText || shown?.diagnostic != diagnostic else { return }
            shown = desired
            var payload: [String: Any] = ["index": id, "diagnostic": NSNull()]
            if let diagnostic, let line = diagnostic.line {
                payload["diagnostic"] = ["line": line, "message": PlantUMLDiagnostics.editorMessage(for: diagnostic.message)]
            }
            if replacesText {
                payload["source"] = text
                payload["language"] = language
                webView?.undoState = EditorUndoState()
            }
            if !hasShownText, let restoredViewState { payload["viewState"] = restoredViewState }
            hasShownText = true
            guard let data = try? JSONSerialization.data(withJSONObject: payload), let json = String(data: data, encoding: .utf8) else { return }
            webView?.evaluateJavaScript("window.diagramStudio?.setSourceEditor(\(json))")
        }

        /// The latest reveal request, and the last one the editor showed.
        private var desiredReveal: SourceReveal?
        private var shownRevealID: Int?

        /// Selects the line of a new request once the editor shows its text.
        func show(_ reveal: SourceReveal?) {
            desiredReveal = reveal
            guard ready, let reveal, reveal.id != shownRevealID, reveal.textID == shown?.id, let webView else { return }
            shownRevealID = reveal.id
            if reveal.focus, let window = webView.window { window.makeFirstResponder(webView) }
            webView.evaluateJavaScript("window.diagramStudio?.revealLine(\(reveal.line), \(reveal.focus))")
        }

        /// Whether the page is read-only, as the view asks.
        private var readOnly = false
        private var shownReadOnly = false

        func setReadOnly(_ value: Bool) {
            readOnly = value
            guard ready, value != shownReadOnly else { return }
            shownReadOnly = value
            webView?.evaluateJavaScript("window.diagramStudio?.setReadOnly(\(value))")
        }

        func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
            if message.name == "milkdownReady" {
                ready = true
                update(text: desired.text, id: desired.id, historyID: desired.historyID, language: desired.language, diagnostic: desired.diagnostic)
                setReadOnly(readOnly)
                show(desiredReveal)
                return
            }
            if message.name == "undoState", let value = message.body as? [String: Any] {
                webView?.undoState = EditorUndoState(value)
                return
            }
            if message.name == "viewState", let json = message.body as? String {
                onViewState?(json)
                return
            }
            if message.name == "findString", let search = message.body as? String {
                EditorWebView.shareSearchString(search)
                return
            }
            guard message.name == "diagramSourceChanged", let value = message.body as? [String: Any],
                  let index = value["index"] as? Int, let source = value["source"] as? String,
                  index == shown?.id else { return }
            shown?.text = source
            onChange(source, value["isUndoOrRedo"] as? Bool ?? false)
        }

        func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
            WebPagePolicy.decide(navigationAction, page: page, decisionHandler: decisionHandler)
        }
    }
}

/// Where an editor page is scrolled to and what it selects, as the JSON
/// object that the page reports in a `viewState` message: `scrollTop`,
/// `anchor` and `head`. A window keeps it in its scene storage, so after a
/// relaunch the editor shows the same place. The page checks the values.
enum EditorViewState {
    /// The reported object, or nil when `json` is not a JSON object.
    static func object(from json: String) -> [String: Any]? {
        guard let data = json.data(using: .utf8) else { return nil }
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }
}

/// What the Edit menu's Undo and Redo do in an editor page, as the page
/// reports it in an `undoState` message.
struct EditorUndoState: Equatable {
    var canUndo = false
    var canRedo = false
    /// The names of the steps, such as "Typing", or empty when unknown.
    var undoName = ""
    var redoName = ""

    init() {}

    init(_ values: [String: Any]) {
        canUndo = values["canUndo"] as? Bool ?? false
        canRedo = values["canRedo"] as? Bool ?? false
        undoName = values["undoName"] as? String ?? ""
        redoName = values["redoName"] as? String ?? ""
    }
}

/// A web view whose page keeps the undo history of its editor: CodeMirror
/// or Milkdown. The Edit menu's Undo and Redo go to the page, and their
/// titles and enabling follow the page's reports. WebKit records its own undo
/// steps for the page in a separate undo manager, so they never reach the
/// document's undo manager. The Edit menu's Find commands go to the page's
/// find bar.
class EditorWebView: DiagramMenuWebView {
    var undoState = EditorUndoState()
    private let pageUndoManager = UndoManager()

    override var undoManager: UndoManager? { pageUndoManager }

    @objc func undo(_ sender: Any?) {
        evaluateJavaScript("window.diagramStudio?.undo()")
    }

    @objc func redo(_ sender: Any?) {
        evaluateJavaScript("window.diagramStudio?.redo()")
    }

    // MARK: Find

    /// Sends the Edit menu's Find commands to the page's find bar.
    override func performTextFinderAction(_ sender: Any?) {
        find(NSTextFinder.Action(rawValue: (sender as? NSValidatedUserInterfaceItem)?.tag ?? 0) ?? .showFindInterface)
    }

    @objc func performFindPanelAction(_ sender: Any?) {
        find(NSTextFinder.Action(rawValue: (sender as? NSValidatedUserInterfaceItem)?.tag ?? 0) ?? .showFindInterface)
    }

    /// Edit > Find > Jump to Selection.
    override func centerSelectionInVisibleArea(_ sender: Any?) {
        find("jumpToSelection")
    }

    private func find(_ action: NSTextFinder.Action) {
        switch action {
        case .nextMatch: find("next")
        case .previousMatch: find("previous")
        case .setSearchString: find("useSelection")
        case .showReplaceInterface: find("showReplace")
        case .hideFindInterface: find("hide")
        default: find("show")
        }
    }

    /// Runs a Find command in the page. The page gets the search string that
    /// Mac apps share, and Use Selection for Find shares the selection.
    private func find(_ action: String) {
        let shared = NSPasteboard(name: .find).string(forType: .string)
        guard let arguments = try? JSONSerialization.data(withJSONObject: [action, shared ?? NSNull()] as [Any]),
              let json = String(data: arguments, encoding: .utf8) else { return }
        evaluateJavaScript("window.diagramStudio?.find(...\(json))") { result, _ in
            if let search = result as? String { Self.shareSearchString(search) }
        }
    }

    /// Puts a search string on the find pasteboard, where Find in other apps reads it.
    static func shareSearchString(_ search: String) {
        let pasteboard = NSPasteboard(name: .find)
        guard pasteboard.string(forType: .string) != search else { return }
        pasteboard.clearContents()
        pasteboard.setString(search, forType: .string)
    }

    override func validateUserInterfaceItem(_ item: NSValidatedUserInterfaceItem) -> Bool {
        // Without a name the system titles end in a space.
        switch item.action {
        case #selector(undo(_:)):
            (item as? NSMenuItem)?.title = pageUndoManager.undoMenuTitle(forUndoActionName: undoState.undoName).trimmingCharacters(in: .whitespaces)
            return undoState.canUndo
        case #selector(redo(_:)):
            (item as? NSMenuItem)?.title = pageUndoManager.redoMenuTitle(forUndoActionName: undoState.redoName).trimmingCharacters(in: .whitespaces)
            return undoState.canRedo
        case #selector(performTextFinderAction(_:)), #selector(performFindPanelAction(_:)), #selector(centerSelectionInVisibleArea(_:)):
            return true
        default:
            return super.validateUserInterfaceItem(item)
        }
    }
}

/// The web view of the diagram source editor, CodeMirror.
final class SourceEditorWebView: EditorWebView {}
