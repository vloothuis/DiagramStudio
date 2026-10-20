import Foundation
import Combine

/// Holds an open document with its rendering state. `DiagramFile` reads and
/// saves it. Window and panel concerns stay in the view, so the model runs
/// without UI.
@MainActor
final class DiagramDocumentModel: ObservableObject {
    /// Debounce intervals; tests use shorter ones.
    struct Delays {
        var render: Duration
        var markdownRender: Duration
        var focusedDiagramRender: Duration

        static let standard = Delays(render: .milliseconds(350), markdownRender: .milliseconds(180), focusedDiagramRender: .milliseconds(250))
    }

    @Published var document: DiagramDocument
    /// The saved file, or nil for an untitled document. The view reports it.
    @Published private(set) var fileURL: URL?
    @Published private(set) var svg = ""
    @Published private(set) var error: String?
    @Published private(set) var selectedRenderer = "plantuml"
    @Published private(set) var markdownDiagrams: [MarkdownDiagramBlock] = []
    @Published private(set) var markdownRendering = false
    @Published private(set) var focusedDiagramID: Int?
    @Published var focusedDiagramCode = ""
    @Published private(set) var markdownDiagramError: String?
    @Published private(set) var markdownDiagramErrorLine: Int?
    /// The code of the focused block as the document last had it. Unlike
    /// `focusedDiagramCode`, it does not run ahead of the document while the
    /// inspector reports an edit.
    private var focusedBlockCode = ""
    private var markdownDiagramErrors: [Int: String] = [:]
    private var markdownDiagramErrorLines: [Int: Int] = [:]
    private var markdownRenderGeneration = 0
    private var renderTask: Task<Void, Never>?
    /// Finds the diagrams in Markdown. It is separate from `renderTask`, so it
    /// does not cancel the render of a focused diagram.
    private var markdownParseTask: Task<Void, Never>?
    private let registry: RendererRegistry
    /// Renders diagrams embedded in Markdown, which are always PlantUML.
    private let diagramRenderer: any DiagramRenderer
    private let delays: Delays
    /// Called after each edit in an editor, so the view can mark the document as edited.
    var onEdit: @MainActor () -> Void = {}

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
        onEdit()
    }

    /// Text reported by the Markdown editor.
    func markdownChanged(_ text: String) {
        guard text != source else { return }
        document.text = text
        scheduleMarkdownRender()
        onEdit()
    }

    func selectRenderer(_ id: String) {
        guard registry.renderer(for: id) != nil else { return }
        selectedRenderer = id
        if !isMarkdownDocument { scheduleRender(source) }
    }

    // MARK: Rendering

    /// Installs the native PlantUML engine on first launch, then renders the document.
    func prepareRenderer() async {
        // A chosen JAR renders even when it is unusable, so the render reports the problem.
        let jarPath = UserDefaults.standard.string(forKey: PlantUMLEngine.jarPathKey) ?? ""
        if (try? PlantUMLEngine.current()) != nil || !jarPath.isEmpty {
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
        if isMarkdownDocument { scheduleMarkdownRender() } else { scheduleRender(source) }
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

    /// Finds the diagrams in the document text after a short delay. The
    /// Markdown editor renders them itself.
    func scheduleMarkdownRender() {
        guard isMarkdownDocument else { return }
        markdownParseTask?.cancel()
        markdownRenderGeneration += 1
        let generation = markdownRenderGeneration
        markdownParseTask = Task { [delays] in
            try? await Task.sleep(for: delays.markdownRender)
            guard !Task.isCancelled, generation == markdownRenderGeneration else { return }
            setMarkdownDiagrams(MarkdownDiagramParser().parse(source))
            markdownRendering = false
            error = nil
        }
    }

    /// Waits until the pending render and diagram search have finished. Used by tests.
    func waitForRender() async {
        await markdownParseTask?.value
        await renderTask?.value
    }

    // MARK: Markdown diagrams

    /// Focuses a diagram block for editing. Returns false when the block is unknown.
    @discardableResult
    func focusDiagram(_ id: Int) -> Bool {
        guard let block = markdownDiagrams.first(where: { $0.id == id }) else { return false }
        focusedDiagramID = id; focusedDiagramCode = block.code; focusedBlockCode = block.code; error = nil
        markdownDiagramError = markdownDiagramErrors[id]
        markdownDiagramErrorLine = markdownDiagramErrorLines[id]
        return true
    }

    /// Ends the focus on a diagram, for example when the user clicks elsewhere
    /// in the document or closes the inspector.
    func clearDiagramFocus() {
        guard focusedDiagramID != nil else { return }
        focusedDiagramID = nil
        focusedDiagramCode = ""; focusedBlockCode = ""
        markdownDiagramError = nil
        markdownDiagramErrorLine = nil
    }

    /// Keeps the focus while the focused block is unchanged in the text, and
    /// clears it when the block is gone or the text around it was replaced.
    private func setMarkdownDiagrams(_ blocks: [MarkdownDiagramBlock]) {
        markdownDiagrams = blocks
        guard let id = focusedDiagramID else { return }
        if !blocks.indices.contains(id) || blocks[id].code != focusedBlockCode { clearDiagramFocus() }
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
        guard let id = focusedDiagramID else { return }
        // The text may have changed since the last diagram search, so the block ranges are found again.
        let blocks = MarkdownDiagramParser().parse(source)
        guard blocks.indices.contains(id), blocks[id].code == focusedBlockCode else { return setMarkdownDiagrams(blocks) }
        guard code != blocks[id].code else { return }
        updateFocusedDiagram(code, block: blocks[id])
    }

    private func updateFocusedDiagram(_ code: String, block: MarkdownDiagramBlock) {
        guard focusedDiagramID == block.id, let text = document.replacingCode(of: block, with: code) else { return }
        document.text = text
        focusedBlockCode = code
        onEdit()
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

    /// Keeps the renderer choice and the last preview when a reload from disk
    /// replaces the window's model, so the preview does not flash while the
    /// new contents render.
    func adoptViewState(from previous: DiagramDocumentModel) {
        selectedRenderer = previous.selectedRenderer
        if !isMarkdownDocument, !previous.isMarkdownDocument { svg = previous.svg; error = previous.error }
    }

    /// Follows the window's file after Save As, Rename or Move. Saving under a
    /// Markdown name turns a diagram into a Markdown document, and the reverse.
    func fileURLChanged(_ url: URL?) {
        fileURL = url
        guard let url else { return }
        let kind = DiagramDocument.Kind(url: url)
        guard kind != document.kind else { return }
        document.kind = kind
        clearDiagramFocus()
        markdownDiagrams = []
        error = nil; svg = ""
        renderDocument()
    }
}
