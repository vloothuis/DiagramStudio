import AppKit
import Combine
import SwiftUI
import WebKit
import UniformTypeIdentifiers

struct ContentView: View {
    @ObservedObject var recentDocuments: RecentDocuments
    var openingURL: URL? = nil
    @StateObject private var model: DiagramDocumentModel
    @State private var hostWindow = WeakWindow()
    @State private var previewZoom: CGFloat = 0 // zero means fit-to-pane
    @State private var alertMessage = ""
    @State private var markdownEditorError: String?
    @State private var markdownCommand = ""
    @State private var markdownCommandPayload = ""
    @State private var markdownCommandSequence = 0
    @State private var markdownFormatState = MarkdownFormattingState()
    @State private var isSelectionInspectorPresented = false

    init(recentDocuments: RecentDocuments, openingURL: URL? = nil) {
        self.recentDocuments = recentDocuments
        self.openingURL = openingURL
        let launchURL = openingURL ?? CommandLine.arguments.dropFirst().first.map { URL(fileURLWithPath: $0) }
        _model = StateObject(wrappedValue: DiagramDocumentModel(document: DiagramDocument(launchURL: launchURL)))
    }

    private var exporter: DiagramExporter {
        DiagramExporter(model: model) { alertMessage = $0 }
    }

    var body: some View {
        VStack(spacing: 0) {
            if model.isMarkdownDocument {
                if let markdownEditorError {
                    ContentUnavailableView("Markdown editor couldn't start", systemImage: "exclamationmark.triangle", description: Text(markdownEditorError))
                } else {
                    MilkdownEditorView(markdown: model.source, command: markdownCommand, commandPayload: markdownCommandPayload, commandSequence: markdownCommandSequence, deferDocumentUpdate: model.focusedDiagramID != nil, focusedDiagramUpdate: model.focusedDiagramID.map { FocusedDiagramUpdate(index: $0, source: model.focusedDiagramCode) }, onFormattingState: { markdownFormatState = $0 }, onChange: { value in
                        model.markdownChanged(value)
                    }, onDiagramFocus: { id in focusDiagram(id) }, onDiagramRenderFailure: { id, message, line in model.diagramRenderFailed(id, message: message, line: line) }, onError: { markdownEditorError = $0 }, onReady: {})
                }
            } else {
            HStack(spacing: 0) {
                VStack(alignment: .leading, spacing: 0) {
                    paneHeader("SOURCE", detail: model.currentFile?.lastPathComponent ?? "Untitled.puml")
                    TextEditor(text: Binding(get: { model.source }, set: { model.editSource($0) }))
                        .font(.system(size: 13, design: .monospaced))
                        .padding(8)
                        .onChange(of: model.source) { _, value in model.scheduleRender(value) }
                }
                .frame(minWidth: 350)
                Divider()
                VStack(alignment: .leading, spacing: 0) {
                    previewHeader
                    if let error = model.error {
                        ContentUnavailableView("Preview unavailable", systemImage: "exclamationmark.triangle", description: Text(error))
                    } else if !model.svg.isEmpty {
                        SVGPreview(svg: model.svg, zoom: $previewZoom)
                    } else {
                        ContentUnavailableView("Waiting for preview", systemImage: "arrow.triangle.2.circlepath")
                    }
                }
                .frame(minWidth: 350)
            }
            }
            Divider()
            statusBar
        }
        .frame(minWidth: 800, minHeight: 520)
        .inspector(isPresented: $isSelectionInspectorPresented) {
            selectionInspector
                .inspectorColumnWidth(min: 280, ideal: 360, max: 560)
        }
        .toolbar { markdownToolbar }
        .toolbarRole(.editor)
        .task { await prepareDocumentAndRenderer() }
        // State restoration can deliver the window's URL after the view and its
        // task have started, so load the document when the value arrives.
        .onChange(of: openingURL) { _, url in
            guard let url, url != model.currentFile, let text = try? String(contentsOf: url, encoding: .utf8) else { return }
            loadFile(url, text: text)
        }
        .onReceive(menuCommand(.diagramNewRequested)) { _ in newDiagram() }
        .onReceive(NotificationCenter.default.publisher(for: .diagramOpenRequested)) { _ in openFile() }
        .onReceive(NotificationCenter.default.publisher(for: .diagramOpenURLRequested)) { notification in
            guard let url = notification.object as? URL,
                  let text = try? String(contentsOf: url, encoding: .utf8) else { return }
            loadFile(url, text: text)
        }
        .onReceive(menuCommand(.diagramSaveRequested)) { _ in saveFile() }
        .onReceive(menuCommand(.diagramSaveAsRequested)) { _ in saveAsFile() }
        .background { exportCommandReceivers }
        .onReceive(menuCommand(.diagramReturnToDocumentRequested)) { _ in isSelectionInspectorPresented = false }
        .onReceive(menuCommand(.diagramSelectRendererRequested)) { notification in
            guard let id = notification.object as? String else { return }
            model.selectRenderer(id)
        }
        .alert("Export", isPresented: Binding(get: { !alertMessage.isEmpty }, set: { if !$0 { alertMessage = "" } })) {
            Button("OK") { alertMessage = "" }
        } message: { Text(alertMessage) }
    }

    private var statusBar: some View {
        let error = model.error, svg = model.svg, isMarkdownDocument = model.isMarkdownDocument, markdownRendering = model.markdownRendering
        return HStack {
            Circle().fill(error == nil && (!svg.isEmpty || isMarkdownDocument && !markdownRendering) ? Color.green : Color.orange).frame(width: 7, height: 7)
            Text(error ?? (isMarkdownDocument ? (markdownRendering ? "Rendering diagrams…" : "Markdown document ready") : (!svg.isEmpty ? "Rendered locally" : "Rendering…")))
                .lineLimit(1).truncationMode(.middle)
            Spacer()
            Text("\(model.source.split(separator: "\n", omittingEmptySubsequences: false).count) lines")
                .foregroundStyle(.secondary)
        }
        .font(.system(size: 11))
        .padding(.horizontal, 14).padding(.vertical, 8)
    }

    /// Menu commands are broadcast to every window; only the main window acts on them.
    private func menuCommand(_ name: Notification.Name) -> Publishers.Filter<NotificationCenter.Publisher> {
        let hostWindow = hostWindow
        return NotificationCenter.default.publisher(for: name).filter { _ in hostWindow.window?.isMainWindow == true }
    }

    /// Kept apart from `body` so its modifier chain stays small enough to type-check.
    private var exportCommandReceivers: some View {
        HostingWindowReader { hostWindow.window = $0 }
            .onReceive(menuCommand(.diagramExportSVGRequested)) { _ in exporter.exportSVG() }
            .onReceive(menuCommand(.diagramExportPNGRequested)) { _ in exporter.exportPNG() }
            .onReceive(menuCommand(.diagramExportPDFRequested)) { _ in exporter.exportPDF() }
            .onReceive(menuCommand(.diagramExportDOCXRequested)) { _ in exporter.exportDocument(.docx) }
            .onReceive(menuCommand(.diagramExportODTRequested)) { _ in exporter.exportDocument(.odt) }
    }

    @ViewBuilder
    private var selectionInspector: some View {
        Group {
            if let block = model.focusedDiagram {
                VStack(alignment: .leading, spacing: 0) {
                    paneHeader("DIAGRAM SOURCE", detail: "Diagram \(block.id + 1) · \(model.currentFile?.lastPathComponent ?? "Markdown")")
                    if let markdownDiagramError = model.markdownDiagramError {
                        Label(markdownDiagramError, systemImage: "exclamationmark.triangle.fill")
                            .font(.system(size: 12))
                            .foregroundStyle(.red)
                            .textSelection(.enabled)
                            .padding(.horizontal, 12).padding(.vertical, 8)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(Color.red.opacity(0.08))
                    }
                    MilkdownSourceEditor(code: $model.focusedDiagramCode, diagramIndex: block.id, highlightedLine: model.markdownDiagramErrorLine)
                }
            } else {
                ContentUnavailableView("Nothing Selected", systemImage: "sidebar.right", description: Text("Select a diagram or another supported item to inspect it."))
            }
        }
        .onChange(of: model.focusedDiagramCode) { _, code in model.focusedDiagramCodeChanged(code) }
    }

    private func prepareDocumentAndRenderer() async {
        if let openingURL, let text = try? String(contentsOf: openingURL, encoding: .utf8) {
            loadFile(openingURL, text: text, renderImmediately: false)
        } else if let argument = CommandLine.arguments.dropFirst().first {
            let launchURL = URL(fileURLWithPath: argument)
            if FileManager.default.fileExists(atPath: launchURL.path),
               let text = try? String(contentsOf: launchURL, encoding: .utf8) {
                loadFile(launchURL, text: text, renderImmediately: false)
            }
        }
        await model.prepareRenderer()
    }

    @ToolbarContentBuilder
    private var markdownToolbar: some ToolbarContent {
        if model.isMarkdownDocument, model.focusedDiagramID == nil, markdownEditorError == nil {
            ToolbarItemGroup(placement: .automatic) {
                Picker("", selection: Binding(get: { markdownFormatState.blockStyle }, set: { value in
                    if value == "paragraph" { sendMarkdownCommand("paragraph") }
                    else if value == "code-block" { sendMarkdownCommand("codeBlock") }
                    else if value.hasPrefix("heading-") { sendMarkdownCommand("heading", payload: String(value.dropFirst("heading-".count))) }
                })) {
                    Text("Paragraph").tag("paragraph")
                    ForEach(1...6, id: \.self) { level in Text("Heading \(level)").tag("heading-\(level)") }
                    Text("Code Block").tag("code-block")
                }
                .pickerStyle(.menu)
                .frame(width: 145)
                .help("Text style")
            }
            ToolbarItemGroup(placement: .automatic) {
                formatButton("Bold", symbol: "bold", command: "bold", active: markdownFormatState.bold)
                formatButton("Italic", symbol: "italic", command: "italic", active: markdownFormatState.italic)
                formatButton("Strikethrough", symbol: "strikethrough", command: "strikethrough", active: markdownFormatState.strikethrough)
                formatButton("Inline code", symbol: "chevron.left.forwardslash.chevron.right", command: "inlineCode", active: markdownFormatState.inlineCode)
                formatButton("Link", symbol: "link", command: "link", active: markdownFormatState.link)
            }
            ToolbarItemGroup(placement: .automatic) {
                formatButton("Bulleted list", symbol: "list.bullet", command: "bulletList", active: markdownFormatState.bulletList)
                formatButton("Numbered list", symbol: "list.number", command: "orderedList", active: markdownFormatState.orderedList)
                formatButton("Task list", symbol: "checklist", command: "taskList", active: markdownFormatState.taskList)
                formatButton("Block quote", symbol: "text.quote", command: "quote", active: markdownFormatState.blockquote)
            }
            ToolbarItem(placement: .automatic) {
                Menu {
                    Button("Insert 3 × 3 Table") { sendMarkdownCommand("insertTable") }
                    Divider()
                    Button("Add Row Above") { sendMarkdownCommand("addRowBefore") }.disabled(!markdownFormatState.inTable)
                    Button("Add Row Below") { sendMarkdownCommand("addRowAfter") }.disabled(!markdownFormatState.inTable)
                    Button("Add Column Before") { sendMarkdownCommand("addColBefore") }.disabled(!markdownFormatState.inTable)
                    Button("Add Column After") { sendMarkdownCommand("addColAfter") }.disabled(!markdownFormatState.inTable)
                    Button("Delete Selected Cells") { sendMarkdownCommand("deleteCells") }.disabled(!markdownFormatState.inTable)
                } label: {
                    Label("Table", systemImage: "tablecells")
                        .padding(.horizontal, 7).padding(.vertical, 4)
                        .background(markdownFormatState.inTable ? Color.accentColor.opacity(0.16) : Color.clear, in: RoundedRectangle(cornerRadius: 6))
                }
                .menuStyle(.borderlessButton)
                .help("Insert or edit a GFM table")
            }
            ToolbarItemGroup(placement: .automatic) {
                formatButton("Horizontal rule", symbol: "minus", command: "horizontalRule")
                Button { sendMarkdownCommand("insertPlantUML") } label: {
                    Label("PlantUML", systemImage: "point.3.connected.trianglepath.dotted")
                }
                .help("Insert a ready-to-render PlantUML diagram")
            }
        }
    }

    private func formatButton(_ title: String, symbol: String, command: String, active: Bool = false) -> some View {
        Button { sendMarkdownCommand(command) } label: {
            Image(systemName: symbol)
                .frame(width: 25, height: 23)
                .foregroundStyle(active ? Color.accentColor : Color.primary)
                .background(active ? Color.accentColor.opacity(0.14) : Color.clear, in: RoundedRectangle(cornerRadius: 5))
        }
        .help(title)
        .accessibilityLabel(title)
    }

    private func sendMarkdownCommand(_ command: String, payload: String = "") {
        if command == "link" {
            let alert = NSAlert()
            alert.messageText = "Add Link"
            alert.informativeText = "Enter the link address."
            let field = NSTextField(string: "https://")
            field.frame = NSRect(x: 0, y: 0, width: 280, height: 24)
            alert.accessoryView = field
            alert.addButton(withTitle: "Add Link")
            alert.addButton(withTitle: "Cancel")
            guard alert.runModal() == .alertFirstButtonReturn else { return }
            markdownCommandPayload = field.stringValue
        } else {
            markdownCommandPayload = payload
        }
        markdownCommand = command
        markdownCommandSequence += 1
    }

    private func paneHeader(_ title: String, detail: String) -> some View {
        HStack {
            Text(title).font(.system(size: 10, weight: .semibold, design: .rounded)).tracking(1.2)
            Spacer()
            Text(detail).font(.system(size: 10)).foregroundStyle(.secondary)
        }.padding(.horizontal, 14).padding(.vertical, 9).background(.quaternary.opacity(0.35))
    }

    private var previewHeader: some View {
        HStack(spacing: 7) {
            Text("PREVIEW").font(.system(size: 10, weight: .semibold, design: .rounded)).tracking(1.2)
            Text(model.error == nil ? "Live" : "Needs setup").font(.system(size: 10)).foregroundStyle(.secondary)
            Spacer()
            Button { adjustZoom(-1) } label: { Image(systemName: "minus.magnifyingglass") }
                .help("Zoom out").disabled(model.svg.isEmpty)
            Text(previewZoom <= 0 ? "Fit" : "\(Int(previewZoom * 100))%")
                .font(.system(size: 10, design: .monospaced)).frame(minWidth: 38)
            Button { adjustZoom(1) } label: { Image(systemName: "plus.magnifyingglass") }
                .help("Zoom in").disabled(model.svg.isEmpty)
            Button("Fit") { previewZoom = 0 }.help("Fit diagram to preview pane").disabled(model.svg.isEmpty)
            Button("100%") { previewZoom = 1 }.help("Show diagram at actual size").disabled(model.svg.isEmpty)
        }
        .buttonStyle(.borderless)
        .padding(.horizontal, 14).padding(.vertical, 8)
        .background(.quaternary.opacity(0.35))
    }

    private func adjustZoom(_ direction: Int) {
        let current = previewZoom <= 0 ? 1.0 : previewZoom
        previewZoom = min(4, max(0.1, current + CGFloat(direction) * 0.1))
    }

    private func focusDiagram(_ id: Int) {
        guard model.focusDiagram(id) else { return }
        previewZoom = 0
        isSelectionInspectorPresented = true
    }

    private func openFile() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.plainText, UTType(filenameExtension: "md") ?? .plainText]
        panel.allowsOtherFileTypes = true
        panel.canChooseDirectories = false
        guard panel.runModal() == .OK, let url = panel.url,
              let text = try? String(contentsOf: url, encoding: .utf8) else { return }
        loadFile(url, text: text)
    }

    private func loadFile(_ url: URL, text: String, renderImmediately: Bool = true) {
        recentDocuments.add(url)
        previewZoom = 0; isSelectionInspectorPresented = false
        markdownEditorError = nil
        model.load(url, text: text, renderImmediately: renderImmediately)
    }

    private func newDiagram() {
        model.newDocument()
        isSelectionInspectorPresented = false
        previewZoom = 0
    }

    private func saveFile() {
        guard let currentFile = model.currentFile else { saveAsFile(); return }
        model.write(to: currentFile)
    }

    private func saveAsFile() {
        let panel = NSSavePanel()
        let markdownType = UTType(filenameExtension: "md") ?? .plainText
        let plantUMLType = UTType(filenameExtension: "puml") ?? .plainText
        panel.allowedContentTypes = model.isMarkdownDocument ? [markdownType, .plainText, plantUMLType] : [plantUMLType, .plainText, markdownType]
        panel.nameFieldStringValue = model.currentFile?.lastPathComponent ?? model.document.kind.defaultFileName
        if let currentFile = model.currentFile { panel.directoryURL = currentFile.deletingLastPathComponent() }
        guard panel.runModal() == .OK, let url = panel.url else { return }
        model.write(to: url)
    }
}


final class WeakWindow {
    weak var window: NSWindow?
}

/// Reports the window that hosts a SwiftUI view.
struct HostingWindowReader: NSViewRepresentable {
    let onWindow: (NSWindow?) -> Void

    func makeNSView(context: Context) -> NSView { WindowObservingView(onWindow: onWindow) }
    func updateNSView(_ view: NSView, context: Context) {}

    final class WindowObservingView: NSView {
        let onWindow: (NSWindow?) -> Void

        init(onWindow: @escaping (NSWindow?) -> Void) {
            self.onWindow = onWindow
            super.init(frame: .zero)
        }

        required init?(coder: NSCoder) { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            onWindow(window)
        }
    }
}

struct SVGPreview: NSViewRepresentable {
    let svg: String
    @Binding var zoom: CGFloat

    func makeCoordinator() -> Coordinator { Coordinator() }
    func makeNSView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.userContentController.add(context.coordinator, name: "zoom")
        let view = WKWebView(frame: .zero, configuration: configuration)
        view.navigationDelegate = context.coordinator
        view.setValue(false, forKey: "drawsBackground")
        return view
    }
    func updateNSView(_ view: WKWebView, context: Context) {
        let zoomBinding = $zoom
        context.coordinator.zoomBinding = zoomBinding
        context.coordinator.requestedZoom = zoom
        if context.coordinator.lastSVG != svg {
            context.coordinator.lastSVG = svg
            let html = """
            <!doctype html><html><head><meta name="viewport" content="width=device-width,initial-scale=1">
            <style>html,body{width:100%;height:100%;margin:0;overflow:hidden;background:transparent}#viewport{width:100%;height:100%;overflow:auto}#stage{display:grid;place-items:center;min-width:100%;min-height:100%;width:max-content;height:max-content;padding:12px;box-sizing:border-box}svg{display:block;max-width:none!important;max-height:none!important}</style>
            </head><body><div id="viewport"><div id="stage">\(svg)</div></div>
            <script>
            const viewport=document.getElementById('viewport'), svg=document.querySelector('#stage svg');
            const box=svg.viewBox.baseVal, width=box.width||parseFloat(svg.getAttribute('width'))||svg.getBBox().width, height=box.height||parseFloat(svg.getAttribute('height'))||svg.getBBox().height;
            let fitMode=true, scale=1;
            function setZoom(z){fitMode=(z===0);scale=fitMode?Math.min((viewport.clientWidth-28)/width,(viewport.clientHeight-28)/height):z;scale=Math.max(.1,Math.min(scale,4));svg.style.width=(width*scale)+'px';svg.style.height=(height*scale)+'px';}
            window.setZoom=setZoom;window.addEventListener('resize',()=>{if(fitMode)setZoom(0)});
            viewport.addEventListener('wheel',e=>{if(e.metaKey){e.preventDefault();setZoom(Math.max(.1,Math.min(4,scale*(e.deltaY<0?1.1:.9))));window.webkit.messageHandlers.zoom.postMessage(scale)}},{passive:false});
            setZoom(\(zoom));
            </script></body></html>
            """
            view.loadHTMLString(html, baseURL: nil)
        } else {
            view.evaluateJavaScript("window.setZoom && window.setZoom(\(zoom))")
        }
    }

    final class Coordinator: NSObject, WKScriptMessageHandler, WKNavigationDelegate {
        var lastSVG: String?
        var requestedZoom: CGFloat = 0
        var zoomBinding: Binding<CGFloat>?

        func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
            guard message.name == "zoom", let number = message.body as? NSNumber else { return }
            zoomBinding?.wrappedValue = CGFloat(number.doubleValue)
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            webView.evaluateJavaScript("window.setZoom && window.setZoom(\(requestedZoom))")
        }
    }
}

struct SettingsView: View {
    @AppStorage("plantumlJarPath") private var jarPath = ""
    @AppStorage("plantumlNativePath") private var nativePath = ""
    @State private var installing = false
    @State private var status = ""
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Renderer setup").font(.title2.bold())
            Text("Install PlantUML's official Apple Silicon native build for offline rendering. Source stays on your Mac.")
                .foregroundStyle(.secondary)
            HStack {
                Button(installing ? "Downloading…" : (nativePath.isEmpty ? "Download PlantUML" : "Update PlantUML")) {
                    installing = true; status = "Downloading latest stable release from GitHub…"
                    Task {
                        do {
                            let version = try await PlantUMLInstaller.installLatest()
                            await MainActor.run { status = "PlantUML \(version) installed and ready."; installing = false }
                        } catch {
                            await MainActor.run { status = error.localizedDescription; installing = false }
                        }
                    }
                }.disabled(installing)
                if !nativePath.isEmpty { Text("Native engine installed").foregroundStyle(.secondary) }
            }
            if !status.isEmpty { Text(status).font(.caption).foregroundStyle(.secondary).textSelection(.enabled) }
            Divider()
            Text("Advanced: use a local PlantUML JAR with Java").font(.subheadline.weight(.medium))
            HStack {
                TextField("Path to plantuml.jar", text: $jarPath)
                Button("Choose…") {
                    let panel = NSOpenPanel(); panel.allowedContentTypes = [.item]; panel.allowsOtherFileTypes = true
                    if panel.runModal() == .OK { jarPath = panel.url?.path ?? jarPath }
                }
            }
            Link("PlantUML releases and checksum details", destination: URL(string: "https://github.com/plantuml/plantuml/releases")!)
            Spacer()
        }.padding(22)
    }
}
