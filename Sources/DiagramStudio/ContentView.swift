import AppKit
import Combine
import SwiftUI
import WebKit
import UniformTypeIdentifiers

private let starter = """
@startuml
title A small example
Alice -> Bob: Hello
Bob --> Alice: Hi there
@enduml
"""

struct ContentView: View {
    @ObservedObject var recentDocuments: RecentDocuments
    var openingURL: URL? = nil
    @State private var source: String
    @State private var svg = ""
    @State private var error: String?
    @State private var selectedRenderer = "plantuml"
    @State private var currentFile: URL?
    @State private var renderTask: Task<Void, Never>?
    @State private var autosaveTask: Task<Void, Never>?
    @State private var hostWindow = WeakWindow()
    @State private var previewZoom: CGFloat = 0 // zero means fit-to-pane
    @State private var alertMessage = ""
    @State private var isMarkdownDocument: Bool
    @State private var markdownEditorError: String?
    @State private var markdownDiagrams: [MarkdownDiagramBlock] = []
    @State private var markdownDiagramErrors: [Int: String] = [:]
    @State private var markdownDiagramErrorLines: [Int: Int] = [:]
    @State private var markdownCommand = ""
    @State private var markdownCommandPayload = ""
    @State private var markdownCommandSequence = 0
    @State private var markdownFormatState = MarkdownFormattingState()
    @State private var markdownRendering = false
    @State private var focusedDiagramID: Int?
    @State private var focusedDiagramCode = ""
    @State private var markdownDiagramError: String?
    @State private var markdownDiagramErrorLine: Int?
    @State private var isSelectionInspectorPresented = false
    @State private var markdownRenderGeneration = 0
    private let registry = RendererRegistry()

    init(recentDocuments: RecentDocuments, openingURL: URL? = nil) {
        self.recentDocuments = recentDocuments
        self.openingURL = openingURL
        let launchURL = openingURL ?? CommandLine.arguments.dropFirst().first.map { URL(fileURLWithPath: $0) }
        let markdown = launchURL.map { ["md", "markdown"].contains($0.pathExtension.lowercased()) } ?? false
        _isMarkdownDocument = State(initialValue: markdown)
        _source = State(initialValue: launchURL.flatMap { try? String(contentsOf: $0, encoding: .utf8) } ?? starter)
    }

    var body: some View {
        VStack(spacing: 0) {
            if isMarkdownDocument {
                if let markdownEditorError {
                    ContentUnavailableView("Markdown editor couldn't start", systemImage: "exclamationmark.triangle", description: Text(markdownEditorError))
                } else {
                    MilkdownEditorView(markdown: source, command: markdownCommand, commandPayload: markdownCommandPayload, commandSequence: markdownCommandSequence, deferDocumentUpdate: focusedDiagramID != nil, focusedDiagramUpdate: focusedDiagramID.map { FocusedDiagramUpdate(index: $0, source: focusedDiagramCode) }, onFormattingState: { markdownFormatState = $0 }, onChange: { value in
                        guard value != source else { return }
                        source = value
                        scheduleMarkdownRender(value)
                        scheduleAutosave()
                    }, onDiagramFocus: { id in focusDiagram(id) }, onDiagramRenderFailure: { id, message, line in focusDiagramError(id, message: message, line: line) }, onError: { markdownEditorError = $0 }, onReady: {})
                }
            } else {
            HStack(spacing: 0) {
                VStack(alignment: .leading, spacing: 0) {
                    paneHeader("SOURCE", detail: currentFile?.lastPathComponent ?? "Untitled.puml")
                    TextEditor(text: Binding(get: { source }, set: { value in
                        source = value
                        scheduleAutosave()
                    }))
                        .font(.system(size: 13, design: .monospaced))
                        .padding(8)
                        .onChange(of: source) { _, value in scheduleRender(value) }
                }
                .frame(minWidth: 350)
                Divider()
                VStack(alignment: .leading, spacing: 0) {
                    previewHeader
                    if let error {
                        ContentUnavailableView("Preview unavailable", systemImage: "exclamationmark.triangle", description: Text(error))
                    } else if !svg.isEmpty {
                        SVGPreview(svg: svg, zoom: $previewZoom)
                    } else {
                        ContentUnavailableView("Waiting for preview", systemImage: "arrow.triangle.2.circlepath")
                    }
                }
                .frame(minWidth: 350)
            }
            }
            Divider()
            HStack {
                Circle().fill(error == nil && (!svg.isEmpty || isMarkdownDocument && !markdownRendering) ? Color.green : Color.orange).frame(width: 7, height: 7)
                Text(error ?? (isMarkdownDocument ? (markdownRendering ? "Rendering diagrams…" : "Markdown document ready") : (!svg.isEmpty ? "Rendered locally" : "Rendering…")))
                    .lineLimit(1).truncationMode(.middle)
                Spacer()
                Text("\(source.split(separator: "\n", omittingEmptySubsequences: false).count) lines")
                    .foregroundStyle(.secondary)
            }
            .font(.system(size: 11))
            .padding(.horizontal, 14).padding(.vertical, 8)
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
            guard let url, url != currentFile, let text = try? String(contentsOf: url, encoding: .utf8) else { return }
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
            guard registry.renderer(for: id) != nil else { return }
            selectedRenderer = id
            if !isMarkdownDocument { scheduleRender(source) }
        }
        .alert("Export", isPresented: Binding(get: { !alertMessage.isEmpty }, set: { if !$0 { alertMessage = "" } })) {
            Button("OK") { alertMessage = "" }
        } message: { Text(alertMessage) }
    }

    /// Menu commands are broadcast to every window; only the main window acts on them.
    private func menuCommand(_ name: Notification.Name) -> Publishers.Filter<NotificationCenter.Publisher> {
        let hostWindow = hostWindow
        return NotificationCenter.default.publisher(for: name).filter { _ in hostWindow.window?.isMainWindow == true }
    }

    /// Kept apart from `body` so its modifier chain stays small enough to type-check.
    private var exportCommandReceivers: some View {
        HostingWindowReader { hostWindow.window = $0 }
            .onReceive(menuCommand(.diagramExportSVGRequested)) { _ in exportSVG() }
            .onReceive(menuCommand(.diagramExportPNGRequested)) { _ in exportPNG() }
            .onReceive(menuCommand(.diagramExportPDFRequested)) { _ in exportPDF() }
            .onReceive(menuCommand(.diagramExportDOCXRequested)) { _ in exportDocument(.docx) }
            .onReceive(menuCommand(.diagramExportODTRequested)) { _ in exportDocument(.odt) }
    }

    @ViewBuilder
    private var selectionInspector: some View {
        Group {
            if isMarkdownDocument, let focusedDiagramID,
               let block = markdownDiagrams.first(where: { $0.id == focusedDiagramID }) {
                VStack(alignment: .leading, spacing: 0) {
                    paneHeader("DIAGRAM SOURCE", detail: "Diagram \(focusedDiagramID + 1) · \(currentFile?.lastPathComponent ?? "Markdown")")
                    if let markdownDiagramError {
                        Label(markdownDiagramError, systemImage: "exclamationmark.triangle.fill")
                            .font(.system(size: 12))
                            .foregroundStyle(.red)
                            .textSelection(.enabled)
                            .padding(.horizontal, 12).padding(.vertical, 8)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(Color.red.opacity(0.08))
                    }
                    MilkdownSourceEditor(code: $focusedDiagramCode, diagramIndex: block.id, highlightedLine: markdownDiagramErrorLine)
                }
            } else {
                ContentUnavailableView("Nothing Selected", systemImage: "sidebar.right", description: Text("Select a diagram or another supported item to inspect it."))
            }
        }
        .onChange(of: focusedDiagramCode) { _, code in focusedDiagramCodeChanged(code) }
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
        if let path = UserDefaults.standard.string(forKey: "plantumlNativePath"), FileManager.default.isExecutableFile(atPath: path) {
            if isMarkdownDocument { scheduleMarkdownRender(source) } else { scheduleRender(source) }
        } else {
            error = "First launch: downloading the official PlantUML renderer…"
            do {
                _ = try await PlantUMLInstaller.installLatest()
                error = nil
                if isMarkdownDocument { scheduleMarkdownRender(source) } else { scheduleRender(source) }
            } catch {
                self.error = "Could not install the local PlantUML renderer: \(error.localizedDescription) Open Settings to retry or choose a JAR."
            }
        }
    }

    @ToolbarContentBuilder
    private var markdownToolbar: some ToolbarContent {
        if isMarkdownDocument, focusedDiagramID == nil, markdownEditorError == nil {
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
            Text(error == nil ? "Live" : "Needs setup").font(.system(size: 10)).foregroundStyle(.secondary)
            Spacer()
            Button { adjustZoom(-1) } label: { Image(systemName: "minus.magnifyingglass") }
                .help("Zoom out").disabled(svg.isEmpty)
            Text(previewZoom <= 0 ? "Fit" : "\(Int(previewZoom * 100))%")
                .font(.system(size: 10, design: .monospaced)).frame(minWidth: 38)
            Button { adjustZoom(1) } label: { Image(systemName: "plus.magnifyingglass") }
                .help("Zoom in").disabled(svg.isEmpty)
            Button("Fit") { previewZoom = 0 }.help("Fit diagram to preview pane").disabled(svg.isEmpty)
            Button("100%") { previewZoom = 1 }.help("Show diagram at actual size").disabled(svg.isEmpty)
        }
        .buttonStyle(.borderless)
        .padding(.horizontal, 14).padding(.vertical, 8)
        .background(.quaternary.opacity(0.35))
    }

    private func adjustZoom(_ direction: Int) {
        let current = previewZoom <= 0 ? 1.0 : previewZoom
        previewZoom = min(4, max(0.1, current + CGFloat(direction) * 0.1))
    }

    private func exportSVG() {
        guard !svg.isEmpty, let url = exportURL(extension: "svg", type: UTType(filenameExtension: "svg") ?? .image) else { return }
        do { try Data(svg.utf8).write(to: url, options: .atomic) }
        catch { alertMessage = "Could not export SVG: \(error.localizedDescription)" }
    }

    private func exportPNG() {
        guard !source.isEmpty, let url = exportURL(extension: "png", type: .png) else { return }
        Task {
            do {
                let data = try await PlantUMLRenderer().renderPNG(source)
                try data.write(to: url, options: .atomic)
            } catch { await MainActor.run { alertMessage = "Could not export PNG: \(error.localizedDescription)" } }
        }
    }

    private func exportPDF() {
        guard !source.isEmpty, let url = exportURL(extension: "pdf", type: .pdf) else { return }
        Task {
            do {
                let data = try await PlantUMLRenderer().renderPDF(source)
                try data.write(to: url, options: .atomic)
            } catch { await MainActor.run { alertMessage = "Could not export PDF: \(error.localizedDescription)" } }
        }
    }

    private func exportDocument(_ format: DocumentExporter.Format) {
        // A single diagram exports as a document that contains just that diagram.
        let markdown = isMarkdownDocument ? source : "```plantuml\n\(source)\n```\n"
        guard let url = exportURL(extension: format.rawValue, type: UTType(filenameExtension: format.rawValue) ?? .data) else { return }
        let baseDirectory = currentFile?.deletingLastPathComponent()
        Task {
            do { try await DocumentExporter().export(markdown: markdown, baseDirectory: baseDirectory, format: format, to: url) }
            catch { await MainActor.run { alertMessage = "Could not export \(format.displayName): \(error.localizedDescription)" } }
        }
    }

    private func exportSource() {
        guard !source.isEmpty, let url = exportURL(extension: "puml", type: .plainText) else { return }
        do { try source.write(to: url, atomically: true, encoding: .utf8) }
        catch { alertMessage = "Could not export source: \(error.localizedDescription)" }
    }

    private func exportURL(extension fileExtension: String, type: UTType) -> URL? {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [type]
        let base = currentFile?.deletingPathExtension().lastPathComponent ?? "Diagram"
        panel.nameFieldStringValue = "\(base).\(fileExtension)"
        return panel.runModal() == .OK ? panel.url : nil
    }

    private func scheduleRender(_ text: String) {
        renderTask?.cancel()
        renderTask = Task {
            try? await Task.sleep(for: .milliseconds(350))
            guard !Task.isCancelled, let renderer = registry.renderer(for: selectedRenderer) else { return }
            do {
                let result = try await renderer.render(text)
                guard !Task.isCancelled else { return }
                await MainActor.run { svg = result; error = nil }
            } catch {
                guard !Task.isCancelled else { return }
                await MainActor.run { self.error = error.localizedDescription }
            }
        }
    }

    private func scheduleMarkdownRender(_ text: String) {
        guard isMarkdownDocument, focusedDiagramID == nil else { return }
        renderTask?.cancel()
        markdownRenderGeneration += 1
        let generation = markdownRenderGeneration
        renderTask = Task {
            try? await Task.sleep(for: .milliseconds(180))
            guard !Task.isCancelled else { return }
            let blocks = MarkdownDiagramParser().parse(text)
            await MainActor.run {
                guard !Task.isCancelled, generation == markdownRenderGeneration else { return }
                markdownDiagrams = blocks
                markdownRendering = false
                error = nil
            }
        }
    }

    private func focusDiagram(_ id: Int) {
        guard let block = markdownDiagrams.first(where: { $0.id == id }) else { return }
        focusedDiagramID = id; focusedDiagramCode = block.code; previewZoom = 0; error = nil
        markdownDiagramError = markdownDiagramErrors[id]
        markdownDiagramErrorLine = markdownDiagramErrorLines[id]
        isSelectionInspectorPresented = true
    }

    private func focusDiagramError(_ id: Int, message: String, line: Int?) {
        guard markdownDiagrams.contains(where: { $0.id == id }) else { return }
        markdownDiagramErrors[id] = message
        markdownDiagramErrorLines[id] = line
        if focusedDiagramID == id {
            markdownDiagramError = message
            markdownDiagramErrorLine = line
        }
    }

    private func renderFocusedDiagram(_ code: String) {
        guard let diagramID = focusedDiagramID else { return }
        renderTask?.cancel()
        renderTask = Task {
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled, focusedDiagramCode == code else { return }
            do {
                let result = try await PlantUMLRenderer().render(code)
                guard !Task.isCancelled else { return }
                await MainActor.run {
                    svg = result
                    error = nil
                    markdownDiagramErrors[diagramID] = nil
                    markdownDiagramErrorLines[diagramID] = nil
                    if focusedDiagramID == diagramID {
                        markdownDiagramError = nil
                        markdownDiagramErrorLine = nil
                    }
                }
            } catch {
                guard !Task.isCancelled else { return }
                await MainActor.run {
                    let message = error.localizedDescription
                    let line = PlantUMLDiagnostics.lineNumber(in: message)
                    markdownDiagramErrors[diagramID] = message
                    markdownDiagramErrorLines[diagramID] = line
                    if focusedDiagramID == diagramID {
                        markdownDiagramError = message
                        markdownDiagramErrorLine = line
                    }
                }
            }
        }
    }

    private func updateFocusedDiagram(_ code: String, block: MarkdownDiagramBlock) {
        guard focusedDiagramID == block.id else { return }
        let nsSource = source as NSString
        guard NSMaxRange(block.range) <= nsSource.length else { return }
        source = nsSource.replacingCharacters(in: block.range, with: code)
        scheduleAutosave()
        markdownDiagramError = nil
        markdownDiagramErrorLine = nil
        markdownDiagramErrors[block.id] = nil
        markdownDiagramErrorLines[block.id] = nil
        error = nil
        markdownDiagrams = MarkdownDiagramParser().parse(source)
        renderFocusedDiagram(code)
    }

    private func focusedDiagramCodeChanged(_ code: String) {
        guard let id = focusedDiagramID,
              let block = markdownDiagrams.first(where: { $0.id == id }),
              code != block.code else { return }
        updateFocusedDiagram(code, block: block)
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
        currentFile = url; source = text; previewZoom = 0; focusedDiagramID = nil; isSelectionInspectorPresented = false
        autosaveTask?.cancel()
        isMarkdownDocument = url.pathExtension.lowercased() == "md" || url.pathExtension.lowercased() == "markdown"
        error = nil; svg = ""
        markdownDiagramError = nil
        markdownDiagramErrorLine = nil
        markdownDiagrams = []; markdownRendering = false
        markdownDiagramErrors = [:]
        markdownDiagramErrorLines = [:]
        markdownEditorError = nil
        renderTask?.cancel()
        if renderImmediately {
            if isMarkdownDocument { scheduleMarkdownRender(text) } else { scheduleRender(text) }
        }
    }

    private func newDiagram() {
        autosaveTask?.cancel()
        currentFile = nil
        source = starter
        isMarkdownDocument = false; focusedDiagramID = nil; isSelectionInspectorPresented = false
        previewZoom = 0
    }

    private func saveFile() {
        guard let currentFile else { saveAsFile(); return }
        writeFile(to: currentFile)
    }

    private func saveAsFile() {
        let panel = NSSavePanel()
        let markdownType = UTType(filenameExtension: "md") ?? .plainText
        let plantUMLType = UTType(filenameExtension: "puml") ?? .plainText
        panel.allowedContentTypes = isMarkdownDocument ? [markdownType, .plainText, plantUMLType] : [plantUMLType, .plainText, markdownType]
        panel.nameFieldStringValue = currentFile?.lastPathComponent ?? (isMarkdownDocument ? "Document.md" : "Diagram.puml")
        if let currentFile { panel.directoryURL = currentFile.deletingLastPathComponent() }
        guard panel.runModal() == .OK, let url = panel.url else { return }
        writeFile(to: url)
    }

    private func writeFile(to url: URL) {
        do {
            try source.write(to: url, atomically: true, encoding: .utf8); currentFile = url
            autosaveTask?.cancel()
            let markdown = url.pathExtension.lowercased() == "md" || url.pathExtension.lowercased() == "markdown"
            if markdown != isMarkdownDocument { isMarkdownDocument = markdown; focusedDiagramID = nil }
            if isMarkdownDocument { scheduleMarkdownRender(source) } else { scheduleRender(source) }
        }
        catch { self.error = "Could not save file: \(error.localizedDescription)" }
    }

    private func scheduleAutosave() {
        guard currentFile != nil else { return }
        autosaveTask?.cancel()
        autosaveTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(700))
            guard !Task.isCancelled, let currentFile else { return }
            writeFile(to: currentFile)
        }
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
