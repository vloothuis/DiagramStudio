import AppKit
import UniformTypeIdentifiers

/// Exports the open document through a save panel: the preview as SVG, the
/// diagram as PNG or PDF, the source, or the whole document with
/// `DocumentExporter` or `HTMLDocumentExporter`. Failures are passed to `onError`.
@MainActor
struct DiagramExporter {
    let model: DiagramDocumentModel
    let onError: @MainActor (String) -> Void
    var onPandocMissing: @MainActor (DocumentExporter.Format) -> Void = { _ in }

    /// Exports the preview's diagram. A dark preview is rendered light first.
    func exportSVG() {
        guard !model.svg.isEmpty else {
            return onError("There is no rendered diagram to export yet. Wait until the preview shows the diagram, then try again.")
        }
        guard let url = exportURL(extension: "svg", type: UTType(filenameExtension: "svg") ?? .image) else { return }
        Task {
            do {
                let svg = try await model.lightSVG()
                try Data(svg.utf8).write(to: url, options: .atomic)
            } catch { onError("Could not export SVG: \(error.localizedDescription)") }
        }
    }

    func exportPNG() {
        let source = model.source
        guard !source.isEmpty else { return onError("The document is empty, so there is nothing to export.") }
        guard let url = exportURL(extension: "png", type: .png) else { return }
        let renderer = model.previewRenderer
        Task {
            do {
                let data = try await renderer.renderPNG(source)
                try data.write(to: url, options: .atomic)
            } catch { onError("Could not export PNG: \(error.localizedDescription)") }
        }
    }

    func exportPDF() {
        let source = model.source
        guard !source.isEmpty else { return onError("The document is empty, so there is nothing to export.") }
        guard let url = exportURL(extension: "pdf", type: .pdf) else { return }
        let renderer = model.previewRenderer
        Task {
            do {
                let data = try await renderer.renderPDF(source)
                try data.write(to: url, options: .atomic)
            } catch { onError("Could not export PDF: \(error.localizedDescription)") }
        }
    }

    /// Exports with pandoc. Without pandoc, `onPandocMissing` offers to download it.
    func exportDocument(_ format: DocumentExporter.Format) {
        guard PandocExecutable.find() != nil else { return onPandocMissing(format) }
        let markdown = model.document.exportMarkdown
        guard let url = exportURL(extension: format.rawValue, type: UTType(filenameExtension: format.rawValue) ?? .data) else { return }
        let baseDirectory = model.fileURL?.deletingLastPathComponent()
        Task {
            do { try await DocumentExporter().export(markdown: markdown, baseDirectory: baseDirectory, format: format, to: url) }
            catch { onError("Could not export \(format.displayName): \(error.localizedDescription)") }
        }
    }

    /// Exports the whole document as one HTML file, or as a PDF printed from it.
    func exportWebDocument(asPDF: Bool) {
        let markdown = model.document.exportMarkdown
        guard !markdown.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return onError("The document is empty, so there is nothing to export.") }
        guard let url = exportURL(extension: asPDF ? "pdf" : "html", type: asPDF ? .pdf : .html) else { return }
        let baseDirectory = model.fileURL?.deletingLastPathComponent()
        let title = model.fileURL?.deletingPathExtension().lastPathComponent ?? "Document"
        Task {
            do {
                let exporter = HTMLDocumentExporter()
                if asPDF { try await exporter.exportPDF(markdown: markdown, baseDirectory: baseDirectory, title: title, to: url) }
                else { try await exporter.exportHTML(markdown: markdown, baseDirectory: baseDirectory, title: title, to: url) }
            } catch { onError("Could not export \(asPDF ? "PDF document" : "HTML document"): \(error.localizedDescription)") }
        }
    }

    func exportSource() {
        let source = model.source
        guard !source.isEmpty else { return onError("The document is empty, so there is nothing to export.") }
        guard let url = exportURL(extension: model.document.kind == .mermaid ? "mmd" : "puml", type: .plainText) else { return }
        do { try source.write(to: url, atomically: true, encoding: .utf8) }
        catch { onError("Could not export source: \(error.localizedDescription)") }
    }

    private func exportURL(extension fileExtension: String, type: UTType) -> URL? {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [type]
        let base = model.fileURL?.deletingPathExtension().lastPathComponent ?? "Diagram"
        panel.nameFieldStringValue = "\(base).\(fileExtension)"
        return panel.runModal() == .OK ? panel.url : nil
    }
}
