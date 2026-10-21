import SwiftUI
import AppKit

extension Notification.Name {
    static let diagramExportSVGRequested = Notification.Name("DiagramStudio.exportSVG")
    static let diagramExportPNGRequested = Notification.Name("DiagramStudio.exportPNG")
    static let diagramExportPDFRequested = Notification.Name("DiagramStudio.exportPDF")
    static let diagramExportDOCXRequested = Notification.Name("DiagramStudio.exportDOCX")
    static let diagramExportODTRequested = Notification.Name("DiagramStudio.exportODT")
    static let diagramExportHTMLDocumentRequested = Notification.Name("DiagramStudio.exportHTMLDocument")
    static let diagramExportPDFDocumentRequested = Notification.Name("DiagramStudio.exportPDFDocument")
    static let diagramReturnToDocumentRequested = Notification.Name("DiagramStudio.returnToDocument")
    static let diagramSelectRendererRequested = Notification.Name("DiagramStudio.selectRenderer")
    static let diagramCopyRequested = Notification.Name("DiagramStudio.copyDiagram")
    static let diagramPrintRequested = Notification.Name("DiagramStudio.print")
    static let diagramPageSetupRequested = Notification.Name("DiagramStudio.pageSetup")
}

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

/// Whether the active window shows a Markdown document, which has an outline.
private struct IsMarkdownDocumentKey: FocusedValueKey {
    typealias Value = Bool
}

/// The renderer of the active window's preview.
private struct SelectedRendererKey: FocusedValueKey {
    typealias Value = String
}

/// Whether the active window has a diagram to copy.
private struct CanCopyDiagramKey: FocusedValueKey {
    typealias Value = Bool
}

/// Whether the active window has a document to print.
private struct CanPrintKey: FocusedValueKey {
    typealias Value = Bool
}

extension FocusedValues {
    var canPrint: Bool? {
        get { self[CanPrintKey.self] }
        set { self[CanPrintKey.self] = newValue }
    }

    var canCopyDiagram: Bool? {
        get { self[CanCopyDiagramKey.self] }
        set { self[CanCopyDiagramKey.self] = newValue }
    }

    var isMarkdownDocument: Bool? {
        get { self[IsMarkdownDocumentKey.self] }
        set { self[IsMarkdownDocumentKey.self] = newValue }
    }

    var selectedRenderer: String? {
        get { self[SelectedRendererKey.self] }
        set { self[SelectedRendererKey.self] = newValue }
    }
}

/// Diagram > Render with. It marks the renderer of the active diagram file.
/// In a Markdown document each fence names its renderer, so it is disabled.
private struct RendererMenu: View {
    @FocusedValue(\.selectedRenderer) private var selectedRenderer
    @FocusedValue(\.isMarkdownDocument) private var isMarkdownDocument
    private let registry = RendererRegistry()

    var body: some View {
        Picker("Render with", selection: Binding(get: { selectedRenderer ?? "" }, set: { id in
            NotificationCenter.default.post(name: .diagramSelectRendererRequested, object: id)
        })) {
            ForEach(registry.ids, id: \.self) { id in
                Text(registry.displayName(for: id)).tag(id)
            }
        }
        .disabled(selectedRenderer == nil || isMarkdownDocument == true)
    }
}

/// View > Show Outline. The setting applies to all Markdown windows.
private struct ShowOutlineButton: View {
    @AppStorage(ContentView.showsOutlineKey) private var showsOutline = true
    @FocusedValue(\.isMarkdownDocument) private var isMarkdownDocument

    var body: some View {
        Button(showsOutline ? "Hide Outline" : "Show Outline") { showsOutline.toggle() }
            .keyboardShortcut("s", modifiers: [.control, .command])
            .disabled(isMarkdownDocument != true)
    }
}

/// Edit > Copy Diagram copies the diagram file, or the focused diagram of a
/// Markdown document, as an image. ⌘C still copies text in the editors.
private struct CopyDiagramButton: View {
    @FocusedValue(\.canCopyDiagram) private var canCopyDiagram

    var body: some View {
        Button("Copy Diagram") { NotificationCenter.default.post(name: .diagramCopyRequested, object: nil) }
            .keyboardShortcut("c", modifiers: [.command, .option])
            .disabled(canCopyDiagram != true)
    }
}

/// File > Page Setup and Print for the active document window. Page Setup
/// needs a document window; Print also needs something to print.
private struct PrintButtons: View {
    @FocusedValue(\.canPrint) private var canPrint

    var body: some View {
        Button("Page Setup…") { NotificationCenter.default.post(name: .diagramPageSetupRequested, object: nil) }
            .keyboardShortcut("p", modifiers: [.command, .shift])
            .disabled(canPrint == nil)
        Button("Print…") { NotificationCenter.default.post(name: .diagramPrintRequested, object: nil) }
            .keyboardShortcut("p", modifiers: .command)
            .disabled(canPrint != true)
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
            CommandGroup(replacing: .importExport) {
                Menu("Export") {
                    Button("SVG…") { NotificationCenter.default.post(name: .diagramExportSVGRequested, object: nil) }
                    Button("PNG…") { NotificationCenter.default.post(name: .diagramExportPNGRequested, object: nil) }
                    Button("PDF…") { NotificationCenter.default.post(name: .diagramExportPDFRequested, object: nil) }
                    Divider()
                    Button("Word Document…") { NotificationCenter.default.post(name: .diagramExportDOCXRequested, object: nil) }
                    Button("OpenDocument Text…") { NotificationCenter.default.post(name: .diagramExportODTRequested, object: nil) }
                    Button("HTML Document…") { NotificationCenter.default.post(name: .diagramExportHTMLDocumentRequested, object: nil) }
                    Button("PDF Document…") { NotificationCenter.default.post(name: .diagramExportPDFDocumentRequested, object: nil) }
                }
            }
            CommandMenu("Diagram") {
                RendererMenu()
                Divider()
                Button("Return to Markdown Document") {
                    NotificationCenter.default.post(name: .diagramReturnToDocumentRequested, object: nil)
                }
            }
        }
        Settings {
            SettingsView().frame(width: 520, height: 520)
        }
    }
}
