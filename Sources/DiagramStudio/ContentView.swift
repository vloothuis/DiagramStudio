import AppKit
import Combine
import DiagramStudioCore
import SwiftUI
import WebKit
import UniformTypeIdentifiers

struct ContentView: View {
    @ObservedObject var model: DiagramDocumentModel
    /// The document's file, or nil while it is untitled.
    let fileURL: URL?
    @State private var hostWindow = WeakWindow()
    // The window keeps its scene storage when the app quits and gets it back
    // when the app restores the window.
    /// The preview's zoom for this window. See `PreviewZoom`.
    @SceneStorage("previewZoom") private var previewZoom: Double = PreviewZoom.fit
    /// The editor's scroll position and selection. See `EditorViewState`.
    @SceneStorage("editorViewState") private var editorViewState = ""
    /// The Markdown diagram that the inspector shows, or -1.
    @SceneStorage("inspectedDiagram") private var inspectedDiagram = -1
    /// The diagram to show in the inspector once the document's diagrams are known.
    @State private var restoredDiagram: Int?
    @State private var alertMessage = ""
    /// The export that waits for the user to download pandoc.
    @State private var pandocPrompt: DocumentExporter.Format?
    /// The export that continues when the pandoc download finishes.
    @State private var pandocDownloadExport: DocumentExporter.Format?
    @State private var markdownEditorError: String?
    @State private var markdownCommand = ""
    @State private var markdownCommandPayload = ""
    @State private var markdownCommandSequence = 0
    @State private var markdownFormatState = MarkdownFormattingState()
    @State private var isSelectionInspectorPresented = false
    /// The outline sidebar's visibility, the same for all windows.
    @AppStorage(ContentView.showsOutlineKey) private var showsOutline = true
    /// The heading whose section holds the cursor, or -1 before the first heading.
    @State private var outlineSection = -1
    @State private var outlineReveal: OutlineReveal?
    @State private var fileMonitor = ExternalFileMonitor()
    /// The model this window showed before Revert or a reload replaced it.
    @State private var preparedModel: DiagramDocumentModel?
    @StateObject private var copier = DiagramCopier()
    @State private var printer = DocumentPrinter()
    @State private var printError: String?
    @State private var sharer = DiagramSharer()
    @State private var shareError: String?
    /// The window's appearance. Diagrams render dark in a dark window.
    @Environment(\.colorScheme) private var colorScheme

    static let showsOutlineKey = "showsOutline"

    private var exporter: DiagramExporter {
        DiagramExporter(model: model, onError: { alertMessage = $0 }, onPandocMissing: { pandocPrompt = $0 })
    }

    var body: some View {
        documentLayout
        .frame(minWidth: 800, minHeight: 520)
        .inspector(isPresented: $isSelectionInspectorPresented) {
            selectionInspector
                .inspectorColumnWidth(min: 280, ideal: 360, max: 560)
        }
        .toolbar {
            markdownToolbar
            shareToolbarItem
        }
        .toolbarRole(.editor)
        // Dropped documents open in their own windows. The web views handle
        // drops on the editors and the preview themselves.
        .dropDestination(for: URL.self) { urls, _ in
            guard let documents = DocumentDrop.documentURLs(urls) else { return false }
            DocumentDrop.open(documents)
            return true
        }
        .focusedSceneValue(\.documentActions, documentActions)
        // Revert To replaces the document object, so prepare each one it shows.
        .task(id: ObjectIdentifier(model)) { await prepareDocument() }
        .onChange(of: colorScheme) { _, scheme in model.setSystemAppearance(DiagramAppearance(scheme)) }
        .onChange(of: fileURL) { _, url in
            model.fileURLChanged(url)
            watchFile()
        }
        .background { windowAlerts }
        // The inspector shows the focused diagram, so closing it ends the focus.
        .onChange(of: isSelectionInspectorPresented) { _, presented in if !presented { model.clearDiagramFocus() } }
        .onChange(of: model.focusedDiagramID) { _, id in if restoredDiagram == nil { inspectedDiagram = id ?? -1 } }
        .onChange(of: model.markdownDiagrams.count) { restoreInspectedDiagram() }
        .alert("Export", isPresented: Binding(get: { !alertMessage.isEmpty }, set: { if !$0 { alertMessage = "" } })) {
            Button("OK") { alertMessage = "" }
        } message: { Text(alertMessage) }
    }

    /// Markdown documents have an outline in a sidebar. A PlantUML file is one
    /// diagram, so it has no sidebar.
    @ViewBuilder
    private var documentLayout: some View {
        if model.isMarkdownDocument {
            NavigationSplitView(columnVisibility: Binding(get: { showsOutline ? .all : .detailOnly }, set: { showsOutline = $0 != .detailOnly })) {
                outlineSidebar
                    .navigationSplitViewColumnWidth(min: 180, ideal: 230, max: 360)
            } detail: {
                editorLayout
            }
        } else {
            editorLayout
        }
    }

    private var editorLayout: some View {
        VStack(spacing: 0) {
            if model.isMarkdownDocument {
                if let markdownEditorError {
                    ContentUnavailableView("Markdown editor couldn't start", systemImage: "exclamationmark.triangle", description: Text(markdownEditorError))
                } else {
                    MilkdownEditorView(markdown: model.source, historyID: model.historyID, command: markdownCommand, commandPayload: markdownCommandPayload, commandSequence: markdownCommandSequence, deferDocumentUpdate: model.focusedDiagramID != nil, focusedDiagramUpdate: model.focusedDiagramID.map { FocusedDiagramUpdate(index: $0, source: model.focusedDiagramCode) }, diagramRevision: model.diagramRevision, outlineReveal: outlineReveal, viewState: editorViewState, onFormattingState: { markdownFormatState = $0 }, onChange: { value, isUndoOrRedo in
                        model.markdownChanged(value, isUndoOrRedo: isUndoOrRedo)
                    }, onDiagramFocus: { id in focusDiagram(id) }, onDiagramBlur: { model.clearDiagramFocus() }, onDiagramRenderFailure: { id, message, line in model.diagramRenderFailed(id, message: message, line: line) }, onOutlineSection: { outlineSection = $0 }, onDiagramCopy: { diagram, format in copyDiagram(diagram, as: format) }, makeDrag: { [model] diagram, index, current in
                        DiagramDrag.make(diagram, fileName: DiagramDragName.forMarkdownDiagram(diagram, index: index, fileURL: model.fileURL), registry: model.registry, reusing: current)
                    }, onViewState: { editorViewState = $0 }, onError: { markdownEditorError = $0 }, onReady: {}, renderDiagram: { [model] source, renderer in try await model.renderEmbeddedDiagram(source, renderer: renderer) })
                }
            } else {
            HStack(spacing: 0) {
                VStack(alignment: .leading, spacing: 0) {
                    paneHeader("SOURCE", detail: model.fileURL?.lastPathComponent ?? (model.document.kind == .mermaid ? "Untitled.mmd" : "Untitled.puml"))
                    SourceCodeEditor(text: model.source, historyID: model.historyID, language: model.selectedRenderer, diagnostic: model.sourceDiagnostic, viewState: editorViewState, onViewState: { editorViewState = $0 }) { text, isUndoOrRedo in
                        model.editSource(text, isUndoOrRedo: isUndoOrRedo)
                    }
                    .onChange(of: model.source) { _, value in model.scheduleRender(value) }
                }
                .frame(minWidth: 350)
                Divider()
                VStack(alignment: .leading, spacing: 0) {
                    previewHeader
                    if let error = model.error {
                        ContentUnavailableView("Preview unavailable", systemImage: "exclamationmark.triangle", description: Text(error))
                    } else if !model.svg.isEmpty {
                        SVGPreview(svg: model.svg, zoom: Binding(get: { CGFloat(previewZoom) }, set: { previewZoom = $0 }), makeDrag: { [model] current in
                            let diagram = model.copyableDiagram
                            return DiagramDrag.make(diagram, fileName: diagram.map { DiagramDragName.forFile($0, fileURL: model.fileURL) } ?? "", registry: model.registry, reusing: current)
                        }) { format in copyDiagram(model.copyableDiagram, as: format) }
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
    }

    /// Lists the headings and diagrams. Selecting one scrolls the editor to
    /// it; the selection follows the section that holds the cursor.
    private var outlineSidebar: some View {
        let outline = model.outline
        let topLevel = outline.filter { $0.kind == .heading }.map(\.level).min() ?? 1
        let selection = Binding<String?>(get: { activeOutlineItemID }, set: { id in
            if let item = outline.first(where: { $0.id == id }) { revealOutlineItem(item) }
        })
        return List(selection: selection) {
            ForEach(outline) { item in
                outlineRow(item, isTopLevel: item.level == topLevel)
                    .padding(.leading, CGFloat(max(0, item.level - topLevel)) * 12)
                    .tag(item.id)
            }
        }
        .listStyle(.sidebar)
        .overlay {
            if outline.isEmpty {
                ContentUnavailableView("No Outline", systemImage: "list.bullet.indent", description: Text("Headings and diagrams appear here."))
            }
        }
    }

    private func outlineRow(_ item: MarkdownOutlineItem, isTopLevel: Bool) -> some View {
        Group {
            if item.kind == .diagram {
                Label(item.title, systemImage: "point.3.connected.trianglepath.dotted")
            } else {
                Text(item.title.isEmpty ? "Untitled Heading" : item.title)
                    .fontWeight(isTopLevel ? .semibold : .regular)
            }
        }
        .lineLimit(1)
        .help(item.title)
        .contextMenu {
            if item.kind == .diagram, let diagram = model.markdownDiagram(item.index) {
                ForEach(DiagramClipboard.Format.allCases, id: \.self) { format in
                    if format == .source { Divider() }
                    Button(format.menuTitle) { copyDiagram(diagram, as: format) }
                }
            }
        }
    }

    private func copyDiagram(_ diagram: DiagramSource?, as format: DiagramClipboard.Format) {
        copier.copy(diagram, as: format, registry: model.registry)
    }

    /// Prints the document with the print panel as a sheet on this window.
    private func printDocument() {
        guard let window = hostWindow.window, let content = model.printContent else { return }
        let title = hostWindow.document?.displayName ?? model.fileURL?.deletingPathExtension().lastPathComponent ?? "Untitled"
        Task {
            do { try await printer.print(content, title: title, on: window, registry: model.registry) }
            catch { printError = "Could not print: \(error.localizedDescription)" }
        }
    }

    /// The focused diagram, or else the heading of the section with the cursor.
    private var activeOutlineItemID: String? {
        if let diagramID = model.focusedDiagramID {
            return model.outline.first { $0.kind == .diagram && $0.index == diagramID }?.id
        }
        return model.outline.first { $0.kind == .heading && $0.index == outlineSection }?.id
    }

    private func revealOutlineItem(_ item: MarkdownOutlineItem) {
        if item.kind == .heading { outlineSection = item.index }
        outlineReveal = OutlineReveal(target: item.target, sequence: (outlineReveal?.sequence ?? 0) + 1)
    }

    private var statusBar: some View {
        let error = model.error, svg = model.svg, isMarkdownDocument = model.isMarkdownDocument, markdownRendering = model.markdownRendering
        // The preview and the source editor show the full message of a render error.
        let errorStatus = model.errorLine.map { "Render error on line \($0)" } ?? error
        return HStack {
            Circle().fill(error == nil && (!svg.isEmpty || isMarkdownDocument && !markdownRendering) ? Color.green : Color.orange).frame(width: 7, height: 7)
            Text(errorStatus ?? (isMarkdownDocument ? (markdownRendering ? "Rendering diagrams…" : "Markdown document ready") : (!svg.isEmpty ? "Rendered locally" : "Rendering…")))
                .lineLimit(1).truncationMode(.middle)
            Spacer()
            copyStatus
            Text("\(model.source.split(separator: "\n", omittingEmptySubsequences: false).count) lines")
                .foregroundStyle(.secondary)
        }
        .font(.system(size: 11))
        .padding(.horizontal, 14).padding(.vertical, 8)
    }

    /// The result of the last copy, shown for a few seconds.
    @ViewBuilder
    private var copyStatus: some View {
        switch copier.status {
        case .copying:
            Text("Copying…").foregroundStyle(.secondary)
        case .copied(let message):
            Label(message, systemImage: "checkmark.circle.fill").foregroundStyle(.secondary)
        case .failed(let message):
            Label(message, systemImage: "exclamationmark.triangle.fill")
                .foregroundStyle(.red)
                .lineLimit(1).truncationMode(.tail)
                .help(message)
        case nil:
            EmptyView()
        }
    }

    /// This window's commands. The menus call them through the focused scene
    /// value, so they only reach the key window.
    private var documentActions: DocumentActions {
        DocumentActions(
            isMarkdownDocument: model.isMarkdownDocument,
            selectedRenderer: model.selectedRenderer,
            canCopyDiagram: model.copyableDiagram != nil,
            canPrint: model.printContent != nil,
            canShareDocument: model.fileURL != nil,
            canReturnToDocument: isSelectionInspectorPresented,
            previewZoom: showsPreview ? CGFloat(previewZoom) : nil,
            export: { exporter.export($0) },
            copyDiagram: { copyDiagram(model.copyableDiagram, as: .image) },
            pageSetup: { if let window = hostWindow.window { printer.runPageLayout(on: window) } },
            print: { printDocument() },
            selectRenderer: { model.selectRenderer($0) },
            returnToDocument: { isSelectionInspectorPresented = false },
            setPreviewZoom: { previewZoom = $0 },
            share: { share($0) })
    }

    /// Shows the share picker for the document's file or for the diagram
    /// that Copy Diagram copies.
    private func share(_ item: DiagramShare.Item) {
        sharer.share(item, content: DiagramShare(model: model), registry: model.registry, document: hostWindow.document, window: hostWindow.window) { shareError = $0 }
    }

    /// Whether a diagram file's preview shows a diagram that can zoom.
    private var showsPreview: Bool {
        !model.isMarkdownDocument && model.error == nil && !model.svg.isEmpty
    }

    /// Kept apart from `body` so its modifier chain stays small enough to type-check.
    private var windowAlerts: some View {
        HostingWindowReader { window in
            hostWindow.window = window
            DispatchQueue.main.async {
                adoptUntitledFileType()
                watchFile()
            }
        }
            .alert("Print", isPresented: Binding(get: { printError != nil }, set: { if !$0 { printError = nil } })) {
                Button("OK") { printError = nil }
            } message: { Text(printError ?? "") }
            .alert("Share", isPresented: Binding(get: { shareError != nil }, set: { if !$0 { shareError = nil } })) {
                Button("OK") { shareError = nil }
            } message: { Text(shareError ?? "") }
            .alert("Download pandoc?", isPresented: Binding(get: { pandocPrompt != nil }, set: { if !$0 { pandocPrompt = nil } }), presenting: pandocPrompt) { format in
                Button("Download") { pandocDownloadExport = format }
                Button("Cancel", role: .cancel) {}
            } message: { _ in
                Text((PandocExecutable.outdatedNote().map { $0 + "\n\n" } ?? "") + "Word and OpenDocument export needs pandoc, a free document converter. Diagram Studio can download the official pandoc release for this Mac from GitHub (about 40 MB), check it, and keep it in its Application Support folder. If you install pandoc with Homebrew instead, Diagram Studio uses that.\n\nHTML and PDF export do not need pandoc.")
            }
            .sheet(item: $pandocDownloadExport) { format in
                PandocDownloadView {
                    pandocDownloadExport = nil
                    exporter.exportDocument(format)
                } onClose: { pandocDownloadExport = nil }
            }
    }

    @ViewBuilder
    private var selectionInspector: some View {
        Group {
            if let block = model.focusedDiagram {
                VStack(alignment: .leading, spacing: 0) {
                    paneHeader("DIAGRAM SOURCE", detail: "Diagram \(block.id + 1) · \(model.fileURL?.lastPathComponent ?? "Markdown")")
                    if let markdownDiagramError = model.markdownDiagramError {
                        Label(markdownDiagramError, systemImage: "exclamationmark.triangle.fill")
                            .font(.system(size: 12))
                            .foregroundStyle(.red)
                            .textSelection(.enabled)
                            .padding(.horizontal, 12).padding(.vertical, 8)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(Color.red.opacity(0.08))
                    }
                    SourceCodeEditor(text: model.focusedDiagramCode, textID: block.id, language: block.renderer, diagnostic: model.focusedDiagramDiagnostic) { code, isUndoOrRedo in
                        model.focusedDiagramCode = code
                        model.focusedDiagramCodeChanged(code, isUndoOrRedo: isUndoOrRedo)
                    }
                }
            } else {
                ContentUnavailableView("Nothing Selected", systemImage: "sidebar.right", description: Text("Select a diagram or another supported item to inspect it."))
            }
        }
    }

    private func prepareDocument() async {
        // A restored window shows its diagram again. A reload starts without a
        // selection but keeps the zoom, renderer and preview.
        restoredDiagram = preparedModel == nil && inspectedDiagram >= 0 ? inspectedDiagram : nil
        isSelectionInspectorPresented = false
        markdownEditorError = nil
        outlineSection = -1
        if let preparedModel, preparedModel !== model { model.adoptViewState(from: preparedModel) }
        preparedModel = model
        model.fileURLChanged(fileURL)
        model.setSystemAppearance(DiagramAppearance(colorScheme))
        let hostWindow = hostWindow
        // Web editors keep their own undo history, so edits mark the document
        // as edited directly instead of through the window's undo manager.
        // An undo or redo back to the saved text clears the edited state.
        model.onEdit = { restoresSavedFile in
            hostWindow.document?.updateChangeCount(restoresSavedFile ? .changeCleared : .changeDone)
        }
        adoptUntitledFileType()
        watchFile()
        #if DEBUG
        DebugControlServer.register(hostWindow, model: model, previewZoom: { CGFloat(previewZoom) }, setPreviewZoom: { previewZoom = $0 })
        #endif
        restoreInspectedDiagram()
        await model.prepareRenderer()
    }

    /// Opens the inspector on the diagram it showed before the app quit, once
    /// the document's diagrams are known.
    private func restoreInspectedDiagram() {
        guard let id = restoredDiagram, !model.markdownDiagrams.isEmpty else { return }
        restoredDiagram = nil
        focusDiagram(id)
    }

    /// Reloads or asks when another app changes, moves or deletes the file.
    private func watchFile() {
        fileMonitor.watch(hostWindow) { [model] in model.document.data }
    }

    /// An untitled document saves as its own kind, not as the app's first type.
    /// The window may get its document after the view appears, so this runs
    /// again when the window is known.
    private func adoptUntitledFileType() {
        guard fileURL == nil, let document = hostWindow.document else { return }
        document.fileType = model.document.kind.contentType.identifier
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
                Button { sendMarkdownCommand("insertMermaid") } label: {
                    Label("Mermaid", systemImage: "flowchart")
                }
                .help("Insert a ready-to-render Mermaid diagram")
            }
        }
    }

    /// Share offers the document's file and the diagram that Copy Diagram
    /// copies, in every window. See `DiagramSharer` for where the picker opens.
    private var shareToolbarItem: some ToolbarContent {
        let actions = documentActions
        return ToolbarItem(placement: .primaryAction) {
            Menu {
                ForEach(DiagramShare.Item.allCases, id: \.self) { item in
                    Button(item.menuTitle) { share(item) }.disabled(!actions.canShare(item))
                }
            } label: {
                Label("Share", systemImage: "square.and.arrow.up")
            }
            .help("Share the document or the diagram")
            .disabled(!DiagramShare.Item.allCases.contains(where: actions.canShare))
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
            Button { previewZoom = PreviewZoom.zoomed(previewZoom, by: -1) } label: { Image(systemName: "minus.magnifyingglass") }
                .help("Zoom out").disabled(model.svg.isEmpty || !PreviewZoom.canZoomOut(previewZoom))
            Text(previewZoom <= 0 ? "Fit" : "\(Int(previewZoom * 100))%")
                .font(.system(size: 10, design: .monospaced)).frame(minWidth: 38)
            Button { previewZoom = PreviewZoom.zoomed(previewZoom, by: 1) } label: { Image(systemName: "plus.magnifyingglass") }
                .help("Zoom in").disabled(model.svg.isEmpty || !PreviewZoom.canZoomIn(previewZoom))
            Button("Fit") { previewZoom = PreviewZoom.fit }.help("Fit diagram to preview pane").disabled(model.svg.isEmpty)
            Button("100%") { previewZoom = PreviewZoom.actualSize }.help("Show diagram at actual size").disabled(model.svg.isEmpty)
        }
        .buttonStyle(.borderless)
        .padding(.horizontal, 14).padding(.vertical, 8)
        .background(.quaternary.opacity(0.35))
    }

    private func focusDiagram(_ id: Int) {
        guard model.focusDiagram(id) else { return }
        previewZoom = PreviewZoom.fit
        isSelectionInspectorPresented = true
    }

}

final class WeakWindow {
    weak var window: NSWindow?

    /// The system document that owns the window.
    var document: NSDocument? { window.flatMap { NSDocumentController.shared.document(for: $0) } }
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
    /// Prepares a drag of the diagram when the user presses it. It gets the
    /// current drag, to reuse it.
    var makeDrag: (DiagramDrag?) -> DiagramDrag? = { _ in nil }
    /// Copies the diagram with a command from the preview's context menu.
    var onCopy: (DiagramClipboard.Format) -> Void = { _ in }

    func makeCoordinator() -> Coordinator { Coordinator() }
    func makeNSView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.userContentController.add(context.coordinator, name: "zoom")
        configuration.userContentController.add(context.coordinator, name: "diagramPress")
        let view = DiagramMenuWebView(frame: .zero, configuration: configuration)
        view.copyAction = { [weak coordinator = context.coordinator] in coordinator?.onCopy }
        view.navigationDelegate = context.coordinator
        view.setValue(false, forKey: "drawsBackground")
        context.coordinator.webView = view
        context.coordinator.previewView = view
        // The page shows the SVG as an image, so the SVG cannot run scripts.
        if let page = WebPagePolicy.bundledPage("Preview") {
            context.coordinator.page = page
            view.loadFileURL(page, allowingReadAccessTo: page.deletingLastPathComponent())
        }
        return view
    }
    func updateNSView(_ view: WKWebView, context: Context) {
        context.coordinator.zoomBinding = $zoom
        context.coordinator.onCopy = onCopy
        context.coordinator.makeDrag = makeDrag
        context.coordinator.update(svg: svg, zoom: zoom)
    }

    final class Coordinator: NSObject, WKScriptMessageHandler, WKNavigationDelegate {
        weak var webView: WKWebView?
        var page: URL?
        var zoomBinding: Binding<CGFloat>?
        var onCopy: ((DiagramClipboard.Format) -> Void)?
        weak var previewView: DiagramMenuWebView?
        var makeDrag: (DiagramDrag?) -> DiagramDrag? = { _ in nil }
        private var isLoaded = false
        private var desired: (svg: String, zoom: CGFloat) = ("", 0)
        /// What the page shows, so the same SVG is not sent again.
        private var shown: (svg: String, zoom: CGFloat)?

        func update(svg: String, zoom: CGFloat) {
            desired = (svg, zoom)
            guard isLoaded, let webView else { return }
            if shown?.svg != svg {
                webView.callAsyncJavaScript("showDiagram(svg, zoom)", arguments: ["svg": svg, "zoom": Double(zoom)], in: nil, in: .page)
            } else if shown?.zoom != zoom {
                webView.evaluateJavaScript("window.setZoom(\(Double(zoom)))")
            }
            shown = desired
        }

        func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
            // A press on the diagram prepares its drag.
            if message.name == "diagramPress", let previewView {
                previewView.pendingDrag = makeDrag(previewView.pendingDrag)
                return
            }
            guard message.name == "zoom", let number = message.body as? NSNumber else { return }
            zoomBinding?.wrappedValue = CGFloat(number.doubleValue)
        }

        func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
            WebPagePolicy.decide(navigationAction, page: page, decisionHandler: decisionHandler)
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            isLoaded = true
            shown = nil
            update(svg: desired.svg, zoom: desired.zoom)
        }
    }
}

extension DiagramAppearance {
    init(_ colorScheme: ColorScheme) {
        self = colorScheme == .dark ? .dark : .light
    }
}

/// Shows the pandoc download that an export waits for. It calls `onReady`
/// when pandoc is ready, so the export continues.
struct PandocDownloadView: View {
    let onReady: () -> Void
    let onClose: () -> Void
    @ObservedObject private var setup = PandocSetup.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Downloading pandoc").font(.headline)
            if let progress = setup.progress {
                ProgressView(value: progress)
                Text("\(setup.status) \(Int(progress * 100))%").font(.caption).foregroundStyle(.secondary)
            } else {
                Text(setup.status).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
            }
            HStack {
                Spacer()
                if setup.isDownloading {
                    Button("Cancel", role: .cancel) { setup.cancel() }
                } else {
                    Button("Close", role: .cancel) { onClose() }
                }
            }
        }
        .padding(20)
        .frame(width: 400)
        .task {
            if await setup.install() { onReady() }
        }
    }
}

/// Settings for the pandoc that Word and OpenDocument export use.
private struct PandocSettings: View {
    @ObservedObject private var setup = PandocSetup.shared

    var body: some View {
        Text("Word and OpenDocument export").font(.subheadline.weight(.medium))
        Text("These exports use pandoc, a free document converter under the GPL. HTML and PDF export do not need it.")
            .font(.caption).foregroundStyle(.secondary)
        HStack {
            Button(setup.isDownloading ? "Downloading…" : (setup.executable?.isDownloaded == true ? "Update pandoc" : "Download pandoc")) {
                Task { await setup.install() }
            }.disabled(setup.isDownloading)
            if let progress = setup.progress {
                ProgressView(value: progress).frame(width: 120)
                Button("Cancel") { setup.cancel() }
            } else if let executable = setup.executable {
                Text(executable.isDownloaded ? "pandoc \(executable.version ?? "") is installed" : "Using \(executable.path)").foregroundStyle(.secondary)
            } else {
                Text("pandoc is not installed").foregroundStyle(.secondary)
            }
        }
        if setup.executable == nil, let note = PandocExecutable.outdatedNote() {
            Text(note).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
        }
        if !setup.status.isEmpty { Text(setup.status).font(.caption).foregroundStyle(.secondary).textSelection(.enabled) }
    }
}

struct SettingsView: View {
    @AppStorage(PlantUMLEngine.jarPathKey) private var jarPath = ""
    @AppStorage(PlantUMLEngine.nativePathKey) private var nativePath = ""
    @AppStorage(DiagramAppearanceSetting.key) private var appearance = DiagramAppearanceSetting.system
    @State private var installing = false
    @State private var status = ""
    @State private var cacheSize = 0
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
                if !nativePath.isEmpty {
                    if FileManager.default.isExecutableFile(atPath: nativePath) {
                        Text("Native engine installed").foregroundStyle(.secondary)
                    } else {
                        Text("The native engine is missing. Click Update PlantUML.").foregroundStyle(.red)
                    }
                }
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
            if !jarPath.isEmpty, !FileManager.default.fileExists(atPath: jarPath) {
                Text("There is no file at this path. Choose the PlantUML JAR again.").font(.caption).foregroundStyle(.red)
            }
            Link("PlantUML releases and checksum details", destination: URL(string: "https://github.com/plantuml/plantuml/releases")!)
            Divider()
            Picker("Diagram appearance:", selection: $appearance) {
                ForEach(DiagramAppearanceSetting.allCases) { Text($0.displayName).tag($0) }
            }
            .fixedSize()
            Text("Applies to the preview and to diagrams in Markdown documents. Exports are always light.")
                .font(.caption).foregroundStyle(.secondary)
            Divider()
            PandocSettings()
            Divider()
            HStack {
                Text("Rendered diagrams are cached on disk: \(ByteCountFormatter.string(fromByteCount: Int64(cacheSize), countStyle: .file))")
                    .foregroundStyle(.secondary)
                Button("Clear Cache") {
                    RenderCache.shared.clear()
                    cacheSize = RenderCache.shared.diskSize()
                }.disabled(cacheSize == 0)
            }
            Spacer()
        }.padding(22)
        .onAppear { cacheSize = RenderCache.shared.diskSize() }
    }
}
