import AppKit
import DiagramStudioCore

/// What File > Share and the toolbar's Share button share from a window:
/// the document's file, or the diagram of a diagram file or the selected
/// diagram of a Markdown document as a PNG or PDF file.
struct DiagramShare {
    enum Item: CaseIterable {
        case document, diagramPNG, diagramPDF

        var menuTitle: String {
            switch self {
            case .document: return "Document…"
            case .diagramPNG: return "Diagram as PNG…"
            case .diagramPDF: return "Diagram as PDF…"
            }
        }
    }

    /// The document's file, or nil while it is untitled. An untitled
    /// document has no file to share, so Share Document is disabled.
    let documentURL: URL?
    /// The diagram to share, or nil when there is none.
    let diagram: DiagramSource?
    /// The diagram's file name without its extension, as a drag names it.
    let diagramName: String

    init(documentURL: URL?, diagram: DiagramSource?, diagramName: String) {
        self.documentURL = documentURL
        self.diagram = diagram
        self.diagramName = diagramName
    }

    /// The diagram that Copy Diagram copies, named as a drag of it is named.
    @MainActor
    init(model: DiagramDocumentModel) {
        let diagram = model.copyableDiagram
        var name = "Diagram"
        if let diagram {
            if model.isMarkdownDocument, let id = model.focusedDiagramID {
                name = DiagramDragName.forMarkdownDiagram(diagram, index: id, fileURL: model.fileURL)
            } else {
                name = DiagramDragName.forFile(diagram, fileURL: model.fileURL)
            }
        }
        self.init(documentURL: model.fileURL, diagram: diagram, diagramName: name)
    }

    func canShare(_ item: Item) -> Bool {
        item == .document ? documentURL != nil : diagram != nil
    }

    /// The files to share. The diagram is rendered light, as for Copy Image
    /// and drags, from the render cache when it can be, and written to a new
    /// folder in `directory`.
    func files(for item: Item, registry: RendererRegistry, in directory: URL) async throws -> [URL] {
        switch item {
        case .document:
            guard let documentURL else { throw RendererError.renderFailed("Save the document to share it.") }
            return [documentURL]
        case .diagramPNG, .diagramPDF:
            guard let diagram else { throw RendererError.renderFailed("There is no diagram to share.") }
            guard let renderer = registry.renderer(for: diagram.renderer) else {
                throw RendererError.renderFailed("The \(diagram.renderer) renderer is not available.")
            }
            let data: Data, fileExtension: String
            if item == .diagramPNG {
                (data, fileExtension) = (try await DiagramClipboard.imageData(for: diagram, renderer: renderer).png, "png")
            } else {
                (data, fileExtension) = (try await renderer.renderPDF(diagram.source, folder: diagram.folder), "pdf")
            }
            // Each share gets its own folder, so the file keeps the
            // diagram's name while an earlier share may still read its file.
            let folder = directory.appendingPathComponent(UUID().uuidString, isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let url = folder.appendingPathComponent(diagramName).appendingPathExtension(fileExtension)
            try data.write(to: url, options: .atomic)
            return [url]
        }
    }

    /// The folder for shared diagram files. Folders from shares more than
    /// a day old are removed; the system also empties it in time.
    static func directory() -> URL {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("Shared Diagrams", isDirectory: true)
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
                onError("Could not share the \(item == .document ? "document" : "diagram"): \(error.localizedDescription)")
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
           let button = window.toolbar?.items.first(where: { $0.label == "Share" })?.view,
           button.window === window, !button.isHiddenOrHasHiddenAncestor, !button.visibleRect.isEmpty {
            return (button, button.bounds, button.isFlipped ? .maxY : .minY, true)
        }
        guard let view = window.contentView else { return nil }
        let layout = window.contentLayoutRect
        let point = view.convert(NSRect(x: layout.maxX - 36, y: layout.maxY - 1, width: 1, height: 1), from: nil)
        return (view, point, view.isFlipped ? .maxY : .minY, false)
    }
}
