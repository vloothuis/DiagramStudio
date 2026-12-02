import AppKit
import DiagramStudioCore
import UniformTypeIdentifiers

/// Exports the open document through a save panel: the preview as SVG, the
/// diagram as PNG or PDF, the source, or the whole document with
/// `DocumentExporter` or `HTMLDocumentExporter`. Failures are passed to `onError`.
@MainActor
struct DiagramExporter {
    let model: DiagramDocumentModel
    let onError: @MainActor (String) -> Void
    /// The open comments of the document, which HTML, PDF and Word exports
    /// can include. See docs/comments-design.md.
    var comments: [DocumentComment] = []

    static let includesCommentsKey = "exportIncludesComments"
    static let commentAuthorKey = "exportCommentAuthor"

    /// The exports in File > Export, in menu order. Diagram exports come
    /// before whole-document exports. The App Store build has no Word and
    /// OpenDocument export.
    enum Kind: CaseIterable {
        case svg, png, pdf, docx, odt, htmlDocument, pdfDocument

        static var allCases: [Kind] {
            [.svg, .png, .pdf] + (DocumentExporter.isIncluded ? [.docx, .odt] : []) + [.htmlDocument, .pdfDocument]
        }

        /// The first whole-document export. The menu puts a separator before it.
        static var firstDocumentExport: Kind { DocumentExporter.isIncluded ? .docx : .htmlDocument }

        var menuTitle: String {
            switch self {
            case .svg: String(localized: "SVG…")
            case .png: String(localized: "PNG…")
            case .pdf: String(localized: "PDF…")
            case .docx: String(localized: "Word Document…")
            case .odt: String(localized: "OpenDocument Text…")
            case .htmlDocument: String(localized: "HTML Document…")
            case .pdfDocument: String(localized: "PDF Document…")
            }
        }

        /// SVG, PNG and PDF export the preview of a diagram file. A Markdown
        /// document has no preview, so only the document exports apply.
        func isAvailable(isMarkdownDocument: Bool) -> Bool {
            switch self {
            case .svg, .png, .pdf: !isMarkdownDocument
            case .docx, .odt, .htmlDocument, .pdfDocument: true
            }
        }

        /// The export that ⇧⌘E runs: a PDF of a Markdown document, which
        /// prints and shares the same everywhere, or a PNG of a diagram,
        /// which slides, wikis and chat apps all accept.
        static func primary(isMarkdownDocument: Bool) -> Kind {
            isMarkdownDocument ? .pdfDocument : .png
        }
    }

    func export(_ kind: Kind) {
        switch kind {
        case .svg: exportSVG()
        case .png: exportPNG()
        case .pdf: exportPDF()
        case .docx: exportDocument(.docx)
        case .odt: exportDocument(.odt)
        case .htmlDocument: exportWebDocument(asPDF: false)
        case .pdfDocument: exportWebDocument(asPDF: true)
        }
    }

    /// Exports the preview's diagram. A dark preview is rendered light first.
    func exportSVG() {
        guard !model.svg.isEmpty else {
            return onError(String(localized: "There is no rendered diagram to export yet. Wait until the preview shows the diagram, then try again."))
        }
        guard let url = exportURL(extension: "svg", type: UTType(filenameExtension: "svg") ?? .image) else { return }
        Task {
            do {
                let svg = try await model.lightSVG()
                try Data(svg.utf8).write(to: url, options: .atomic)
            } catch { onError(String(localized: "Could not export SVG: \(error.localizedDescription)")) }
        }
    }

    func exportPNG() {
        let source = model.source
        guard !source.isEmpty else { return onError(String(localized: "The document is empty, so there is nothing to export.")) }
        guard let url = exportURL(extension: "png", type: .png) else { return }
        let renderer = model.previewRenderer
        let folder = model.includeFolder
        Task {
            do {
                let data = try await renderer.renderPNG(source, folder: folder)
                try data.write(to: url, options: .atomic)
            } catch { onError(String(localized: "Could not export PNG: \(error.localizedDescription)")) }
        }
    }

    func exportPDF() {
        let source = model.source
        guard !source.isEmpty else { return onError(String(localized: "The document is empty, so there is nothing to export.")) }
        guard let url = exportURL(extension: "pdf", type: .pdf) else { return }
        let renderer = model.previewRenderer
        let folder = model.includeFolder
        Task {
            do {
                let data = try await renderer.renderPDF(source, folder: folder)
                try data.write(to: url, options: .atomic)
            } catch { onError(String(localized: "Could not export PDF: \(error.localizedDescription)")) }
        }
    }

    /// Exports with the bundled pandoc.
    func exportDocument(_ format: DocumentExporter.Format) {
        let markdown = model.document.exportMarkdown
        let options = CommentOptions(comments: format == .docx ? comments : [], asksAuthor: true)
        guard let url = exportURL(extension: format.rawValue, type: UTType(filenameExtension: format.rawValue) ?? .data, comments: options) else { return }
        let baseDirectory = model.fileURL?.deletingLastPathComponent()
        let chosen = options.chosen, author = options.author
        Task {
            do { try await DocumentExporter().export(markdown: markdown, baseDirectory: baseDirectory, format: format, to: url, comments: chosen, author: author) }
            catch { onError(String(localized: "Could not export \(format.displayName): \(error.localizedDescription)")) }
        }
    }

    /// Exports the whole document as one HTML file, or as a PDF printed from it.
    func exportWebDocument(asPDF: Bool) {
        let markdown = model.document.exportMarkdown
        guard !markdown.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return onError(String(localized: "The document is empty, so there is nothing to export.")) }
        let options = CommentOptions(comments: comments, asksAuthor: false)
        guard let url = exportURL(extension: asPDF ? "pdf" : "html", type: asPDF ? .pdf : .html, comments: options) else { return }
        let baseDirectory = model.fileURL?.deletingLastPathComponent()
        let title = model.fileURL?.deletingPathExtension().lastPathComponent ?? String(localized: "Document")
        let chosen = options.chosen
        Task {
            do {
                let exporter = HTMLDocumentExporter()
                if asPDF { try await exporter.exportPDF(markdown: markdown, baseDirectory: baseDirectory, title: title, to: url, comments: chosen) }
                else { try await exporter.exportHTML(markdown: markdown, baseDirectory: baseDirectory, title: title, to: url, comments: chosen) }
            } catch { onError(asPDF ? String(localized: "Could not export PDF document: \(error.localizedDescription)") : String(localized: "Could not export HTML document: \(error.localizedDescription)")) }
        }
    }

    func exportSource() {
        let source = model.source
        guard !source.isEmpty else { return onError(String(localized: "The document is empty, so there is nothing to export.")) }
        guard let url = exportURL(extension: model.document.kind == .mermaid ? "mmd" : "puml", type: .plainText) else { return }
        do { try source.write(to: url, atomically: true, encoding: .utf8) }
        catch { onError(String(localized: "Could not export source: \(error.localizedDescription)")) }
    }

    private func exportURL(extension fileExtension: String, type: UTType, comments: CommentOptions? = nil) -> URL? {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [type]
        let base = model.fileURL?.deletingPathExtension().lastPathComponent ?? String(localized: "Diagram")
        panel.nameFieldStringValue = "\(base).\(fileExtension)"
        panel.accessoryView = comments?.accessoryView()
        guard panel.runModal() == .OK else { return nil }
        comments?.read()
        return panel.url
    }

    /// The save panel's Include Comments check box, and for Word the
    /// author of the comments. It shows only when the document has open
    /// comments, is off by default and remembers the choice.
    @MainActor
    final class CommentOptions {
        let comments: [DocumentComment]
        let asksAuthor: Bool
        private let defaults: UserDefaults
        private var checkbox: NSButton?
        private var authorField: NSTextField?
        private(set) var chosen: [DocumentComment] = []
        private(set) var author = ""

        init(comments: [DocumentComment], asksAuthor: Bool, defaults: UserDefaults = .standard) {
            self.comments = comments
            self.asksAuthor = asksAuthor
            self.defaults = defaults
        }

        var savedAuthor: String {
            let saved = defaults.string(forKey: DiagramExporter.commentAuthorKey)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return saved.isEmpty ? NSFullUserName() : saved
        }

        func accessoryView() -> NSView? {
            guard !comments.isEmpty else { return nil }
            let box = NSButton(checkboxWithTitle: String(localized: "Include comments (\(comments.count))"), target: nil, action: nil)
            box.state = defaults.bool(forKey: DiagramExporter.includesCommentsKey) ? .on : .off
            checkbox = box
            var views: [NSView] = [box]
            if asksAuthor {
                let label = NSTextField(labelWithString: String(localized: "Author:"))
                let field = NSTextField(string: savedAuthor)
                field.placeholderString = NSFullUserName()
                field.widthAnchor.constraint(equalToConstant: 200).isActive = true
                field.setAccessibilityLabel(String(localized: "Author of the comments"))
                authorField = field
                views.append(NSStackView(views: [label, field]))
            }
            let stack = NSStackView(views: views)
            stack.orientation = .vertical
            stack.alignment = .leading
            stack.edgeInsets = NSEdgeInsets(top: 10, left: 20, bottom: 10, right: 20)
            return stack
        }

        /// Reads the choice after the panel closed with OK.
        func read() {
            guard let checkbox else { return }
            let includes = checkbox.state == .on
            defaults.set(includes, forKey: DiagramExporter.includesCommentsKey)
            chosen = includes ? comments : []
            if let authorField {
                let typed = authorField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
                defaults.set(typed, forKey: DiagramExporter.commentAuthorKey)
                author = typed.isEmpty ? NSFullUserName() : typed
            } else {
                author = savedAuthor
            }
        }
    }
}
