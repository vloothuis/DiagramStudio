import SwiftUI
import AppKit
import UniformTypeIdentifiers

extension Notification.Name {
    static let diagramNewRequested = Notification.Name("DiagramStudio.new")
    static let diagramOpenRequested = Notification.Name("DiagramStudio.open")
    static let diagramOpenURLRequested = Notification.Name("DiagramStudio.openURL")
    static let diagramSaveRequested = Notification.Name("DiagramStudio.save")
    static let diagramSaveAsRequested = Notification.Name("DiagramStudio.saveAs")
    static let diagramExportSVGRequested = Notification.Name("DiagramStudio.exportSVG")
    static let diagramExportPNGRequested = Notification.Name("DiagramStudio.exportPNG")
    static let diagramExportPDFRequested = Notification.Name("DiagramStudio.exportPDF")
    static let diagramExportDOCXRequested = Notification.Name("DiagramStudio.exportDOCX")
    static let diagramExportODTRequested = Notification.Name("DiagramStudio.exportODT")
    static let diagramReturnToDocumentRequested = Notification.Name("DiagramStudio.returnToDocument")
    static let diagramSelectRendererRequested = Notification.Name("DiagramStudio.selectRenderer")
}

/// Receives files opened from Finder or `open`, and holds them until a window
/// has appeared and can open document windows.
final class AppDelegate: NSObject, NSApplicationDelegate {
    var openDocument: ((URL) -> Void)? { didSet { openPendingURLs() } }
    /// Whether the app was launched to open files, so the launch window with
    /// the starter diagram is not needed. Reading it clears it.
    var launchedForFiles: Bool {
        defer { opensFilesAtLaunch = false }
        return opensFilesAtLaunch
    }
    private var opensFilesAtLaunch = false
    private var didFinishLaunching = false
    private var pendingURLs: [URL] = []

    func applicationDidFinishLaunching(_ notification: Notification) {
        didFinishLaunching = true
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        if !didFinishLaunching { opensFilesAtLaunch = true }
        pendingURLs += urls
        openPendingURLs()
    }

    private func openPendingURLs() {
        guard let openDocument else { return }
        let urls = pendingURLs
        pendingURLs = []
        urls.forEach(openDocument)
    }
}

/// The window SwiftUI opens at launch. It closes itself when the app was
/// launched to open files, which get their own document windows.
private struct UntitledWindow: View {
    let appDelegate: AppDelegate
    let recentDocuments: RecentDocuments
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        ContentView(recentDocuments: recentDocuments)
            .background(WindowReader { window in
                let launchedForFiles = appDelegate.launchedForFiles
                appDelegate.openDocument = { openWindow(value: $0) }
                if launchedForFiles { window.close() }
            })
    }
}

/// Calls back with the window that hosts this view once it is in one.
private struct WindowReader: NSViewRepresentable {
    let onWindow: (NSWindow) -> Void

    func makeNSView(context: Context) -> NSView { WindowReaderView(onWindow: onWindow) }
    func updateNSView(_ view: NSView, context: Context) {}

    private final class WindowReaderView: NSView {
        let onWindow: (NSWindow) -> Void
        init(onWindow: @escaping (NSWindow) -> Void) {
            self.onWindow = onWindow
            super.init(frame: .zero)
        }
        required init?(coder: NSCoder) { nil }
        override func viewDidMoveToWindow() {
            guard let window else { return }
            DispatchQueue.main.async { [onWindow] in onWindow(window) }
        }
    }
}

@main
struct DiagramStudioApp: App {
    @NSApplicationDelegateAdaptor private var appDelegate: AppDelegate
    @StateObject private var recentDocuments = RecentDocuments()
    @Environment(\.openWindow) private var openWindow

    init() {
        PlantUMLServerProcesses.terminateOrphans()
        NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: nil) { _ in
            PlantUMLServerProcesses.shared.terminate()
        }
    }

    var body: some Scene {
        WindowGroup("Diagram Studio") {
            UntitledWindow(appDelegate: appDelegate, recentDocuments: recentDocuments)
        }
            // The app delegate opens files, so SwiftUI must not create a
            // window for each open event as well.
            .handlesExternalEvents(matching: [])
            .defaultSize(width: 1100, height: 720)
            .windowToolbarStyle(.unified)
        WindowGroup("Diagram Studio", id: "document", for: URL.self) { $url in
            ContentView(recentDocuments: recentDocuments, openingURL: url)
        }
        .handlesExternalEvents(matching: [])
        .defaultSize(width: 1100, height: 720)
        .windowToolbarStyle(.unified)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("New Diagram") { NotificationCenter.default.post(name: .diagramNewRequested, object: nil) }
                    .keyboardShortcut("n", modifiers: .command)
            }
            CommandGroup(after: .newItem) {
                Button("Open…") {
                    let panel = NSOpenPanel()
                    panel.allowedContentTypes = [.plainText, UTType(filenameExtension: "md") ?? .plainText]
                    panel.allowsOtherFileTypes = true
                    panel.canChooseDirectories = false
                    panel.canChooseFiles = true
                    if panel.runModal() == .OK, let url = panel.url { openWindow(value: url) }
                }
                    .keyboardShortcut("o", modifiers: .command)
                Menu("Open Recent") {
                    if recentDocuments.urls.isEmpty {
                        Button("No Recent Documents") {}.disabled(true)
                    } else {
                        ForEach(recentDocuments.urls, id: \.path) { url in
                            Button(url.lastPathComponent) { openWindow(value: url) }
                        }
                        Divider()
                        Button("Clear Menu") { recentDocuments.clear() }
                    }
                }
            }
        }
        .commands {
                CommandGroup(replacing: .saveItem) {
                    Button("Save") { NotificationCenter.default.post(name: .diagramSaveRequested, object: nil) }
                        .keyboardShortcut("s", modifiers: .command)
                    Button("Save As…") { NotificationCenter.default.post(name: .diagramSaveAsRequested, object: nil) }
                        .keyboardShortcut("s", modifiers: [.command, .shift])
                    Divider()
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
            SettingsView().frame(width: 520, height: 300)
        }
    }
}
