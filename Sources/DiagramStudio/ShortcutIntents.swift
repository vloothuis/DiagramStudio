import AppIntents
import AppKit
import DiagramStudioCore
import UniformTypeIdentifiers

// The actions that Diagram Studio offers in the Shortcuts app. Render Diagram
// and Export Document run without a window, also while the app is in the
// background. New Diagram opens a window, which is its purpose.
// build-app.sh writes the metadata that Shortcuts reads to
// Contents/Resources/Metadata.appintents.

/// A diagram renderer that Render Diagram can use.
enum ShortcutRenderer: String, AppEnum {
    case plantuml, mermaid

    static var typeDisplayRepresentation: TypeDisplayRepresentation = "Renderer"
    static var caseDisplayRepresentations: [ShortcutRenderer: DisplayRepresentation] = [
        .plantuml: "PlantUML",
        .mermaid: "Mermaid",
    ]
}

/// The image formats of Render Diagram. The raw value is the file extension.
enum ShortcutImageFormat: String, AppEnum {
    case png, pdf, svg

    static var typeDisplayRepresentation: TypeDisplayRepresentation = "Image Format"
    static var caseDisplayRepresentations: [ShortcutImageFormat: DisplayRepresentation] = [
        .png: "PNG",
        .pdf: "PDF",
        .svg: "SVG",
    ]
}

/// The document formats of Export Document. The raw value is the file
/// extension. Shortcuts reads the cases from the metadata that the build
/// writes, so the App Store build, which has no pandoc, leaves out Word and
/// OpenDocument at compile time.
enum ShortcutDocumentFormat: String, AppEnum {
    #if APP_STORE
    case pdf, html
    #else
    case pdf, html, docx, odt
    #endif

    static var typeDisplayRepresentation: TypeDisplayRepresentation = "Document Format"
    #if APP_STORE
    static var caseDisplayRepresentations: [ShortcutDocumentFormat: DisplayRepresentation] = [
        .pdf: "PDF",
        .html: "HTML",
    ]
    #else
    static var caseDisplayRepresentations: [ShortcutDocumentFormat: DisplayRepresentation] = [
        .pdf: "PDF",
        .html: "HTML",
        .docx: "Word Document",
        .odt: "OpenDocument Text",
    ]
    #endif
}

/// The kinds of document that New Diagram creates.
enum ShortcutDocumentKind: String, AppEnum {
    case plantuml, mermaid, markdown

    static var typeDisplayRepresentation: TypeDisplayRepresentation = "Document Kind"
    static var caseDisplayRepresentations: [ShortcutDocumentKind: DisplayRepresentation] = [
        .plantuml: "PlantUML Diagram",
        .mermaid: "Mermaid Diagram",
        .markdown: "Markdown Document",
    ]

    var kind: DocumentKind {
        switch self {
        case .plantuml: return .plantUML
        case .mermaid: return .mermaid
        case .markdown: return .markdown
        }
    }
}

/// An error that Shortcuts shows to the user as it is.
struct ShortcutError: LocalizedError, CustomLocalizedStringResourceConvertible {
    let message: String
    init(_ message: String) { self.message = message }

    var errorDescription: String? { message }
    var localizedStringResource: LocalizedStringResource { "\(message)" }
}

/// What the actions do once their input is read. Output is light and
/// sanitised, the same as File > Export. Shortcuts and the other apps of
/// Services get short, general error messages. The render error itself can
/// name files and quote the source, so it stays in Diagram Studio, which
/// shows it when the diagram is opened there.
struct ShortcutActions {
    static let renderFailed = ShortcutError(String(localized: "Could not render the diagram. Open it in Diagram Studio to see the problem."))
    static let exportFailed = ShortcutError(String(localized: "Could not export the document. Open it in Diagram Studio to see the problem."))

    var registry = RendererRegistry()

    /// A diagram rendered as a PNG, a PDF or an SVG. PlantUML includes files
    /// only from `folder`, the folder of the diagram file, when Shortcuts
    /// passes its location.
    func image(source: String, renderer id: String, format: ShortcutImageFormat, name: String, folder: URL? = nil) async throws -> IntentFile {
        let renderer = try renderer(id, for: source)
        let data: Data
        do {
            switch format {
            case .png: data = try await renderer.renderPNG(source, folder: folder)
            case .pdf: data = try await renderer.renderPDF(source, folder: folder)
            case .svg: data = Data(try await renderer.render(source, appearance: .light, folder: folder).utf8)
            }
        } catch {
            throw Self.renderFailed
        }
        return Self.file(data, name: name, extension: format.rawValue)
    }

    /// A diagram as the light PNG, PDF and TIFF of Copy Image, for the
    /// Services menu. The selected text has no folder, so it includes no files.
    func imageItem(source: String, renderer id: String) async throws -> NSPasteboardItem {
        let renderer = try renderer(id, for: source)
        do {
            return try await DiagramClipboard.item(for: DiagramSource(source, renderer: id)!, as: .image, renderer: renderer)
        } catch {
            throw Self.renderFailed
        }
    }

    /// The renderer for a diagram that is not empty.
    private func renderer(_ id: String, for source: String) throws -> any DiagramRenderer {
        guard !source.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw ShortcutError(String(localized: "The diagram is empty, so there is nothing to render."))
        }
        guard let renderer = registry.renderer(for: id) else { throw ShortcutError(String(localized: "The \(id) renderer is not available.")) }
        return renderer
    }

    /// A whole document as PDF, HTML, Word or OpenDocument. Images follow
    /// `ExportImagePolicy`, so only images in `baseDirectory` or below it are
    /// embedded; without a folder, no local images are.
    func document(markdown: String, baseDirectory: URL?, title: String, format: ShortcutDocumentFormat) async throws -> IntentFile {
        guard !markdown.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw ShortcutError(String(localized: "The document is empty, so there is nothing to export."))
        }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("DiagramStudio-shortcut-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let output = folder.appendingPathComponent("document.\(format.rawValue)")
        do {
            switch format {
            case .pdf: try await HTMLDocumentExporter(registry: registry).exportPDF(markdown: markdown, baseDirectory: baseDirectory, title: title, to: output)
            case .html: try await HTMLDocumentExporter(registry: registry).exportHTML(markdown: markdown, baseDirectory: baseDirectory, title: title, to: output)
            #if !APP_STORE
            case .docx: try await DocumentExporter(registry: registry).export(markdown: markdown, baseDirectory: baseDirectory, format: .docx, to: output)
            case .odt: try await DocumentExporter(registry: registry).export(markdown: markdown, baseDirectory: baseDirectory, format: .odt, to: output)
            #endif
            }
        } catch DocumentExportError.pandocMissing {
            throw ShortcutError(String(localized: "This copy of Diagram Studio cannot export Word and OpenDocument files."))
        } catch {
            throw Self.exportFailed
        }
        return Self.file(try Data(contentsOf: output), name: title, extension: format.rawValue)
    }

    static func file(_ data: Data, name: String, extension fileExtension: String) -> IntentFile {
        IntentFile(data: data, filename: "\(name).\(fileExtension)", type: UTType(filenameExtension: fileExtension))
    }

    /// The text of a file from Shortcuts, which must be UTF-8.
    static func text(of file: IntentFile) throws -> String {
        guard let text = String(data: file.data, encoding: .utf8) else {
            throw ShortcutError(String(localized: "“\(file.filename)” is not UTF-8 text."))
        }
        return text
    }

    /// The file name without its extension, or `fallback` for an unnamed file.
    static func name(of file: IntentFile?, fallback: String) -> String {
        let name = file.map { URL(fileURLWithPath: $0.filename).deletingPathExtension().lastPathComponent } ?? ""
        return name.isEmpty ? fallback : name
    }
}

/// Renders a diagram file or diagram text to an image file.
struct RenderDiagramIntent: AppIntent {
    static var title: LocalizedStringResource = "Render Diagram"
    static var description = IntentDescription("Renders a PlantUML or Mermaid diagram as a PNG, PDF or SVG image. Give a diagram file or diagram text. The image is light, like an export.")
    static var openAppWhenRun = false

    @Parameter(title: "Diagram File", description: "A PlantUML or Mermaid file. It is used instead of the text.", supportedTypeIdentifiers: ["public.plain-text"])
    var file: IntentFile?

    @Parameter(title: "Diagram Text", description: "The diagram source, when there is no file.", inputOptions: String.IntentInputOptions(multiline: true))
    var text: String?

    @Parameter(title: "Renderer", description: "The renderer to use. Without one, a .mmd or .mermaid file uses Mermaid and anything else uses PlantUML.")
    var renderer: ShortcutRenderer?

    @Parameter(title: "Format", default: .png)
    var format: ShortcutImageFormat

    static var parameterSummary: some ParameterSummary {
        Summary("Render \(\.$file) as \(\.$format)") { // Not localised here: the catalog has the format string.
            \.$text
            \.$renderer
        }
    }

    func perform() async throws -> some IntentResult & ReturnsValue<IntentFile> {
        .result(value: try await image())
    }

    func image(actions: ShortcutActions = ShortcutActions()) async throws -> IntentFile {
        let source: String
        var rendererID = renderer?.rawValue
        // Includes are read next to the file only when Shortcuts passes its location.
        let folder = file?.fileURL?.deletingLastPathComponent()
        if let file {
            let kind = DocumentKind(url: URL(fileURLWithPath: file.filename))
            guard kind != .markdown else { throw ShortcutError(String(localized: "“\(file.filename)” is a Markdown document. Use Export Document for Markdown.")) }
            source = try ShortcutActions.text(of: file)
            rendererID = rendererID ?? kind.rendererID
        } else {
            source = text ?? ""
        }
        return try await actions.image(source: source, renderer: rendererID ?? "plantuml", format: format, name: ShortcutActions.name(of: file, fallback: String(localized: "Diagram")), folder: folder)
    }
}

/// Exports a Markdown document as PDF, HTML, Word or OpenDocument.
struct ExportDocumentIntent: AppIntent {
    static var title: LocalizedStringResource = "Export Document"
    #if APP_STORE
    static var description = IntentDescription("Exports a Markdown document with its diagrams as PDF or HTML. A diagram file exports as a document with just that diagram.") // Not localised here: the catalog has it for the App Store build.
    #else
    static var description = IntentDescription("Exports a Markdown document with its diagrams as PDF, HTML, Word or OpenDocument. A diagram file exports as a document with just that diagram.")
    #endif
    static var openAppWhenRun = false

    @Parameter(title: "Document", description: "A Markdown, PlantUML or Mermaid file.", supportedTypeIdentifiers: ["public.plain-text"])
    var file: IntentFile

    @Parameter(title: "Format", default: .pdf)
    var format: ShortcutDocumentFormat

    static var parameterSummary: some ParameterSummary {
        Summary("Export \(\.$file) as \(\.$format)") // Not localised here: the catalog has the format string.
    }

    func perform() async throws -> some IntentResult & ReturnsValue<IntentFile> {
        .result(value: try await document())
    }

    func document(actions: ShortcutActions = ShortcutActions()) async throws -> IntentFile {
        let document = DiagramDocument(text: try ShortcutActions.text(of: file), kind: DocumentKind(url: URL(fileURLWithPath: file.filename)))
        // Images next to the document are embedded only when Shortcuts
        // passes the file's location.
        let baseDirectory = file.fileURL?.deletingLastPathComponent()
        return try await actions.document(markdown: document.exportMarkdown, baseDirectory: baseDirectory,
                                          title: ShortcutActions.name(of: file, fallback: String(localized: "Document")), format: format)
    }
}

/// Creates an untitled document with the text and opens it in a window.
struct NewDiagramIntent: AppIntent {
    static var title: LocalizedStringResource = "New Diagram"
    static var description = IntentDescription("Creates a PlantUML or Mermaid diagram, or a Markdown document, with the text, and opens it in Diagram Studio. Without text, a diagram starts from a small example.")
    static var openAppWhenRun = true

    @Parameter(title: "Text", inputOptions: String.IntentInputOptions(multiline: true))
    var text: String?

    @Parameter(title: "Kind", default: .plantuml)
    var kind: ShortcutDocumentKind

    static var parameterSummary: some ParameterSummary {
        Summary("New \(\.$kind) with \(\.$text)") // Not localised here: the catalog has the format string.
    }

    @MainActor
    func perform() async throws -> some IntentResult {
        NewDocumentRequest.open(document)
        return .result()
    }

    var document: DiagramDocument {
        if let text, !text.isEmpty { return DiagramDocument(text: text, kind: kind.kind) }
        switch kind {
        case .plantuml: return DiagramDocument()
        case .mermaid: return DiagramDocument(text: DiagramDocument.mermaidStarter, kind: .mermaid)
        case .markdown: return DiagramDocument(text: "", kind: .markdown)
        }
    }
}

/// Runs a script of the Scripts menu on the frontmost document, as the menu
/// does: on the selection, or on the whole document when nothing is
/// selected. A failed script gives its message to Shortcuts instead of
/// showing an alert.
struct RunScriptIntent: AppIntent {
    static var title: LocalizedStringResource = "Run Script"
    static var description = IntentDescription("Runs a script from the Scripts menu on the frontmost document in Diagram Studio, on its selection or on the whole document. A script in a submenu has a name such as “Markdown/Sort Lines”. Returns whether the document changed.")
    static var openAppWhenRun = false

    @Parameter(title: "Script", description: "The name of the script, as the Scripts menu shows it.", optionsProvider: ScriptNameOptions())
    var name: String

    static var parameterSummary: some ParameterSummary {
        Summary("Run \(\.$name)") // Not localised here: the catalog has the format string.
    }

    func perform() async throws -> some IntentResult & ReturnsValue<Bool> {
        .result(value: try await run() == .changed)
    }

    @MainActor
    func run() async throws -> ScriptSession.Result {
        guard let script = ScriptLibrary.shared.script(named: name) else {
            throw ShortcutError(String(localized: "The Scripts menu has no script named “\(name)”."))
        }
        guard let session = ScriptSession.frontmost else { throw ShortcutError(String(localized: "Open a document in Diagram Studio first.")) }
        let result = await session.run(script, showsFailure: false)
        if case .failed(let message) = result { throw ShortcutError(message) }
        return result
    }
}

/// The names of the scripts in the Scripts menu, for the Script parameter.
struct ScriptNameOptions: DynamicOptionsProvider {
    func results() async throws -> [String] {
        await MainActor.run {
            var seen = Set<String>()
            return ScriptLibrary.shared.allEntries.flatMap(\.scripts).map(\.name).filter { seen.insert($0).inserted }
        }
    }
}

/// Opens an untitled document with given contents. The DocumentGroup makes
/// each new document with `take()`, so File > New and this share one path.
enum NewDocumentRequest {
    private static var pending: DiagramDocument?

    @MainActor
    static func open(_ document: DiagramDocument) {
        pending = document
        NSDocumentController.shared.newDocument(nil)
        pending = nil
    }

    /// The contents for the next new document, or the PlantUML starter.
    static func take() -> DiagramDocument {
        defer { pending = nil }
        return pending ?? DiagramDocument()
    }
}

/// The phrases for Siri and Spotlight, and the actions that Shortcuts shows
/// for the app before the user builds a shortcut. The phrases are in English
/// only: build-app.sh passes --no-app-shortcuts-localization, so there is no
/// AppShortcuts.xcstrings.
struct DiagramStudioShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: RenderDiagramIntent(), phrases: [
            "Render a diagram with \(.applicationName)", // Not localised
            "Render a diagram in \(.applicationName)", // Not localised
            "Make a diagram image with \(.applicationName)", // Not localised
        ], shortTitle: "Render Diagram", systemImageName: "photo")
        AppShortcut(intent: ExportDocumentIntent(), phrases: [
            "Export a document with \(.applicationName)", // Not localised
            "Export a document in \(.applicationName)", // Not localised
        ], shortTitle: "Export Document", systemImageName: "doc.richtext")
        AppShortcut(intent: NewDiagramIntent(), phrases: [
            "New diagram in \(.applicationName)", // Not localised
            "Create a diagram in \(.applicationName)", // Not localised
        ], shortTitle: "New Diagram", systemImageName: "plus.rectangle.on.rectangle")
        AppShortcut(intent: RunScriptIntent(), phrases: [
            "Run a script in \(.applicationName)", // Not localised
        ], shortTitle: "Run Script", systemImageName: "applescript")
    }
}
