import AppKit
import DiagramStudioCore

/// What File > Share and the toolbar's Share button share from a window:
/// the document's file, a Markdown document as a PDF or Word file, or the
/// diagram of a diagram file or the selected diagram of a Markdown document
/// as a PNG or PDF file.
struct DiagramShare {
    enum Item: CaseIterable {
        case document, documentPDF, documentWord, diagramPNG, diagramPDF

        var menuTitle: String {
            switch self {
            case .document: return String(localized: "Document…")
            case .documentPDF: return String(localized: "Document as PDF…")
            case .documentWord: return String(localized: "Document as Word…")
            case .diagramPNG: return String(localized: "Diagram as PNG…")
            case .diagramPDF: return String(localized: "Diagram as PDF…")
            }
        }

        /// The items that the Share menus show. The App Store build has no
        /// pandoc, so it has no Word item.
        static var available: [Item] { allCases.filter { $0 != .documentWord || DocumentExporter.isIncluded } }

        var isDocument: Bool { [.document, .documentPDF, .documentWord].contains(self) }
    }

    /// The document's file, or nil while it is untitled. An untitled
    /// document has no file to share, so Share Document is disabled.
    let documentURL: URL?
    /// The text of a Markdown document, for Document as PDF and Document
    /// as Word, or nil for a diagram file.
    let markdown: String?
    /// The diagram to share, or nil when there is none.
    let diagram: DiagramSource?
    /// The diagram's file name without its extension, as a drag names it.
    let diagramName: String

    init(documentURL: URL?, markdown: String? = nil, diagram: DiagramSource?, diagramName: String) {
        self.documentURL = documentURL
        self.markdown = markdown
        self.diagram = diagram
        self.diagramName = diagramName
    }

    /// The name of a shared PDF or Word file without its extension: the
    /// document's file name, as File > Export suggests it.
    var documentName: String { documentURL?.deletingPathExtension().lastPathComponent ?? String(localized: "Untitled") }

    /// The diagram that Copy Diagram copies, named as a drag of it is named.
    @MainActor
    init(model: DiagramDocumentModel) {
        let diagram = model.copyableDiagram
        var name = String(localized: "Diagram")
        if let diagram {
            if model.isMarkdownDocument, let id = model.focusedDiagramID {
                name = DiagramDragName.forMarkdownDiagram(diagram, index: id, fileURL: model.fileURL)
            } else {
                name = DiagramDragName.forFile(diagram, fileURL: model.fileURL)
            }
        }
        self.init(documentURL: model.fileURL, markdown: model.isMarkdownDocument ? model.document.exportMarkdown : nil,
                  diagram: diagram, diagramName: name)
    }

    func canShare(_ item: Item) -> Bool {
        switch item {
        case .document: return documentURL != nil
        case .documentPDF, .documentWord:
            guard Item.available.contains(item), let markdown else { return false }
            return !markdown.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        case .diagramPNG, .diagramPDF: return diagram != nil
        }
    }

    /// The files to share. A Markdown document is exported as File > Export
    /// exports it. The diagram is rendered light, as for Copy Image and
    /// drags, from the render cache when it can be. Each file is written to
    /// a new folder in `directory`.
    func files(for item: Item, registry: RendererRegistry, in directory: URL) async throws -> [URL] {
        switch item {
        case .document:
            guard let documentURL else { throw RendererError.renderFailed(String(localized: "Save the document to share it.")) }
            return [documentURL]
        case .documentPDF, .documentWord:
            guard canShare(item), let markdown else { throw RendererError.renderFailed(String(localized: "The document is empty, so there is nothing to share.")) }
            let baseDirectory = documentURL?.deletingLastPathComponent()
            let url = try Self.newFile(named: documentName, extension: item == .documentPDF ? "pdf" : "docx", in: directory)
            do {
                if item == .documentPDF {
                    try await HTMLDocumentExporter(registry: registry).exportPDF(markdown: markdown, baseDirectory: baseDirectory, title: documentName, to: url)
                } else {
                    try await DocumentExporter(registry: registry).export(markdown: markdown, baseDirectory: baseDirectory, format: .docx, to: url)
                }
            } catch {
                try? FileManager.default.removeItem(at: url.deletingLastPathComponent())
                throw error
            }
            return [url]
        case .diagramPNG, .diagramPDF:
            guard let diagram else { throw RendererError.renderFailed(String(localized: "There is no diagram to share.")) }
            guard let renderer = registry.renderer(for: diagram.renderer) else {
                throw RendererError.renderFailed(String(localized: "The \(diagram.renderer) renderer is not available."))
            }
            let data: Data, fileExtension: String
            if item == .diagramPNG {
                (data, fileExtension) = (try await DiagramClipboard.imageData(for: diagram, renderer: renderer).png, "png")
            } else {
                (data, fileExtension) = (try await renderer.renderPDF(diagram.source, folder: diagram.folder), "pdf")
            }
            let url = try Self.newFile(named: diagramName, extension: fileExtension, in: directory)
            try data.write(to: url, options: .atomic)
            return [url]
        }
    }

    /// The URL of a file in a new folder in `directory`. Each share gets its
    /// own folder, so the file keeps its name while an earlier share may
    /// still read its file.
    private static func newFile(named name: String, extension fileExtension: String, in directory: URL) throws -> URL {
        let folder = directory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder.appendingPathComponent(name).appendingPathExtension(fileExtension)
    }

    /// The folder for shared diagram files. Folders from shares more than
    /// a day old are removed; the system also empties it in time.
    static func directory() -> URL {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("Shared Diagrams", isDirectory: true) // Not localised: a temporary folder
        let old = Date().addingTimeInterval(-24 * 60 * 60)
        let folders = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.creationDateKey])) ?? []
        for folder in folders where ((try? folder.resourceValues(forKeys: [.creationDateKey]))?.creationDate ?? .distantFuture) < old {
            try? FileManager.default.removeItem(at: folder)
        }
        return directory
    }
}

/// Shows the standard share picker for a window, below the toolbar's Share
/// button.
@MainActor
final class DiagramSharer {
    private var task: Task<Void, Never>?

    /// Saves the document's changes before it shares the file, renders the
    /// diagram before it shares an image, then shows the picker.
    func share(_ item: DiagramShare.Item, content: DiagramShare, registry: RendererRegistry, document: NSDocument?, window: NSWindow?, onError: @escaping (String) -> Void) {
        guard content.canShare(item), let window else { return }
        task?.cancel()
        task = Task {
            do {
                if item == .document, let document, document.isDocumentEdited {
                    await withCheckedContinuation { continuation in
                        document.autosave(withImplicitCancellability: false) { _ in continuation.resume() }
                    }
                }
                let urls = try await content.files(for: item, registry: registry, in: DiagramShare.directory())
                guard !Task.isCancelled, window.isVisible else { return }
                show(urls, in: window)
            } catch {
                guard !Task.isCancelled else { return }
                onError(item.isDocument ? String(localized: "Could not share the document: \(error.localizedDescription)") : String(localized: "Could not share the diagram: \(error.localizedDescription)"))
            }
        }
    }

    private func show(_ items: [Any], in window: NSWindow) {
        guard let place = Self.pickerPlace(in: window) else { return }
        NSSharingServicePicker(items: items).show(relativeTo: place.rect, of: place.view, preferredEdge: place.edge)
    }

    /// Where the picker opens: below the Share button, or, when the button
    /// is in the toolbar's overflow menu or the toolbar is hidden, below the
    /// trailing end of the toolbar.
    static func pickerPlace(in window: NSWindow) -> (view: NSView, rect: NSRect, edge: NSRectEdge, isButton: Bool)? {
        if window.toolbar?.isVisible == true,
           let button = window.toolbar?.items.first(where: { $0.label == DocumentToolbarItem.share.title })?.view,
           button.window === window, !button.isHiddenOrHasHiddenAncestor, !button.visibleRect.isEmpty {
            return (button, button.bounds, button.isFlipped ? .maxY : .minY, true)
        }
        guard let view = window.contentView else { return nil }
        let layout = window.contentLayoutRect
        let point = view.convert(NSRect(x: layout.maxX - 36, y: layout.maxY - 1, width: 1, height: 1), from: nil)
        return (view, point, view.isFlipped ? .maxY : .minY, false)
    }
}
