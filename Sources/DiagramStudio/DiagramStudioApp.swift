import SwiftUI
import AppKit

extension Notification.Name {
    static let diagramExportSVGRequested = Notification.Name("DiagramStudio.exportSVG")
    static let diagramExportPNGRequested = Notification.Name("DiagramStudio.exportPNG")
    static let diagramExportPDFRequested = Notification.Name("DiagramStudio.exportPDF")
    static let diagramExportDOCXRequested = Notification.Name("DiagramStudio.exportDOCX")
    static let diagramExportODTRequested = Notification.Name("DiagramStudio.exportODT")
    static let diagramReturnToDocumentRequested = Notification.Name("DiagramStudio.returnToDocument")
    static let diagramSelectRendererRequested = Notification.Name("DiagramStudio.selectRenderer")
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

/// Whether the active window shows a Markdown document, which has an outline.
private struct IsMarkdownDocumentKey: FocusedValueKey {
    typealias Value = Bool
}

extension FocusedValues {
    var isMarkdownDocument: Bool? {
        get { self[IsMarkdownDocumentKey.self] }
        set { self[IsMarkdownDocumentKey.self] = newValue }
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
        PlantUMLServerProcesses.terminateOrphans()
        NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: nil) { _ in
            PlantUMLServerProcesses.shared.terminate()
        }
    }

    var body: some Scene {
        // New opens the PlantUML starter diagram; File > New Markdown Document opens an empty Markdown document.
        DocumentGroup(newDocument: { DiagramFile() }) { file in
            ContentView(model: file.document.model, fileURL: file.fileURL)
        }
        .defaultSize(width: 1100, height: 720)
        .windowToolbarStyle(.unified)
        .commands {
            CommandGroup(after: .newItem) { NewMarkdownDocumentButton() }
            CommandGroup(before: .sidebar) { ShowOutlineButton() }
            CommandGroup(replacing: .importExport) {
                Menu("Export") {
                    Button("SVG…") { NotificationCenter.default.post(name: .diagramExportSVGRequested, object: nil) }
                    Button("PNG…") { NotificationCenter.default.post(name: .diagramExportPNGRequested, object: nil) }
                    Button("PDF…") { NotificationCenter.default.post(name: .diagramExportPDFRequested, object: nil) }
                    Divider()
                    Button("Word Document…") { NotificationCenter.default.post(name: .diagramExportDOCXRequested, object: nil) }
                    Button("OpenDocument Text…") { NotificationCenter.default.post(name: .diagramExportODTRequested, object: nil) }
                }
            }
            CommandMenu("Diagram") {
                Menu("Render with") {
                    ForEach(RendererRegistry().ids, id: \.self) { id in
                        Button(RendererRegistry().displayName(for: id)) {
                            NotificationCenter.default.post(name: .diagramSelectRendererRequested, object: id)
                        }
                    }
                }
                Divider()
                Button("Return to Markdown Document") {
                    NotificationCenter.default.post(name: .diagramReturnToDocumentRequested, object: nil)
                }
            }
        }
        Settings {
            SettingsView().frame(width: 520, height: 420)
        }
    }
}
