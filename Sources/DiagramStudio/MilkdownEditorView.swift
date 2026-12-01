import AppKit
import DiagramStudioCore
import SwiftUI
import WebKit

struct MilkdownEditorView: NSViewRepresentable {
    let markdown: String
    /// Changes when Revert or a reload replaced the document. A new value
    /// loads the text again and starts a new undo history.
    var historyID = 0
    let command: String
    let commandPayload: String
    let commandSequence: Int
    let deferDocumentUpdate: Bool
    let focusedDiagramUpdate: FocusedDiagramUpdate?
    /// Reloads every diagram when it changes, for example after an engine change.
    let diagramRevision: Int
    /// The latest outline item to scroll to.
    var outlineReveal: OutlineReveal? = nil
    /// The scroll position and selection to show once the editor has loaded
    /// the text, as `onViewState` reported them before the app quit.
    var viewState = ""
    let onFormattingState: (MarkdownFormattingState) -> Void
    /// Called with the edited text, and whether the edit was an undo or redo.
    let onChange: (_ text: String, _ isUndoOrRedo: Bool) -> Void
    let onDiagramFocus: (Int) -> Void
    let onDiagramBlur: () -> Void
    let onDiagramRenderFailure: (Int, String, Int?) -> Void
    /// Reports a diagram that renders again after it failed.
    var onDiagramRendered: (Int) -> Void = { _ in }
    /// The editor's text size, as a factor of the page's size; see `EditorTextSize`.
    var textScale = 1.0
    /// Reports the heading whose section holds the cursor or the top of the view, or -1 before the first heading.
    var onOutlineSection: (Int) -> Void = { _ in }
    /// Copies a diagram with a command from its context menu.
    var onDiagramCopy: (DiagramSource, DiagramClipboard.Format) -> Void = { _, _ in }
    /// Prepares a drag of a diagram, with its index, when the user presses
    /// it. It gets the current drag, to reuse it.
    var makeDrag: (DiagramSource, Int, DiagramDrag?) -> DiagramDrag? = { _, _, _ in nil }
    /// Called with the scroll position and selection when they change. See `EditorViewState`.
    var onViewState: (String) -> Void = { _ in }
    /// The diagram that the window shows in the whole editor area, or nil.
    /// Its card's button then reads Collapse Diagram.
    var expandedDiagram: Int? = nil
    /// The window's copy destination. In GitHub mode the page marks the
    /// diagrams that GitHub does not render. See `CopyDestination`.
    var destination: CopyDestination = .github
    /// Changes when the editor should take the keyboard focus, as after an
    /// expanded diagram closes.
    var focusRequest = 0
    /// Called when the Expand Diagram button of a card is clicked.
    var onDiagramExpand: (Int) -> Void = { _ in }
    /// Reports the diagram that View > Expand Diagram acts on: the selected
    /// diagram, or else the one under the pointer. Nil when there is none.
    var onExpandTarget: (Int?) -> Void = { _ in }
    /// Called after a click on a rendered diagram card with the card's
    /// index, its source, its renderer and the elements under the click.
    /// See `DiagramHitTest`.
    var onDiagramElementClick: (_ index: Int, _ source: String, _ renderer: String, _ hits: [[DiagramHitElement]]) -> Void = { _, _, _, _ in }
    /// A pause at the end of a paragraph asks the assistant for ghost text,
    /// with the request's id and the text before and after the cursor.
    var onGhostTextRequest: (_ id: Int, _ before: String, _ after: String) -> Void = { _, _, _ in }
    let onError: (String) -> Void
    let onReady: () -> Void
    /// Renders the diagram images that the editor requests.
    let renderDiagram: @MainActor (_ source: String, _ renderer: String) async throws -> String
    /// Gets the editor's web view, for the scripts of the Scripts menu.
    var onWebView: (WKWebView) -> Void = { _ in }

    func makeCoordinator() -> Coordinator {
        Coordinator(onFormattingState: onFormattingState, onChange: onChange, onDiagramFocus: onDiagramFocus, onDiagramBlur: onDiagramBlur, onDiagramRenderFailure: onDiagramRenderFailure, onOutlineSection: onOutlineSection, onError: onError, onReady: onReady)
    }

    func makeNSView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        EditorTextServices.configure(configuration, for: .prose)
        let imageHandler = PlantUMLImageSchemeHandler(render: renderDiagram)
        context.coordinator.imageHandler = imageHandler
        configuration.setURLSchemeHandler(imageHandler, forURLScheme: "diagramstudio")
        let controller = configuration.userContentController
        for name in ["milkdownReady", "milkdownFailed", "milkdownState", "markdownChanged", "undoState", "diagramFocus", "diagramBlur", "formattingState", "diagramRenderFailed", "diagramRendered", "outlineSection", "diagramContextMenu", "diagramPress", "viewState", "findString", "diagramExpand", "diagramExpandTarget", "tableContextMenu", "diagramClick", "ghostTextRequest"] {
            controller.add(context.coordinator, name: name)
        }
        // The text and symbols of the diagrams' Expand Diagram button.
        if let script = DiagramExpansion.pageStringsScript() {
            controller.addUserScript(WKUserScript(source: script, injectionTime: .atDocumentStart, forMainFrameOnly: true))
        }
        // The names of the buttons of the table controls in the page.
        if let script = MarkdownTableCommand.pageStringsScript() {
            controller.addUserScript(WKUserScript(source: script, injectionTime: .atDocumentStart, forMainFrameOnly: true))
        }
        let webView = EditorWebView(frame: .zero, configuration: configuration)
        // The page reports the right-clicked diagram before WebKit opens its menu.
        webView.copyAction = { [weak coordinator = context.coordinator] in
            guard let coordinator, let diagram = coordinator.contextDiagram else { return nil }
            coordinator.contextDiagram = nil
            return { format in coordinator.onDiagramCopy(diagram, format) }
        }
        // In a table cell, WebKit's menu also has the table commands.
        webView.extraMenuItems = { [weak coordinator = context.coordinator] in
            guard let coordinator, let table = coordinator.contextTable else { return [] }
            coordinator.contextTable = nil
            return MarkdownTableCommand.menuItems(in: table) { command in coordinator.run(table: command) }
        }
        webView.navigationDelegate = context.coordinator
        webView.setValue(false, forKey: "drawsBackground")
        if textScale != 1 { webView.pageZoom = textScale }
        context.coordinator.webView = webView
        onWebView(webView)

        if let page = WebPagePolicy.bundledPage("Milkdown") {
            context.coordinator.page = page
            webView.loadFileURL(page, allowingReadAccessTo: page.deletingLastPathComponent())
        } else {
            context.coordinator.onError(String(localized: "The bundled Milkdown editor could not be found."))
        }
        return webView
    }

    func updateNSView(_ webView: WKWebView, context: Context) {
        context.coordinator.onFormattingState = onFormattingState
        context.coordinator.onChange = onChange
        context.coordinator.onDiagramFocus = onDiagramFocus
        context.coordinator.onDiagramBlur = onDiagramBlur
        context.coordinator.onDiagramRenderFailure = onDiagramRenderFailure
        context.coordinator.onDiagramRendered = onDiagramRendered
        if webView.pageZoom != textScale { webView.pageZoom = textScale }
        context.coordinator.onOutlineSection = onOutlineSection
        context.coordinator.onDiagramCopy = onDiagramCopy
        context.coordinator.makeDrag = makeDrag
        context.coordinator.onViewState = onViewState
        context.coordinator.onDiagramExpand = onDiagramExpand
        context.coordinator.onExpandTarget = onExpandTarget
        context.coordinator.onDiagramElementClick = onDiagramElementClick
        context.coordinator.onGhostTextRequest = onGhostTextRequest
        context.coordinator.offerViewState(viewState)
        // An expanded diagram covers the editor. The hidden editor keeps its
        // page, so its scroll position, selection and undo history stay, but
        // it leaves the key view loop.
        if webView.isHidden != (expandedDiagram != nil) { webView.isHidden = expandedDiagram != nil }
        context.coordinator.show(expandedDiagram: expandedDiagram, focusRequest: focusRequest)
        context.coordinator.show(destination: destination)
        context.coordinator.onError = onError
        context.coordinator.onReady = onReady
        context.coordinator.imageHandler?.render = renderDiagram
        context.coordinator.update(markdown: markdown, historyID: historyID, command: command, payload: commandPayload, sequence: commandSequence, applyMarkdown: !deferDocumentUpdate, focusedDiagramUpdate: focusedDiagramUpdate, diagramRevision: diagramRevision, outlineReveal: outlineReveal)
    }

    final class Coordinator: NSObject, WKScriptMessageHandler, WKNavigationDelegate {
        weak var webView: EditorWebView?
        /// The editor page, the only page the web view may show.
        var page: URL?
        var onFormattingState: (MarkdownFormattingState) -> Void
        var onChange: (String, Bool) -> Void
        var onDiagramFocus: (Int) -> Void
        var onDiagramBlur: () -> Void
        var onDiagramRenderFailure: (Int, String, Int?) -> Void
        var onDiagramRendered: (Int) -> Void = { _ in }
        var onOutlineSection: (Int) -> Void
        var onDiagramCopy: (DiagramSource, DiagramClipboard.Format) -> Void = { _, _ in }
        var makeDrag: (DiagramSource, Int, DiagramDrag?) -> DiagramDrag? = { _, _, _ in nil }
        var onViewState: (String) -> Void = { _ in }
        var onDiagramExpand: (Int) -> Void = { _ in }
        var onExpandTarget: (Int?) -> Void = { _ in }
        var onDiagramElementClick: (Int, String, String, [[DiagramHitElement]]) -> Void = { _, _, _, _ in }
        var onGhostTextRequest: (Int, String, String) -> Void = { _, _, _ in }
        /// The expanded diagram that the page marks, and the last focus request.
        private var shownExpandedDiagram: Int?
        private var desiredExpandedDiagram: Int?
        private var shownDestination: CopyDestination?
        private var desiredDestination: CopyDestination?
        private var lastFocusRequest = 0
        /// The view state to show once the editor is ready.
        private var restoredViewState: [String: Any]?
        /// The diagram that was right-clicked, for the context menu that opens next.
        var contextDiagram: DiagramSource?
        /// The table cell that was right-clicked, for the context menu that opens next.
        var contextTable: MarkdownTableState?
        var onError: (String) -> Void
        private var editorReady = false
        private var desiredMarkdown: String?
        private var lastEditorMarkdown: String?
        private var lastCommandSequence = 0
        private var lastFocusedDiagramUpdate: FocusedDiagramUpdate?
        private var lastHistoryID: Int?
        /// Counts the visits to diagrams in the inspector. The changes of one
        /// visit are one undo step in the editor.
        private var diagramSession = 0
        private var lastDiagramRevision: Int?
        private var lastOutlineReveal: OutlineReveal?
        fileprivate var imageHandler: PlantUMLImageSchemeHandler?
        var onReady: () -> Void

        init(onFormattingState: @escaping (MarkdownFormattingState) -> Void,
             onChange: @escaping (String, Bool) -> Void,
             onDiagramFocus: @escaping (Int) -> Void,
             onDiagramBlur: @escaping () -> Void,
             onDiagramRenderFailure: @escaping (Int, String, Int?) -> Void,
             onOutlineSection: @escaping (Int) -> Void,
             onError: @escaping (String) -> Void,
             onReady: @escaping () -> Void) {
            self.onFormattingState = onFormattingState
            self.onChange = onChange
            self.onDiagramFocus = onDiagramFocus
            self.onDiagramBlur = onDiagramBlur
            self.onDiagramRenderFailure = onDiagramRenderFailure
            self.onOutlineSection = onOutlineSection
            self.onError = onError
            self.onReady = onReady
        }

        /// Marks the expanded diagram in the page, and gives the editor the
        /// keyboard focus when `focusRequest` changed.
        func show(expandedDiagram: Int?, focusRequest: Int) {
            desiredExpandedDiagram = expandedDiagram
            if focusRequest != lastFocusRequest, let webView, let window = webView.window {
                lastFocusRequest = focusRequest
                window.makeFirstResponder(webView)
            }
            guard editorReady, expandedDiagram != shownExpandedDiagram else { return }
            shownExpandedDiagram = expandedDiagram
            webView?.evaluateJavaScript("window.diagramStudio?.setExpandedDiagram(\(expandedDiagram ?? -1))")
        }

        /// Tells the page the copy destination, for the GitHub badge.
        func show(destination: CopyDestination) {
            desiredDestination = destination
            guard editorReady, destination != shownDestination else { return }
            shownDestination = destination
            let badge = String(localized: "Not rendered on GitHub")
            let css = "\"" + badge.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
            guard let arguments = try? JSONSerialization.data(withJSONObject: [destination.rawValue, css]),
                  let json = String(data: arguments, encoding: .utf8) else { return }
            webView?.evaluateJavaScript("window.diagramStudio?.setDestination(...\(json))")
        }

        /// Keeps the view state to show until the editor is ready. SwiftUI
        /// fills in the scene storage of a restored window only after the view
        /// first appears.
        func offerViewState(_ json: String) {
            guard !editorReady else { return }
            restoredViewState = EditorViewState.object(from: json)
        }

        func update(markdown: String, historyID: Int, command: String, payload: String, sequence: Int, applyMarkdown: Bool, focusedDiagramUpdate: FocusedDiagramUpdate?, diagramRevision: Int, outlineReveal: OutlineReveal?) {
            desiredMarkdown = markdown
            // An editor that is not ready yet loads its diagrams and its text when it is.
            let reloadDiagrams = lastDiagramRevision.map { $0 != diagramRevision } ?? false
            lastDiagramRevision = diagramRevision
            let resetsHistory = lastHistoryID.map { $0 != historyID } ?? false
            lastHistoryID = historyID
            guard editorReady else { return }
            if resetsHistory { setMarkdown(markdown, resetsHistory: true) }
            else if applyMarkdown && markdown != lastEditorMarkdown { setMarkdown(markdown) }
            if reloadDiagrams { webView?.evaluateJavaScript("window.diagramStudio?.reloadDiagrams()") }
            if let focusedDiagramUpdate, focusedDiagramUpdate != lastFocusedDiagramUpdate {
                if focusedDiagramUpdate.index != lastFocusedDiagramUpdate?.index { diagramSession += 1 }
                lastFocusedDiagramUpdate = focusedDiagramUpdate
                setFocusedDiagramSource(focusedDiagramUpdate)
            }
            if focusedDiagramUpdate == nil { lastFocusedDiagramUpdate = nil }
            if sequence != lastCommandSequence {
                lastCommandSequence = sequence
                runCommand(command, payload: payload)
            }
            if let outlineReveal, outlineReveal != lastOutlineReveal {
                lastOutlineReveal = outlineReveal
                reveal(outlineReveal.target)
            }
        }

        func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
            switch message.name {
            case "milkdownReady":
                editorReady = true
                if let desiredMarkdown { setMarkdown(desiredMarkdown) }
                if let restoredViewState, let data = try? JSONSerialization.data(withJSONObject: restoredViewState),
                   let json = String(data: data, encoding: .utf8) {
                    webView?.evaluateJavaScript("window.diagramStudio?.restoreViewState(\(json))")
                }
                restoredViewState = nil
                shownExpandedDiagram = nil
                show(expandedDiagram: desiredExpandedDiagram, focusRequest: lastFocusRequest)
                shownDestination = nil
                if let desiredDestination { show(destination: desiredDestination) }
                onReady()
            case "milkdownFailed":
                onError(String(describing: message.body))
            case "milkdownState":
                if let state = message.body as? [String: Any],
                   let sourceCharacters = state["sourceCharacters"] as? Int,
                   let renderedBlocks = state["renderedBlocks"] as? Int,
                   sourceCharacters > 0, renderedBlocks == 0 {
                    onError(String(localized: "Milkdown received \(sourceCharacters) characters but rendered no document blocks."))
                }
            case "formattingState":
                if let values = message.body as? [String: Any] {
                    onFormattingState(MarkdownFormattingState(values))
                }
            case "markdownChanged":
                guard let change = message.body as? [String: Any], let value = change["markdown"] as? String else { return }
                lastEditorMarkdown = value
                if value != desiredMarkdown {
                    desiredMarkdown = value
                    onChange(value, change["isUndoOrRedo"] as? Bool ?? false)
                }
            case "undoState":
                if let values = message.body as? [String: Any] { webView?.undoState = EditorUndoState(values) }
            case "diagramFocus":
                if let number = message.body as? NSNumber { onDiagramFocus(number.intValue) }
            case "outlineSection":
                if let number = message.body as? NSNumber { onOutlineSection(number.intValue) }
            case "viewState":
                if let json = message.body as? String { onViewState(json) }
            case "findString":
                if let search = message.body as? String { EditorWebView.shareSearchString(search) }
            case "diagramBlur":
                onDiagramBlur()
            case "tableContextMenu":
                contextTable = MarkdownTableState(message.body)
            case "diagramContextMenu":
                let diagram = message.body as? [String: Any]
                contextDiagram = (diagram?["source"] as? String).flatMap { DiagramSource($0, renderer: diagram?["renderer"] as? String ?? "plantuml") }
            case "diagramPress":
                // A press on a rendered diagram prepares its drag; a press elsewhere ends it.
                guard let webView else { return }
                let press = message.body as? [String: Any]
                let diagram = (press?["source"] as? String).flatMap { DiagramSource($0, renderer: press?["renderer"] as? String ?? "plantuml") }
                webView.pendingDrag = diagram.flatMap { makeDrag($0, press?["index"] as? Int ?? 0, webView.pendingDrag) }
            case "diagramRenderFailed":
                guard let failure = message.body as? [String: Any],
                      let index = failure["index"] as? Int,
                      let message = failure["message"] as? String else { return }
                onDiagramRenderFailure(index, message, failure["line"] as? Int)
            case "diagramRendered":
                if let number = message.body as? NSNumber { onDiagramRendered(number.intValue) }
            case "diagramExpand":
                if let number = message.body as? NSNumber { onDiagramExpand(number.intValue) }
            case "diagramClick":
                // The card's image shows the render of its source, so the
                // same render, from the cache, tells what was clicked.
                guard let click = message.body as? [String: Any], let index = click["index"] as? Int,
                      let source = click["source"] as? String, let x = (click["x"] as? NSNumber)?.doubleValue,
                      let y = (click["y"] as? NSNumber)?.doubleValue, let webView, let render = imageHandler?.render else { return }
                let renderer = click["renderer"] as? String ?? "plantuml"
                Task { @MainActor [weak self] in
                    guard let svg = try? await render(source, renderer),
                          let hits = await DiagramHitTest.hits(in: webView, svg: svg, x: x, y: y), !hits.isEmpty else { return }
                    self?.onDiagramElementClick(index, source, renderer, hits)
                }
            case "ghostTextRequest":
                guard let request = message.body as? [String: Any], let id = request["id"] as? Int,
                      let before = request["before"] as? String else { return }
                onGhostTextRequest(id, before, request["after"] as? String ?? "")
            case "diagramExpandTarget":
                if let number = message.body as? NSNumber { onExpandTarget(number.intValue >= 0 ? number.intValue : nil) }
            default:
                break
            }
        }

        /// Replaces the editor's text, which starts a new undo history there.
        private func setMarkdown(_ value: String, resetsHistory: Bool = false) {
            lastEditorMarkdown = value
            guard let argument = Self.jsonString(value) else { return }
            webView?.evaluateJavaScript("window.diagramStudio?.setMarkdown(\(argument), \(resetsHistory))")
        }

        /// Runs a table command from the context menu of a table cell.
        func run(table command: MarkdownTableCommand) {
            runCommand(command.rawValue, payload: "")
        }

        private func runCommand(_ command: String, payload: String) {
            guard let command = Self.jsonString(command), let payload = Self.jsonString(payload) else { return }
            webView?.evaluateJavaScript("window.diagramStudio?.command(\(command), \(payload))")
        }

        /// Scrolls to an outline item. A heading gets the cursor, so the editor takes the keyboard focus first.
        private func reveal(_ target: MarkdownOutlineTarget) {
            guard let webView, let argument = target.json else { return }
            if target.kind == "heading" { webView.window?.makeFirstResponder(webView) }
            webView.evaluateJavaScript("window.diagramStudio?.revealOutlineItem(\(argument))")
        }

        private func setFocusedDiagramSource(_ update: FocusedDiagramUpdate) {
            guard let source = Self.jsonString(update.source) else { return }
            webView?.evaluateJavaScript("window.diagramStudio?.setDiagramSource(\(update.index), \(source), \(diagramSession))")
        }

        private static func jsonString(_ value: String) -> String? {
            guard let data = try? JSONEncoder().encode(value) else { return nil }
            return String(data: data, encoding: .utf8)
        }

        func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
            WebPagePolicy.decide(navigationAction, page: page, decisionHandler: decisionHandler)
        }

        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            onError(String(localized: "Could not load the Milkdown editor: \(error.localizedDescription)"))
        }

        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
            onError(String(localized: "Could not load the Milkdown editor: \(error.localizedDescription)"))
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in
                guard let self, !self.editorReady else { return }
                self.onError(String(localized: "Milkdown's local editor script did not initialize."))
            }
        }
    }
}

/// A request to scroll the editor to an outline item. The sequence number
/// repeats a request for the same item.
struct OutlineReveal: Equatable {
    let target: MarkdownOutlineTarget
    let sequence: Int
}

struct FocusedDiagramUpdate: Equatable {
    let index: Int
    let source: String
}

struct MarkdownFormattingState: Equatable {
    var blockStyle = "paragraph"
    var bold = false
    var italic = false
    var strikethrough = false
    var inlineCode = false
    var link = false
    var bulletList = false
    var orderedList = false
    var taskList = false
    var blockquote = false
    var inTable = false
    /// What the table commands can do at the cursor, or nil outside a table.
    var table: MarkdownTableState?

    init() {}

    init(_ values: [String: Any]) {
        blockStyle = values["blockStyle"] as? String ?? "paragraph"
        bold = values["bold"] as? Bool ?? false
        italic = values["italic"] as? Bool ?? false
        strikethrough = values["strikethrough"] as? Bool ?? false
        inlineCode = values["inlineCode"] as? Bool ?? false
        link = values["link"] as? Bool ?? false
        bulletList = values["bulletList"] as? Bool ?? false
        orderedList = values["orderedList"] as? Bool ?? false
        taskList = values["taskList"] as? Bool ?? false
        blockquote = values["blockquote"] as? Bool ?? false
        inTable = values["inTable"] as? Bool ?? false
        table = MarkdownTableState(values["table"])
    }
}

@MainActor
private final class PlantUMLImageSchemeHandler: NSObject, WKURLSchemeHandler {
    private var tasks: [ObjectIdentifier: Task<Void, Never>] = [:]
    var render: @MainActor (_ source: String, _ renderer: String) async throws -> String

    init(render: @escaping @MainActor (_ source: String, _ renderer: String) async throws -> String) {
        self.render = render
    }

    func webView(_ webView: WKWebView, start urlSchemeTask: WKURLSchemeTask) {
        let key = ObjectIdentifier(urlSchemeTask as AnyObject)
        let task = Task { [weak self] in
            guard let self else { return }
            let image: Data
            var description: DiagramDescription?
            // An engine that failed or ran out of time may render the diagram
            // later, so the page asks again.
            var mayRetry = false
            do {
                guard let source = Self.source(from: urlSchemeTask.request.url) else {
                    throw RendererError.renderFailed(String(localized: "The diagram image URL could not be decoded."))
                }
                let components = urlSchemeTask.request.url?.pathComponents ?? []
                guard urlSchemeTask.request.url?.host == "render", components.count >= 2 else {
                    throw RendererError.renderFailed(String(localized: "The requested diagram renderer is not available."))
                }
                // A long source takes a while to read, so it is described off
                // the main actor while the diagram renders.
                let renderer = components[1]
                let describing = Task.detached(priority: .utility) { DiagramDescription(source: source, renderer: renderer) }
                image = Data(try await render(source, renderer).utf8)
                description = await describing.value
            } catch {
                if case .renderFailed = error as? RendererError {} else { mayRetry = true }
                image = Data(Self.errorSVG(error.localizedDescription, dark: webView.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua).utf8)
            }
            guard !Task.isCancelled else { return }
            let url = urlSchemeTask.request.url ?? URL(string: "diagramstudio://render/plantuml/error")!
            let response = URLResponse(url: url, mimeType: "image/svg+xml", expectedContentLength: image.count, textEncodingName: "utf-8")
            urlSchemeTask.didReceive(response)
            urlSchemeTask.didReceive(image)
            // The page names the card after the description, for VoiceOver.
            var payload: [String: Any] = ["url": url.absoluteString]
            if let description { payload["description"] = ["label": description.label, "text": description.text] }
            if let svg = String(data: image, encoding: .utf8), svg.contains("data-diagramstudio-error=\"") {
                let message = Self.errorMessage(from: svg)
                payload["message"] = message
                if mayRetry { payload["retry"] = true }
                if let line = Self.errorLine(from: svg) ?? PlantUMLDiagnostics.lineNumber(in: message) { payload["line"] = line }
                if let json = Self.jsonString(payload) {
                    _ = try? await webView.evaluateJavaScript("window.diagramStudio?.reportDiagramError(\(json))")
                }
            } else if let json = Self.jsonString(payload) {
                // Clears an error that the card showed for this image.
                _ = try? await webView.evaluateJavaScript("window.diagramStudio?.diagramRendered(\(json))")
            }
            urlSchemeTask.didFinish()
            tasks[key] = nil
        }
        tasks[key] = task
    }

    func webView(_ webView: WKWebView, stop urlSchemeTask: WKURLSchemeTask) {
        let key = ObjectIdentifier(urlSchemeTask as AnyObject)
        tasks[key]?.cancel()
        tasks[key] = nil
    }

    private static func source(from url: URL?) -> String? {
        guard let url else { return nil }
        guard url.host == "render", url.pathComponents.count >= 2 else { return nil }
        // An empty diagram has an empty token, which URL drops from the path.
        guard url.pathComponents.count >= 3 else { return "" }
        var token = url.pathComponents[2]
        token = token.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        token += String(repeating: "=", count: (4 - token.count % 4) % 4)
        guard let data = Data(base64Encoded: token) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    private static func errorSVG(_ message: String, dark: Bool) -> String {
        let escaped = message.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
        let width = 620
        let text = String(escaped.prefix(140))
        let token = Data(message.utf8).base64EncodedString()
        let lineAttribute = PlantUMLDiagnostics.lineNumber(in: message).map { " data-error-line=\"\($0)\"" } ?? ""
        // WebKit does not apply the page's dark appearance inside SVG images,
        // so the card gets the colours of the editor's appearance here.
        let (background, border, title, body, hint) = dark
            ? ("#1e1e1e", "#4a4f55", "#f5b45c", "#e8e8e8", "#8cc4ff")
            : ("#ffffff", "#b9c2cc", "#a15c00", "#202124", "#315f9b")
        return "<svg xmlns=\"http://www.w3.org/2000/svg\" data-diagramstudio-error=\"\(token)\"\(lineAttribute) width=\"\(width)\" height=\"112\" viewBox=\"0 0 \(width) 112\"><rect x=\"1\" y=\"1\" width=\"618\" height=\"110\" rx=\"10\" fill=\"\(background)\" stroke=\"\(border)\"/><text x=\"18\" y=\"32\" font-family=\"-apple-system, sans-serif\" font-size=\"15\" font-weight=\"600\" fill=\"\(title)\">Diagram could not be rendered</text><text x=\"18\" y=\"57\" font-family=\"-apple-system, sans-serif\" font-size=\"12\" fill=\"\(body)\">\(text)</text><text x=\"18\" y=\"88\" font-family=\"-apple-system, sans-serif\" font-size=\"12\" font-weight=\"600\" fill=\"\(hint)\">Click diagram to open source and error details</text></svg>"
    }

    private static func errorMessage(from svg: String) -> String {
        guard let range = svg.range(of: #"data-diagramstudio-error=\"([^\"]+)\""#, options: .regularExpression) else {
            return String(localized: "The diagram could not be rendered.")
        }
        let token = String(svg[range]).dropFirst("data-diagramstudio-error=\"".count).dropLast()
        guard let data = Data(base64Encoded: String(token)),
              let message = String(data: data, encoding: .utf8) else {
            return String(localized: "The diagram could not be rendered.")
        }
        return message
    }

    private static func errorLine(from svg: String) -> Int? {
        guard let match = svg.range(of: #"data-error-line=\"(\d+)\""#, options: .regularExpression) else { return nil }
        let number = String(svg[match]).dropFirst("data-error-line=\"".count).dropLast()
        return Int(number)
    }

    private static func jsonString(_ value: [String: Any]) -> String? {
        guard let data = try? JSONSerialization.data(withJSONObject: value) else { return nil }
        return String(data: data, encoding: .utf8)
    }
}
