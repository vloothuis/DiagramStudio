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
    /// The scale that the preview page fitted the diagram to, for zooming from Fit.
    @State private var previewFitScale: CGFloat = PreviewZoom.actualSize
    /// The preview's scroll position, for a new preview pane after an error.
    @State private var previewScroll: CGPoint?
    /// False until the first zoom of the window, which is not announced.
    @State private var announcesZoom = false
    /// The editor's scroll position and selection. See `EditorViewState`.
    @SceneStorage("editorViewState") private var editorViewState = ""
    /// The Markdown diagram that the inspector shows, or -1.
    @SceneStorage("inspectedDiagram") private var inspectedDiagram = -1
    /// The diagram to show in the inspector once the document's diagrams are known.
    @State private var restoredDiagram: Int?
    @State private var alertMessage = ""
    @State private var markdownEditorError: String?
    @State private var markdownCommand = ""
    @State private var markdownCommandPayload = ""
    @State private var markdownCommandSequence = 0
    @State private var markdownFormatState = MarkdownFormattingState()
    @State private var isSelectionInspectorPresented = false
    /// What the inspector shows: the selected diagram or the findings.
    @SceneStorage("inspectorTab") private var inspectorTab = InspectorTab.diagram
    /// The outline sidebar's visibility, the same for all windows.
    @AppStorage(ContentView.showsOutlineKey) private var showsOutline = true
    /// The heading whose section holds the cursor, or -1 before the first heading.
    @State private var outlineSection = -1
    @State private var outlineReveal: OutlineReveal?
    @State private var fileMonitor = ExternalFileMonitor()
    /// The model this window showed before Revert or a reload replaced it.
    @State private var preparedModel: DiagramDocumentModel?
    @StateObject private var copier = DiagramCopier()
    /// Where Edit > Copy for <destination> copies to. Each saved file
    /// keeps its own. See `CopyDestinationStore`.
    @State private var copyDestination = CopyDestinationStore().destination(for: nil)
    /// Runs the scripts of the Scripts menu on this window's document.
    @StateObject private var scriptSession = ScriptSession()
    @StateObject private var checkerSession = CheckerSession()
    @StateObject private var assistant = AssistantSession()
    @StateObject private var review = ReviewSession()
    @StateObject private var comments = CommentSession()
    @StateObject private var liveView = LiveViewSession()
    @ObservedObject private var handoff = AgentHandoffServer.shared
    @State private var printer = DocumentPrinter()
    @State private var printError: String?
    @State private var sharer = DiagramSharer()
    @State private var shareError: String?
    /// The Markdown diagram that fills the editor area, or nil. See `DiagramExpansion`.
    @State private var expandedDiagram: Int?
    /// Whether a diagram file's preview fills the window, without the source editor.
    @State private var isPreviewExpanded = false
    /// The diagram that the Markdown editor reports as selected or under the pointer.
    @State private var reportedExpandTarget: Int?
    /// Changes to give the Markdown editor or the preview the keyboard focus.
    @State private var markdownFocusRequest = 0
    @State private var previewFocusRequest = 0
    /// The source line that a click on a diagram element asked to show.
    @State private var sourceReveal: SourceReveal?
    /// The window's appearance. Diagrams render dark in a dark window.
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.openSettings) private var openSettings
    // The display settings in System Settings > Accessibility.
    @Environment(\.accessibilityDifferentiateWithoutColor) private var differentiateWithoutColor
    @AppStorage(EditorTextSize.key) private var editorTextSize = 1.0

    static let showsOutlineKey = "showsOutline"

    private var exporter: DiagramExporter {
        DiagramExporter(model: model, onError: { alertMessage = $0 }, comments: model.isMarkdownDocument ? comments.openComments : [])
    }

    var body: some View {
        documentLayout
        .frame(minWidth: 800, minHeight: 520)
        .inspector(isPresented: $isSelectionInspectorPresented) {
            inspectorContent
                .inspectorColumnWidth(min: 280, ideal: 360, max: 560)
        }
        .onChange(of: showsFindings, initial: true) { _, shows in checkerSession.isPanelVisible = shows }
        // Each document kind has its own customisable toolbar. A Markdown
        // window also has the split view's sidebar button for the outline.
        .toolbar(id: currentToolbar.id) { documentToolbar }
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
        .onAppear {
            // A `copy: slack` line in the front matter wins over the remembered destination.
            copyDestination = MarkdownFrontMatter(model.document.text)?.value(forKey: "copy").flatMap { CopyDestination(rawValue: $0.lowercased()) }
                ?? CopyDestinationStore().destination(for: fileURL)
        }
        .onChange(of: fileURL) { _, url in
            if let url { CopyDestinationStore().remember(copyDestination, for: url) }
            model.fileURLChanged(url)
            watchFile()
            review.documentOpened()
            comments.documentOpened()
        }
        .background { windowAlerts }
        // The inspector shows the focused diagram, so closing it ends the focus.
        .onChange(of: isSelectionInspectorPresented) { _, presented in if !presented { model.clearDiagramFocus() } }
        .onChange(of: model.focusedDiagramID) { _, id in if restoredDiagram == nil { inspectedDiagram = id ?? -1 } }
        .onChange(of: model.markdownDiagrams.count) {
            restoreInspectedDiagram()
            // An expanded diagram that was deleted closes.
            if let expandedDiagram, model.markdownDiagram(expandedDiagram) == nil { collapseDiagram() }
        }
        // VoiceOver reads render errors and copy results, which appear
        // without the focus moving to them.
        .onChange(of: model.error) { _, error in
            guard !model.isMarkdownDocument else { return }
            if let error {
                let detail = model.errorLine.map { String(localized: "Render error on line \($0).") } ?? error
                announce(String(localized: "Preview unavailable. \(detail)"), about: "preview")
            }
            else { AccessibilityAnnouncer.clear(announcementSubject("preview")) }
        }
        .onChange(of: copier.status) { _, status in
            switch status {
            case .copied(let message), .failed(let message): announce(message, about: "copy")
            default: AccessibilityAnnouncer.clear(announcementSubject("copy"))
            }
        }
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

    /// Whether this document opens in the native Buttermilk editor. It is
    /// decided when a document loads, so typing a diagram fence does not
    /// switch editors.
    @State private var usesButtermilk = false

    private func chooseMarkdownEditor() {
        #if canImport(ButtermilkView)
        usesButtermilk = model.isMarkdownDocument && ButtermilkEditorSetting.applies(to: model.source)
        #endif
    }

    @ViewBuilder private var buttermilkEditor: some View {
        #if canImport(ButtermilkView)
        ButtermilkMarkdownEditorView(markdown: model.source, historyID: model.historyID, command: markdownCommand, commandPayload: markdownCommandPayload, commandSequence: markdownCommandSequence, textScale: editorTextSize,
                                     onFormattingState: { markdownFormatState = $0 },
                                     onChange: { value, isUndoOrRedo in model.markdownChanged(value, isUndoOrRedo: isUndoOrRedo) },
                                     onError: { markdownEditorError = $0 }, onReady: {},
                                     renderDiagram: { [model] source, renderer in try await model.renderPreview(source, renderer: renderer) })
        #endif
    }

    private var editorLayout: some View {
        editorStack
            .onAppear { chooseMarkdownEditor() }
            .onChange(of: model.historyID) { chooseMarkdownEditor() }
    }

    private var editorStack: some View {
        VStack(spacing: 0) {
            if model.isMarkdownDocument {
                if let markdownEditorError {
                    ContentUnavailableView("Markdown editor couldn't start", systemImage: "exclamationmark.triangle", description: Text(markdownEditorError))
                } else if usesButtermilk {
                    buttermilkEditor
                } else {
                    MilkdownEditorView(markdown: model.source, historyID: model.historyID, command: markdownCommand, commandPayload: markdownCommandPayload, commandSequence: markdownCommandSequence, deferDocumentUpdate: model.focusedDiagramID != nil, focusedDiagramUpdate: model.focusedDiagramID.map { FocusedDiagramUpdate(index: $0, source: model.focusedDiagramCode) }, diagramRevision: model.diagramRevision, outlineReveal: outlineReveal, viewState: editorViewState, onFormattingState: { markdownFormatState = $0 }, onChange: { value, isUndoOrRedo in
                        model.markdownChanged(value, isUndoOrRedo: isUndoOrRedo)
                    }, onDiagramFocus: { id in focusDiagram(id) }, onDiagramBlur: { model.clearDiagramFocus() }, onDiagramRenderFailure: { id, message, line in
                        model.diagramRenderFailed(id, message: message, line: line)
                        let detail = line.map { String(localized: "Error on line \($0).") } ?? message
                        announce(String(localized: "Diagram \(id + 1) could not be rendered. \(detail)"), about: "diagram \(id)")
                    }, onDiagramRendered: { AccessibilityAnnouncer.clear(announcementSubject("diagram \($0)")) }, textScale: editorTextSize, onOutlineSection: { outlineSection = $0 }, onDiagramCopy: { [model] diagram, format in copyDiagram(diagram.in(model.includeFolder), as: format) }, makeDrag: { [model] diagram, index, current in
                        DiagramDrag.make(diagram.in(model.includeFolder), fileName: DiagramDragName.forMarkdownDiagram(diagram, index: index, fileURL: model.fileURL), registry: model.registry, reusing: current)
                    }, onViewState: { editorViewState = $0 }, expandedDiagram: expandedDiagram, destination: copyDestination, focusRequest: markdownFocusRequest, onDiagramExpand: { expandDiagram($0) }, onExpandTarget: { reportedExpandTarget = $0 },
                    onDiagramElementClick: { index, source, renderer, hits in
                        guard model.focusedDiagramID == index else { return }
                        revealSource(of: hits, in: source, renderer: renderer, textID: index, focus: true)
                    },
                    onGhostTextRequest: { [assistant] id, before, after in assistant.answerGhostText(id: id, before: before, after: after) },
                    onError: { markdownEditorError = $0 }, onReady: { [assistant] in assistant.applyGhostText() }, renderDiagram: { [model] source, renderer in try await model.renderEmbeddedDiagram(source, renderer: renderer) },
                    onWebView: { [scriptSession, checkerSession, assistant] in
                        scriptSession.editor = $0
                        checkerSession.editor = $0
                        assistant.editor = $0
                    })
                    // The editor stays, hidden, under an expanded diagram.
                    .accessibilityHidden(expandedDiagram != nil)
                    .overlay {
                        if let expandedDiagram {
                            ExpandedDiagramView(model: model, index: expandedDiagram, zoom: previewZoomBinding, fitScale: $previewFitScale,
                                                onCopy: { copyDiagram($0, as: $1) }, onCollapse: { collapseDiagram() },
                                                onElementClick: { diagram, hits in
                                                    // The inspector opens beside the expanded diagram, at the clicked element.
                                                    if model.focusedDiagramID != expandedDiagram { focusDiagram(expandedDiagram) }
                                                    revealSource(of: hits, in: diagram.source, renderer: diagram.renderer, textID: expandedDiagram, focus: true)
                                                })
                        }
                    }
                }
            } else {
            HStack(spacing: 0) {
                VStack(alignment: .leading, spacing: 0) {
                    paneHeader(String(localized: "Source"), detail: model.fileURL?.lastPathComponent ?? String(localized: "Untitled") + (model.document.kind == .mermaid ? ".mmd" : ".puml"))
                    SourceCodeEditor(text: model.source, historyID: model.historyID, language: model.selectedRenderer, diagnostic: model.sourceDiagnostic, viewState: editorViewState, onViewState: { editorViewState = $0 }, textScale: editorTextSize,
                                     reveal: sourceReveal, onWebView: { [scriptSession, checkerSession, assistant] in
                        scriptSession.editor = $0
                        checkerSession.editor = $0
                        assistant.editor = $0
                    }) { text, isUndoOrRedo in
                        model.editSource(text, isUndoOrRedo: isUndoOrRedo)
                    }
                    .onChange(of: model.source) { _, value in model.scheduleRender(value) }
                }
                // Each pane is a group, so VoiceOver reads its header with its content.
                .accessibilityElement(children: .contain)
                .accessibilityLabel("Source")
                // An expanded preview hides the source editor but keeps it,
                // with its undo history and selection.
                .frame(minWidth: isPreviewExpanded ? 0 : 350, maxWidth: isPreviewExpanded ? 0 : .infinity)
                .opacity(isPreviewExpanded ? 0 : 1)
                .accessibilityHidden(isPreviewExpanded)
                if !isPreviewExpanded { Divider() }
                VStack(alignment: .leading, spacing: 0) {
                    previewHeader
                    if let error = model.error {
                        ContentUnavailableView {
                            Label("Preview unavailable", systemImage: "exclamationmark.triangle")
                        } description: {
                            Text(error)
                        } actions: {
                            suggestFixButton
                        }
                    } else if !model.svg.isEmpty {
                        SVGPreview(svg: model.svg, description: model.previewDescription?.text ?? String(localized: "Diagram"), zoom: previewZoomBinding, fitScale: $previewFitScale, scroll: $previewScroll, makeDrag: { [model] current in
                            let diagram = model.copyableDiagram
                            return DiagramDrag.make(diagram, fileName: diagram.map { DiagramDragName.forFile($0, fileURL: model.fileURL) } ?? "", registry: model.registry, reusing: current)
                        }, onCopy: { format in copyDiagram(model.copyableDiagram, as: format) }, focusRequest: previewFocusRequest, onEscape: isPreviewExpanded ? { collapseDiagram() } : nil,
                        // The source editor selects the clicked element's line; the
                        // preview keeps the keyboard focus, so its keys still scroll.
                        // An expanded preview hides the source, so a click does nothing.
                        onElementClick: isPreviewExpanded ? nil : { hits in
                            revealSource(of: hits, in: model.source, renderer: model.selectedRenderer, textID: 0, focus: false)
                        },
                        // A double-click offers to rename the element, when it maps to a name.
                        onElementDoubleClick: isPreviewExpanded ? nil : { [assistant] hits, view, point in
                            let source = model.source, renderer = model.selectedRenderer
                            guard let target = DiagramRename.target(for: hits, source: source, renderer: renderer) else { return }
                            DiagramRenamePopover.show(target, at: point, in: view) { name in
                                await DiagramRenamePopover.apply(target, to: name, source: source, renderer: renderer, editor: assistant.editor)
                            }
                        })
                    } else {
                        ContentUnavailableView("Waiting for preview", systemImage: "arrow.triangle.2.circlepath")
                    }
                }
                .accessibilityElement(children: .contain)
                .accessibilityLabel("Preview")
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
                Text(item.title.isEmpty ? String(localized: "Untitled Heading") : item.title)
                    .fontWeight(isTopLevel ? .semibold : .regular)
            }
        }
        .lineLimit(1)
        .help(item.title)
        // VoiceOver reads the kind after the title, such as "Heading level 2"
        // or "Diagram, Mermaid flowchart".
        .accessibilityElement(children: .combine)
        .accessibilityLabel(item.title.isEmpty ? String(localized: "Untitled Heading") : item.title)
        .accessibilityValue(outlineRowValue(item))
        .contextMenu {
            if item.kind == .diagram, let diagram = model.markdownDiagram(item.index) {
                ForEach(DiagramClipboard.Format.allCases, id: \.self) { format in
                    if format == .source { Divider() }
                    Button(format.menuTitle) { copyDiagram(diagram, as: format) }
                }
            }
        }
    }

    private func outlineRowValue(_ item: MarkdownOutlineItem) -> String {
        guard item.kind == .diagram else { return String(localized: "Heading level \(item.level)") }
        guard let diagram = model.markdownDiagram(item.index) else { return String(localized: "Diagram") }
        return String(localized: "Diagram, \(DiagramDescription.kind(source: diagram.source, renderer: diagram.renderer))")
    }

    /// Asks VoiceOver to read a message about a subject of this window.
    private func announce(_ message: String, about subject: String) {
        AccessibilityAnnouncer.announce(message, about: announcementSubject(subject), in: hostWindow.window)
    }

    private func announcementSubject(_ subject: String) -> String {
        "\(ObjectIdentifier(hostWindow)) \(subject)"
    }

    private func copyDiagram(_ diagram: DiagramSource?, as format: DiagramClipboard.Format) {
        copier.copy(diagram, as: format, registry: model.registry)
    }

    private func setCopyDestination(_ destination: CopyDestination) {
        copyDestination = destination
        CopyDestinationStore().remember(destination, for: model.fileURL)
    }

    /// Edit > Copy for <destination>.
    private func copyForDestination() {
        copier.copy(for: copyDestination, content: { await copyContent(for: copyDestination) }, registry: model.registry)
    }

    /// What Copy for <destination> copies: a diagram file, the selected
    /// diagram for an image, or else the Markdown selection or document.
    private func copyContent(for destination: CopyDestination) async -> CopyForDestinationContent? {
        guard model.isMarkdownDocument else { return model.copyableDiagram.map { .diagram($0) } }
        if destination == .png || destination == .svg, let diagram = model.copyableDiagram { return .diagram(diagram) }
        var markdown = model.source
        if let editor = scriptSession.editor,
           let selection = try? await editor.callAsyncJavaScript("return window.diagramStudio?.assistantSelection?.() ?? null", arguments: [:], contentWorld: .page) as? [String: Any],
           let selected = selection["markdown"] as? String, !selected.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            markdown = selected
        }
        guard !markdown.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return .markdown(markdown, folder: model.includeFolder)
    }

    /// Prints the document with the print panel as a sheet on this window.
    private func printDocument() {
        guard let window = hostWindow.window, let content = model.printContent else { return }
        let title = hostWindow.document?.displayName ?? model.fileURL?.deletingPathExtension().lastPathComponent ?? String(localized: "Untitled")
        Task {
            do { try await printer.print(content, title: title, on: window, registry: model.registry) }
            catch { printError = String(localized: "Could not print: \(error.localizedDescription)") }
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
        collapseDiagram()
        if item.kind == .heading { outlineSection = item.index }
        outlineReveal = OutlineReveal(target: item.target, sequence: (outlineReveal?.sequence ?? 0) + 1)
    }

    private var statusBar: some View {
        let error = model.error, svg = model.svg, isMarkdownDocument = model.isMarkdownDocument, markdownRendering = model.markdownRendering
        // The preview and the source editor show the full message of a render error.
        let errorStatus = model.errorLine.map { String(localized: "Render error on line \($0)") } ?? error
        let isReady = error == nil && (!svg.isEmpty || isMarkdownDocument && !markdownRendering)
        return HStack {
            // With Differentiate Without Color the state also has a shape.
            Group {
                if differentiateWithoutColor {
                    Image(systemName: error != nil ? "exclamationmark.triangle.fill" : isReady ? "checkmark.circle.fill" : "clock")
                        .foregroundStyle(error != nil ? Color.orange : isReady ? Color.green : Color.secondary)
                } else {
                    Circle().fill(isReady ? Color.green : Color.orange).frame(width: 7, height: 7)
                }
            }
            .accessibilityHidden(true)
            Text(errorStatus ?? (isMarkdownDocument ? (markdownRendering ? String(localized: "Rendering diagrams…") : String(localized: "Markdown document ready"))
                : (!svg.isEmpty ? String(localized: "Rendered locally") : String(localized: "Rendering…"))))
                .lineLimit(1).truncationMode(.middle)
            Spacer()
            copyStatus
            destinationPicker
            Text("\(model.source.split(separator: "\n", omittingEmptySubsequences: false).count) lines")
                .foregroundStyle(.secondary)
        }
        .font(.system(size: 11))
        .padding(.horizontal, 14).padding(.vertical, 8)
    }

    /// The window's copy destination. Edit > Copy for <destination> uses it.
    private var destinationPicker: some View {
        Menu {
            Picker("Copy Destination", selection: Binding(get: { copyDestination }, set: { setCopyDestination($0) })) {
                ForEach(CopyDestination.allCases) { Label($0.title, systemImage: $0.symbol).tag($0) }
            }
            .pickerStyle(.inline)
            Divider()
            Button(copyDestination.copyTitle) { copyForDestination() }
        } label: {
            Label(copyDestination.title, systemImage: copyDestination.symbol)
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .help(String(localized: "Copy destination: \(copyDestination.title)"))
        .accessibilityLabel(String(localized: "Copy destination"))
        .accessibilityValue(copyDestination.title)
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
            // Reading the text here would update the window on each edit.
            canShareMarkdown: model.isMarkdownDocument,
            canReturnToDocument: isSelectionInspectorPresented,
            canExpandDiagram: model.isMarkdownDocument ? expandTarget != nil : true,
            isDiagramExpanded: isDiagramExpanded,
            previewZoom: showsPreview || expandedDiagram != nil ? CGFloat(previewZoom) : nil,
            previewFitScale: previewFitScale,
            markdownTable: markdownTable,
            canInsertTable: model.isMarkdownDocument && canFormat && markdownFormatState.table == nil,
            canRunScripts: scriptSession.running == nil && markdownEditorError == nil,
            canConvertQuotes: model.isMarkdownDocument && canFormat,
            export: { exporter.export($0) },
            copyDiagram: { copyDiagram(model.copyableDiagram, as: .image) },
            copyDestination: copyDestination,
            setCopyDestination: { setCopyDestination($0) },
            copyForDestination: { copyForDestination() },
            pageSetup: { if let window = hostWindow.window { printer.runPageLayout(on: window) } },
            print: { printDocument() },
            selectRenderer: { model.selectRenderer($0) },
            returnToDocument: { isSelectionInspectorPresented = false },
            setPreviewZoom: { previewZoom = $0 },
            toggleDiagramExpansion: { toggleDiagramExpansion() },
            share: { share($0) },
            runTableCommand: { sendMarkdownCommand($0.rawValue) },
            insertTable: { sendMarkdownCommand("insertTable", payload: $0.payload) },
            runScript: { [scriptSession] script in Task { await scriptSession.run(script) } },
            convertQuotes: { sendMarkdownCommand($0.rawValue) },
            revealFinding: { [checkerSession] direction in Task { await checkerSession.revealFinding(direction) } },
            showsFindings: showsFindings,
            toggleFindings: { toggleFindings() },
            exportFindingsReport: { [checkerSession] in FindingsReportExporter.run(checkerSession) },
            assistant: assistantActions,
            canShareLiveView: liveView.isAvailable && !model.isMarkdownDocument,
            isSharingLiveView: liveView.isSharing,
            showLiveView: { liveView.isSheetPresented = true },
            isAgentWaiting: handoff.isWaiting(for: model),
            handBack: { handoff.handBack(model) })
    }

    /// The title viewers of the live view see.
    private var liveViewTitle: String {
        hostWindow.document?.displayName ?? model.fileURL?.deletingPathExtension().lastPathComponent ?? String(localized: "Untitled")
    }

    /// The diagram as viewers see it: light, with named font fallbacks.
    private func liveViewSVG() async -> String {
        (try? await model.lightSVG()) ?? model.svg
    }

    /// The Assistant menu's commands for this window.
    private var assistantActions: AssistantActions {
        let configured = assistant.isConfigured
        let markdown = model.isMarkdownDocument && markdownEditorError == nil && canFormat
        return AssistantActions(
            isConfigured: configured,
            canSuggestFix: configured && assistant.canSuggestFix,
            canDescribe: configured,
            canWrite: configured && markdown,
            canCheck: configured && model.isMarkdownDocument && !assistant.checkerRunning,
            canSuggestNextWords: configured && markdown && assistant.offersGhostText,
            suggestFix: { [assistant] in assistant.suggestFix() },
            describeDiagram: { [assistant] in assistant.describeDiagram(fromSelection: $0) },
            suggestWords: { [assistant] in assistant.suggestWords() },
            helpWithSentence: { [assistant] in assistant.helpWithSentence() },
            suggestNextWords: { [assistant] in assistant.requestGhostText() },
            runChecker: { [assistant] in assistant.runChecker() },
            showPlan: {
                inspectorTab = .plan
                isSelectionInspectorPresented = true
            },
            canAddComment: model.isMarkdownDocument && markdownEditorError == nil,
            addComment: { [comments] in
                inspectorTab = .comments
                isSelectionInspectorPresented = true
                comments.beginAdd()
            },
            canReview: model.isMarkdownDocument && markdownEditorError == nil && !review.isRunning,
            review: { [review] in
                inspectorTab = .review
                isSelectionInspectorPresented = true
                review.showSheet()
            },
            canRunDiagramAction: configured && assistant.canRunDiagramAction,
            customDiagramActions: assistant.service.diagramActions,
            runDiagramAction: { [assistant] in assistant.runDiagramAction($0) })
    }

    /// Whether the inspector shows the findings panel. A diagram file's
    /// inspector has no diagram tab, so it always shows the findings.
    private var showsFindings: Bool {
        isSelectionInspectorPresented && (inspectorTab == .findings || !model.isMarkdownDocument)
    }

    /// Scripts > Show Findings and the Findings toolbar item.
    private func toggleFindings() {
        if showsFindings {
            isSelectionInspectorPresented = false
        } else {
            inspectorTab = .findings
            isSelectionInspectorPresented = true
        }
    }

    /// What the table commands can do at the Markdown editor's cursor, or nil
    /// when they are disabled.
    private var markdownTable: MarkdownTableState? {
        model.isMarkdownDocument && canFormat ? markdownFormatState.table : nil
    }

    /// Shows the share picker for the document's file or for the diagram
    /// that Copy Diagram copies.
    private func share(_ item: DiagramShare.Item) {
        sharer.share(item, content: DiagramShare(model: model), registry: model.registry, document: hostWindow.document, window: hostWindow.window) { shareError = $0 }
    }

    /// Whether a diagram fills the editor area. See `DiagramExpansion`.
    private var isDiagramExpanded: Bool { model.isMarkdownDocument ? expandedDiagram != nil : isPreviewExpanded }

    /// The Markdown diagram that View > Expand Diagram expands.
    private var expandTarget: Int? {
        DiagramExpansion.target(inspected: model.focusedDiagramID, reported: reportedExpandTarget, diagrams: model.markdownDiagrams)
    }

    /// View > Expand Diagram and Collapse Diagram.
    private func toggleDiagramExpansion() {
        if isDiagramExpanded { return collapseDiagram() }
        if model.isMarkdownDocument {
            if let expandTarget { expandDiagram(expandTarget) }
        } else {
            isPreviewExpanded = true
            previewFocusRequest += 1
        }
    }

    /// Shows a Markdown diagram in the whole editor area, fitted to it.
    private func expandDiagram(_ index: Int) {
        guard model.isMarkdownDocument, model.markdownDiagram(index) != nil else { return }
        previewZoom = PreviewZoom.fit
        expandedDiagram = index
    }

    /// Returns to the document, or to the source editor of a diagram file.
    /// The Markdown editor gets the keyboard focus back.
    private func collapseDiagram() {
        if expandedDiagram != nil {
            expandedDiagram = nil
            markdownFocusRequest += 1
        }
        isPreviewExpanded = false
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
                if OpenDocuments.closeIfOpenTwice(hostWindow.document) { return }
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
            // A script that runs longer than a moment shows its progress and Stop.
            .sheet(isPresented: $scriptSession.showsProgress) {
                ScriptProgressSheet(title: scriptSession.running?.title ?? "") { scriptSession.stop() }
            }
            .alert(scriptSession.failure?.title ?? "", isPresented: Binding(get: { scriptSession.failure != nil }, set: { if !$0 { scriptSession.failure = nil } })) {
                Button("OK") { scriptSession.failure = nil }
            } message: { Text(scriptSession.failure?.message ?? "") }
            // Scripts and checkers stop with their window.
            .onDisappear {
                scriptSession.stop()
                checkerSession.stop()
                assistant.stop()
                review.close()
                liveView.stop()
            }
            .sheet(isPresented: $liveView.isSheetPresented) {
                LiveViewSheet(session: liveView) {
                    Task { liveView.start(title: liveViewTitle, svg: await liveViewSVG()) }
                }
            }
            // Viewers of the live view follow the preview.
            .task(id: LiveViewInput(svg: model.svg, title: liveViewTitle, isActive: liveView.isActive)) {
                guard liveView.isActive else { return }
                let svg = await liveViewSVG()
                guard !Task.isCancelled else { return }
                liveView.update(title: liveViewTitle, svg: svg)
            }
            .sheet(item: Binding(get: { assistant.sheet }, set: { if $0 == nil { assistant.dismissSheet() } })) { sheet in
                AssistantSheet(session: assistant, sheet: sheet) { sendMarkdownCommand($0, payload: $1) }
            }
            .assistantConsent(assistant.consent, isActive: assistant.sheet == nil && !review.showsSheet)
            .sheet(isPresented: $review.showsSheet) { ReviewSheet(session: review) }
            .sheet(item: $comments.draft) { CommentSheet(session: comments, draft: $0) }
            .alert(comments.failure ?? "", isPresented: Binding(get: { comments.failure != nil }, set: { if !$0 { comments.failure = nil } })) {
                Button("OK") { comments.failure = nil }
            }
            .alert("Keep Reviews in the Project?", isPresented: Binding(get: { review.folderQuestion != nil }, set: { if !$0 { review.folderQuestion = nil } }),
                   presenting: review.folderQuestion) { _ in
                Button("Use Project Folder") { review.answerFolderQuestion(useProject: true) }
                Button("Keep on This Mac") { review.answerFolderQuestion(useProject: false) }
            } message: { question in
                Text("Reviews can go in “.diagramstudio/reviews” in \(question.project.lastPathComponent), so they travel with the project. Git can track them or ignore them.")
            }
            .alert(assistant.failure?.title ?? "", isPresented: Binding(get: { assistant.failure != nil }, set: { if !$0 { assistant.failure = nil } }), presenting: assistant.failure) { failure in
                if failure.opensSettings {
                    Button("Assistant Settings…") { SettingsNavigation.shared.showAssistant { openSettings() } }
                }
                Button("OK", role: .cancel) { assistant.failure = nil }
            } message: { Text($0.message) }
            .onChange(of: model.source) {
                checkerSession.textChanged()
                review.textChanged()
                comments.textChanged()
            }
            // VoiceOver reads the new zoom once a pinch or a run of Zoom In
            // presses has paused. A new value cancels the wait.
            .task(id: previewZoom) {
                guard announcesZoom else { return announcesZoom = true }
                try? await Task.sleep(for: .milliseconds(400))
                guard !Task.isCancelled, showsPreview || expandedDiagram != nil else { return }
                announce(PreviewZoom.announcement(CGFloat(previewZoom), fitScale: previewFitScale), about: "zoom")
            }
    }

    /// The zoom of the preview and of an expanded diagram.
    private var previewZoomBinding: Binding<CGFloat> {
        Binding(get: { CGFloat(previewZoom) }, set: { previewZoom = Double($0) })
    }

    /// A Markdown document's inspector has two tabs, as Xcode's and Pages'
    /// inspectors have: the selected diagram's source and the findings.
    @ViewBuilder
    private var inspectorContent: some View {
        if model.isMarkdownDocument {
            VStack(spacing: 0) {
                Picker("Inspector", selection: $inspectorTab) {
                    ForEach(InspectorTab.allCases) { tab in
                        Label(tab.title, systemImage: tab.symbol).tag(tab)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .padding(.horizontal, 12).padding(.vertical, 8)
                Divider()
                switch inspectorTab {
                case .diagram: selectionInspector
                case .findings: FindingsPanel(session: checkerSession, assistant: assistant)
                case .plan: PlanPanel(session: assistant)
                case .review: ReviewPanel(session: review)
                case .comments: CommentsPanel(session: comments)
                }
            }
        } else {
            FindingsPanel(session: checkerSession, assistant: assistant)
        }
    }

    /// Suggest Fix beside a render error, when a provider is chosen.
    @ViewBuilder private var suggestFixButton: some View {
        if assistant.isConfigured, assistant.canSuggestFix {
            Button(AssistantFeature.fixDiagram.title, systemImage: "sparkles") { assistant.suggestFix() }
                .controlSize(.small)
                .help("Ask the assistant for a fix that renders. You see the changes before they apply.")
        }
    }

    @ViewBuilder
    private var selectionInspector: some View {
        Group {
            if let block = model.focusedDiagram {
                VStack(alignment: .leading, spacing: 0) {
                    paneHeader(String(localized: "Diagram Source"), detail: String(localized: "Diagram \(block.id + 1) · \(model.fileURL?.lastPathComponent ?? String(localized: "Markdown"))"))
                    if let markdownDiagramError = model.markdownDiagramError {
                        HStack(alignment: .firstTextBaseline) {
                            Label(markdownDiagramError, systemImage: "exclamationmark.triangle.fill")
                                .font(.system(size: 12))
                                .foregroundStyle(.red)
                                .textSelection(.enabled)
                            Spacer()
                            suggestFixButton
                        }
                            .padding(.horizontal, 12).padding(.vertical, 8)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(Color.red.opacity(0.08))
                    }
                    // A script on the document keeps the diagram's code as it is too.
                    SourceCodeEditor(text: model.focusedDiagramCode, textID: block.id, language: block.renderer, diagnostic: model.focusedDiagramDiagnostic, textScale: editorTextSize,
                                     isReadOnly: scriptSession.running != nil, reveal: sourceReveal, onWebView: { [assistant] in assistant.inspectorEditor = $0 }) { code, isUndoOrRedo in
                        model.focusedDiagramCode = code
                        model.focusedDiagramCodeChanged(code, isUndoOrRedo: isUndoOrRedo)
                    }
                }
                .accessibilityElement(children: .contain)
                .accessibilityLabel("Diagram Source")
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
        expandedDiagram = nil
        reportedExpandTarget = nil
        markdownEditorError = nil
        outlineSection = -1
        if let preparedModel, preparedModel !== model { model.adoptViewState(from: preparedModel) }
        preparedModel = model
        model.fileURLChanged(fileURL)
        model.setSystemAppearance(DiagramAppearance(colorScheme))
        let hostWindow = hostWindow
        scriptSession.window = { hostWindow.window }
        scriptSession.document = { [model] in (model.fileURL, model.document.kind) }
        checkerSession.window = { hostWindow.window }
        checkerSession.document = { [model] in (model.fileURL, model.document.kind) }
        model.onSave = { [checkerSession, assistant] in
            checkerSession.documentSaved()
            assistant.documentSaved()
        }
        assistant.window = { hostWindow.window }
        assistant.model = model
        assistant.checkerSession = checkerSession
        review.window = { hostWindow.window }
        review.model = model
        review.assistant = assistant
        review.checkerSession = checkerSession
        review.documentOpened()
        comments.window = { hostWindow.window }
        comments.model = model
        comments.checkerSession = checkerSession
        comments.documentOpened()
        checkerSession.documentOpened()
        // Web editors keep their own undo history, so edits mark the document
        // as edited directly instead of through the window's undo manager.
        // An undo or redo back to the saved text clears the edited state.
        model.onEdit = { restoresSavedFile in
            hostWindow.document?.updateChangeCount(restoresSavedFile ? .changeCleared : .changeDone)
        }
        adoptUntitledFileType()
        watchFile()
        AgentHandoffServer.shared.register(model, window: hostWindow)
        #if DEBUG
        DebugControlServer.register(hostWindow, model: model, previewZoom: { CGFloat(previewZoom) }, previewFitScale: { previewFitScale },
                                    setPreviewZoom: { previewZoom = $0 },
                                    expansion: DebugExpansion(expanded: { model.isMarkdownDocument ? expandedDiagram : (isPreviewExpanded ? 0 : nil) },
                                                              target: { model.isMarkdownDocument ? expandTarget : 0 }, toggle: { toggleDiagramExpansion() },
                                                              expand: { index in
                                                                  if model.isMarkdownDocument { expandDiagram(index) } else if !isPreviewExpanded { toggleDiagramExpansion() }
                                                              }, collapse: { collapseDiagram() }),
                                    destination: DebugDestination(get: { copyDestination }, set: { setCopyDestination($0) },
                                                                  content: { await copyContent(for: $0) }))
        #endif
        restoreInspectedDiagram()
        model.renderDocument()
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

    /// The toolbar of the document's kind. Each item has an identifier, so
    /// users can customise the toolbar; see `DocumentToolbarItem`.
    @ToolbarContentBuilder
    private var documentToolbar: some CustomizableToolbarContent {
        if model.isMarkdownDocument {
            toolbarItem(.textStyle) {
                Picker(DocumentToolbarItem.textStyle.title, selection: Binding(get: { markdownFormatState.blockStyle }, set: { value in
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
                .help(DocumentToolbarItem.textStyle.help)
                .accessibilityLabel(DocumentToolbarItem.textStyle.title)
                .disabled(!canFormat)
            }
            formatItems
            toolbarItem(.table) {
                // The same items as the Table menu, without its keys.
                Menu {
                    MarkdownTableMenuItems(table: markdownTable, canInsertTable: canFormat && markdownFormatState.table == nil, showsShortcuts: false,
                                           run: { sendMarkdownCommand($0.rawValue) }, insert: { sendMarkdownCommand("insertTable", payload: $0.payload) })
                } label: {
                    Label(DocumentToolbarItem.table.title, systemImage: DocumentToolbarItem.table.symbol)
                }
                .help(DocumentToolbarItem.table.help)
                // A menu takes its VoiceOver name from the symbol otherwise.
                .accessibilityLabel(DocumentToolbarItem.table.title)
                .accessibilityValue(markdownTable != nil ? Text("In a table") : Text(verbatim: ""))
                .disabled(!canFormat)
            }
            toolbarItem(.horizontalRule) { toolbarButton(.horizontalRule) { sendMarkdownCommand("horizontalRule") }.disabled(!canFormat) }
            insertItems
            documentItems
            toolbarItem(.inspector, placement: .primaryAction) { toolbarButton(.inspector) { isSelectionInspectorPresented.toggle() } }
            findingsItem
            shareItem
        } else {
            toolbarItem(.renderer) {
                Picker(DocumentToolbarItem.renderer.title, selection: Binding(get: { model.selectedRenderer }, set: { model.selectRenderer($0) })) {
                    ForEach(model.registry.ids, id: \.self) { Text(model.registry.displayName(for: $0)).tag($0) }
                }
                .pickerStyle(.menu)
                .frame(width: 110)
                .help(DocumentToolbarItem.renderer.help)
                .accessibilityLabel(DocumentToolbarItem.renderer.title)
            }
            toolbarItem(.zoom) {
                ControlGroup {
                    Button { previewZoom = PreviewZoom.zoomed(previewZoom, by: -1, fitScale: previewFitScale) } label: { Label("Zoom Out", systemImage: "minus.magnifyingglass") }
                        .disabled(!showsPreview || !PreviewZoom.canZoomOut(previewZoom, fitScale: previewFitScale))
                    Button { previewZoom = PreviewZoom.zoomed(previewZoom, by: 1, fitScale: previewFitScale) } label: { Label("Zoom In", systemImage: "plus.magnifyingglass") }
                        .disabled(!showsPreview || !PreviewZoom.canZoomIn(previewZoom, fitScale: previewFitScale))
                } label: {
                    Label(DocumentToolbarItem.zoom.title, systemImage: DocumentToolbarItem.zoom.symbol)
                }
                .help(DocumentToolbarItem.zoom.help)
            }
            documentItems
            findingsItem
            shareItem
        }
    }

    /// Shows or hides the findings panel; waits in the palette by default.
    private var findingsItem: some CustomizableToolbarContent {
        toolbarItem(.findings, placement: .primaryAction) { toolbarButton(.findings) { toggleFindings() } }
    }

    /// The inline and paragraph formats. A builder takes at most ten items.
    @ToolbarContentBuilder
    private var formatItems: some CustomizableToolbarContent {
        formatItem(.bold, command: "bold", active: markdownFormatState.bold)
        formatItem(.italic, command: "italic", active: markdownFormatState.italic)
        formatItem(.strikethrough, command: "strikethrough", active: markdownFormatState.strikethrough)
        formatItem(.inlineCode, command: "inlineCode", active: markdownFormatState.inlineCode)
        formatItem(.link, command: "link", active: markdownFormatState.link)
        formatItem(.bulletList, command: "bulletList", active: markdownFormatState.bulletList)
        formatItem(.numberedList, command: "orderedList", active: markdownFormatState.orderedList)
        formatItem(.taskList, command: "taskList", active: markdownFormatState.taskList)
        formatItem(.quote, command: "quote", active: markdownFormatState.blockquote)
    }

    /// The items that insert a diagram: a menu with both kinds, or a button
    /// for each.
    @ToolbarContentBuilder
    private var insertItems: some CustomizableToolbarContent {
        toolbarItem(.insertDiagram) {
            Menu {
                Button("PlantUML") { sendMarkdownCommand("insertPlantUML") }
                Button("Mermaid") { sendMarkdownCommand("insertMermaid") }
            } label: {
                Label(DocumentToolbarItem.insertDiagram.title, systemImage: DocumentToolbarItem.insertDiagram.symbol)
            }
            .help(DocumentToolbarItem.insertDiagram.help)
            // A menu takes its VoiceOver name from the symbol otherwise.
            .accessibilityLabel(DocumentToolbarItem.insertDiagram.title)
            .disabled(!canFormat)
        }
        toolbarItem(.insertPlantUML) { toolbarButton(.insertPlantUML) { sendMarkdownCommand("insertPlantUML") }.disabled(!canFormat) }
        toolbarItem(.insertMermaid) { toolbarButton(.insertMermaid) { sendMarkdownCommand("insertMermaid") }.disabled(!canFormat) }
    }

    /// Copy Diagram, Export and Print, which both kinds offer.
    @ToolbarContentBuilder
    private var documentItems: some CustomizableToolbarContent {
        copyDiagramItem
        exportItem
        printItem
    }

    /// The toolbar that this window shows.
    private var currentToolbar: DocumentToolbarItem.Toolbar { .init(isMarkdownDocument: model.isMarkdownDocument) }

    /// The formatting items work in the Markdown editor, not while the
    /// inspector edits a diagram.
    private var canFormat: Bool { markdownEditorError == nil && model.focusedDiagramID == nil && expandedDiagram == nil }

    /// An item that the toolbar shows, or keeps in the palette, as its
    /// default set says.
    private func toolbarItem<Content: View>(_ item: DocumentToolbarItem, placement: ToolbarItemPlacement = .automatic, @ViewBuilder content: () -> Content) -> some CustomizableToolbarContent {
        ToolbarItem(id: item.rawValue, placement: placement, content: content)
            .defaultCustomization(item.isShownByDefault(in: currentToolbar) ? .automatic : .hidden)
    }

    /// A button with the item's title and symbol. The toolbar shows the title
    /// in Icon and Text mode, and VoiceOver reads it.
    private func toolbarButton(_ item: DocumentToolbarItem, action: @escaping () -> Void) -> some View {
        Button(action: action) { Label(item.title, systemImage: item.symbol) }
            .help(item.help)
    }

    /// A format that is on while the selection has it, such as Bold.
    private func formatItem(_ item: DocumentToolbarItem, command: String, active: Bool) -> some CustomizableToolbarContent {
        toolbarItem(item) {
            Toggle(isOn: Binding(get: { active }, set: { _ in sendMarkdownCommand(command) })) {
                Label(item.title, systemImage: item.symbol)
            }
            .help(item.help)
            .disabled(!canFormat)
        }
    }

    private var copyDiagramItem: some CustomizableToolbarContent {
        toolbarItem(.copyDiagram) { toolbarButton(.copyDiagram) { copyDiagram(model.copyableDiagram, as: .image) }.disabled(model.copyableDiagram == nil) }
    }

    private var exportItem: some CustomizableToolbarContent {
        let isMarkdownDocument = model.isMarkdownDocument
        return toolbarItem(.export) {
            Menu {
                ForEach(DiagramExporter.Kind.allCases, id: \.self) { kind in
                    if kind == .firstDocumentExport { Divider() }
                    Button(kind.menuTitle) { exporter.export(kind) }
                        .disabled(!kind.isAvailable(isMarkdownDocument: isMarkdownDocument))
                }
            } label: {
                Label(DocumentToolbarItem.export.title, systemImage: DocumentToolbarItem.export.symbol)
            }
            .help(DocumentToolbarItem.export.help)
            // A menu takes its VoiceOver name from the symbol otherwise.
            .accessibilityLabel(DocumentToolbarItem.export.title)
        }
    }

    private var printItem: some CustomizableToolbarContent {
        toolbarItem(.print) { toolbarButton(.print) { printDocument() }.disabled(model.printContent == nil) }
    }

    /// Share offers the document's file, a Markdown document as a PDF or
    /// Word file, and the diagram that Copy Diagram copies, in every window. See `DiagramSharer` for where the picker opens.
    private var shareItem: some CustomizableToolbarContent {
        let actions = documentActions
        return toolbarItem(.share, placement: .primaryAction) {
            Menu {
                ForEach(DiagramShare.Item.available, id: \.self) { item in
                    Button(item.menuTitle) { share(item) }.disabled(!actions.canShare(item))
                }
            } label: {
                Label(DocumentToolbarItem.share.title, systemImage: DocumentToolbarItem.share.symbol)
            }
            .help(DocumentToolbarItem.share.help)
            // A menu takes its VoiceOver name from the symbol otherwise.
            .accessibilityLabel(DocumentToolbarItem.share.title)
            .disabled(!DiagramShare.Item.available.contains(where: actions.canShare))
        }
    }

    private func sendMarkdownCommand(_ command: String, payload: String = "") {
        if command == "link" {
            let alert = NSAlert()
            alert.messageText = String(localized: "Add Link")
            alert.informativeText = String(localized: "Enter the link address.")
            let field = NSTextField(string: "https://")
            field.frame = NSRect(x: 0, y: 0, width: 280, height: 24)
            alert.accessoryView = field
            alert.addButton(withTitle: String(localized: "Add Link"))
            alert.addButton(withTitle: String(localized: "Cancel"))
            guard alert.runModal() == .alertFirstButtonReturn else { return }
            markdownCommandPayload = field.stringValue
        } else {
            markdownCommandPayload = payload
        }
        markdownCommand = command
        markdownCommandSequence += 1
    }

    /// The header of a pane. The title shows in capitals.
    private func paneHeader(_ title: String, detail: String) -> some View {
        HStack {
            Text(title).textCase(.uppercase).font(.system(size: 10, weight: .semibold, design: .rounded)).tracking(1.2)
            Spacer()
            Text(detail).font(.system(size: 10)).foregroundStyle(.secondary)
        }.padding(.horizontal, 14).padding(.vertical, 9).background(.quaternary.opacity(0.35))
        // VoiceOver reads the header as one heading, such as "Source, Login.puml",
        // and not the capitals letter by letter.
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(title), \(detail)")
        .accessibilityAddTraits(.isHeader)
    }

    private var previewHeader: some View {
        HStack(spacing: 7) {
            HStack(spacing: 7) {
                Text("Preview").textCase(.uppercase).font(.system(size: 10, weight: .semibold, design: .rounded)).tracking(1.2)
                Text(model.error == nil ? "Live" : "Error").font(.system(size: 10)).foregroundStyle(.secondary)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(model.error == nil ? "Preview, Live" : "Preview, Error")
            .accessibilityAddTraits(.isHeader)
            Spacer()
            PreviewZoomControls(zoom: previewZoomBinding, fitScale: previewFitScale, isEnabled: showsPreview)
            Button("Fit") { previewZoom = PreviewZoom.fit }.help("Fit diagram to preview pane").disabled(model.svg.isEmpty)
            Button("100%") { previewZoom = PreviewZoom.actualSize }.help("Show diagram at actual size").disabled(model.svg.isEmpty)
            Button { toggleDiagramExpansion() } label: { Image(systemName: DiagramExpansion.symbol(isExpanded: isPreviewExpanded)) }
                .help(DiagramExpansion.title(isExpanded: isPreviewExpanded))
                .accessibilityLabel(DiagramExpansion.title(isExpanded: isPreviewExpanded))
        }
        .buttonStyle(.borderless)
        .padding(.horizontal, 14).padding(.vertical, 8)
        .background(.quaternary.opacity(0.35))
    }

    /// Selects the source line of the clicked diagram element, when one maps.
    private func revealSource(of hits: [[DiagramHitElement]], in source: String, renderer: String, textID: Int, focus: Bool) {
        guard let line = DiagramSourceMap.line(for: hits, source: source, renderer: renderer, theme: model.diagramTheme) else { return }
        sourceReveal = SourceReveal(line: line, textID: textID, id: (sourceReveal?.id ?? 0) + 1, focus: focus)
    }

    private func focusDiagram(_ id: Int) {
        guard model.focusDiagram(id) else { return }
        previewZoom = PreviewZoom.fit
        inspectorTab = .diagram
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
    /// What VoiceOver reads for the diagram; see `DiagramDescription`.
    var description = String(localized: "Diagram")
    @Binding var zoom: CGFloat
    /// The scale that the page fitted the diagram to, which it reports.
    @Binding var fitScale: CGFloat
    /// The scroll position, which the page reports. A new pane starts there,
    /// as when the diagram renders again after an error.
    var scroll: Binding<CGPoint?> = .constant(nil)
    /// Prepares a drag of the diagram when the user presses it. It gets the
    /// current drag, to reuse it.
    var makeDrag: (DiagramDrag?) -> DiagramDrag? = { _ in nil }
    /// Copies the diagram with a command from the preview's context menu.
    var onCopy: (DiagramClipboard.Format) -> Void = { _ in }
    /// Changes when the preview should take the keyboard focus, as when a
    /// diagram expands.
    var focusRequest = 0
    /// Called when Escape is pressed in the preview, which closes an
    /// expanded diagram. Nil when Escape does nothing.
    var onEscape: (() -> Void)? = nil
    /// Called with the elements under a click on the diagram, so the app can
    /// show the clicked element in the source. See `DiagramHitTest`. Nil
    /// when a click does nothing.
    var onElementClick: (([[DiagramHitElement]]) -> Void)? = nil
    /// Called with the elements under a double-click, the preview and the
    /// point in it, so the app can offer to rename the element. Nil when a
    /// double-click does nothing.
    var onElementDoubleClick: (([[DiagramHitElement]], NSView, NSPoint) -> Void)? = nil

    func makeCoordinator() -> Coordinator { Coordinator() }
    func makeNSView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.userContentController.add(context.coordinator, name: "zoom")
        configuration.userContentController.add(context.coordinator, name: "fitScale")
        configuration.userContentController.add(context.coordinator, name: "scroll")
        configuration.userContentController.add(context.coordinator, name: "diagramPress")
        configuration.userContentController.add(context.coordinator, name: "escape")
        configuration.userContentController.add(context.coordinator, name: "diagramClick")
        configuration.userContentController.add(context.coordinator, name: "diagramDoubleClick")
        let view = PreviewWebView(frame: .zero, configuration: configuration)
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
        context.coordinator.fitScaleBinding = $fitScale
        context.coordinator.scrollBinding = scroll
        context.coordinator.onCopy = onCopy
        context.coordinator.makeDrag = makeDrag
        context.coordinator.onEscape = onEscape
        context.coordinator.onElementClick = onElementClick
        context.coordinator.onElementDoubleClick = onElementDoubleClick
        context.coordinator.update(svg: svg, zoom: zoom, description: description)
        context.coordinator.requestFocus(focusRequest)
    }

    final class Coordinator: NSObject, WKScriptMessageHandler, WKNavigationDelegate {
        weak var webView: WKWebView?
        var page: URL?
        var zoomBinding: Binding<CGFloat>?
        var fitScaleBinding: Binding<CGFloat>?
        var scrollBinding: Binding<CGPoint?>?
        var onCopy: ((DiagramClipboard.Format) -> Void)?
        weak var previewView: DiagramMenuWebView?
        var makeDrag: (DiagramDrag?) -> DiagramDrag? = { _ in nil }
        var onEscape: (() -> Void)?
        var onElementClick: (([[DiagramHitElement]]) -> Void)?
        var onElementDoubleClick: (([[DiagramHitElement]], NSView, NSPoint) -> Void)?
        private var isLoaded = false
        /// The latest focus request, and the one the preview has taken.
        private var focusRequest = 0
        private var takenFocusRequest = 0

        /// Makes the preview the window's first responder, once it is loaded
        /// and in a window, so its keys and Escape reach the page.
        func requestFocus(_ request: Int) {
            focusRequest = request
            guard request != takenFocusRequest, isLoaded, let webView, let window = webView.window else { return }
            takenFocusRequest = request
            window.makeFirstResponder(webView)
            webView.evaluateJavaScript("document.getElementById('viewport')?.focus()")
        }
        private var desired: (svg: String, zoom: CGFloat, description: String) = ("", 0, String(localized: "Diagram"))
        /// What the page shows, so the same SVG is not sent again.
        private var shown: (svg: String, zoom: CGFloat, description: String)?

        func update(svg: String, zoom: CGFloat, description: String) {
            desired = (svg, zoom, description)
            guard isLoaded, let webView else { return }
            if shown?.svg != svg || shown?.description != description {
                // The first diagram of a new pane starts at the kept scroll position.
                let scroll: Any = shown == nil ? scrollBinding?.wrappedValue.map { ["x": Double($0.x), "y": Double($0.y)] } ?? NSNull() : NSNull()
                webView.callAsyncJavaScript("showDiagram(svg, zoom, description, scroll)", arguments: ["svg": svg, "zoom": Double(zoom), "description": description, "scroll": scroll], in: nil, in: .page)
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
            if message.name == "escape" {
                onEscape?()
                return
            }
            if message.name == "diagramClick", onElementClick != nil, let point = message.body as? [String: Any],
               let x = (point["x"] as? NSNumber)?.doubleValue, let y = (point["y"] as? NSNumber)?.doubleValue,
               let svg = shown?.svg, !svg.isEmpty, let webView {
                Task { @MainActor [weak self] in
                    guard let hits = await DiagramHitTest.hits(in: webView, svg: svg, x: x, y: y), !hits.isEmpty,
                          self?.shown?.svg == svg else { return }
                    self?.onElementClick?(hits)
                }
                return
            }
            if message.name == "diagramDoubleClick", onElementDoubleClick != nil, let point = message.body as? [String: Any],
               let x = (point["x"] as? NSNumber)?.doubleValue, let y = (point["y"] as? NSNumber)?.doubleValue,
               let pageX = (point["pageX"] as? NSNumber)?.doubleValue, let pageY = (point["pageY"] as? NSNumber)?.doubleValue,
               let svg = shown?.svg, !svg.isEmpty, let webView {
                Task { @MainActor [weak self] in
                    guard let hits = await DiagramHitTest.hits(in: webView, svg: svg, x: x, y: y), !hits.isEmpty,
                          self?.shown?.svg == svg else { return }
                    let at = NSPoint(x: pageX, y: webView.isFlipped ? pageY : webView.bounds.height - pageY)
                    self?.onElementDoubleClick?(hits, webView, at)
                }
                return
            }
            if message.name == "scroll", let point = message.body as? [NSNumber], point.count == 2 {
                scrollBinding?.wrappedValue = CGPoint(x: point[0].doubleValue, y: point[1].doubleValue)
                return
            }
            guard let number = message.body as? NSNumber else { return }
            if message.name == "zoom" {
                // The page already shows a zoom that it reports, so it is
                // not sent back.
                let zoom = CGFloat(number.doubleValue)
                if shown != nil { shown?.zoom = zoom }
                desired.zoom = zoom
                zoomBinding?.wrappedValue = zoom
            }
            if message.name == "fitScale", fitScaleBinding?.wrappedValue != CGFloat(number.doubleValue) {
                fitScaleBinding?.wrappedValue = CGFloat(number.doubleValue)
            }
        }

        func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
            WebPagePolicy.decide(navigationAction, page: page, decisionHandler: decisionHandler)
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            isLoaded = true
            shown = nil
            update(svg: desired.svg, zoom: desired.zoom, description: desired.description)
            requestFocus(focusRequest)
        }
    }
}

extension DiagramAppearance {
    init(_ colorScheme: ColorScheme) {
        self = colorScheme == .dark ? .dark : .light
    }
}

/// What the live view of a window follows.
private struct LiveViewInput: Equatable {
    var svg: String
    var title: String
    var isActive: Bool
}
