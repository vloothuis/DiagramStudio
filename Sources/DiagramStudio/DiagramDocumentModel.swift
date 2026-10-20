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

    /// Everything a render result depends on. A render runs only when this differs
    /// from what the preview shows or is rendering.
    struct RenderInput: Hashable {
        let renderer: String
        let source: String
        let engine: String
    }

    /// A render that several requests wait for. It is cancelled when all of them
    /// stop waiting.
    private final class SharedRender {
        let task: Task<String, any Error>
        var waiters: Set<Int> = []

        init(task: Task<String, any Error>) { self.task = task }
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
    /// Changes when the engine changes, so the Markdown editor loads its diagrams again.
    @Published private(set) var engineRevision = 0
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
    /// The text that `markdownDiagrams` was found in, and the text the pending search will use.
    private var parsedSource: String?
    private var pendingParseSource: String?
    /// The input that `svg` and `error` show, with its result, and the input `renderTask` renders.
    private var rendered: (input: RenderInput, result: Result<String, any Error>)?
    private var pendingRender: RenderInput?
    /// Renders in progress, so identical requests share one render.
    private var sharedRenders: [RenderInput: SharedRender] = [:]
    private var nextWaiter = 0
    private let registry: RendererRegistry
    /// Renders diagrams embedded in Markdown, which are always PlantUML.
    private let diagramRenderer: any DiagramRenderer
    private let delays: Delays
    /// Describes the engine settings, so a settings change renders again.
    private let engineSettings: @MainActor () -> String
    /// The engine settings when the document last checked them.
    private var lastEngineSettings: String
    private var settingsObserver: AnyCancellable?
    /// Called after each edit in an editor, so the view can mark the document
    /// as edited. `restoresSavedFile` is true when an undo or redo made the
    /// text the same as the saved file again, so the document is not edited.
    var onEdit: @MainActor (_ restoresSavedFile: Bool) -> Void = { _ in }

    init(document: DiagramDocument = DiagramDocument(), registry: RendererRegistry = RendererRegistry(), diagramRenderer: any DiagramRenderer = PlantUMLRenderer(), delays: Delays = .standard, engineSettings: @escaping @MainActor () -> String = DiagramDocumentModel.plantUMLEngineSettings) {
        self.document = document
        self.registry = registry
        self.diagramRenderer = diagramRenderer
        self.delays = delays
        self.engineSettings = engineSettings
        lastEngineSettings = engineSettings()
        // Settings and the installer change the standard defaults, sometimes off
        // the main thread. The JAR path field changes them with each keystroke.
        settingsObserver = NotificationCenter.default.publisher(for: UserDefaults.didChangeNotification, object: UserDefaults.standard)
            .debounce(for: .milliseconds(400), scheduler: DispatchQueue.main)
            .sink { [weak self] _ in MainActor.assumeIsolated { self?.engineSettingsChanged() } }
    }

    /// The identity of the engine in use, or the settings when no engine can run.
    static func plantUMLEngineSettings() -> String {
        if let engine = try? PlantUMLEngine.current() { return engine.identity }
        return [PlantUMLEngine.nativePathKey, PlantUMLEngine.jarPathKey].map { UserDefaults.standard.string(forKey: $0) ?? "" }.joined(separator: "\n")
    }

    var source: String { document.text }
    var isMarkdownDocument: Bool { document.isMarkdown }

    /// The source line that the preview's render error names, if any.
    var errorLine: Int? { error.flatMap(PlantUMLDiagnostics.lineNumber(in:)) }

    var focusedDiagram: MarkdownDiagramBlock? {
        guard isMarkdownDocument, let focusedDiagramID else { return nil }
        return markdownDiagrams.first { $0.id == focusedDiagramID }
    }

    // MARK: Editing

    /// Text typed in the PlantUML source editor. The view renders it when the source changes.
    func editSource(_ text: String, isUndoOrRedo: Bool = false) {
        document.text = text
        reportEdit(isUndoOrRedo: isUndoOrRedo)
    }

    /// Text reported by the Markdown editor.
    func markdownChanged(_ text: String) {
        guard text != source else { return }
        document.text = text
        scheduleMarkdownRender()
        onEdit(false)
    }

    /// The source editors keep their own undo history. After an undo or redo,
    /// the file is read to check whether the text is the saved text again.
    private func reportEdit(isUndoOrRedo: Bool) {
        let restoresSavedFile = isUndoOrRedo && fileURL.flatMap { try? Data(contentsOf: $0) } == document.data
        onEdit(restoresSavedFile)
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

    /// Renders the document again when another engine was chosen or installed.
    /// The Markdown editor reloads its diagrams when `engineRevision` changes,
    /// and that also renders the focused diagram.
    func engineSettingsChanged() {
        let settings = engineSettings()
        guard settings != lastEngineSettings else { return }
        lastEngineSettings = settings
        engineRevision += 1
        if !isMarkdownDocument { scheduleRender(source) }
    }

    func scheduleRender(_ text: String) {
        guard let renderer = registry.renderer(for: selectedRenderer) else { return }
        let input = RenderInput(renderer: renderer.id, source: text, engine: engineSettings())
        guard startsRender(input) else { return }
        // A cached result shows at once, without the delay for typing.
        if let svg = renderer.cachedRender(text) { return showRender(.success(svg), of: input) }
        renderTask = Task { [delays] in
            try? await Task.sleep(for: delays.render)
            guard !Task.isCancelled else { return }
            let result = await sharedRender(input, with: renderer)
            guard !Task.isCancelled else { return }
            showRender(result, of: input)
        }
    }

    /// Cancels a pending render that the new input replaces. Returns false when
    /// the preview already shows the input or is rendering it.
    private func startsRender(_ input: RenderInput) -> Bool {
        guard input != pendingRender else { return false }
        renderTask?.cancel()
        pendingRender = nil
        guard input != rendered?.input else { return false }
        pendingRender = input
        return true
    }

    /// Shows a render result in the preview.
    private func showRender(_ result: Result<String, any Error>, of input: RenderInput) {
        if pendingRender == input { pendingRender = nil }
        switch result {
        case .success(let result): svg = result; error = nil
        case .failure(let error): self.error = error.localizedDescription
        }
        remember(result, of: input)
    }

    /// Records what the preview shows. A failed engine is not recorded, so the
    /// next request tries again.
    private func remember(_ result: Result<String, any Error>, of input: RenderInput) {
        if case .failure(let error) = result, !Self.isSourceError(error) {
            rendered = nil
        } else {
            rendered = (input, result)
        }
    }

    private static func isSourceError(_ error: any Error) -> Bool {
        if case .renderFailed = error as? RendererError { return true }
        return false
    }

    /// Renders an input, or waits for a render of the same input that is
    /// already running. A result the preview shows is used again.
    private func sharedRender(_ input: RenderInput, with renderer: any DiagramRenderer) async -> Result<String, any Error> {
        if let rendered, rendered.input == input { return rendered.result }
        let shared = sharedRenders[input] ?? SharedRender(task: Task { try await renderer.render(input.source) })
        sharedRenders[input] = shared
        let waiter = nextWaiter
        nextWaiter += 1
        shared.waiters.insert(waiter)
        let result = await withTaskCancellationHandler {
            await shared.task.result
        } onCancel: {
            Task { @MainActor [weak self] in self?.stopWaiting(waiter, for: shared, input: input) }
        }
        shared.waiters.remove(waiter)
        if sharedRenders[input] === shared { sharedRenders[input] = nil }
        return result
    }

    /// Cancels a shared render when nobody waits for it any more.
    private func stopWaiting(_ waiter: Int, for shared: SharedRender, input: RenderInput) {
        guard shared.waiters.remove(waiter) != nil, shared.waiters.isEmpty else { return }
        shared.task.cancel()
        if sharedRenders[input] === shared { sharedRenders[input] = nil }
    }

    /// Finds the diagrams in the document text after a short delay, unless
    /// they were already found in the same text. The Markdown editor renders them itself.
    func scheduleMarkdownRender() {
        guard isMarkdownDocument else { return }
        let text = source
        guard text != pendingParseSource else { return }
        markdownParseTask?.cancel()
        pendingParseSource = nil
        guard text != parsedSource else { return }
        pendingParseSource = text
        markdownRenderGeneration += 1
        let generation = markdownRenderGeneration
        markdownParseTask = Task { [delays] in
            try? await Task.sleep(for: delays.markdownRender)
            guard !Task.isCancelled, generation == markdownRenderGeneration else { return }
            pendingParseSource = nil
            setMarkdownDiagrams(MarkdownDiagramParser().parse(source), in: source)
            markdownRendering = false
            error = nil
        }
    }

    /// Renders a diagram that the Markdown editor shows. Requests for the same
    /// diagram share one render, and a render of the focused diagram updates
    /// the inspector, so its own render does not run again.
    func renderEmbeddedDiagram(_ source: String, renderer id: String) async throws -> String {
        guard let renderer = id == diagramRenderer.id ? diagramRenderer : registry.renderer(for: id) else {
            throw RendererError.renderFailed("The requested diagram renderer is not available.")
        }
        let input = RenderInput(renderer: renderer.id, source: source, engine: engineSettings())
        let result = await sharedRender(input, with: renderer)
        if !Task.isCancelled, let diagramID = focusedDiagramID, focusedDiagramCode == source, renderer.id == diagramRenderer.id {
            if pendingRender == input { renderTask?.cancel() }
            showFocusedRender(result, of: input, diagramID: diagramID)
        }
        return try result.get()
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
    private func setMarkdownDiagrams(_ blocks: [MarkdownDiagramBlock], in text: String) {
        markdownDiagrams = blocks
        parsedSource = text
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

    func focusedDiagramCodeChanged(_ code: String, isUndoOrRedo: Bool = false) {
        guard let id = focusedDiagramID else { return }
        // The text may have changed since the last diagram search, so the block ranges are found again.
        let blocks = parsedSource == source ? markdownDiagrams : MarkdownDiagramParser().parse(source)
        guard blocks.indices.contains(id), blocks[id].code == focusedBlockCode else { return setMarkdownDiagrams(blocks, in: source) }
        guard code != blocks[id].code else { return }
        updateFocusedDiagram(code, block: blocks[id], isUndoOrRedo: isUndoOrRedo)
    }

    private func updateFocusedDiagram(_ code: String, block: MarkdownDiagramBlock, isUndoOrRedo: Bool) {
        guard focusedDiagramID == block.id, let text = document.replacingCode(of: block, with: code) else { return }
        document.text = text
        focusedBlockCode = code
        reportEdit(isUndoOrRedo: isUndoOrRedo)
        markdownDiagramError = nil
        markdownDiagramErrorLine = nil
        markdownDiagramErrors[block.id] = nil
        markdownDiagramErrorLines[block.id] = nil
        error = nil
        // The new text is searched now, so a pending search is not needed.
        markdownParseTask?.cancel()
        pendingParseSource = nil
        markdownDiagrams = MarkdownDiagramParser().parse(source)
        parsedSource = source
        renderFocusedDiagram(code)
    }

    private func renderFocusedDiagram(_ code: String) {
        guard let diagramID = focusedDiagramID else { return }
        let input = RenderInput(renderer: diagramRenderer.id, source: code, engine: engineSettings())
        guard startsRender(input) else {
            // The edit cleared the errors, so show the result of this code again.
            if pendingRender == nil, let rendered, rendered.input == input { showFocusedRender(rendered.result, of: input, diagramID: diagramID) }
            return
        }
        renderTask = Task { [delays, diagramRenderer] in
            try? await Task.sleep(for: delays.focusedDiagramRender)
            guard !Task.isCancelled else { return }
            guard focusedDiagramCode == code else {
                if pendingRender == input { pendingRender = nil }
                return
            }
            let result = await sharedRender(input, with: diagramRenderer)
            guard !Task.isCancelled else { return }
            showFocusedRender(result, of: input, diagramID: diagramID)
        }
    }

    private func showFocusedRender(_ result: Result<String, any Error>, of input: RenderInput, diagramID: Int) {
        if pendingRender == input { pendingRender = nil }
        switch result {
        case .success(let result):
            svg = result
            error = nil
            markdownDiagramErrors[diagramID] = nil
            markdownDiagramErrorLines[diagramID] = nil
            if focusedDiagramID == diagramID {
                markdownDiagramError = nil
                markdownDiagramErrorLine = nil
            }
        case .failure(let error):
            let message = error.localizedDescription
            let line = PlantUMLDiagnostics.lineNumber(in: message)
            markdownDiagramErrors[diagramID] = message
            markdownDiagramErrorLines[diagramID] = line
            if focusedDiagramID == diagramID {
                markdownDiagramError = message
                markdownDiagramErrorLine = line
            }
        }
        remember(result, of: input)
    }

    // MARK: Files

    /// Keeps the renderer choice and the last preview when a reload from disk
    /// replaces the window's model, so the preview does not flash while the
    /// new contents render.
    func adoptViewState(from previous: DiagramDocumentModel) {
        selectedRenderer = previous.selectedRenderer
        if !isMarkdownDocument, !previous.isMarkdownDocument {
            svg = previous.svg; error = previous.error
            // Reloaded text that matches the preview does not render again.
            rendered = previous.rendered
        }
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
        renderTask?.cancel(); markdownParseTask?.cancel()
        markdownDiagrams = []; parsedSource = nil; pendingParseSource = nil
        error = nil; svg = ""; rendered = nil; pendingRender = nil
        renderDocument()
    }
}
