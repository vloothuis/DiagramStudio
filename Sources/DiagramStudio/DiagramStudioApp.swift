import SwiftUI
import AppKit
import DiagramStudioCore

/// Creates an untitled Markdown document in a new window.
private struct NewMarkdownDocumentButton: View {
    @Environment(\.newDocument) private var newDocument

    var body: some View {
        Button("New Markdown Document", systemImage: "doc.text") {
            newDocument { DiagramFile(document: DiagramDocument(text: "", kind: .markdown)) }
        }
        .keyboardShortcut("n", modifiers: [.command, .option])
    }
}

/// Creates an untitled Mermaid diagram in a new window.
private struct NewMermaidDiagramButton: View {
    @Environment(\.newDocument) private var newDocument

    var body: some View {
        Button("New Mermaid Diagram", systemImage: DocumentToolbarItem.insertMermaid.symbol) {
            newDocument { DiagramFile(document: DiagramDocument(text: DiagramDocument.mermaidStarter, kind: .mermaid)) }
        }
    }
}

/// Diagram > Render With. It marks the renderer of the active diagram file.
/// In a Markdown document each fence names its renderer, so it is disabled.
/// The renderers get ⌃⌘1, ⌃⌘2 and so on in menu order.
private struct RendererMenu: View {
    @FocusedValue(\.documentActions) private var actions
    private let registry = RendererRegistry()

    var body: some View {
        Menu("Render With", systemImage: DocumentToolbarItem.renderer.symbol) {
            ForEach(Array(registry.ids.enumerated()), id: \.element) { index, id in
                Toggle(registry.displayName(for: id), isOn: Binding(get: { actions?.selectedRenderer == id }, set: { _ in
                    actions?.selectRenderer(id)
                }))
                .keyboardShortcut(index < 9 ? KeyboardShortcut(KeyEquivalent(Character("\(index + 1)")), modifiers: [.control, .command]) : nil)
            }
        }
        .disabled(actions == nil || actions?.isMarkdownDocument == true)
    }
}

/// View > Actual Size, Zoom to Fit, Zoom In and Zoom Out for the preview of
/// the active diagram file. The shortcuts match Preview. ⌘= also zooms in;
/// see `PreviewZoom.zoomInEvent(for:)`.
private struct ZoomButtons: View {
    @FocusedValue(\.documentActions) private var actions

    var body: some View {
        let zoom = actions?.previewZoom
        let fitScale = actions?.previewFitScale ?? PreviewZoom.actualSize
        Button("Actual Size", systemImage: "1.magnifyingglass") { actions?.setPreviewZoom(PreviewZoom.actualSize) }
            .keyboardShortcut("0", modifiers: .command)
            .disabled(zoom == nil)
        Button("Zoom to Fit", systemImage: "arrow.up.left.and.down.right.magnifyingglass") { actions?.setPreviewZoom(PreviewZoom.fit) }
            .keyboardShortcut("9", modifiers: .command)
            .disabled(zoom == nil)
        Button("Zoom In", systemImage: "plus.magnifyingglass") { if let zoom { actions?.setPreviewZoom(PreviewZoom.zoomed(zoom, by: 1, fitScale: fitScale)) } }
            .keyboardShortcut("+", modifiers: .command)
            .disabled(zoom.map { PreviewZoom.canZoomIn($0, fitScale: fitScale) } != true)
        Button("Zoom Out", systemImage: "minus.magnifyingglass") { if let zoom { actions?.setPreviewZoom(PreviewZoom.zoomed(zoom, by: -1, fitScale: fitScale)) } }
            .keyboardShortcut("-", modifiers: .command)
            .disabled(zoom.map { PreviewZoom.canZoomOut($0, fitScale: fitScale) } != true)
    }
}

/// View > Expand Diagram shows the selected or hovered diagram of a Markdown
/// document, or the preview of a diagram file, in the whole editor area.
/// The same item then reads Collapse Diagram. See `DiagramExpansion`.
private struct ExpandDiagramButton: View {
    @FocusedValue(\.documentActions) private var actions

    var body: some View {
        let isExpanded = actions?.isDiagramExpanded == true
        Button(DiagramExpansion.title(isExpanded: isExpanded), systemImage: DiagramExpansion.symbol(isExpanded: isExpanded)) { actions?.toggleDiagramExpansion() }
            .keyboardShortcut(DiagramExpansion.shortcut)
            .disabled(!isExpanded && actions?.canExpandDiagram != true)
    }
}

/// View > Show Outline. The setting applies to all Markdown windows.
private struct ShowOutlineButton: View {
    @AppStorage(ContentView.showsOutlineKey) private var showsOutline = true
    @FocusedValue(\.documentActions) private var actions

    var body: some View {
        Button(showsOutline ? "Hide Outline" : "Show Outline", systemImage: "sidebar.left") { showsOutline.toggle() }
            .keyboardShortcut("s", modifiers: [.control, .command])
            .disabled(actions?.isMarkdownDocument != true)
    }
}

/// Edit > Copy Diagram copies the diagram file, or the focused diagram of a
/// Markdown document, as an image. ⌘C still copies text in the editors.
/// Edit > Add Comment, as in Pages: a note on the selected text. See
/// CommentSession.
private struct AddCommentButton: View {
    @FocusedValue(\.documentActions) private var actions

    var body: some View {
        Button("Add Comment\u{2026}", systemImage: "bubble.left") { actions?.assistant.addComment() }
            .keyboardShortcut("k", modifiers: [.command, .shift])
            .disabled(actions?.assistant.canAddComment != true)
    }
}

private struct CopyDiagramButton: View {
    @FocusedValue(\.documentActions) private var actions

    var body: some View {
        Button("Copy Diagram", systemImage: DocumentToolbarItem.copyDiagram.symbol) { actions?.copyDiagram() }
            .keyboardShortcut("c", modifiers: [.command, .option])
            .disabled(actions?.canCopyDiagram != true)
    }
}

/// Edit > Copy for <destination> (⇧⌘C) and Edit > Copy Destination, the
/// window's destination. See `CopyDestination`.
private struct CopyForDestinationButtons: View {
    @FocusedValue(\.documentActions) private var actions

    var body: some View {
        let destination = actions?.copyDestination ?? .github
        Button(destination.copyTitle, systemImage: destination.symbol) { actions?.copyForDestination() }
            .keyboardShortcut("c", modifiers: [.command, .shift])
            .disabled(actions == nil)
        Picker("Copy Destination", selection: Binding(get: { destination }, set: { actions?.setCopyDestination($0) })) {
            ForEach(CopyDestination.allCases) { Text($0.title).tag($0) }
        }
        .disabled(actions == nil)
    }
}

/// File > Page Setup and Print for the active document window. Page Setup
/// needs a document window; Print also needs something to print.
private struct PrintButtons: View {
    @FocusedValue(\.documentActions) private var actions

    var body: some View {
        Button("Page Setup…", systemImage: "doc.badge.gearshape") { actions?.pageSetup() }
            .keyboardShortcut("p", modifiers: [.command, .shift])
            .disabled(actions == nil)
        Button("Print…", systemImage: DocumentToolbarItem.print.symbol) { actions?.print() }
            .keyboardShortcut("p", modifiers: .command)
            .disabled(actions?.canPrint != true)
    }
}

/// File > Export for the active document window. Diagram exports are disabled
/// in a Markdown document. ⇧⌘E runs the primary export of the document kind.
private struct ExportMenu: View {
    @FocusedValue(\.documentActions) private var actions

    var body: some View {
        let isMarkdownDocument = actions?.isMarkdownDocument == true
        let primary = DiagramExporter.Kind.primary(isMarkdownDocument: isMarkdownDocument)
        Menu("Export", systemImage: DocumentToolbarItem.export.symbol) {
            ForEach(DiagramExporter.Kind.allCases, id: \.self) { kind in
                if kind == .firstDocumentExport { Divider() }
                Button(kind.menuTitle) { actions?.export(kind) }
                    .keyboardShortcut(kind == primary ? KeyboardShortcut("e", modifiers: [.command, .shift]) : nil)
                    .disabled(!kind.isAvailable(isMarkdownDocument: isMarkdownDocument))
            }
            Divider()
            Button("Findings Report\u{2026}") { actions?.exportFindingsReport() }
        }
        .disabled(actions == nil)
    }
}

/// File > Share shares the document's file, or the diagram that Copy
/// Diagram copies as a PNG or PDF file. Untitled documents have no file
/// to share.
private struct ShareMenu: View {
    @FocusedValue(\.documentActions) private var actions

    var body: some View {
        Menu("Share", systemImage: DocumentToolbarItem.share.symbol) {
            ForEach(DiagramShare.Item.available, id: \.self) { item in
                Button(item.menuTitle) { actions?.share(item) }
                    .disabled(actions?.canShare(item) != true)
            }
        }
        .disabled(actions == nil)
    }
}

/// File > Share Live View shows the window's diagram in web browsers through a
/// Tin Can link. It is checked while the window shares. See `LiveView`.
private struct LiveViewButton: View {
    @FocusedValue(\.documentActions) private var actions

    var body: some View {
        Button(actions?.isSharingLiveView == true ? "Live View Shared…" : "Share Live View…",
               systemImage: "dot.radiowaves.left.and.right") { actions?.showLiveView() }
            .disabled(actions?.canShareLiveView != true)
    }
}

/// File > Done, Hand Back to Agent gives the document's text to the agent
/// that waits for it with `diagramstudio wait`. See AgentHandoffServer.
private struct HandBackButton: View {
    @FocusedValue(\.documentActions) private var actions

    var body: some View {
        Button("Done, Hand Back to Agent", systemImage: "arrowshape.turn.up.backward") { actions?.handBack() }
            .keyboardShortcut(.return, modifiers: [.command, .shift])
            .disabled(actions?.isAgentWaiting != true)
    }
}

/// Diagram > Return to Markdown Document closes the inspector of the active
/// window. ⌥⌘I is the shortcut that hides the inspector in Apple's apps.
private struct ReturnToDocumentButton: View {
    @FocusedValue(\.documentActions) private var actions

    var body: some View {
        Button("Return to Markdown Document", systemImage: DocumentToolbarItem.inspector.symbol) { actions?.returnToDocument() }
            .keyboardShortcut("i", modifiers: [.command, .option])
            .disabled(actions?.canReturnToDocument != true)
    }
}

/// The Table menu edits the table with the cursor in the key window's
/// Markdown editor. See `MarkdownTableCommand` for the commands and keys.
private struct TableMenu: View {
    @FocusedValue(\.documentActions) private var actions

    var body: some View {
        MarkdownTableMenuItems(table: actions?.markdownTable, canInsertTable: actions?.canInsertTable == true,
                               run: { actions?.runTableCommand($0) }, insert: { actions?.insertTable($0) })
    }
}

/// The Assistant menu, after the Scripts menu. Its commands propose; see
/// `AssistantSession`.
private struct AssistantMenu: View {
    @FocusedValue(\.documentActions) private var actions
    @Environment(\.openSettings) private var openSettings

    var body: some View {
        let assistant = actions?.assistant ?? AssistantActions()
        Button(AssistantFeature.fixDiagram.title, systemImage: "wrench.and.screwdriver") { assistant.suggestFix() }
            .disabled(!assistant.canSuggestFix)
        Button("Diagram from Description\u{2026}", systemImage: "rectangle.connected.to.line.below") { assistant.describeDiagram(false) }
            .disabled(!assistant.canDescribe)
        Button("Diagram from Selection\u{2026}") { assistant.describeDiagram(true) }
            .disabled(!assistant.canWrite)
        Menu("Diagram Actions") {
            ForEach(DiagramAction.builtIn) { action in
                Button(action.title + "\u{2026}") { assistant.runDiagramAction(action) }
            }
            if !assistant.customDiagramActions.isEmpty {
                Divider()
                ForEach(assistant.customDiagramActions) { action in
                    Button(action.title + "\u{2026}") { assistant.runDiagramAction(action) }
                }
            }
        }
        .disabled(!assistant.canRunDiagramAction)
        Divider()
        Button("Suggest Words\u{2026}", systemImage: "character.book.closed") { assistant.suggestWords() }
            .keyboardShortcut("w", modifiers: [.command, .control])
            .disabled(!assistant.canWrite)
        Button("Help with Sentence\u{2026}", systemImage: "text.bubble") { assistant.helpWithSentence() }
            .keyboardShortcut("h", modifiers: [.command, .control])
            .disabled(!assistant.canWrite)
        Button("Suggest Next Words", systemImage: "text.append") { assistant.suggestNextWords() }
            .keyboardShortcut(.escape, modifiers: .option)
            .disabled(!assistant.canSuggestNextWords)
        Divider()
        Button("Check Document with Assistant", systemImage: "text.magnifyingglass") { assistant.runChecker() }
            .disabled(!assistant.canCheck)
        Button("Show Plan", systemImage: "list.bullet.clipboard") { assistant.showPlan() }
            .disabled(actions?.isMarkdownDocument != true)
        Button("Review Document\u{2026}", systemImage: "text.bubble") { assistant.review() }
            .keyboardShortcut("r", modifiers: [.command, .option])
            .disabled(!assistant.canReview)
        Divider()
        Button("Assistant Settings\u{2026}") { SettingsNavigation.shared.showAssistant { openSettings() } }
    }
}

/// SwiftUI creates an untitled document at launch before it opens the files
/// the app was launched with from Finder or `open`, and before the system
/// restores the windows of the last run. This closes that document again when
/// other documents opened and it is still untouched. The delegate also
/// provides the Services menu items.
final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationWillFinishLaunching(_ notification: Notification) {
        // The Services menu items; see DiagramServices. A service request
        // that launched the app arrives after this.
        NSApp.servicesProvider = DiagramServices()
        // Reads the system's Increase Contrast setting on the main thread,
        // before the first render, and follows its changes.
        SystemContrast.start()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        // ⌘= reaches View > Zoom In as ⌘+.
        NSEvent.addLocalMonitorForEvents(matching: .keyDown) { PreviewZoom.zoomInEvent(for: $0) ?? $0 }
        EditorTextServices.validateMenusWhenOpened()
        #if DEBUG
        // Lets scripts drive a debug build; see DebugControlServer.
        DebugControlServer.startIfRequested()
        #endif
        // The socket of the diagramstudio tool; see AgentHandoffServer.
        #if !APP_STORE
        AgentHandoffServer.shared.start()
        #endif
        // Only when the user turned on "Check for style updates weekly".
        ValePackageStore.shared.checkWeeklyIfDue()
        // Comments of documents that are gone, and comments not used for
        // the retention period; see CommentStore.removeOrphans.
        Task.detached(priority: .background) { CommentStore.removeOrphans() }
        let launchDocuments = NSDocumentController.shared.documents.filter { $0.fileURL == nil }
        guard !launchDocuments.isEmpty else { return }
        let closeLaunchDocuments = {
            let documents = NSDocumentController.shared.documents
            guard documents.contains(where: { document in !launchDocuments.contains { $0 === document } }) else { return }
            for document in launchDocuments where !document.isDocumentEdited && documents.contains(where: { $0 === document }) {
                document.close()
            }
        }
        DispatchQueue.main.async(execute: closeLaunchDocuments)
        NotificationCenter.default.addObserver(forName: NSApplication.didFinishRestoringWindowsNotification, object: nil, queue: .main) { _ in
            closeLaunchDocuments()
        }
    }
}

@main
struct DiagramStudioApp: App {
    @NSApplicationDelegateAdaptor private var appDelegate: AppDelegate

    init() {
        // A development build from `swift run` has no bundle identifier.
        if Bundle.main.bundleIdentifier != nil { LegacyIdentifier.migrate() }
        EditorTextServices.registerDefaults()
        // The debug build shares Application Support with an installed
        // release, which can be an earlier version that still uses the engines.
        #if !DEBUG
        if Bundle.main.bundleIdentifier != nil { LegacyEngines.remove() }
        #endif
    }

    var body: some Scene {
        // New opens the PlantUML starter diagram; File > New Markdown Document opens an
        // empty Markdown document, and New Mermaid Diagram a Mermaid starter.
        // The New Diagram shortcut action passes its text through NewDocumentRequest.
        DocumentGroup(newDocument: { DiagramFile(document: NewDocumentRequest.take()) }) { file in
            ContentView(model: file.document.model, fileURL: file.fileURL)
        }
        .defaultSize(width: 1100, height: 720)
        .windowToolbarStyle(.unified)
        .commands {
            // Edit > Find, Spelling and Grammar, Substitutions, Transformations
            // and Speech. The editors' web views handle these commands.
            TextEditingCommands()
            // View > Show or Hide Toolbar and Customize Toolbar.
            ToolbarCommands()
            CommandGroup(after: .appInfo) { AcknowledgementsButton() }
            CommandGroup(after: .newItem) {
                NewMarkdownDocumentButton()
                NewMermaidDiagramButton()
            }
            CommandGroup(after: .saveItem) { AgentDraftsMenu() }
            CommandGroup(after: .pasteboard) {
                CopyDiagramButton()
                CopyForDestinationButtons()
                Divider()
                AddCommentButton()
            }
            // Edit > Convert to Smart Quotes, Convert to Straight Quotes and
            // Writing Checks, after Spelling and Grammar and the other text
            // items of TextEditingCommands.
            CommandGroup(after: .textEditing) {
                ConvertQuotesButtons()
                WritingChecksMenu()
            }
            CommandGroup(replacing: .printItem) { PrintButtons() }
            CommandGroup(before: .sidebar) { ShowOutlineButton() }
            CommandGroup(after: .sidebar) {
                Divider()
                ExpandDiagramButton()
                Divider()
                ZoomButtons()
            }
            CommandGroup(replacing: .importExport) {
                ExportMenu()
                ShareMenu()
                if LiveView.isAvailable { LiveViewButton() }
                Divider()
                HandBackButton()
            }
            CommandMenu("Diagram") {
                RendererMenu()
                Divider()
                ReturnToDocumentButton()
            }
            CommandMenu("Table") { TableMenu() }
            CommandMenu("Scripts") { ScriptsMenu() }
            CommandMenu("Assistant") { AssistantMenu() }
        }
        // Its tabs remember the last one; see SettingsView.
        Settings {
            SettingsView()
        }
        // The app menu opens it, so the Window menu does not list it. The
        // link in the About panel opens it through its URL; see Credits.rtf.
        Window("Acknowledgements", id: AcknowledgementsView.windowID) {
            AcknowledgementsView()
        }
        .defaultSize(width: 900, height: 620)
        .commandsRemoved()
        .handlesExternalEvents(matching: [AcknowledgementsView.urlHost])
    }
}
