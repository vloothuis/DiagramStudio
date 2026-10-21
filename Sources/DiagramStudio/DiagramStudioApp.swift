import SwiftUI
import AppKit

/// Creates an untitled Markdown document in a new window.
private struct NewMarkdownDocumentButton: View {
    @Environment(\.newDocument) private var newDocument

    var body: some View {
        Button("New Markdown Document") {
            newDocument { DiagramFile(document: DiagramDocument(text: "", kind: .markdown)) }
        }
        .keyboardShortcut("n", modifiers: [.command, .option])
    }
}

/// Creates an untitled Mermaid diagram in a new window.
private struct NewMermaidDiagramButton: View {
    @Environment(\.newDocument) private var newDocument

    var body: some View {
        Button("New Mermaid Diagram") {
            newDocument { DiagramFile(document: DiagramDocument(text: DiagramDocument.mermaidStarter, kind: .mermaid)) }
        }
    }
}

/// Diagram > Render with. It marks the renderer of the active diagram file.
/// In a Markdown document each fence names its renderer, so it is disabled.
private struct RendererMenu: View {
    @FocusedValue(\.documentActions) private var actions
    private let registry = RendererRegistry()

    var body: some View {
        Picker("Render with", selection: Binding(get: { actions?.selectedRenderer ?? "" }, set: { id in
            actions?.selectRenderer(id)
        })) {
            ForEach(registry.ids, id: \.self) { id in
                Text(registry.displayName(for: id)).tag(id)
            }
        }
        .disabled(actions == nil || actions?.isMarkdownDocument == true)
    }
}

/// View > Show Outline. The setting applies to all Markdown windows.
private struct ShowOutlineButton: View {
    @AppStorage(ContentView.showsOutlineKey) private var showsOutline = true
    @FocusedValue(\.documentActions) private var actions

    var body: some View {
        Button(showsOutline ? "Hide Outline" : "Show Outline") { showsOutline.toggle() }
            .keyboardShortcut("s", modifiers: [.control, .command])
            .disabled(actions?.isMarkdownDocument != true)
    }
}

/// Edit > Copy Diagram copies the diagram file, or the focused diagram of a
/// Markdown document, as an image. ⌘C still copies text in the editors.
private struct CopyDiagramButton: View {
    @FocusedValue(\.documentActions) private var actions

    var body: some View {
        Button("Copy Diagram") { actions?.copyDiagram() }
            .keyboardShortcut("c", modifiers: [.command, .option])
            .disabled(actions?.canCopyDiagram != true)
    }
}

/// File > Page Setup and Print for the active document window. Page Setup
/// needs a document window; Print also needs something to print.
private struct PrintButtons: View {
    @FocusedValue(\.documentActions) private var actions

    var body: some View {
        Button("Page Setup…") { actions?.pageSetup() }
            .keyboardShortcut("p", modifiers: [.command, .shift])
            .disabled(actions == nil)
        Button("Print…") { actions?.print() }
            .keyboardShortcut("p", modifiers: .command)
            .disabled(actions?.canPrint != true)
    }
}

/// File > Export for the active document window.
private struct ExportMenu: View {
    @FocusedValue(\.documentActions) private var actions

    var body: some View {
        Menu("Export") {
            ForEach(DiagramExporter.Kind.allCases, id: \.self) { kind in
                if kind == .docx { Divider() }
                Button(kind.menuTitle) { actions?.export(kind) }
            }
        }
        .disabled(actions == nil)
    }
}

/// Diagram > Return to Markdown Document closes the inspector of the active window.
private struct ReturnToDocumentButton: View {
    @FocusedValue(\.documentActions) private var actions

    var body: some View {
        Button("Return to Markdown Document") { actions?.returnToDocument() }
            .disabled(actions?.canReturnToDocument != true)
    }
}

/// SwiftUI creates an untitled document at launch before it opens the files
/// the app was launched with from Finder or `open`. This closes that document
/// again when files opened and it is still untouched.
final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        let launchDocuments = NSDocumentController.shared.documents.filter { $0.fileURL == nil }
        guard !launchDocuments.isEmpty else { return }
        DispatchQueue.main.async {
            guard NSDocumentController.shared.documents.contains(where: { $0.fileURL != nil }) else { return }
            for document in launchDocuments where !document.isDocumentEdited { document.close() }
        }
    }
}

@main
struct DiagramStudioApp: App {
    @NSApplicationDelegateAdaptor private var appDelegate: AppDelegate

    init() {
        // A development build from `swift run` has no bundle identifier.
        if Bundle.main.bundleIdentifier != nil { LegacyIdentifier.migrate() }
        PlantUMLServerProcesses.terminateOrphans()
        NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: nil) { _ in
            PlantUMLServerProcesses.shared.terminate()
        }
    }

    var body: some Scene {
        // New opens the PlantUML starter diagram; File > New Markdown Document opens an
        // empty Markdown document, and New Mermaid Diagram a Mermaid starter.
        DocumentGroup(newDocument: { DiagramFile() }) { file in
            ContentView(model: file.document.model, fileURL: file.fileURL)
        }
        .defaultSize(width: 1100, height: 720)
        .windowToolbarStyle(.unified)
        .commands {
            CommandGroup(after: .newItem) {
                NewMarkdownDocumentButton()
                NewMermaidDiagramButton()
            }
            CommandGroup(after: .pasteboard) { CopyDiagramButton() }
            CommandGroup(replacing: .printItem) { PrintButtons() }
            CommandGroup(before: .sidebar) { ShowOutlineButton() }
            CommandGroup(replacing: .importExport) { ExportMenu() }
            CommandMenu("Diagram") {
                RendererMenu()
                Divider()
                ReturnToDocumentButton()
            }
        }
        Settings {
            SettingsView().frame(width: 520, height: 520)
        }
    }
}
