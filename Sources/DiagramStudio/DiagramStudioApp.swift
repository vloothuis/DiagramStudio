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
    static let diagramReturnToDocumentRequested = Notification.Name("DiagramStudio.returnToDocument")
    static let diagramSelectRendererRequested = Notification.Name("DiagramStudio.selectRenderer")
}

@main
struct DiagramStudioApp: App {
    @StateObject private var recentDocuments = RecentDocuments()
    @Environment(\.openWindow) private var openWindow

    var body: some Scene {
        WindowGroup("Diagram Studio") { ContentView(recentDocuments: recentDocuments) }
            .defaultSize(width: 1100, height: 720)
            .windowToolbarStyle(.unified)
        WindowGroup("Diagram Studio", id: "document", for: URL.self) { $url in
            ContentView(recentDocuments: recentDocuments, openingURL: url)
        }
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
