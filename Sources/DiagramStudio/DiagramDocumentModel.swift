import Foundation
import Combine

/// Holds an open document with its rendering and autosave state. Window and
/// panel concerns stay in the view, so the model runs without UI.
@MainActor
final class DiagramDocumentModel: ObservableObject {
    /// Debounce intervals; tests use shorter ones.
    struct Delays {
        var render: Duration
        var markdownRender: Duration
        var focusedDiagramRender: Duration
        var autosave: Duration

        static let standard = Delays(render: .milliseconds(350), markdownRender: .milliseconds(180), focusedDiagramRender: .milliseconds(250), autosave: .milliseconds(700))
    }

    @Published var document: DiagramDocument
    @Published private(set) var currentFile: URL?
    @Published private(set) var svg = ""
    @Published private(set) var error: String?
    @Published private(set) var selectedRenderer = "plantuml"
    @Published private(set) var markdownDiagrams: [MarkdownDiagramBlock] = []
    @Published private(set) var markdownRendering = false
    @Published private(set) var focusedDiagramID: Int?
    @Published var focusedDiagramCode = ""
    @Published private(set) var markdownDiagramError: String?
    @Published private(set) var markdownDiagramErrorLine: Int?
    private var markdownDiagramErrors: [Int: String] = [:]
    private var markdownDiagramErrorLines: [Int: Int] = [:]
    private var markdownRenderGeneration = 0
    private var renderTask: Task<Void, Never>?
    private var autosaveTask: Task<Void, Never>?
    private let registry: RendererRegistry
    /// Renders diagrams embedded in Markdown, which are always PlantUML.
    private let diagramRenderer: any DiagramRenderer
    private let delays: Delays

    init(document: DiagramDocument = DiagramDocument(), registry: RendererRegistry = RendererRegistry(), diagramRenderer: any DiagramRenderer = PlantUMLRenderer(), delays: Delays = .standard) {
        self.document = document
        self.registry = registry
        self.diagramRenderer = diagramRenderer
        self.delays = delays
    }

    var source: String { document.text }
    var isMarkdownDocument: Bool { document.isMarkdown }

    var focusedDiagram: MarkdownDiagramBlock? {
        guard isMarkdownDocument, let focusedDiagramID else { return nil }
        return markdownDiagrams.first { $0.id == focusedDiagramID }
    }

    // MARK: Editing

    /// Text typed in the PlantUML source editor. The view renders it when the source changes.
    func editSource(_ text: String) {
        document.text = text
        scheduleAutosave()
    }

    /// Text reported by the Markdown editor.
    func markdownChanged(_ text: String) {
        guard text != source else { return }
        document.text = text
        scheduleMarkdownRender(text)
        scheduleAutosave()
    }

    func selectRenderer(_ id: String) {
        guard registry.renderer(for: id) != nil else { return }
        selectedRenderer = id
        if !isMarkdownDocument { scheduleRender(source) }
    }

    // MARK: Rendering

    /// Installs the native PlantUML engine on first launch, then renders the document.
    func prepareRenderer() async {
        if let path = UserDefaults.standard.string(forKey: "plantumlNativePath"), FileManager.default.isExecutableFile(atPath: path) {
            renderDocument()
        } else {
            error = "First launch: downloading the official PlantUML renderer…"
            do {
                _ = try await PlantUMLInstaller.installLatest()
                error = nil
                renderDocument()
            } catch {
                self.error = "Could not install the local PlantUML renderer: \(error.localizedDescription) Open Settings to retry or choose a JAR."
            }
        }
    }

    func renderDocument() {
        if isMarkdownDocument { scheduleMarkdownRender(source) } else { scheduleRender(source) }
    }

    func scheduleRender(_ text: String) {
        renderTask?.cancel()
        renderTask = Task { [delays] in
            try? await Task.sleep(for: delays.render)
            guard !Task.isCancelled, let renderer = registry.renderer(for: selectedRenderer) else { return }
            do {
                let result = try await renderer.render(text)
                guard !Task.isCancelled else { return }
                svg = result; error = nil
            } catch {
                guard !Task.isCancelled else { return }
                self.error = error.localizedDescription
            }
        }
    }

    func scheduleMarkdownRender(_ text: String) {
        guard isMarkdownDocument, focusedDiagramID == nil else { return }
        renderTask?.cancel()
        markdownRenderGeneration += 1
        let generation = markdownRenderGeneration
        renderTask = Task { [delays] in
            try? await Task.sleep(for: delays.markdownRender)
            guard !Task.isCancelled else { return }
            let blocks = MarkdownDiagramParser().parse(text)
            guard !Task.isCancelled, generation == markdownRenderGeneration else { return }
            markdownDiagrams = blocks
            markdownRendering = false
            error = nil
        }
    }

    /// Waits until the pending render has finished. Used by tests.
    func waitForRender() async {
        await renderTask?.value
    }

    // MARK: Markdown diagrams

    /// Focuses a diagram block for editing. Returns false when the block is unknown.
    @discardableResult
    func focusDiagram(_ id: Int) -> Bool {
        guard let block = markdownDiagrams.first(where: { $0.id == id }) else { return false }
        focusedDiagramID = id; focusedDiagramCode = block.code; error = nil
        markdownDiagramError = markdownDiagramErrors[id]
        markdownDiagramErrorLine = markdownDiagramErrorLines[id]
        return true
    }

    /// Records a render failure that the Markdown editor reported for a diagram.
    func diagramRenderFailed(_ id: Int, message: String, line: Int?) {
        guard markdownDiagrams.contains(where: { $0.id == id }) else { return }
        markdownDiagramErrors[id] = message
        markdownDiagramErrorLines[id] = line
        if focusedDiagramID == id {
            markdownDiagramError = message
            markdownDiagramErrorLine = line
        }
    }

    func focusedDiagramCodeChanged(_ code: String) {
        guard let id = focusedDiagramID,
              let block = markdownDiagrams.first(where: { $0.id == id }),
              code != block.code else { return }
        updateFocusedDiagram(code, block: block)
    }

    private func updateFocusedDiagram(_ code: String, block: MarkdownDiagramBlock) {
        guard focusedDiagramID == block.id, let text = document.replacingCode(of: block, with: code) else { return }
        document.text = text
        scheduleAutosave()
        markdownDiagramError = nil
        markdownDiagramErrorLine = nil
        markdownDiagramErrors[block.id] = nil
        markdownDiagramErrorLines[block.id] = nil
        error = nil
        markdownDiagrams = MarkdownDiagramParser().parse(source)
        renderFocusedDiagram(code)
    }

    private func renderFocusedDiagram(_ code: String) {
        guard let diagramID = focusedDiagramID else { return }
        renderTask?.cancel()
        renderTask = Task { [delays, diagramRenderer] in
            try? await Task.sleep(for: delays.focusedDiagramRender)
            guard !Task.isCancelled, focusedDiagramCode == code else { return }
            do {
                let result = try await diagramRenderer.render(code)
                guard !Task.isCancelled else { return }
                svg = result
                error = nil
                markdownDiagramErrors[diagramID] = nil
                markdownDiagramErrorLines[diagramID] = nil
                if focusedDiagramID == diagramID {
                    markdownDiagramError = nil
                    markdownDiagramErrorLine = nil
                }
            } catch {
                guard !Task.isCancelled else { return }
                let message = error.localizedDescription
                let line = PlantUMLDiagnostics.lineNumber(in: message)
                markdownDiagramErrors[diagramID] = message
                markdownDiagramErrorLines[diagramID] = line
                if focusedDiagramID == diagramID {
                    markdownDiagramError = message
                    markdownDiagramErrorLine = line
                }
            }
        }
    }

    // MARK: Files

    func load(_ url: URL, text: String, renderImmediately: Bool = true) {
        currentFile = url; document = DiagramDocument(text: text, kind: .init(url: url)); focusedDiagramID = nil
        autosaveTask?.cancel()
        error = nil; svg = ""
        markdownDiagramError = nil
        markdownDiagramErrorLine = nil
        markdownDiagrams = []; markdownRendering = false
        markdownDiagramErrors = [:]
        markdownDiagramErrorLines = [:]
        renderTask?.cancel()
        if renderImmediately { renderDocument() }
    }

    func newDocument() {
        autosaveTask?.cancel()
        currentFile = nil
        document = DiagramDocument()
        focusedDiagramID = nil
    }

    func write(to url: URL) {
        do {
            try source.write(to: url, atomically: true, encoding: .utf8); currentFile = url
            autosaveTask?.cancel()
            let kind = DiagramDocument.Kind(url: url)
            if kind != document.kind { document.kind = kind; focusedDiagramID = nil }
            renderDocument()
        }
        catch { self.error = "Could not save file: \(error.localizedDescription)" }
    }

    private func scheduleAutosave() {
        guard currentFile != nil else { return }
        autosaveTask?.cancel()
        autosaveTask = Task { [delays] in
            try? await Task.sleep(for: delays.autosave)
            guard !Task.isCancelled, let currentFile else { return }
            write(to: currentFile)
        }
    }

    /// Waits until the pending autosave has finished. Used by tests.
    func waitForAutosave() async {
        await autosaveTask?.value
    }
}
