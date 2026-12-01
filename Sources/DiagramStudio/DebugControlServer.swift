#if DEBUG
import AppIntents
import AppKit
#if canImport(ButtermilkView)
import ButtermilkView
#endif
import Combine
import DiagramStudioCore
import Network
import SwiftUI
import WebKit

/// A small HTTP server that lets scripts and agents drive a debug build. It
/// lists windows, sends key events and menu commands, runs JavaScript in the
/// editors, reads document state and takes screenshots. It starts only when
/// `DIAGRAMSTUDIO_DEBUG_PORT` and `DIAGRAMSTUDIO_DEBUG_PORT_FILE` are set, and
/// only listens on 127.0.0.1. Release builds do not contain it. README.md
/// describes the commands.
///
/// Each request is `POST /<command>` with a JSON object as the body. It needs
/// the token from the port file; see DebugRequestPolicy. The reply is a JSON
/// object, with an `error` key and status 400 when the command fails.
@MainActor
final class DebugControlServer {
    private static var server: DebugControlServer?
    private static var windows: [DebugWindowEntry] = []
    /// Set once the server listens and has written the port file.
    private static var policy: DebugRequestPolicy?
    /// The hidden window of the `settings-theme` command.
    private static var settingsWindow: NSWindow?

    private let listener: NWListener

    /// Starts the server when the environment asks for it. An empty port
    /// means no server, and 0 lets the system choose the port. Without a port
    /// file a client cannot learn the token, so the server does not start.
    static func startIfRequested() {
        let environment = ProcessInfo.processInfo.environment
        guard let value = environment["DIAGRAMSTUDIO_DEBUG_PORT"], !value.isEmpty else { return }
        Milestones.finishedLaunching = Milestones.now
        guard let number = UInt16(value), let port = NWEndpoint.Port(rawValue: number) else {
            FileHandle.standardError.write(Data("Debug control: invalid port \(value)\n".utf8))
            return
        }
        guard let portFile = environment["DIAGRAMSTUDIO_DEBUG_PORT_FILE"], !portFile.isEmpty else {
            FileHandle.standardError.write(Data("Debug control: not started, because DIAGRAMSTUDIO_DEBUG_PORT_FILE is not set\n".utf8))
            return
        }
        do {
            server = try DebugControlServer(port: port, portFile: portFile)
            sendUnhandledKeysToMenus()
        } catch {
            FileHandle.standardError.write(Data("Debug control: could not listen: \(error)\n".utf8))
        }
    }

    /// Lets the server read the model and the preview zoom of a document
    /// window, and change the zoom. Revert and reloads replace the model, so
    /// the view registers again.
    static func register(_ hostWindow: WeakWindow, model: DiagramDocumentModel, previewZoom: @escaping @MainActor () -> CGFloat,
                         previewFitScale: @escaping @MainActor () -> CGFloat, setPreviewZoom: @escaping @MainActor (CGFloat) -> Void,
                         expansion: DebugExpansion, destination: DebugDestination? = nil) {
        windows.removeAll { $0.hostWindow == nil || $0.hostWindow === hostWindow }
        Milestones.noteWindow(model)
        windows.append(DebugWindowEntry(hostWindow: hostWindow, model: model, previewZoom: previewZoom, previewFitScale: previewFitScale,
                                        setPreviewZoom: setPreviewZoom, expansion: expansion, destination: destination))
    }

    private init(port: NWEndpoint.Port, portFile: String) throws {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: port)
        parameters.allowLocalEndpointReuse = true
        listener = try NWListener(using: parameters)
        listener.newConnectionHandler = { connection in
            connection.start(queue: .main)
            Self.receive(on: connection, buffer: Data())
        }
        listener.stateUpdateHandler = { [listener] state in
            switch state {
            case .ready:
                // The token is not printed; only the port file has it.
                let policy = DebugRequestPolicy(token: DebugRequestPolicy.makeToken(), port: listener.port?.rawValue ?? 0)
                do {
                    try policy.writePortFile(portFile)
                } catch {
                    FileHandle.standardError.write(Data("Debug control: could not write \(portFile): \(error)\n".utf8))
                    listener.cancel()
                    return
                }
                MainActor.assumeIsolated { Self.policy = policy }
                FileHandle.standardError.write(Data("Debug control listening on 127.0.0.1:\(policy.port)\n".utf8))
            case .failed(let error):
                FileHandle.standardError.write(Data("Debug control failed: \(error)\n".utf8))
            default:
                break
            }
        }
        listener.start(queue: .main)
    }

    // MARK: HTTP

    /// Reads until the headers and the body of one request have arrived, then
    /// answers it and closes the connection. A malformed or too large request
    /// closes the connection without an answer.
    private nonisolated static func receive(on connection: NWConnection, buffer: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 64 << 10) { data, _, isComplete, error in
            var buffer = buffer
            if let data { buffer.append(data) }
            switch DebugHTTPRequest.parse(buffer) {
            case .complete(let request):
                Task { @MainActor in
                    let (status, body) = await respond(to: request)
                    send(status: status, body: body, on: connection)
                }
            case .invalid:
                connection.cancel()
            case .incomplete:
                if isComplete || error != nil { connection.cancel() } else { receive(on: connection, buffer: buffer) }
            }
        }
    }

    private nonisolated static func send(status: Int, body: [String: Any], on connection: NWConnection) {
        let json = DebugJSON.data(body)
        let reasons = [200: "OK", 401: "Unauthorized", 403: "Forbidden", 404: "Not Found", 405: "Method Not Allowed",
                       415: "Unsupported Media Type", 503: "Service Unavailable"]
        let reason = reasons[status] ?? "Bad Request"
        let head = "HTTP/1.1 \(status) \(reason)\r\nContent-Type: application/json\r\nContent-Length: \(json.count)\r\nConnection: close\r\n\r\n"
        connection.send(content: Data(head.utf8) + json, completion: .contentProcessed { _ in connection.cancel() })
    }

    private static func respond(to request: DebugHTTPRequest) async -> (Int, [String: Any]) {
        guard let policy else { return (503, ["error": "The server is not ready."]) }
        if let rejection = policy.rejection(of: request) { return (rejection.status, ["error": rejection.message]) }
        let command = request.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard let handler = commands[command] else { return (404, ["error": "Unknown command \(command). Commands: \(commands.keys.sorted().joined(separator: ", "))"]) }
        guard let arguments = (request.body.isEmpty ? [:] : try? JSONSerialization.jsonObject(with: request.body)) as? [String: Any] else {
            return (400, ["error": "The body must be a JSON object."])
        }
        do { return (200, try await handler(arguments)) }
        catch { return (400, ["error": "\(error)"]) }
    }

    // MARK: Commands

    // No command activates the app or orders a window front, so the user can
    // keep typing in other apps while a script runs. Keys and menu commands go
    // straight to the window, also while the app is in the background.
    private static let commands: [String: @MainActor ([String: Any]) async throws -> [String: Any]] = [
        "windows": { _ in ["active": NSApp.isActive, "windows": visibleWindows.map(describe)] },
        "focus": { arguments in
            let window = try targetWindow(arguments)
            focusedWindow = window
            window.makeKey()
            if let editor = arguments["editor"] as? String {
                if let view = webViews(in: window).first(where: { editorName($0) == editor }) {
                    window.makeFirstResponder(view)
                } else if editor == "markdown", let view = nativeMarkdownEditor(in: window) {
                    window.makeFirstResponder(view)
                } else {
                    throw DebugError("No \(editor) editor in the window.")
                }
            }
            return describe(window)
        },
        "key": { arguments in
            guard let key = arguments["key"] as? String else { throw DebugError("Give a key, such as \"z\" or \"return\".") }
            let window = try targetWindow(arguments)
            try sendKey(key, modifiers: arguments["modifiers"] as? [String] ?? [], characters: arguments["characters"] as? String, to: window)
            return [:]
        },
        "type": { arguments in
            guard let text = arguments["text"] as? String else { throw DebugError("Give the text to type.") }
            let window = try targetWindow(arguments)
            for character in text {
                let key = ["\n": "return", "\t": "tab", " ": "space"][character] ?? String(character)
                try sendKey(key, modifiers: [], characters: KeyCodes.named[key] == nil ? String(character) : nil, to: window)
            }
            return [:]
        },
        "menu": { arguments in
            let item = try menuItem(arguments)
            return describe(item, in: try? targetWindow(arguments))
        },
        "menus": { _ in
            guard let menu = NSApp.mainMenu else { throw DebugError("The app has no main menu.") }
            return ["menus": menuTree(menu)]
        },
        "perform-menu": { arguments in
            let item = try menuItem(arguments)
            try perform(item, in: try? targetWindow(arguments))
            return describe(item, in: try? targetWindow(arguments))
        },
        "eval": { arguments in
            guard let script = arguments["script"] as? String else { throw DebugError("Give a script.") }
            let window = try targetWindow(arguments)
            let editor = arguments["editor"] as? String ?? "all"
            var results: [[String: Any]] = []
            for view in webViews(in: window) where editor == "all" || editorName(view) == editor {
                do {
                    let value = try await view.callAsyncJavaScript(script, contentWorld: .page)
                    results.append(["editor": editorName(view), "value": jsonValue(value), "writingTools": writingToolsBehavior(view)])
                } catch {
                    results.append(["editor": editorName(view), "error": "\(error)"])
                }
            }
            return ["results": results]
        },
        "document": { arguments in
            let window = try targetWindow(arguments)
            var state = describe(window)
            if let entry = entry(for: window), let model = entry.model {
                state["text"] = model.document.text
                state["renderer"] = model.selectedRenderer
                let expanded = entry.expansion.expanded()
                let hasPreview = !model.isMarkdownDocument || expanded != nil
                state["previewZoom"] = hasPreview ? entry.previewZoom() : NSNull()
                state["previewFitScale"] = hasPreview ? entry.previewFitScale() : NSNull()
                state["previewPercent"] = hasPreview ? PreviewZoom.percent(entry.previewZoom(), fitScale: entry.previewFitScale()) : NSNull()
                // What the preview page shows: its scale and scroll position.
                if hasPreview, let preview = webViews(in: window).first(where: { $0 is PreviewWebView }) {
                    state["preview"] = jsonValue(try? await preview.callAsyncJavaScript("return window.previewState?.() ?? null", contentWorld: .page))
                } else {
                    state["preview"] = NSNull()
                }
                state["expandedDiagram"] = expanded ?? NSNull()
                state["expandTarget"] = entry.expansion.target() ?? NSNull()
                state["inspectedDiagram"] = model.focusedDiagramID ?? NSNull()
                state["error"] = model.error ?? NSNull()
                state["svgLength"] = model.svg.utf8.count
            }
            for (key, title) in [("undo", "Undo"), ("redo", "Redo")] {
                if let item = try? menuItem(["path": ["Edit", title]]) { state[key] = describe(item, in: window) }
            }
            return state
        },
        "zoom": { arguments in
            let window = try targetWindow(arguments)
            guard let entry = entry(for: window), entry.model?.isMarkdownDocument == false || entry.expansion.expanded() != nil else { throw DebugError("The window has no preview.") }
            // A step zooms in or out as View > Zoom In and Zoom Out do.
            if let steps = arguments["step"] as? Int {
                entry.setPreviewZoom(PreviewZoom.zoomed(entry.previewZoom(), by: steps, fitScale: entry.previewFitScale()))
            } else if let zoom = arguments["zoom"] as? Double {
                entry.setPreviewZoom(CGFloat(zoom))
            } else {
                throw DebugError("Give a zoom, such as 1.5, or 0 for Fit, or a step, such as 1 or -1.")
            }
            return ["previewZoom": entry.previewZoom(), "previewFitScale": entry.previewFitScale()]
        },
        "magnify": { arguments in
            // A trackpad pinch or smart zoom, as `PreviewWebView` sends it.
            let window = try targetWindow(arguments)
            guard let preview = webViews(in: window).first(where: { $0 is PreviewWebView }) else { throw DebugError("The window has no preview.") }
            let size = preview.bounds.size
            let point = CGPoint(x: arguments["x"] as? Double ?? size.width / 2, y: arguments["y"] as? Double ?? size.height / 2)
            let script: String
            if arguments["smart"] as? Bool == true {
                script = PreviewWebView.smartZoomScript(at: point)
            } else if let magnification = arguments["magnification"] as? Double {
                script = PreviewWebView.pinchScript(magnification: magnification, at: point)
            } else {
                throw DebugError("Give a magnification, such as 0.5 or -0.2, or smart set to true.")
            }
            _ = try await preview.callAsyncJavaScript(script, contentWorld: .page)
            return ["preview": jsonValue(try? await preview.callAsyncJavaScript("return window.previewState()", contentWorld: .page))]
        },
        "expand": { arguments in
            let window = try targetWindow(arguments)
            guard let entry = entry(for: window) else { throw DebugError("The window has no document.") }
            // As View > Expand Diagram and Collapse Diagram do, or for a given
            // diagram, or to close the expanded diagram.
            if arguments["collapse"] as? Bool == true { entry.expansion.collapse() }
            else if let index = arguments["diagram"] as? Int { entry.expansion.expand(index) }
            else { entry.expansion.toggle() }
            try await Task.sleep(for: .milliseconds(50))
            return ["expandedDiagram": entry.expansion.expanded() ?? NSNull(), "expandTarget": entry.expansion.target() ?? NSNull()]
        },
        "click-diagram": { arguments in
            // Clicks the middle of an element of a rendered diagram, as the
            // mouse does in the page: the preview of a diagram file, or with
            // `diagram` the card of that Markdown diagram. `element` is a CSS
            // selector for the diagram's SVG. The click is a DOM event on the
            // image, so the window stays in the background, and the page and
            // the app handle it as a real click from there.
            let window = try targetWindow(arguments)
            guard let model = entry(for: window)?.model else { throw DebugError("The window has no document.") }
            guard let selector = arguments["element"] as? String else { throw DebugError("Give an element, a CSS selector such as \"[data-qualified-name=Bob]\".") }
            let views = webViews(in: window)
            let page: WKWebView
            let svg: String
            let image: String
            if let index = arguments["diagram"] as? Int {
                guard let diagram = model.markdownDiagram(index) else { throw DebugError("The document has no diagram \(index).") }
                guard let editor = views.first(where: { editorName($0) == "markdown" }) else { throw DebugError("The window has no Markdown editor.") }
                page = editor
                svg = try await model.renderEmbeddedDiagram(diagram.source, renderer: diagram.renderer)
                image = "document.querySelectorAll('.plantuml-card img')[\(index)]"
            } else {
                guard let preview = views.first(where: { $0 is PreviewWebView }) else { throw DebugError("The window has no preview.") }
                page = preview
                svg = model.svg
                image = "document.getElementById('diagram')"
            }
            guard let point = try await page.callAsyncJavaScript(diagramLocateScript, arguments: ["svg": svg, "selector": selector], in: nil, contentWorld: DiagramHitTest.world) as? [String: Any],
                  let x = point["x"] as? Double, let y = point["y"] as? Double else { throw DebugError("The diagram has no element \(selector).") }
            let click = """
                const image = \(image)
                if (!image) return null
                image.scrollIntoView({ block: 'nearest' })
                const box = image.getBoundingClientRect()
                const at = { bubbles: true, cancelable: true, button: 0, detail: 1, clientX: box.left + x * box.width, clientY: box.top + y * box.height }
                image.dispatchEvent(new MouseEvent('mousedown', at))
                image.dispatchEvent(new MouseEvent('mouseup', at))
                const event = new MouseEvent('click', at)
                image.dispatchEvent(event)
                // The point that the page got, in whole pixels.
                return { x: (event.clientX - box.left) / box.width, y: (event.clientY - box.top) / box.height }
                """
            guard let clicked = try await page.callAsyncJavaScript(click, arguments: ["x": x, "y": y], contentWorld: .page) as? [String: Any],
                  let clickedX = clicked["x"] as? Double, let clickedY = clicked["y"] as? Double else { throw DebugError("The page shows no diagram image.") }
            try? await Task.sleep(for: .milliseconds(arguments["wait"] as? Int ?? 500))
            // What the hit test finds where the page got the click: the
            // innermost element of each hit.
            let hits = await DiagramHitTest.hits(in: page, svg: svg, x: clickedX, y: clickedY) ?? []
            let found = hits.compactMap(\.first).map { ["tag": $0.tag, "id": $0.id, "classes": $0.classes, "attributes": $0.attributes] as [String: Any] }
            return ["x": clickedX, "y": clickedY, "hits": found, "inspectedDiagram": model.focusedDiagramID ?? NSNull()]
        },
        "rename-diagram-element": { arguments in
            // Renames the element of a diagram file's preview that the CSS
            // selector `element` finds to `name`, as the field of a
            // double-click does, without the field.
            let window = try targetWindow(arguments)
            guard let model = entry(for: window)?.model else { throw DebugError("The window has no document.") }
            guard let selector = arguments["element"] as? String, let name = arguments["name"] as? String else { throw DebugError("Give an element and a name.") }
            let views = webViews(in: window)
            guard let preview = views.first(where: { $0 is PreviewWebView }) else { throw DebugError("The window has no preview.") }
            let svg = model.svg, source = model.source, renderer = model.selectedRenderer
            guard let point = try await preview.callAsyncJavaScript(diagramLocateScript, arguments: ["svg": svg, "selector": selector], in: nil, contentWorld: DiagramHitTest.world) as? [String: Any],
                  let x = point["x"] as? Double, let y = point["y"] as? Double else { throw DebugError("The diagram has no element \(selector).") }
            let hits = await DiagramHitTest.hits(in: preview, svg: svg, x: x, y: y) ?? []
            guard let target = DiagramRename.target(for: hits, source: source, renderer: renderer) else { return ["renamed": false, "target": NSNull()] }
            let error = await DiagramRenamePopover.apply(target, to: name, source: source, renderer: renderer, editor: views.first { editorName($0) == "source" })
            return ["renamed": error == nil, "target": target.currentName, "error": error ?? NSNull()]
        },
        "open": { arguments in
            guard let path = arguments["path"] as? String else { throw DebugError("Give a path.") }
            let url = URL(fileURLWithPath: (path as NSString).expandingTildeInPath)
            let controller = NSDocumentController.shared
            guard arguments["duplicate"] as? Bool == true else {
                let document = try await controller.openDocument(withContentsOf: url, display: true).0
                return describe(try await documentWindow(document))
            }
            // A second document for a file that is already open, as when the
            // system restores a window while it opens the same file.
            let document = try controller.makeDocument(withContentsOf: url, ofType: try controller.typeForContents(of: url))
            controller.addDocument(document)
            document.makeWindowControllers()
            document.showWindows()
            try await Task.sleep(for: .seconds(1))
            return ["documents": controller.documents.filter { $0.fileURL?.standardizedFileURL == url.standardizedFileURL }.count]
        },
        "new": { arguments in
            // The titles as the menu shows them, also in another language. New
            // is SwiftUI's own item.
            let titles = ["plantuml": "New", "markdown": String(localized: "New Markdown Document"), "mermaid": String(localized: "New Mermaid Diagram")]
            let kind = arguments["kind"] as? String ?? "plantuml"
            guard let title = titles[kind] else { throw DebugError("The kind must be plantuml, markdown or mermaid.") }
            let before = Set(NSDocumentController.shared.documents.map(ObjectIdentifier.init))
            try perform(try menuItem(["path": ["File", title]]), in: nil)
            for _ in 0..<100 {
                if let document = NSDocumentController.shared.documents.first(where: { !before.contains(ObjectIdentifier($0)) }) {
                    return describe(try await documentWindow(document))
                }
                try await Task.sleep(for: .milliseconds(20))
            }
            throw DebugError("No new document appeared.")
        },
        "hand-back": { arguments in
            // File > Done, Hand Back to Agent, which needs a key window.
            let window = try targetWindow(arguments)
            guard let model = entry(for: window)?.model else { throw DebugError("The window has no document.") }
            let waiting = AgentHandoffServer.shared.isWaiting(for: model)
            if waiting { AgentHandoffServer.shared.handBack(model) }
            return ["waiting": waiting]
        },
        "close": { arguments in
            let window = try targetWindow(arguments)
            if arguments["discard"] as? Bool == true, let document = NSDocumentController.shared.document(for: window) {
                // Closing the document directly skips autosave and the sheet
                // about unsaved changes.
                document.close()
            } else {
                window.performClose(nil)
            }
            return [:]
        },
        "screenshot": { arguments in
            // `drawn` draws the window and snapshots its web views, which
            // also shows web content that WebKit stopped painting in a
            // covered window.
            let window = try targetWindow(arguments)
            let png = arguments["drawn"] as? Bool == true ? try await drawnImage(window) : try await screenshot(window)
            if let path = arguments["path"] as? String {
                try png.write(to: URL(fileURLWithPath: (path as NSString).expandingTildeInPath))
                return ["path": path]
            }
            return ["png": png.base64EncodedString()]
        },
        "drag": { arguments in
            guard let name = arguments["pasteboard"] as? String, !name.isEmpty else { throw DebugError("Give the name of a pasteboard, such as \"DiagramStudioDebug.drag\".") }
            let systemNames: [NSPasteboard.Name] = [.general, .find, .drag, .font, .ruler]
            guard !systemNames.map(\.rawValue).contains(name) else { throw DebugError("Use a pasteboard of your own, not \(name).") }
            let window = try targetWindow(arguments)
            let editor = arguments["editor"] as? String
            let views = webViews(in: window).compactMap { $0 as? DiagramMenuWebView }.filter { editor == nil || editorName($0) == editor }
            guard let view = views.first(where: { $0.pendingDrag != nil }), let drag = view.pendingDrag else {
                throw DebugError("No diagram drag is prepared. Press a diagram first, for example with a mousedown event from eval.")
            }
            await drag.waitForRender()
            let writer = drag.writer()
            let pasteboard = NSPasteboard(name: NSPasteboard.Name(name))
            pasteboard.clearContents()
            pasteboard.writeObjects([writer])
            let types = pasteboard.pasteboardItems?.first?.types ?? []
            var reply: [String: Any] = ["editor": editorName(view), "fileName": writer.fileName, "types": types.map(\.rawValue), "startsDrags": view.startsDiagramDrags]
            for (key, type) in [("png", NSPasteboard.PasteboardType.png), ("pdf", .pdf), ("tiff", .tiff), ("svg", DiagramClipboard.svgType)] {
                if let data = pasteboard.data(forType: type) { reply[key] = data.count }
            }
            // Writes the promised file, as Finder asks for it after a drop.
            if let directory = arguments["directory"] as? String {
                let url = URL(fileURLWithPath: (directory as NSString).expandingTildeInPath)
                    .appendingPathComponent(writer.filePromiseProvider(writer, fileNameForType: writer.fileType))
                try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                    writer.filePromiseProvider(writer, writePromiseTo: url) { error in
                        if let error { continuation.resume(throwing: error) } else { continuation.resume() }
                    }
                }
                reply["file"] = url.path
            }
            return reply
        },
        "agent-drafts": { arguments in
            // Lists File > Agent Drafts; `archive` archives a path first.
            if let path = arguments["archive"] as? String { AgentDrafts.shared.archive(path) }
            return ["drafts": AgentDrafts.shared.drafts.map { ["path": $0.path, "archived": $0.archived] }]
        },
        "copy-for": { arguments in
            // Sets the window's copy destination when `destination` is given,
            // and with `pasteboard` copies for it as Edit > Copy for
            // <destination> does, to that private pasteboard.
            let window = try targetWindow(arguments)
            guard let entry = entry(for: window), let model = entry.model, let destination = entry.destination else { throw DebugError("The window has no document.") }
            if let name = arguments["destination"] as? String {
                guard let chosen = CopyDestination(rawValue: name) else {
                    throw DebugError("The destination must be one of \(CopyDestination.allCases.map(\.rawValue).joined(separator: ", ")).")
                }
                destination.set(chosen)
            }
            var reply: [String: Any] = ["destination": destination.get().rawValue]
            guard let name = arguments["pasteboard"] as? String else { return reply }
            let systemNames: [NSPasteboard.Name] = [.general, .find, .drag, .font, .ruler]
            guard !name.isEmpty, !systemNames.map(\.rawValue).contains(name) else { throw DebugError("Use a pasteboard of your own, such as \"DiagramStudioDebug.copy\".") }
            let pasteboard = NSPasteboard(name: NSPasteboard.Name(name))
            pasteboard.clearContents()
            do {
                guard let content = await destination.content(destination.get()) else { throw CopyForDestinationError.nothingToCopy }
                let item = try await CopyForDestination.item(for: content, destination: destination.get(), registry: model.registry)
                pasteboard.writeObjects([item])
            } catch {
                reply["error"] = error.localizedDescription
                return reply
            }
            let item = pasteboard.pasteboardItems?.first
            reply["types"] = (item?.types ?? []).map(\.rawValue)
            reply["string"] = item?.string(forType: .string) ?? NSNull()
            reply["html"] = item?.string(forType: .html) ?? NSNull()
            for (key, type) in [("png", NSPasteboard.PasteboardType.png), ("svg", DiagramClipboard.svgType)] {
                if let data = item?.data(forType: type) { reply[key] = data.count }
            }
            return reply
        },
        "share": { arguments in
            let items: [String: DiagramShare.Item] = ["document": .document, "documentPDF": .documentPDF, "documentWord": .documentWord,
                                                      "png": .diagramPNG, "pdf": .diagramPDF]
            guard let name = arguments["item"] as? String, let item = items[name] else {
                throw DebugError("The item must be document, documentPDF, documentWord, png or pdf.")
            }
            guard let directory = arguments["directory"] as? String else { throw DebugError("Give a directory for the diagram files.") }
            let window = try targetWindow(arguments)
            guard let entry = entry(for: window), let model = entry.model else { throw DebugError("The window has no document.") }
            let content = DiagramShare(model: model)
            var reply: [String: Any] = ["canShare": content.canShare(item), "diagramName": content.diagramName]
            // Whether the picker would open below the toolbar's Share button.
            reply["pickerAtButton"] = DiagramSharer.pickerPlace(in: window)?.isButton ?? false
            if content.canShare(item) {
                let url = URL(fileURLWithPath: (directory as NSString).expandingTildeInPath)
                reply["files"] = try await content.files(for: item, registry: model.registry, in: url).map(\.path)
            }
            return reply
        },
        "run-script": { arguments in
            // Runs a script of the Scripts menu on the window's document, as
            // the menu does, and waits until it ends. A failure gives its
            // message here instead of an alert.
            guard let name = arguments["name"] as? String else { throw DebugError("Give the name of a script, such as \"Number Headings\".") }
            let window = try targetWindow(arguments)
            guard let session = ScriptSession.session(for: window) else { throw DebugError("The window has no document.") }
            guard let script = ScriptLibrary.shared.script(named: name) else {
                throw DebugError("No script \(name). Scripts: \(ScriptLibrary.shared.allEntries.flatMap(\.scripts).map(\.name).joined(separator: ", "))")
            }
            let result = await session.run(script, showsFailure: arguments["alert"] as? Bool ?? false)
            var reply: [String: Any] = ["script": script.name, "builtIn": script.isBuiltIn, "file": script.url.path]
            switch result {
            case .changed: reply["result"] = "changed"
            case .unchanged: reply["result"] = "unchanged"
            case .stopped: reply["result"] = "stopped"
            case .failed(let message): reply["result"] = "failed"; reply["message"] = message
            }
            return reply
        },
        "diagram-action": { arguments in
            // Runs a diagram action of the Assistant menu, as the menu does,
            // and waits until its sheet shows candidates or it fails.
            // `action` is simplify, layout, alternatives or a custom name.
            let window = try targetWindow(arguments)
            guard let session = AssistantSession.session(for: window) else { throw DebugError("The window has no document.") }
            let name = arguments["action"] as? String ?? ""
            guard let action = (DiagramAction.builtIn + session.service.diagramActions).first(where: { $0.kind.rawValue == name || $0.name == name }) else {
                throw DebugError("No action \(name). Give simplify, layout, alternatives or the name of a custom action.")
            }
            guard session.canRunDiagramAction else { throw DebugError("The window has no diagram for diagram actions.") }
            session.failure = nil
            session.runDiagramAction(action)
            let started = Date(), deadline = started.addingTimeInterval(arguments["timeout"] as? Double ?? 300)
            while Date() < deadline {
                try await Task.sleep(for: .milliseconds(100))
                if let failure = session.failure { return ["result": "failed", "message": failure.message] }
                if case .candidates(let proposal)? = session.sheet {
                    return ["result": "candidates", "dropped": proposal.dropped, "isSelection": proposal.isSelection,
                            "candidates": proposal.candidates.map { ["title": $0.title, "source": $0.source, "svgLength": $0.svg.utf8.count] }]
                }
                if session.sheet == nil, Date().timeIntervalSince(started) > 2 { return ["result": "none"] }
            }
            throw DebugError("The action did not finish in time.")
        },
        "choose-diagram-candidate": { arguments in
            // Chooses a candidate of the diagram action's sheet, as Use does,
            // or with `cancel`, closes the sheet as Esc does.
            let window = try targetWindow(arguments)
            guard let session = AssistantSession.session(for: window) else { throw DebugError("The window has no document.") }
            guard case .candidates(let proposal)? = session.sheet else { throw DebugError("No candidates show.") }
            if arguments["cancel"] as? Bool == true {
                session.dismissSheet()
                return ["cancelled": true]
            }
            let index = arguments["index"] as? Int ?? 0
            guard proposal.candidates.indices.contains(index) else { throw DebugError("No candidate \(index).") }
            session.choose(proposal.candidates[index], of: proposal)
            try await Task.sleep(for: .milliseconds(300))
            return ["chosen": proposal.candidates[index].title, "failure": session.failure?.message ?? NSNull()]
        },
        "stop-script": { arguments in
            // Stop in the progress sheet.
            let window = try targetWindow(arguments)
            guard let session = ScriptSession.session(for: window) else { throw DebugError("The window has no document.") }
            let running = session.running?.name
            session.stop()
            return ["stopped": running ?? NSNull(), "progress": session.showsProgress]
        },
        "checkers": { _ in
            // The checker scripts of Settings > Checks and whether they are on,
            // and Check Document.
            let library = ScriptLibrary.shared
            library.reload()
            return ["checkDocument": ChecksLibrary.shared.checkDocument,
                    "enabled": ChecksLibrary.shared.enabledCheckers.map(\.id),
                    "checkers": library.allCheckers.map { checker -> [String: Any] in
                ["name": checker.name, "title": checker.title, "id": checker.checkerID, "builtIn": checker.isBuiltIn,
                 "enabled": library.isEnabled(checker), "file": checker.url.path]
            }]
        },
        "set-checker": { arguments in
            // Turns a checker script on or off, as its switch in Settings > Checks does.
            guard let name = arguments["name"] as? String else { throw DebugError("Give the name of a checker script, such as \"Probe\".") }
            guard let checker = ScriptLibrary.shared.checker(named: name) else {
                throw DebugError("No checker \(name). Checkers: \(ScriptLibrary.shared.allCheckers.map(\.name).joined(separator: ", "))")
            }
            let enabled = arguments["enabled"] as? Bool ?? true
            ScriptLibrary.shared.setEnabled(checker, enabled)
            return ["checker": checker.checkerID, "enabled": ScriptLibrary.shared.isEnabled(checker)]
        },
        "set-check-document": { arguments in
            // Edit > Writing Checks > Check Document.
            ChecksLibrary.shared.setCheckDocument(arguments["enabled"] as? Bool ?? true)
            return ["checkDocument": ChecksLibrary.shared.checkDocument]
        },
        "styles": { _ in
            // The Vale styles of Settings > Checks with their rules and settings.
            let checks = ChecksLibrary.shared
            checks.reload()
            return ["vale": BuiltInVale.bundledProgram?.path ?? NSNull(),
                    "root": checks.root?.path ?? NSNull(),
                    "styles": checks.allStyles.map { style -> [String: Any] in
                ["name": style.name, "builtIn": style.isBuiltIn, "enabled": checks.settings.isEnabled(style),
                 "languages": checks.settings.languages(of: style), "folder": style.folder.path,
                 "rules": style.rules.map { rule -> [String: Any] in
                     ["id": rule.id, "enabled": checks.settings.isEnabled(rule), "level": checks.settings.level(of: rule).rawValue,
                      "languages": rule.languages, "example": rule.example]
                 }]
            }]
        },
        "set-style": { arguments in
            // A style's switch in Settings > Checks, and its languages.
            let checks = ChecksLibrary.shared
            checks.reload()
            guard let name = arguments["name"] as? String, let style = checks.allStyles.first(where: { $0.name == name }) else {
                throw DebugError("Give the name of a style: \(checks.allStyles.map(\.name).joined(separator: ", ")).")
            }
            if let enabled = arguments["enabled"] as? Bool { checks.setEnabled(style, enabled) }
            if let languages = arguments["languages"] as? [String] { checks.setLanguages(languages, of: style) }
            return ["style": style.name, "enabled": checks.settings.isEnabled(style), "languages": checks.settings.languages(of: style)]
        },
        "set-rule": { arguments in
            // A rule's switch and severity in Settings > Checks, by "Style.Rule".
            let checks = ChecksLibrary.shared
            guard let id = arguments["rule"] as? String, let rule = checks.allStyles.flatMap(\.rules).first(where: { $0.id == id }) else {
                throw DebugError("Give a rule such as \"DiagramStudio.PassiveVoice\".")
            }
            if let enabled = arguments["enabled"] as? Bool { checks.setEnabled(rule, enabled) }
            if let level = (arguments["level"] as? String).flatMap(ValeLevel.init(rawValue:)) { checks.setLevel(level, of: rule) }
            return ["rule": rule.id, "enabled": checks.settings.isEnabled(rule), "level": checks.settings.level(of: rule).rawValue]
        },
        "vale-config": { arguments in
            // The app's Vale configuration for a language, as the app writes it.
            let language = ValeLanguage(code: arguments["language"] as? String ?? "en")
            guard let url = ChecksLibrary.shared.configuration(for: language) else { return ["config": NSNull()] }
            return ["config": url.path, "text": (try? String(contentsOf: url, encoding: .utf8)) ?? ""]
        },
        "import-style": { arguments in
            // Import in Settings > Checks, without the panel. Replaces a style of the same name.
            guard let path = arguments["path"] as? String else { throw DebugError("Give the path of a style folder or zip.") }
            let names = try ChecksLibrary.shared.importStyles(from: URL(fileURLWithPath: path))
            return ["imported": names]
        },
        "export-checks": { arguments in
            // Export in Settings > Checks, without the panel.
            guard let path = arguments["path"] as? String else { throw DebugError("Give the path of the zip to write.") }
            try ChecksLibrary.shared.exportArchive().write(to: URL(fileURLWithPath: path), options: .atomic)
            return ["exported": path]
        },
        "remove-style": { arguments in
            // Moves a user's style to the Trash, as Remove in Settings > Checks does.
            let checks = ChecksLibrary.shared
            guard let name = arguments["name"] as? String, let style = checks.userStyles.first(where: { $0.name == name }) else { throw DebugError("No such style.") }
            try checks.remove(style)
            return ["removed": name]
        },
        "package-server": { arguments in
            // Points Get Styles at a local fake of GitHub's API ("api") and,
            // with "catalogue", at a catalogue file instead of the bundled one.
            let store = ValePackageStore.shared
            if let api = arguments["api"] as? String {
                guard let url = URL(string: api) else { throw DebugError("Give the address of the API.") }
                store.client.apiBase = url
                store.client.allowsLoopback = true
            }
            if let path = arguments["catalogue"] as? String {
                store.catalogue = try ValePackageCatalog.read(Data(contentsOf: URL(fileURLWithPath: path)))
            }
            return ["api": store.client.apiBase.absoluteString, "catalogue": store.catalogue.packages.map(\.id)]
        },
        "packages": { _ in
            // The installed packages and the updates that Check for Updates found.
            let store = ValePackageStore.shared
            return ["installed": store.library.packages.map { package -> [String: Any] in
                        ["style": package.style, "source": package.source.title, "version": package.version ?? NSNull(), "digest": package.digest,
                         "verified": package.verified, "licence": package.licence ?? NSNull(), "catalogueID": package.catalogueID ?? NSNull()]
                    },
                    "updates": store.updates, "updateFailure": store.updateFailure ?? NSNull(), "weekly": store.checksWeekly]
        },
        "install-package": { arguments in
            // Install in Get Styles: a catalogue entry by "id", or Add from URL with "url" (and "asset").
            let store = ValePackageStore.shared
            let download: ValePackageDownload
            do {
                if let id = arguments["id"] as? String {
                    guard let entry = store.catalogue.packages.first(where: { $0.id == id }) else { throw DebugError("No catalogue entry \(id).") }
                    download = try await store.download(entry)
                } else if let address = arguments["url"] as? String {
                    var source = try ValePackageSource.parse(address, allowsLoopback: store.client.allowsLoopback)
                    if let asset = arguments["asset"] as? String, case .github(let repository, _, let tag) = source { source = .github(repository, asset: asset, tag: tag) }
                    download = try await store.download(source, requiresDigest: false)
                } else {
                    throw DebugError("Give the id of a catalogue entry or a url.")
                }
            } catch let error as ValePackageError {
                return ["installed": [String](), "failure": error.localizedDescription]
            }
            let names = try store.install(download)
            return ["installed": names, "verified": download.isVerified, "version": download.version ?? NSNull(), "licence": download.licence ?? NSNull(),
                    "hasLicenceText": download.licenceText != nil]
        },
        "check-package-updates": { _ in
            // Check for Updates in Get Styles. It installs nothing.
            let store = ValePackageStore.shared
            await store.checkForUpdates()
            return ["updates": store.updates, "updateFailure": store.updateFailure ?? NSNull()]
        },
        "update-package": { arguments in
            // Update in Get Styles: downloads, checks and installs a package's latest release.
            let store = ValePackageStore.shared
            guard let style = arguments["style"] as? String, let package = store.installed(style) else { throw DebugError("No installed package of that name.") }
            let download = try await store.downloadUpdate(package)
            return ["installed": try store.install(download), "version": download.version ?? NSNull()]
        },
        "uninstall-package": { arguments in
            // Move to Trash in Get Styles.
            // Gives the path in the Trash, so a check can empty it.
            guard let style = arguments["style"] as? String else { throw DebugError("Give the style.") }
            let library = ChecksLibrary.shared
            let trash = library.trash
            var trashed: URL?
            library.trash = { url in
                var result: NSURL?
                try FileManager.default.trashItem(at: url, resultingItemURL: &result)
                trashed = result as URL?
            }
            defer { library.trash = trash }
            try ValePackageStore.shared.uninstall(style)
            return ["removed": style, "trashed": trashed?.path ?? NSNull()]
        },
        "get-styles": { arguments in
            // Opens Get Styles in Settings > Checks, or closes it with "close".
            let window = try await openSettings(.checks, selection: nil)
            let show = arguments["close"] as? Bool != true
            NotificationCenter.default.post(name: ChecksTab.getStylesNotification, object: nil, userInfo: ["show": show])
            for _ in 0..<30 where (window.attachedSheet != nil) != show { try? await Task.sleep(for: .milliseconds(100)) }
            try? await Task.sleep(for: .milliseconds(300))
            return ["sheet": window.attachedSheet != nil, "window": describe(window)]
        },
        "rule-form": { arguments in
            // Opens New Rule in a user's style in Settings > Checks, or
            // closes the rule form with "close".
            let show = arguments["close"] as? Bool != true
            guard !show || arguments["style"] is String else { throw DebugError("Give the name of a user's style.") }
            let window = try await openSettings(.checks, selection: nil)
            NotificationCenter.default.post(name: ChecksTab.ruleFormNotification, object: nil, userInfo: ["show": show, "style": arguments["style"] ?? ""])
            for _ in 0..<30 where (window.attachedSheet != nil) != show { try? await Task.sleep(for: .milliseconds(100)) }
            try? await Task.sleep(for: .milliseconds(300))
            return ["sheet": window.attachedSheet != nil, "window": describe(window)]
        },
        "readability": { arguments in
            // The readability summary of the findings panel.
            let window = try targetWindow(arguments)
            guard let session = CheckerSession.session(for: window) else { throw DebugError("The window has no document.") }
            session.refreshPanel()
            for _ in 0..<30 where session.readability == nil { try? await Task.sleep(for: .milliseconds(100)) }
            guard let summary = session.readability else { return ["readability": NSNull()] }
            return ["readability": ["words": summary.words, "sentences": summary.sentences, "syllables": summary.syllables,
                                    "longest": summary.longestSentence, "distribution": summary.distribution,
                                    "passive": summary.passiveSentences ?? NSNull(), "level": summary.levelText ?? NSNull(),
                                    "score": summary.scoreText ?? NSNull()]]
        },
        "export-findings-report": { arguments in
            // File > Export > Findings Report without the save panel: "path" and "format" (markdown or csv).
            let window = try targetWindow(arguments)
            guard let session = CheckerSession.session(for: window) else { throw DebugError("The window has no document.") }
            guard let path = arguments["path"] as? String else { throw DebugError("Give the path of the report.") }
            let format = (arguments["format"] as? String) == "csv" ? FindingsReport.Format.csv : .markdown
            await session.updatePanelFindings()
            try Data(session.report().text(format).utf8).write(to: URL(fileURLWithPath: path), options: .atomic)
            return ["exported": path]
        },
        "settings": { arguments in
            // Opens Settings at a tab, as the menus do: "general", "diagrams", "assistant",
            // "reviews" or "checks". The Checks tab selects a style by name, a checker
            // script by its path, or a rule by "Style.Rule".
            guard let tab = SettingsTab(rawValue: arguments["tab"] as? String ?? SettingsTab.stored().rawValue) else {
                throw DebugError("Give a tab: \(SettingsTab.allCases.map(\.rawValue).joined(separator: ", ")).")
            }
            var selection: ChecksSelection?
            if let style = arguments["style"] as? String { selection = .style(style) }
            if let script = arguments["script"] as? String { selection = .script(URL(fileURLWithPath: script)) }
            if let rule = arguments["rule"] as? String {
                guard let ruleSelection = ChecksSelection.rule(rule) else { throw DebugError("Give a rule such as \"DiagramStudio.LongSentences\".") }
                selection = ruleSelection
            }
            if selection != nil, tab != .checks { throw DebugError("Only the Checks tab selects a style, a script or a rule.") }
            let window = try await openSettings(tab, selection: selection)
            try? await Task.sleep(for: .milliseconds(500))
            var reply = describe(window)
            reply["tab"] = SettingsTab.stored().rawValue
            return reply
        },
        "new-checker-script": { _ in
            // New Script in Settings > Checks, without showing Finder.
            let url = try ChecksLibrary.shared.newScript()
            return ["file": url.path]
        },
        "findings": { arguments in
            // The findings that the window's editor underlines.
            let window = try targetWindow(arguments)
            guard let session = CheckerSession.session(for: window) else { throw DebugError("The window has no document.") }
            return ["findings": jsonValue(await session.findings())]
        },
        "review": { arguments in
            // The review's comments. "visible" shows their quotes in the
            // editor, as the Review tab does. "accept" and "reject" take a
            // comment's id; "acceptAll" and "rejectAll" take true.
            let window = try targetWindow(arguments)
            guard let session = ReviewSession.session(for: window) else { throw DebugError("The window has no document.") }
            if let visible = arguments["visible"] as? Bool { session.isPanelVisible = visible }
            @MainActor func comment(_ key: String) throws -> ReviewComment? {
                guard let id = arguments[key] as? String else { return nil }
                guard let comment = session.review.comments.first(where: { $0.id.uuidString == id }) else { throw DebugError("The review has no comment \(id).") }
                return comment
            }
            var acted = arguments["visible"] != nil
            if let accepted = try comment("accept") { session.applySuggestion(accepted); acted = true }
            if let rejected = try comment("reject") { session.rejectSuggestion(rejected); acted = true }
            if arguments["acceptAll"] as? Bool == true { session.acceptAllSuggestions(); acted = true }
            if arguments["rejectAll"] as? Bool == true { session.rejectAllSuggestions(); acted = true }
            // The comments' locations follow the text after a pause.
            if acted { try? await Task.sleep(for: .milliseconds(1500)) }
            return ["visible": session.isPanelVisible, "pending": session.pendingSuggestions.map(\.id.uuidString),
                    "comments": session.review.comments.map { comment -> [String: Any] in
                        let location: String
                        switch session.locations[comment.id] {
                        case .text: location = "text"
                        case .heading: location = "heading"
                        case .outdated: location = "outdated"
                        case .document: location = "document"
                        case nil: location = "none"
                        }
                        return ["id": comment.id.uuidString, "status": comment.status.rawValue, "edit": comment.edit?.rawValue ?? NSNull(),
                                "quote": comment.quote ?? NSNull(), "suggestion": comment.suggestion ?? NSNull(), "location": location]
                    }]
        },
        "new-style": { arguments in
            // New Style in Settings > Checks, without the sheet.
            guard let name = arguments["name"] as? String else { throw DebugError("Give the name of the style.") }
            return ["folder": try ChecksLibrary.shared.newStyle(named: name).path]
        },
        "save-rule": { arguments in
            // Save in the rule form, without the sheet: "style", "kind", "name" and the fields of the type.
            let checks = ChecksLibrary.shared
            guard let styleName = arguments["style"] as? String, let style = checks.userStyles.first(where: { $0.name == styleName }) else { throw DebugError("Give a user style.") }
            var draft = ValeRuleDraft()
            draft.kind = (arguments["kind"] as? String).flatMap(ValeRuleDraft.Kind.init(rawValue:)) ?? .existence
            draft.name = arguments["name"] as? String ?? ""
            draft.message = arguments["message"] as? String ?? draft.kind.defaultMessage
            draft.level = (arguments["level"] as? String).flatMap(ValeLevel.init(rawValue:)) ?? .warning
            draft.words = arguments["words"] as? [String] ?? []
            draft.pairs = (arguments["pairs"] as? [[String]] ?? []).compactMap { $0.count == 2 ? ValeRuleDraft.Pair(from: $0[0], to: $0[1]) : nil }
            draft.phrase = arguments["phrase"] as? String ?? ""
            draft.maximum = arguments["maximum"] as? Int ?? 3
            let url = try checks.saveRule(draft, in: style, replacing: arguments["replacing"] as? String)
            return ["file": url.path, "yaml": draft.yaml]
        },
        "delete-rule": { arguments in
            let checks = ChecksLibrary.shared
            guard let id = arguments["rule"] as? String, let rule = checks.userStyles.flatMap(\.rules).first(where: { $0.id == id }) else { throw DebugError("Give a user rule such as \"Mine.Rule\".") }
            try checks.deleteRule(rule)
            return ["deleted": id]
        },
        "profiles": { arguments in
            // The profiles; "default" makes one the default and "edit" shows one in Settings > Checks.
            let checks = ChecksLibrary.shared
            if let id = arguments["default"] as? String, let profile = checks.profile(id) { checks.setDefault(profile) }
            if let id = arguments["edit"] as? String, checks.profile(id) != nil { checks.editedProfileID = id }
            return ["default": checks.defaultProfile.id, "edited": checks.editedProfileID,
                    "profiles": checks.profiles.map { ["id": $0.id, "name": $0.name, "builtIn": $0.isBuiltIn] }]
        },
        "panel-findings": { arguments in
            // What the findings panel lists, and which configuration checked the document.
            let window = try targetWindow(arguments)
            guard let session = CheckerSession.session(for: window) else { throw DebugError("The window has no document.") }
            session.refreshPanel()
            try? await Task.sleep(for: .milliseconds(200))
            return ["visible": session.isPanelVisible, "status": session.status.text ?? NSNull(), "valeFailure": session.valeFailure ?? NSNull(),
                    "ignored": session.ignoredInDocument.count,
                    "findings": session.panelFindings.map { finding -> [String: Any] in
                        ["id": finding.id, "rule": finding.rule ?? NSNull(), "message": finding.message, "text": finding.text,
                         "line": finding.line, "severity": finding.severity.rawValue, "fixes": finding.fixes, "label": finding.accessibilityLabel]
                    }]
        },
        "fix-finding": { arguments in
            // Fix (with "id" and the index of "fix") or Fix All (with "rule") in the findings panel.
            let window = try targetWindow(arguments)
            guard let session = CheckerSession.session(for: window) else { throw DebugError("The window has no document.") }
            session.refreshPanel()
            try? await Task.sleep(for: .milliseconds(200))
            if let rule = arguments["rule"] as? String { return ["fixed": await session.fixAll(rule: rule)] }
            guard let id = arguments["id"] as? String, let finding = session.panelFindings.first(where: { $0.id == id }) else { throw DebugError("No finding with that id.") }
            let index = arguments["fix"] as? Int ?? 0
            guard finding.fixes.indices.contains(index) else { throw DebugError("The finding has no fix \(index).") }
            return ["fixed": await session.fix(finding, with: finding.fixes[index]) ? 1 : 0]
        },
        "ignore-finding": { arguments in
            // Ignore Once ("once") or Ignore in This Document ("document").
            let window = try targetWindow(arguments)
            guard let session = CheckerSession.session(for: window) else { throw DebugError("The window has no document.") }
            guard let id = arguments["id"] as? String, let finding = session.panelFindings.first(where: { $0.id == id }) else { throw DebugError("No finding with that id.") }
            if arguments["scope"] as? String == "document" { await session.ignoreInDocument(finding) } else { await session.ignoreOnce(finding) }
            return ["ignored": session.ignoredInDocument.count]
        },
        "select-finding": { arguments in
            // Selects a finding in the findings panel as a click does: the
            // panel's table selects the row and becomes the first
            // responder, so SwiftUI sets the list's selection. "id" names
            // the finding. Then "key" sends arrows and Return to the panel.
            let window = try targetWindow(arguments)
            guard let session = CheckerSession.session(for: window) else { throw DebugError("The window has no document.") }
            guard let id = arguments["id"] as? String else { throw DebugError("Give the id of a finding, from panel-findings.") }
            await session.updatePanelFindings()
            let rows = FindingsPanel.tableRows(of: session.panelFindings, by: findingsGrouping)
            let table = try findingsTable(in: window, rows: rows.count)
            guard rows.count == table.numberOfRows else { throw DebugError("The panel's table has \(table.numberOfRows) rows, not \(rows.count). Clear its filter.") }
            guard let row = rows.firstIndex(of: id) else { throw DebugError("The panel does not list \(id).") }
            window.makeFirstResponder(table)
            table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
            table.scrollRowToVisible(row)
            try? await Task.sleep(for: .milliseconds(arguments["wait"] as? Int ?? 500))
            return findingsPanelState(window, session: session, table: table)
        },
        "click-finding": { arguments in
            // Clicks a finding's row in the findings panel as the mouse
            // does, up to the window: a mouse down at the middle of the row
            // goes through the app's event queue, so the app's event
            // monitors see it, among them that of FindingsPanel.watchClicks.
            // Then the debug server's own monitor takes the event, so it
            // never reaches the window: AppKit could make a window in the
            // background key. A click on the row that the panel already
            // selects therefore reveals the finding again, as a mouse click
            // does; a click on another row changes nothing, so select-finding
            // selects that. Replies as panel-selection, with `seen` true
            // when the event went through the queue.
            let window = try targetWindow(arguments)
            guard let session = CheckerSession.session(for: window) else { throw DebugError("The window has no document.") }
            guard let id = arguments["id"] as? String else { throw DebugError("Give the id of a finding, from panel-findings.") }
            await session.updatePanelFindings()
            let rows = FindingsPanel.tableRows(of: session.panelFindings, by: findingsGrouping)
            let table = try findingsTable(in: window, rows: rows.count)
            guard rows.count == table.numberOfRows else { throw DebugError("The panel's table has \(table.numberOfRows) rows, not \(rows.count). Clear its filter.") }
            guard let row = rows.firstIndex(of: id) else { throw DebugError("The panel does not list \(id).") }
            table.scrollRowToVisible(row)
            let rect = table.rect(ofRow: row)
            let point = table.convert(NSPoint(x: rect.midX, y: rect.midY), to: nil)
            guard let down = NSEvent.mouseEvent(with: .leftMouseDown, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                                windowNumber: window.windowNumber, context: nil, eventNumber: syntheticClickNumber, clickCount: 1, pressure: 1)
            else { throw DebugError("Could not create the mouse event.") }
            // After the panel's monitor, which the panel added when it appeared.
            takeSyntheticClicks()
            syntheticClickSeen = false
            NSApp.postEvent(down, atStart: false)
            try? await Task.sleep(for: .milliseconds(arguments["wait"] as? Int ?? 500))
            var reply = findingsPanelState(window, session: session, table: table)
            reply["seen"] = syntheticClickSeen
            return reply
        },
        "panel-selection": { arguments in
            // The row that the findings panel selects, the first responder,
            // and the last announcement.
            let window = try targetWindow(arguments)
            guard let session = CheckerSession.session(for: window) else { throw DebugError("The window has no document.") }
            let table = try? findingsTable(in: window, rows: FindingsPanel.tableRows(of: session.panelFindings, by: findingsGrouping).count)
            return findingsPanelState(window, session: session, table: table)
        },
        "reveal-finding": { arguments in
            // Scripts > Next Finding (direction 1) or Previous Finding (-1).
            let window = try targetWindow(arguments)
            guard let session = CheckerSession.session(for: window) else { throw DebugError("The window has no document.") }
            await session.revealFinding(arguments["direction"] as? Int ?? 1)
            return ["announcements": Array(AccessibilityAnnouncer.history.suffix(1))]
        },
        "intent": { arguments in
            // Runs a Shortcuts action with the parameters that Shortcuts would pass.
            let path = (arguments["path"] as? String).map { URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath) }
            let output: IntentFile
            switch arguments["name"] as? String {
            case "render":
                let intent = RenderDiagramIntent()
                intent.file = path.map { IntentFile(fileURL: $0) }
                intent.text = arguments["text"] as? String
                intent.renderer = (arguments["renderer"] as? String).flatMap(ShortcutRenderer.init(rawValue:))
                intent.format = (arguments["format"] as? String).flatMap(ShortcutImageFormat.init(rawValue:)) ?? .png
                output = try await intent.image()
            case "export":
                guard let path else { throw DebugError("Give the path of the document.") }
                let intent = ExportDocumentIntent()
                intent.file = IntentFile(fileURL: path)
                intent.format = (arguments["format"] as? String).flatMap(ShortcutDocumentFormat.init(rawValue:)) ?? .pdf
                output = try await intent.document()
            case "script":
                let intent = RunScriptIntent()
                intent.name = arguments["script"] as? String ?? ""
                let result = try await intent.run()
                return ["changed": result == .changed, "result": String(describing: result)]
            case "new":
                let intent = NewDiagramIntent()
                intent.text = arguments["text"] as? String
                intent.kind = (arguments["kind"] as? String).flatMap(ShortcutDocumentKind.init(rawValue:)) ?? .plantuml
                let before = Set(NSDocumentController.shared.documents.map(ObjectIdentifier.init))
                _ = try await intent.perform()
                guard let document = NSDocumentController.shared.documents.first(where: { !before.contains(ObjectIdentifier($0)) }) else {
                    throw DebugError("No new document appeared.")
                }
                return describe(try await documentWindow(document))
            default:
                throw DebugError("The name must be render, export, script or new.")
            }
            guard let directory = arguments["directory"] as? String else { throw DebugError("Give a directory for the output file.") }
            let folder = URL(fileURLWithPath: (directory as NSString).expandingTildeInPath)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let file = folder.appendingPathComponent(output.filename)
            try output.data.write(to: file)
            return ["file": file.path, "type": output.type?.identifier ?? NSNull(), "bytes": output.data.count]
        },
        "pandoc": { _ in
            // Whether the pandoc page is open, its web content process, so a
            // script can measure its memory, and the times of the conversions.
            let engine = PandocEngine.shared
            return ["bundled": PandocEngine.isBundled, "loaded": engine.isLoaded, "pid": engine.webProcessIdentifier ?? NSNull(), "timings": engine.timings]
        },
        "service": { arguments in
            // Calls a Services menu item as AppKit does, from the run loop,
            // with the text on a named pasteboard. New Diagram from Selection
            // does not bring the app to the front here.
            let messages = ["render": #selector(DiagramServices.renderDiagramAsImage(_:userData:error:)),
                            "copy": #selector(DiagramServices.copyDiagramAsImage(_:userData:error:)),
                            "new": #selector(DiagramServices.newDiagramFromSelection(_:userData:error:))]
            guard let name = arguments["name"] as? String, let message = messages[name] else { throw DebugError("The name must be render, copy or new.") }
            guard let text = arguments["text"] as? String else { throw DebugError("Give the selected text.") }
            guard let pasteboardName = arguments["pasteboard"] as? String, !pasteboardName.isEmpty else {
                throw DebugError("Give the name of a pasteboard, such as \"DiagramStudioDebug.service\".")
            }
            let systemNames: [NSPasteboard.Name] = [.general, .find, .drag, .font, .ruler]
            guard !systemNames.map(\.rawValue).contains(pasteboardName) else { throw DebugError("Use a pasteboard of your own, not \(pasteboardName).") }
            let pasteboard = NSPasteboard(name: NSPasteboard.Name(pasteboardName))
            let clipboard = NSPasteboard(name: NSPasteboard.Name(pasteboardName + ".clipboard"))
            pasteboard.clearContents()
            pasteboard.setString(text, forType: .string)
            clipboard.clearContents()
            let before = Set(NSDocumentController.shared.documents.map(ObjectIdentifier.init))
            let error: String? = await withCheckedContinuation { continuation in
                RunLoop.main.perform(inModes: [.default]) {
                    MainActor.assumeIsolated {
                        let services = DiagramServices()
                        services.clipboard = NSPasteboard(name: NSPasteboard.Name(pasteboardName + ".clipboard"))
                        services.activatesApp = false
                        let pasteboard = NSPasteboard(name: NSPasteboard.Name(pasteboardName))
                        var error: NSString?
                        switch name {
                        case "render": services.renderDiagramAsImage(pasteboard, userData: nil, error: &error)
                        case "copy": services.copyDiagramAsImage(pasteboard, userData: nil, error: &error)
                        default: services.newDiagramFromSelection(pasteboard, userData: nil, error: &error)
                        }
                        continuation.resume(returning: error as String?)
                    }
                }
            }
            var reply: [String: Any] = ["message": NSStringFromSelector(message), "error": error ?? NSNull()]
            if name == "new" {
                if let document = NSDocumentController.shared.documents.first(where: { !before.contains(ObjectIdentifier($0)) }) {
                    reply["window"] = describe(try await documentWindow(document))
                }
                return reply
            }
            let output = name == "render" ? pasteboard : clipboard
            reply["types"] = (output.pasteboardItems?.first?.types ?? []).map(\.rawValue)
            for (key, type) in [("png", NSPasteboard.PasteboardType.png), ("pdf", .pdf), ("tiff", .tiff)] {
                if let data = output.data(forType: type) { reply[key] = data.count }
            }
            return reply
        },
        "accessibility-audit": { arguments in
            // Checks the window's accessibility tree and the pages of its web
            // views. See DebugAccessibilityAudit.
            let window = try targetWindow(arguments)
            let note = await DebugAccessibilityAudit.prepare()
            let native = DebugAccessibilityAudit.native(window, frames: arguments["frames"] as? Bool == true)
            let web = await DebugAccessibilityAudit.web(window, webViews: webViews(in: window), name: editorName)
            let webProblems = web.reduce(0) { $0 + (($1["problems"] as? [Any])?.count ?? 0) + ($1["error"] == nil ? 0 : 1) }
            var reply: [String: Any] = ["window": describe(window), "elements": native.elements, "problems": native.problems, "web": web,
                                        "problemCount": native.problems.count + webProblems]
            if arguments["tree"] as? Bool == true { reply["tree"] = native.tree }
            if let note { reply["note"] = note }
            return reply
        },
        "announcements": { _ in
            // What the app asked VoiceOver to announce, oldest first.
            ["announcements": AccessibilityAnnouncer.history]
        },
        "toolbar": { arguments in
            let window = try targetWindow(arguments)
            guard let toolbar = window.toolbar else { throw DebugError("The window has no toolbar.") }
            // Changes the toolbar as the customisation palette does, so
            // AppKit saves the result in the same way.
            if let mode = arguments["displayMode"] as? String {
                let modes: [String: NSToolbar.DisplayMode] = ["default": .default, "iconAndLabel": .iconAndLabel, "iconOnly": .iconOnly, "labelOnly": .labelOnly]
                guard let displayMode = modes[mode] else { throw DebugError("The display mode must be one of \(modes.keys.sorted()).") }
                toolbar.displayMode = displayMode
            }
            if let index = arguments["remove"] as? Int {
                guard toolbar.items.indices.contains(index) else { throw DebugError("No item at \(index).") }
                toolbar.removeItem(at: index)
            }
            if let identifier = arguments["insert"] as? String {
                let index = arguments["index"] as? Int ?? toolbar.items.count
                guard (0...toolbar.items.count).contains(index) else { throw DebugError("The index must be 0 to \(toolbar.items.count).") }
                toolbar.insertItem(withItemIdentifier: NSToolbarItem.Identifier(identifier), at: index)
            }
            // Clicks an item by its identifier, for buttons whose menu
            // command needs the window to be the key window.
            if let identifier = arguments["press"] as? String {
                guard let item = toolbar.items.first(where: { $0.itemIdentifier.rawValue == identifier || $0.itemIdentifier.rawValue.hasSuffix("." + identifier) }) else { throw DebugError("No item \(identifier) in the toolbar.") }
                func button(in view: NSView?) -> NSButton? {
                    guard let view else { return nil }
                    if let button = view as? NSButton { return button }
                    return view.subviews.lazy.compactMap(button(in:)).first
                }
                if let action = item.action {
                    NSApp.sendAction(action, to: item.target, from: item)
                } else if let button = button(in: item.view) {
                    button.performClick(nil)
                } else {
                    throw DebugError("The item \(identifier) has no button.")
                }
            }
            // Closes the sheet of View > Customize Toolbar, as its Done button does.
            if arguments["endCustomization"] as? Bool == true, let sheet = window.attachedSheet { window.endSheet(sheet) }
            let visible = Set((toolbar.visibleItems ?? []).map(ObjectIdentifier.init))
            let modes: [NSToolbar.DisplayMode: String] = [.default: "default", .iconAndLabel: "iconAndLabel", .iconOnly: "iconOnly", .labelOnly: "labelOnly"]
            return ["identifier": toolbar.identifier, "visible": toolbar.isVisible, "customizable": toolbar.allowsUserCustomization,
                    "autosaves": toolbar.autosavesConfiguration, "displayMode": modes[toolbar.displayMode] ?? "unknown",
                    "customizing": toolbar.customizationPaletteIsRunning, "sheet": window.attachedSheet.map { ["class": "\(type(of: $0))", "id": $0.windowNumber] as [String: Any] } ?? NSNull(),
                    "items": toolbar.items.map { item in
                        ["identifier": item.itemIdentifier.rawValue, "label": item.label, "paletteLabel": item.paletteLabel,
                         "toolTip": item.toolTip ?? NSNull(), "enabled": item.isEnabled, "overflow": !visible.contains(ObjectIdentifier(item))] as [String: Any]
                    }]
        },
        "performance": { _ in
            // The times that Scripts/measure-performance.sh reports, in
            // milliseconds since the process started.
            let documents = visibleWindows.compactMap { window -> [String: Any]? in
                guard let model = entry(for: window)?.model else { return nil }
                let key = ObjectIdentifier(model)
                return ["id": window.windowNumber, "opened": Milestones.opened[key] ?? NSNull(), "rendered": Milestones.rendered[key] ?? NSNull()]
            }
            return ["now": Milestones.now, "finishedLaunching": Milestones.finishedLaunching ?? NSNull(),
                    "firstWindow": Milestones.firstWindow ?? NSNull(), "windows": documents]
        },
        "appearance": { arguments in
            // Sets the app's own appearance, as a change in System Settings
            // does for the app, without changing the system's. The accent and
            // highlight colours cannot change in a running process; launch
            // with -AppleAccentColor and -AppleHighlightColor instead.
            switch arguments["appearance"] as? String {
            case "dark": NSApp.appearance = NSAppearance(named: .darkAqua)
            case "light": NSApp.appearance = NSAppearance(named: .aqua)
            case "system": NSApp.appearance = nil
            default: throw DebugError("Give an appearance: dark, light or system.")
            }
            return ["appearance": NSApp.effectiveAppearance.name.rawValue]
        },
        "theme": { arguments in
            // Chooses the diagram theme, as Settings does. Open documents
            // render again.
            guard let name = arguments["theme"] as? String, let theme = DiagramTheme(rawValue: name) else {
                throw DebugError("Give a theme: \(DiagramTheme.allCases.map(\.rawValue).joined(separator: ", ")).")
            }
            UserDefaults.standard.set(theme.rawValue, forKey: DiagramTheme.key)
            return ["theme": theme.rawValue]
        },
        "increase-contrast": { arguments in
            // Acts as if the system's Increase Contrast setting were on or
            // off, for this process only, without changing the system's.
            // Null follows the system again. Open documents render again.
            switch arguments["increased"] {
            case let value as Bool: SystemContrast.setOverride(value)
            case is NSNull: SystemContrast.setOverride(nil)
            default: throw DebugError("Give increased: true, false or null.")
            }
            return ["increased": SystemContrast.isIncreased, "theme": DiagramTheme.current().rawValue,
                    "chosenTheme": DiagramTheme.chosen().rawValue]
        },
        "settings-theme": { arguments in
            // Chooses the diagram theme with the picker of Settings >
            // Diagrams, in a window that is never shown.
            guard let name = arguments["theme"] as? String, let theme = DiagramTheme(rawValue: name) else {
                throw DebugError("Give a theme: \(DiagramTheme.allCases.map(\.rawValue).joined(separator: ", ")).")
            }
            let window = settingsWindow ?? NSWindow(contentRect: NSRect(x: -10000, y: -10000, width: 520, height: 520), styleMask: [.borderless], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            if settingsWindow == nil { window.contentView = NSHostingView(rootView: DiagramsSettings()) }
            settingsWindow = window
            window.contentView?.layoutSubtreeIfNeeded()
            func popUps(in view: NSView) -> [NSPopUpButton] { (view as? NSPopUpButton).map { [$0] } ?? view.subviews.flatMap(popUps) }
            guard let picker = window.contentView.flatMap(popUps)?.first(where: { $0.itemTitles.contains(theme.displayName) }) else {
                throw DebugError("The Settings view has no theme picker.")
            }
            // SwiftUI reads the choice from the menu item's action, as a click does.
            let index = picker.indexOfItem(withTitle: theme.displayName)
            picker.selectItem(at: index)
            picker.menu?.performActionForItem(at: index)
            return ["theme": UserDefaults.standard.string(forKey: DiagramTheme.key) ?? NSNull()]
        },
        "resize": { arguments in
            // Sets the size of the window's content, as dragging its edge
            // does, and keeps its top left corner. AppKit keeps the size
            // within the window's minimum and maximum.
            let window = try targetWindow(arguments)
            guard let width = arguments["width"] as? Double, let height = arguments["height"] as? Double else { throw DebugError("Give a width and a height.") }
            NotificationCenter.default.post(name: NSWindow.willStartLiveResizeNotification, object: window)
            let content = window.contentRect(forFrameRect: window.frame)
            var size = CGSize(width: width, height: height)
            size.width = min(max(size.width, window.contentMinSize.width), window.contentMaxSize.width)
            size.height = min(max(size.height, window.contentMinSize.height), window.contentMaxSize.height)
            let frame = window.frameRect(forContentRect: NSRect(x: content.minX, y: content.maxY - size.height, width: size.width, height: size.height))
            window.setFrame(frame, display: true)
            NotificationCenter.default.post(name: NSWindow.didEndLiveResizeNotification, object: window)
            try? await Task.sleep(for: .milliseconds(300))
            return layout(of: window)
        },
        "divider": { arguments in
            // Moves the first divider of the window's first split view, as
            // a drag does, and tells the split view's observers so.
            let window = try targetWindow(arguments)
            guard let position = arguments["position"] as? Double else { throw DebugError("Give a position.") }
            func split(in view: NSView) -> NSSplitView? { view as? NSSplitView ?? view.subviews.lazy.compactMap(split).first }
            guard let view = window.contentView.flatMap(split) else { throw DebugError("The window has no split view.") }
            NotificationCenter.default.post(name: NSSplitView.willResizeSubviewsNotification, object: view, userInfo: ["NSSplitViewDividerIndex": 0])
            view.setPosition(position, ofDividerAt: 0)
            NotificationCenter.default.post(name: NSSplitView.didResizeSubviewsNotification, object: view, userInfo: ["NSSplitViewDividerIndex": 0])
            try? await Task.sleep(for: .milliseconds(300))
            return layout(of: window)
        },
        "layout": { arguments in
            // The sizes that the window's content has, its split views and
            // its tables; see `layout(of:)`.
            layout(of: try targetWindow(arguments))
        },
        "quit": { _ in
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { NSApp.terminate(nil) }
            return [:]
        },
    ]

    // MARK: Windows

    /// The Settings window, when it is open. SwiftUI names it after its
    /// selected tab, so it is found by its identifier.
    private static var settingsSceneWindow: NSWindow? {
        visibleWindows.first { $0.identifier?.rawValue == "com_apple_SwiftUI_Settings_window" }
    }

    /// Opens Settings at a tab with Diagram Studio > Settings, as ⌘, does,
    /// and gives the Checks tab a selection.
    private static func openSettings(_ tab: SettingsTab, selection: ChecksSelection?) async throws -> NSWindow {
        if tab == .checks {
            SettingsNavigation.shared.showChecks(selection) {}
        } else {
            SettingsNavigation.shared.tab = tab
        }
        if settingsSceneWindow == nil {
            update(NSApp.mainMenu?.items.first?.submenu ?? NSMenu())
            guard let item = NSApp.mainMenu?.items.first?.submenu?.items.first(where: { $0.keyEquivalent == "," && $0.keyEquivalentModifierMask == .command }) else {
                throw DebugError("The app menu has no Settings item.")
            }
            try perform(item, in: nil)
        }
        for _ in 0..<50 where settingsSceneWindow == nil { try? await Task.sleep(for: .milliseconds(100)) }
        guard let window = settingsSceneWindow else { throw DebugError("Settings did not open.") }
        return window
    }

    /// The window of the last `focus` command.
    private static weak var focusedWindow: NSWindow?

    private static var visibleWindows: [NSWindow] {
        NSApp.orderedWindows.filter { $0.isVisible && $0.windowNumber > 0 }
    }

    /// The window that `window` names, or else the focused, key or front window.
    private static func targetWindow(_ arguments: [String: Any]) throws -> NSWindow {
        if let number = arguments["window"] as? Int {
            guard let window = NSApp.window(withWindowNumber: number) else { throw DebugError("No window \(number).") }
            return window
        }
        let focused = focusedWindow.flatMap { $0.isVisible ? $0 : nil }
        guard let window = focused ?? NSApp.keyWindow ?? NSApp.mainWindow ?? visibleWindows.first else { throw DebugError("No window is open.") }
        return window
    }

    private static func entry(for window: NSWindow) -> DebugWindowEntry? {
        windows.last { $0.hostWindow?.window === window }
    }

    /// The window's content size, its limits and whether it can resize,
    /// zoom and go full screen; the sizes of the panes of its split views;
    /// and its tables: the columns, whether a table is wider than its
    /// scroll view, header titles that do not fit and cells whose content
    /// is taller or wider than the cell.
    private static func layout(of window: NSWindow) -> [String: Any] {
        func views<T: NSView>(_ type: T.Type, in view: NSView) -> [T] {
            ((view as? T).map { [$0] } ?? []) + view.subviews.flatMap { views(type, in: $0) }
        }
        // JSON has no infinity, which SwiftUI gives as a maximum. AppKit
        // gives the largest finite value, which overflows when it is rounded.
        func number(_ value: CGFloat) -> Any {
            let rounded = (Double(value) * 10).rounded() / 10
            return rounded.isFinite ? rounded : "infinity"
        }
        func size(_ size: CGSize) -> [Any] { [number(size.width), number(size.height)] }
        let root = window.contentView?.superview ?? window.contentView ?? NSView()
        var reply = describe(window)
        reply["contentSize"] = size(window.contentRect(forFrameRect: window.frame).size)
        reply["contentMinSize"] = size(window.contentMinSize)
        reply["contentMaxSize"] = size(window.contentMaxSize)
        reply["resizable"] = window.styleMask.contains(.resizable)
        reply["zoomEnabled"] = window.standardWindowButton(.zoomButton)?.isEnabled ?? false
        reply["fullScreen"] = SettingsWindowSize.allowsFullScreen(window.styleMask, window.collectionBehavior)
        reply["collectionBehavior"] = window.collectionBehavior.rawValue
        reply["splitViews"] = views(NSSplitView.self, in: root).map { split in
            ["vertical": split.isVertical, "autosaveName": split.autosaveName ?? NSNull(),
             "panes": split.arrangedSubviews.map { number(split.isVertical ? $0.frame.width : $0.frame.height) }] as [String: Any]
        }
        if let sheet = window.attachedSheet { reply["sheet"] = layout(of: sheet) }
        reply["tables"] = views(NSTableView.self, in: root).map { table -> [String: Any] in
            let clip = table.enclosingScrollView?.contentView.bounds.width ?? table.bounds.width
            let scroller = table.enclosingScrollView?.horizontalScroller
            var clipped: [String] = []
            let rows = table.rows(in: table.visibleRect)
            for row in rows.lowerBound..<rows.upperBound {
                for (index, column) in table.tableColumns.enumerated() {
                    guard let cell = table.view(atColumn: index, row: row, makeIfNecessary: false) else { continue }
                    let fitting = cell.fittingSize
                    if fitting.height > cell.frame.height + 1 || fitting.width > cell.frame.width + 1 {
                        clipped.append("row \(row), \(column.title): \(size(fitting)) in \(size(cell.frame.size))")
                    }
                }
            }
            return ["class": String(describing: type(of: table)), "width": number(table.bounds.width), "visibleWidth": number(clip),
                    "scrollsHorizontally": table.bounds.width > clip + 0.5,
                    "horizontalScroller": table.enclosingScrollView?.hasHorizontalScroller == true && scroller.map { !$0.isHidden && $0.knobProportion < 1 } == true,
                    "rows": table.numberOfRows, "clipped": clipped, "columnAutoresizingStyle": table.columnAutoresizingStyle.rawValue,
                    "columns": table.tableColumns.enumerated().map { index, column in
                        ["title": column.title, "x": number(table.rect(ofColumn: index).minX), "width": number(column.width),
                         "minWidth": number(column.minWidth), "maxWidth": number(column.maxWidth), "resizable": column.resizingMask.contains(.userResizingMask),
                         "headerFits": column.headerCell.cellSize.width <= column.width + 0.5] as [String: Any]
                    }]
        }
        return reply
    }

    private static func describe(_ window: NSWindow) -> [String: Any] {
        let document = NSDocumentController.shared.document(for: window)
        let kind = entry(for: window)?.model.map { String(describing: $0.document.kind).lowercased() } ?? (document == nil ? "window" : "document")
        let frame = window.frame
        return ["id": window.windowNumber, "title": window.title, "file": document?.fileURL?.path ?? NSNull(), "kind": kind,
                "key": window.isKeyWindow, "main": window.isMainWindow, "edited": document?.isDocumentEdited ?? window.isDocumentEdited,
                "frame": [frame.minX, frame.minY, frame.width, frame.height],
                // The class of the view with keyboard focus, for checks of the key view loop.
                "firstResponder": window.firstResponder.map { String(describing: type(of: $0)) } ?? NSNull()]
    }

    /// The window of a document that just opened, once its view has
    /// registered the model. SwiftUI adds them a moment later.
    private static func documentWindow(_ document: NSDocument) async throws -> NSWindow {
        for _ in 0..<150 {
            if let window = document.windowControllers.first?.window, window.isVisible, entry(for: window) != nil { return window }
            try await Task.sleep(for: .milliseconds(20))
        }
        throw DebugError("The document has no window.")
    }

    // MARK: Keys

    /// Sends a key down and key up to the window, as AppKit does for a typed
    /// key: a key with ⌘ or ⌃ goes to the window's views, then to the menus,
    /// and otherwise to the focused view. NSApp would send keys only to the
    /// key window of the active app.
    private static func sendKey(_ key: String, modifiers: [String], characters: String?, to window: NSWindow) throws {
        var flags: NSEvent.ModifierFlags = []
        for modifier in modifiers {
            switch modifier.lowercased() {
            case "cmd", "command": flags.insert(.command)
            case "shift": flags.insert(.shift)
            case "option", "alt", "opt": flags.insert(.option)
            case "control", "ctrl": flags.insert(.control)
            default: throw DebugError("Unknown modifier \(modifier). Use cmd, shift, option or control.")
            }
        }
        guard let (keyCode, base, special) = KeyCodes.lookup(key) else { throw DebugError("Unknown key \(key).") }
        if special.contains(.function) { flags.formUnion(special) }
        let typed = characters ?? (flags.contains(.shift) ? base.uppercased() : base)
        for type in [NSEvent.EventType.keyDown, .keyUp] {
            guard var event = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime,
                                               windowNumber: window.windowNumber, context: nil, characters: typed,
                                               charactersIgnoringModifiers: flags.contains(.shift) ? typed : base, isARepeat: false, keyCode: keyCode)
            else { throw DebugError("Could not create the key event.") }
            // The app's event monitor, which this path skips, turns ⌘= into ⌘+.
            event = PreviewZoom.zoomInEvent(for: event) ?? event
            if type == .keyDown, !flags.isDisjoint(with: [.command, .control]) {
                if window.performKeyEquivalent(with: event) { continue }
                if let item = NSApp.mainMenu.flatMap({ menuItem(for: event, in: $0) }), isEnabled(item, in: window) {
                    try perform(item, in: window)
                    continue
                }
            }
            window.sendEvent(event)
        }
    }

    /// A web view takes every key with ⌘ and gives the keys that its page
    /// does not handle, such as ⌘F, back to NSApp. NSApp gives them to the
    /// menus for the key window only, and a window in the background is not
    /// key. While the app is in the background, this sends them to the menu
    /// item for their window instead.
    private static func sendUnhandledKeysToMenus() {
        NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            guard !NSApp.isActive, !event.modifierFlags.isDisjoint(with: [.command, .control]),
                  let window = NSApp.window(withWindowNumber: event.windowNumber),
                  let item = NSApp.mainMenu.flatMap({ menuItem(for: event, in: $0) }), isEnabled(item, in: window)
            else { return event }
            try? perform(item, in: window)
            return nil
        }
    }

    // MARK: Menus

    /// The item at a path of titles, such as ["Edit", "Undo"]. A title that
    /// ends in "…" may leave it out. Undo and Redo match their changing
    /// titles, such as "Undo Typing". Titles that follow the window, such as
    /// "Hide Toolbar", match the window's state.
    private static func menuItem(_ arguments: [String: Any]) throws -> NSMenuItem {
        guard let path = arguments["path"] as? [String], !path.isEmpty else { throw DebugError("Give a menu path, such as [\"Edit\", \"Undo\"].") }
        guard var menu = NSApp.mainMenu else { throw DebugError("The app has no main menu.") }
        let window = try? targetWindow(arguments)
        for (depth, title) in path.enumerated() {
            update(menu)
            if depth == path.count - 1, let window { for item in menu.items { _ = isEnabled(item, in: window) } }
            guard let item = menu.items.first(where: { matches($0.title, title) }) else {
                throw DebugError("No menu item \(title) in \(menu.title.isEmpty ? "the menu bar" : menu.title). Items: \(menu.items.map(\.title).filter { !$0.isEmpty })")
            }
            if depth == path.count - 1 { return item }
            guard let submenu = item.submenu else { throw DebugError("\(title) has no submenu.") }
            menu = submenu
        }
        throw DebugError("No menu item.")
    }

    /// The titles of a menu's items and of their submenus, without
    /// separators, hidden items and the items of the Services menu, which
    /// come from other apps.
    private static func menuTree(_ menu: NSMenu) -> [[String: Any]] {
        update(menu)
        return menu.items.filter { !$0.isSeparatorItem && !$0.isHidden }.map { item in
            var entry: [String: Any] = ["title": item.title]
            if let image = item.image { entry["image"] = imageName(image) }
            if let submenu = item.submenu, submenu !== NSApp.servicesMenu { entry["items"] = menuTree(submenu) }
            return entry
        }
    }

    /// The name of a menu item's image: the SF Symbol's name, or else the
    /// image's name or its description.
    private static func imageName(_ image: NSImage) -> String {
        let text = String(describing: image)
        if let range = text.range(of: #"symbol = [^ ,>)]+"#, options: [.regularExpression, .caseInsensitive]) {
            return String(text[range].split(separator: " ").last ?? "")
        }
        return image.name() ?? text
    }

    /// SwiftUI fills in its items when a menu is about to show.
    private static func update(_ menu: NSMenu) {
        menu.delegate?.menuNeedsUpdate?(menu)
        menu.update()
    }

    private static func matches(_ itemTitle: String, _ title: String) -> Bool {
        if itemTitle == title || itemTitle == title + "…" { return true }
        return (title == "Undo" || title == "Redo") && itemTitle.hasPrefix(title)
    }

    /// The menu item whose key equivalent matches a key event.
    private static func menuItem(for event: NSEvent, in menu: NSMenu) -> NSMenuItem? {
        update(menu)
        let flags = event.modifierFlags.intersection([.command, .shift, .option, .control])
        let key = (event.charactersIgnoringModifiers ?? "").lowercased()
        for item in menu.items where !item.isHidden {
            if let submenu = item.submenu {
                if let found = menuItem(for: event, in: submenu) { return found }
                continue
            }
            guard !item.keyEquivalent.isEmpty else { continue }
            var mask = item.keyEquivalentModifierMask.intersection([.command, .shift, .option, .control])
            if item.keyEquivalent != item.keyEquivalent.lowercased() { mask.insert(.shift) }
            if item.keyEquivalent.lowercased() == key && mask == flags { return item }
        }
        return nil
    }

    /// The object that handles an action sent to the first responder of the
    /// window, found the way AppKit finds it for the key window.
    private static func target(for action: Selector, in window: NSWindow) -> AnyObject? {
        var responder = window.firstResponder
        while let current = responder {
            if current.responds(to: action) { return current }
            responder = current.nextResponder
        }
        let others: [AnyObject?] = [window.delegate, window.windowController, NSDocumentController.shared.document(for: window), NSApp, NSApp.delegate, NSDocumentController.shared]
        return others.compactMap { $0 }.first { $0.responds(to: action) }
    }

    /// Whether the item is enabled for the window. AppKit checks items that
    /// go to the first responder against the key window only, so this asks
    /// the window's responders directly. Validation also updates titles,
    /// such as "Undo Typing".
    private static func isEnabled(_ item: NSMenuItem, in window: NSWindow?) -> Bool {
        guard item.target == nil, let action = item.action, let window else { return item.isEnabled }
        guard let target = target(for: action, in: window) else { return false }
        if let validator = target as? NSMenuItemValidation { return validator.validateMenuItem(item) }
        if let validator = target as? NSUserInterfaceValidations { return validator.validateUserInterfaceItem(item) }
        return true
    }

    /// Chooses the item, as a click does. Items without a target go to the
    /// window's responders. SwiftUI's items act on the window that SwiftUI
    /// considers focused.
    private static func perform(_ item: NSMenuItem, in window: NSWindow?) throws {
        guard isEnabled(item, in: window) else { throw DebugError("The menu item \(item.title) is disabled.") }
        if item.target == nil, let action = item.action, let window {
            NSApp.sendAction(action, to: target(for: action, in: window), from: item)
        } else if let menu = item.menu {
            menu.performActionForItem(at: menu.index(of: item))
        }
    }

    private static func describe(_ item: NSMenuItem, in window: NSWindow?) -> [String: Any] {
        let enabled = isEnabled(item, in: window)
        let state = item.state == .on ? "on" : item.state == .mixed ? "mixed" : "off"
        return ["title": item.title, "enabled": enabled, "state": state, "keyEquivalent": item.keyEquivalent,
                "action": item.action.map(NSStringFromSelector) ?? NSNull(), "tag": item.tag]
    }

    // MARK: Findings panel

    /// The table of the findings panel's list: the one with its identifier
    /// or, as SwiftUI does not always pass that on, the only table with as
    /// many rows as the panel shows.
    private static func findingsTable(in window: NSWindow, rows: Int) throws -> NSTableView {
        func tables(in view: NSView) -> [NSTableView] {
            ((view as? NSTableView).map { [$0] } ?? []) + view.subviews.flatMap(tables)
        }
        let all = (window.contentView?.superview ?? window.contentView).map(tables) ?? []
        let identified = all.first(where: FindingsPanel.isFindingsTable)
        let counted = all.filter { $0.numberOfRows == rows }
        guard let table = identified ?? (counted.count == 1 ? counted.first : nil) else { throw DebugError("The window shows no findings panel with findings. Tables: \(all.map { String(describing: type(of: $0)) })") }
        return table
    }

    /// The event number of the mouse downs of click-finding. A posted
    /// event keeps only 16 bits of it.
    private static let syntheticClickNumber = 0x5DC1
    private static var syntheticClickMonitor: Any?
    private static var syntheticClickSeen = false

    /// Takes the mouse downs of click-finding after the app's other event
    /// monitors saw them, so they do not reach a window. AppKit calls the
    /// monitors in the order they were added, so this one starts at the
    /// first click-finding, after the findings panel added its own.
    private static func takeSyntheticClicks() {
        guard syntheticClickMonitor == nil else { return }
        syntheticClickMonitor = NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown) { event in
            guard event.eventNumber == syntheticClickNumber else { return event }
            MainActor.assumeIsolated { syntheticClickSeen = true }
            return nil
        }
    }

    private static var findingsGrouping: FindingsGrouping {
        FindingsGrouping(rawValue: UserDefaults.standard.string(forKey: "findingsGrouping") ?? "") ?? .rule
    }

    private static func findingsPanelState(_ window: NSWindow, session: CheckerSession, table: NSTableView?) -> [String: Any] {
        ["selectedRow": table?.selectedRow ?? NSNull(), "selected": session.selectedFindingID ?? NSNull(),
         "firstResponder": window.firstResponder.map { String(describing: type(of: $0)) } ?? NSNull(),
         "tableIsFirstResponder": table != nil && window.firstResponder === table,
         "announcements": Array(AccessibilityAnnouncer.history.suffix(1))]
    }

    // MARK: Web views

    /// The middle of the first element of `svg` that matches `selector`, as
    /// fractions of the diagram's width and height, for `click-diagram`. It
    /// lays out an invisible copy, as `DiagramHitTest` does.
    private static let diagramLocateScript = """
        const root = new DOMParser().parseFromString(svg, 'image/svg+xml').documentElement
        if (!root || root.localName !== 'svg') return null
        const box = root.viewBox?.baseVal
        const width = box?.width || parseFloat(root.getAttribute('width')) || 0
        const height = box?.height || parseFloat(root.getAttribute('height')) || 0
        const host = document.createElement('div')
        host.style.cssText = `all: initial; position: fixed; left: 0; top: 0; width: ${width}px; height: ${height}px; opacity: 0; pointer-events: none`
        const shadow = host.attachShadow({ mode: 'closed' })
        const copy = document.importNode(root, true)
        copy.setAttribute('width', String(width))
        copy.setAttribute('height', String(height))
        copy.style.display = 'block'
        shadow.append(copy)
        document.documentElement.append(host)
        try {
          const target = copy.querySelector(selector)
          if (!target) return null
          const frame = copy.getBoundingClientRect()
          const shape = target.getBoundingClientRect()
          return { x: (shape.left + shape.width / 2 - frame.left) / frame.width, y: (shape.top + shape.height / 2 - frame.top) / frame.height }
        } finally {
          host.remove()
        }
        """

    private static func webViews(in window: NSWindow) -> [WKWebView] {
        func collect(_ view: NSView) -> [WKWebView] {
            if let webView = view as? WKWebView { return [webView] }
            return view.subviews.flatMap(collect)
        }
        return window.contentView.map(collect) ?? []
    }

    /// The native Buttermilk Markdown editor, when the window uses it.
    private static func nativeMarkdownEditor(in window: NSWindow) -> NSTextView? {
        #if canImport(ButtermilkView)
        func find(_ view: NSView) -> NSTextView? {
            if let textView = view as? ButtermilkTextView { return textView }
            return view.subviews.lazy.compactMap(find).first
        }
        return window.contentView.flatMap(find)
        #else
        return nil
        #endif
    }

    /// "markdown" for Milkdown, "source" for CodeMirror and "preview" for a
    /// diagram file's preview.
    private static func editorName(_ view: WKWebView) -> String {
        switch view {
        case is SourceEditorWebView: "source"
        case is EditorWebView: "markdown"
        default: "preview"
        }
    }

    /// The web view's Writing Tools behaviour: `none`, `default`, `limited`
    /// or `complete`, or null before macOS 15.
    private static func writingToolsBehavior(_ view: WKWebView) -> Any {
        guard #available(macOS 15.0, *) else { return NSNull() }
        switch view.configuration.writingToolsBehavior {
        case .none: return "none"
        case .limited: return "limited"
        case .complete: return "complete"
        default: return "default"
        }
    }

    private static func jsonValue(_ value: Any?) -> Any {
        guard let value, !(value is NSNull) else { return NSNull() }
        if JSONSerialization.isValidJSONObject([value]) { return value }
        return "\(value)"
    }

    // MARK: Screenshots

    /// The window as the window server shows it, also when other windows
    /// cover it. Otherwise the window's own drawing, which can miss parts.
    private static func screenshot(_ window: NSWindow) async throws -> Data {
        if let image = windowServerImage(window), let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) {
            return png
        }
        return try await drawnImage(window)
    }

    /// CGWindowListCreateImage is unavailable in the macOS 15 SDK but still
    /// works, and needs no permission for the app's own windows. ScreenCaptureKit
    /// would ask for screen recording permission.
    private static func windowServerImage(_ window: NSWindow) -> CGImage? {
        typealias CreateImage = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?
        guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGWindowListCreateImage") else { return nil }
        let createImage = unsafeBitCast(symbol, to: CreateImage.self)
        // The window only (kCGWindowListOptionIncludingWindow), without its
        // shadow (kCGWindowImageBoundsIgnoreFraming).
        return createImage(.null, 1 << 3, UInt32(window.windowNumber), 1 << 0)?.takeRetainedValue()
    }

    /// Draws the window's views, then the web views on top, because web views
    /// draw in another process. SwiftUI content may not draw this way.
    private static func drawnImage(_ window: NSWindow) async throws -> Data {
        guard let frameView = window.contentView?.superview ?? window.contentView,
              let bitmap = frameView.bitmapImageRepForCachingDisplay(in: frameView.bounds) else { throw DebugError("Could not draw the window.") }
        frameView.cacheDisplay(in: frameView.bounds, to: bitmap)
        for webView in webViews(in: window) where !webView.isHiddenOrHasHiddenAncestor && webView.visibleRect.width > 0 {
            let configuration = WKSnapshotConfiguration()
            configuration.rect = webView.visibleRect
            let image = try await webView.takeSnapshot(configuration: configuration)
            let rect = webView.convert(webView.visibleRect, to: frameView)
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
            let flipped = frameView.isFlipped ? NSRect(x: rect.minX, y: frameView.bounds.height - rect.maxY, width: rect.width, height: rect.height) : rect
            image.draw(in: flipped)
            NSGraphicsContext.restoreGraphicsState()
        }
        guard let png = bitmap.representation(using: .png, properties: [:]) else { throw DebugError("Could not encode the PNG.") }
        return png
    }
}

/// A document window's model, as the window's view registered it.
/// When the app reached the points that `performance` reports, in
/// milliseconds since the process started.
@MainActor
private enum Milestones {
    static var finishedLaunching: Double?
    static var firstWindow: Double?
    /// When each document's view appeared, and when its preview first had a
    /// rendered diagram, by model.
    static var opened: [ObjectIdentifier: Double] = [:]
    static var rendered: [ObjectIdentifier: Double] = [:]
    private static var observers: [ObjectIdentifier: AnyCancellable] = [:]

    /// When the kernel started the process.
    private static let processStart: Date = {
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.size
        var name = [CTL_KERN, KERN_PROC, KERN_PROC_PID, getpid()]
        guard sysctl(&name, 4, &info, &size, nil, 0) == 0 else { return Date() }
        let start = info.kp_proc.p_un.__p_starttime
        return Date(timeIntervalSince1970: Double(start.tv_sec) + Double(start.tv_usec) / 1_000_000)
    }()

    static var now: Double { (Date().timeIntervalSince(processStart) * 1000).rounded() }

    static func noteWindow(_ model: DiagramDocumentModel) {
        let key = ObjectIdentifier(model)
        if firstWindow == nil { firstWindow = now }
        guard opened[key] == nil else { return }
        opened[key] = now
        observers[key] = model.$svg.first { !$0.isEmpty }.sink { _ in
            MainActor.assumeIsolated { rendered[key] = now }
        }
    }
}

private struct DebugWindowEntry {
    weak var hostWindow: WeakWindow?
    weak var model: DiagramDocumentModel?
    let previewZoom: @MainActor () -> CGFloat
    let previewFitScale: @MainActor () -> CGFloat
    let setPreviewZoom: @MainActor (CGFloat) -> Void
    let expansion: DebugExpansion
    let destination: DebugDestination?
}

/// The copy destination of a window and what Copy for <destination> copies.
struct DebugDestination {
    let get: @MainActor () -> CopyDestination
    let set: @MainActor (CopyDestination) -> Void
    let content: @MainActor (CopyDestination) async -> CopyForDestinationContent?
}

/// The expanded diagram of a window; see `DiagramExpansion`. `expanded` is
/// the index of the expanded Markdown diagram, 0 for an expanded diagram
/// file, or nil. `target` is the diagram that View > Expand Diagram expands.
struct DebugExpansion {
    let expanded: @MainActor () -> Int?
    let target: @MainActor () -> Int?
    let toggle: @MainActor () -> Void
    let expand: @MainActor (Int) -> Void
    let collapse: @MainActor () -> Void
}

private struct DebugError: Error, CustomStringConvertible {
    let description: String
    init(_ description: String) { self.description = description }
}

/// Virtual key codes of a US keyboard, and the characters of special keys.
private enum KeyCodes {
    static let characters: [Character: UInt16] = [
        "a": 0, "s": 1, "d": 2, "f": 3, "h": 4, "g": 5, "z": 6, "x": 7, "c": 8, "v": 9, "b": 11, "q": 12, "w": 13, "e": 14,
        "r": 15, "y": 16, "t": 17, "1": 18, "2": 19, "3": 20, "4": 21, "6": 22, "5": 23, "=": 24, "9": 25, "7": 26, "-": 27,
        "8": 28, "0": 29, "]": 30, "o": 31, "u": 32, "[": 33, "i": 34, "p": 35, "l": 37, "j": 38, "'": 39, "k": 40, ";": 41,
        "\\": 42, ",": 43, "/": 44, "n": 45, "m": 46, ".": 47, "`": 50,
    ]

    static let named: [String: (UInt16, Int)] = [
        "return": (36, 0x0D), "tab": (48, 0x09), "space": (49, 0x20), "delete": (51, 0x7F), "escape": (53, 0x1B),
        "forwardDelete": (117, NSDeleteFunctionKey), "home": (115, NSHomeFunctionKey), "end": (119, NSEndFunctionKey),
        "pageUp": (116, NSPageUpFunctionKey), "pageDown": (121, NSPageDownFunctionKey),
        "left": (123, NSLeftArrowFunctionKey), "right": (124, NSRightArrowFunctionKey),
        "down": (125, NSDownArrowFunctionKey), "up": (126, NSUpArrowFunctionKey),
    ]

    /// The key code, the unshifted characters and the flags that the system
    /// adds for the key, such as `.function` for arrow keys.
    static func lookup(_ key: String) -> (UInt16, String, NSEvent.ModifierFlags)? {
        if let (code, scalar) = named[key], let unicode = Unicode.Scalar(scalar) {
            var flags: NSEvent.ModifierFlags = scalar >= 0xF700 ? .function : []
            if (123...126).contains(code) { flags.insert(.numericPad) }
            return (code, String(Character(unicode)), flags)
        }
        guard key.count == 1, let character = key.first else { return nil }
        // Other characters, such as "é", keep key code 0; the focused view
        // reads the characters.
        return (characters[Character(character.lowercased())] ?? 0, key.lowercased() == key ? key : key.lowercased(), [])
    }
}
#endif
