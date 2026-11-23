import DiagramStudioCore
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
        /// The document's folder, which PlantUML reads included files from.
        let folder: URL?
        let appearance: DiagramAppearance
        /// The diagram theme, which the renderer reads from Settings too.
        let theme: DiagramTheme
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
    /// The headings and diagrams of a Markdown document, found with the diagrams.
    @Published private(set) var outline: [MarkdownOutlineItem] = []
    @Published private(set) var markdownRendering = false
    @Published private(set) var focusedDiagramID: Int?
    @Published var focusedDiagramCode = ""
    /// The render error of the focused diagram. It stays while the code is
    /// edited, until the next render of the code succeeds or fails.
    @Published private(set) var focusedDiagramDiagnostic: SourceDiagnostic?
    /// Changes when the diagram appearance changes, so the Markdown editor
    /// loads its diagrams again.
    @Published private(set) var diagramRevision = 0
    /// The render that `svg` shows, so an export can render it light.
    private(set) var svgInput: RenderInput? {
        didSet { if svgInput != oldValue { describePreview() } }
    }
    /// The code of the focused block as the document last had it. Unlike
    /// `focusedDiagramCode`, it does not run ahead of the document while the
    /// inspector reports an edit.
    private var focusedBlockCode = ""
    /// The codes that the inspector replaced in the focused block. The
    /// Markdown editor reports its text a moment after each change, so a
    /// report can still hold one of them.
    private var replacedBlockCodes: Set<String> = []
    private var markdownDiagramErrors: [Int: SourceDiagnostic] = [:]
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
    /// The renderers for the preview and for the diagrams in Markdown, whose
    /// fences name their renderer.
    let registry: RendererRegistry
    private let delays: Delays
    /// The Diagram appearance choice in Settings.
    private let appearanceSetting: @MainActor () -> DiagramAppearanceSetting
    /// The theme that diagrams render in: the Diagram theme choice in
    /// Settings, or Increased Contrast while the system increases contrast.
    private let themeSetting: @MainActor () -> DiagramTheme
    /// The window's appearance, which the view reports.
    private var systemAppearance = DiagramAppearance.light
    /// The diagram appearance and theme when the document last checked them.
    private var lastAppearance: DiagramAppearance
    private var lastTheme: DiagramTheme
    private var settingsObserver: AnyCancellable?
    /// Called after each edit in an editor, so the view can mark the document
    /// as edited. `restoresSavedFile` is true when an undo or redo made the
    /// text the same as the saved file again, so the document is not edited.
    var onEdit: @MainActor (_ restoresSavedFile: Bool) -> Void = { _ in }
    /// Called when the document is about to be saved, so the checkers of
    /// Scripts > Checkers run again.
    var onSave: @MainActor () -> Void = {}
    /// The text the document opened with. An untitled document that returns
    /// to it is not edited.
    private let openedData: Data
    /// Identifies the model. Revert and reloads replace the model, so the
    /// editors start a new undo history when it changes.
    let historyID: Int
    private static var nextHistoryID = 1

    init(document: DiagramDocument = DiagramDocument(), registry: RendererRegistry = RendererRegistry(), delays: Delays = .standard, appearanceSetting: @escaping @MainActor () -> DiagramAppearanceSetting = { DiagramAppearanceSetting.current() },
         themeSetting: @escaping @MainActor () -> DiagramTheme = { DiagramTheme.current() }, settings: UserDefaults = .standard,
         notifications: NotificationCenter = .default) {
        self.document = document
        openedData = document.data
        historyID = Self.nextHistoryID
        Self.nextHistoryID += 1
        self.registry = registry
        selectedRenderer = document.kind.rendererID ?? "plantuml"
        self.delays = delays
        self.appearanceSetting = appearanceSetting
        self.themeSetting = themeSetting
        lastAppearance = appearanceSetting().resolved(system: .light)
        lastTheme = themeSetting()
        // Settings changes the standard defaults. Key-value observing also
        // reports changes from other processes, such as a second copy of the
        // app; didChangeNotification does not. A change of the system's
        // Increase Contrast setting can change the theme too.
        settingsObserver = Publishers.Merge4(settings.publisher(for: \.diagramTheme, options: [.new]).map { _ in () },
                                             settings.publisher(for: \.diagramAppearance, options: [.new]).map { _ in () },
                                             settings.publisher(for: \.diagramThemeFollowsIncreaseContrast, options: [.new]).map { _ in () },
                                             notifications.publisher(for: SystemContrast.didChangeNotification).map { _ in () })
            .debounce(for: .milliseconds(400), scheduler: DispatchQueue.main)
            .sink { [weak self] _ in
                MainActor.assumeIsolated { self?.appearanceChanged() }
            }
    }

    /// The appearance that the preview and the Markdown diagrams render in.
    var diagramAppearance: DiagramAppearance { appearanceSetting().resolved(system: systemAppearance) }

    /// The theme that the diagrams render in, which can differ from the
    /// choice in Settings; see `DiagramTheme.effective`.
    var diagramTheme: DiagramTheme { themeSetting() }

    /// The folder that PlantUML may read included files from: the folder of
    /// the saved file. An untitled document has none, so it includes nothing.
    var includeFolder: URL? { fileURL?.deletingLastPathComponent() }

    var source: String { document.text }
    var isMarkdownDocument: Bool { document.isMarkdown }

    /// The source line that the preview's render error names, if any.
    var errorLine: Int? { error.flatMap(PlantUMLDiagnostics.lineNumber(in:)) }

    /// The preview's render error, for the source that failed to render.
    var sourceDiagnostic: SourceDiagnostic? {
        guard let error, let rendered, case .failure = rendered.result else { return nil }
        return SourceDiagnostic(message: error, source: rendered.input.source)
    }

    var markdownDiagramError: String? { focusedDiagramDiagnostic?.message }
    var markdownDiagramErrorLine: Int? { focusedDiagramDiagnostic?.line }

    var focusedDiagram: MarkdownDiagramBlock? {
        guard isMarkdownDocument, let focusedDiagramID else { return nil }
        return markdownDiagrams.first { $0.id == focusedDiagramID }
    }

    /// What VoiceOver reads for the diagram in the preview, from the source
    /// that it shows. Nil until the description of a new preview is ready.
    @Published private(set) var previewDescription: DiagramDescription?
    private var describeTask: Task<Void, Never>?

    /// Describes the preview off the main actor, because a long source
    /// takes a while to read.
    private func describePreview() {
        describeTask?.cancel()
        previewDescription = nil
        guard let input = svgInput else { return }
        describeTask = Task { [weak self] in
            let description = await Task.detached(priority: .utility) { DiagramDescription(source: input.source, renderer: input.renderer) }.value
            guard !Task.isCancelled, let self, self.svgInput == input else { return }
            self.previewDescription = description
        }
    }

    /// The diagram that Edit > Copy Diagram copies: the diagram file, or the
    /// focused diagram of a Markdown document. Nil when there is none.
    var copyableDiagram: DiagramSource? {
        guard isMarkdownDocument else { return DiagramSource(source, renderer: selectedRenderer, folder: includeFolder) }
        return focusedDiagram.flatMap { DiagramSource(focusedDiagramCode, renderer: $0.renderer, folder: includeFolder) }
    }

    /// What File > Print prints: the whole Markdown document, or the diagram
    /// file. Nil when the document is blank.
    var printContent: DocumentPrinter.Content? {
        guard isMarkdownDocument else { return DiagramSource(source, renderer: selectedRenderer, folder: includeFolder).map { .diagram($0) } }
        guard !source.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return .markdown(source, baseDirectory: fileURL?.deletingLastPathComponent())
    }

    /// A diagram of a Markdown document, for the outline's menu.
    func markdownDiagram(_ id: Int) -> DiagramSource? {
        guard isMarkdownDocument, let block = markdownDiagrams.first(where: { $0.id == id }) else { return nil }
        return DiagramSource(id == focusedDiagramID ? focusedDiagramCode : block.code, renderer: block.renderer, folder: includeFolder)
    }

    // MARK: Editing

    /// Text typed in the PlantUML source editor. The view renders it when the source changes.
    func editSource(_ text: String, isUndoOrRedo: Bool = false) {
        document.text = text
        reportEdit(isUndoOrRedo: isUndoOrRedo)
    }

    /// Text reported by the Markdown editor.
    func markdownChanged(_ text: String, isUndoOrRedo: Bool = false) {
        // Once the editor has caught up, its later reports are not behind.
        guard text != source else { return replacedBlockCodes.removeAll() }
        guard isUndoOrRedo || !isBehindTheInspector(text) else { return }
        document.text = text
        scheduleMarkdownRender()
        reportEdit(isUndoOrRedo: isUndoOrRedo)
    }

    /// Whether text from the Markdown editor is the document before a later
    /// change in the inspector. It differs only in the focused block, which
    /// holds code that the inspector replaced. Taking it would undo that
    /// change and end the focus.
    private func isBehindTheInspector(_ text: String) -> Bool {
        guard let id = focusedDiagramID, !replacedBlockCodes.isEmpty else { return false }
        let blocks = MarkdownDiagramParser().parse(text)
        guard blocks.indices.contains(id), blocks[id].code != focusedBlockCode, replacedBlockCodes.contains(blocks[id].code) else { return false }
        return DiagramDocument(text: text, kind: .markdown).replacingCode(of: blocks[id], with: focusedBlockCode) == source
    }

    /// The editors keep their own undo history. After an undo or redo, the
    /// file is read to check whether the text is the saved text again. An
    /// untitled document compares with the text it opened with.
    private func reportEdit(isUndoOrRedo: Bool) {
        guard isUndoOrRedo else { return onEdit(false) }
        let savedData = fileURL.map { try? Data(contentsOf: $0) } ?? openedData
        onEdit(savedData == document.data)
    }

    /// The renderer of the preview, which also exports the diagram.
    var previewRenderer: any DiagramRenderer { registry.renderer(for: selectedRenderer) ?? PlantUMLRenderer() }

    func selectRenderer(_ id: String) {
        guard registry.renderer(for: id) != nil else { return }
        selectedRenderer = id
        if !isMarkdownDocument { scheduleRender(source) }
    }

    // MARK: Rendering

    func renderDocument() {
        if isMarkdownDocument { scheduleMarkdownRender() } else { scheduleRender(source) }
    }

    /// Records the window's appearance. With Match System in Settings, the
    /// diagrams follow it.
    func setSystemAppearance(_ appearance: DiagramAppearance) {
        systemAppearance = appearance
        appearanceChanged()
    }

    /// Renders the diagrams again when their appearance or theme changed.
    /// The Markdown editor reloads its diagrams when `diagramRevision`
    /// changes, and that also renders the focused diagram. A preview that has
    /// not rendered yet waits for `renderDocument()`.
    func appearanceChanged() {
        let appearance = diagramAppearance, theme = diagramTheme
        guard appearance != lastAppearance || theme != lastTheme else { return }
        lastAppearance = appearance
        lastTheme = theme
        diagramRevision += 1
        if !isMarkdownDocument, rendered != nil || pendingRender != nil || !svg.isEmpty { scheduleRender(source) }
    }

    /// The preview's diagram in the light appearance and the current theme,
    /// for export, with named fonts after the system font names.
    func lightSVG() async throws -> String {
        guard let input = svgInput, input.appearance != .light || input.theme != diagramTheme,
              let renderer = registry.renderer(for: input.renderer) else { return SVGFontFallback.namingFallbacks(in: svg) }
        return try await renderer.exportSVG(input.source, folder: input.folder)
    }

    func scheduleRender(_ text: String) {
        guard let renderer = registry.renderer(for: selectedRenderer) else { return }
        let input = RenderInput(renderer: renderer.id, source: text, folder: includeFolder, appearance: diagramAppearance, theme: diagramTheme)
        guard startsRender(input) else { return }
        // A cached result shows at once, without the delay for typing.
        if let svg = renderer.cachedRender(text, appearance: input.appearance) { return showRender(.success(svg), of: input) }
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
        case .success(let result): svg = result; svgInput = input; error = nil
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
        let shared = sharedRenders[input] ?? SharedRender(task: Task { try await renderer.render(input.source, appearance: input.appearance, folder: input.folder) })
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
        guard let renderer = registry.renderer(for: id) else {
            throw RendererError.renderFailed(String(localized: "The requested diagram renderer is not available."))
        }
        let input = RenderInput(renderer: renderer.id, source: source, folder: includeFolder, appearance: diagramAppearance, theme: diagramTheme)
        let result = await sharedRender(input, with: renderer)
        if !Task.isCancelled, let diagramID = focusedDiagramID, focusedDiagramCode == source, renderer.id == focusedDiagram?.renderer {
            if pendingRender == input { renderTask?.cancel() }
            showFocusedRender(result, of: input, diagramID: diagramID)
        }
        return try result.get()
    }

    /// Renders a diagram block as PDF for the Buttermilk editor's inline
    /// preview. AppKit cannot draw the renderers' SVG, but draws PDF. Unlike
    /// renderEmbeddedDiagram it does not touch the focused diagram or the inspector.
    func renderPreview(_ source: String, renderer id: String) async throws -> Data {
        guard let renderer = registry.renderer(for: id) else {
            throw RendererError.renderFailed(String(localized: "The requested diagram renderer is not available."))
        }
        return try await renderer.renderPDF(source, folder: includeFolder)
    }

    /// Renders a diagram from the assistant, without the document's folder,
    /// so an answer cannot include local files and a render error cannot
    /// carry their text back to the model.
    func renderCandidate(_ source: String, renderer id: String) async throws -> String {
        guard let renderer = registry.renderer(for: id) else {
            throw RendererError.renderFailed(String(localized: "The requested diagram renderer is not available."))
        }
        let input = RenderInput(renderer: renderer.id, source: source, folder: nil, appearance: diagramAppearance, theme: diagramTheme)
        return try await sharedRender(input, with: renderer).get()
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
        replacedBlockCodes = []
        focusedDiagramDiagnostic = markdownDiagramErrors[id]
        return true
    }

    /// Ends the focus on a diagram, for example when the user clicks elsewhere
    /// in the document or closes the inspector.
    func clearDiagramFocus() {
        guard focusedDiagramID != nil else { return }
        focusedDiagramID = nil
        focusedDiagramCode = ""; focusedBlockCode = ""
        replacedBlockCodes = []
        focusedDiagramDiagnostic = nil
    }

    /// Keeps the focus while the focused block is unchanged in the text, and
    /// clears it when the block is gone or the text around it was replaced.
    private func setMarkdownDiagrams(_ blocks: [MarkdownDiagramBlock], in text: String) {
        markdownDiagrams = blocks
        outline = MarkdownOutlineParser().parse(text, diagrams: blocks)
        parsedSource = text
        guard let id = focusedDiagramID else { return }
        if !blocks.indices.contains(id) || blocks[id].code != focusedBlockCode { clearDiagramFocus() }
    }

    /// Records a render failure that the Markdown editor reported for a diagram.
    func diagramRenderFailed(_ id: Int, message: String, line: Int?) {
        guard let block = markdownDiagrams.first(where: { $0.id == id }) else { return }
        let diagnostic = SourceDiagnostic(message: message, line: line, source: block.code)
        markdownDiagramErrors[id] = diagnostic
        if focusedDiagramID == id { focusedDiagramDiagnostic = diagnostic }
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
        replacedBlockCodes.insert(block.code)
        focusedBlockCode = code
        reportEdit(isUndoOrRedo: isUndoOrRedo)
        error = nil
        // The new text is searched now, so a pending search is not needed.
        markdownParseTask?.cancel()
        pendingParseSource = nil
        setMarkdownDiagrams(MarkdownDiagramParser().parse(source), in: source)
        renderFocusedDiagram(code, renderer: block.renderer)
    }

    private func renderFocusedDiagram(_ code: String, renderer id: String) {
        guard let diagramID = focusedDiagramID, let renderer = registry.renderer(for: id) else { return }
        let input = RenderInput(renderer: renderer.id, source: code, folder: includeFolder, appearance: diagramAppearance, theme: diagramTheme)
        guard startsRender(input) else {
            // The code is back to what was rendered last, so show that result again.
            if pendingRender == nil, let rendered, rendered.input == input { showFocusedRender(rendered.result, of: input, diagramID: diagramID) }
            return
        }
        renderTask = Task { [delays] in
            try? await Task.sleep(for: delays.focusedDiagramRender)
            guard !Task.isCancelled else { return }
            guard focusedDiagramCode == code else {
                if pendingRender == input { pendingRender = nil }
                return
            }
            let result = await sharedRender(input, with: renderer)
            guard !Task.isCancelled else { return }
            showFocusedRender(result, of: input, diagramID: diagramID)
        }
    }

    private func showFocusedRender(_ result: Result<String, any Error>, of input: RenderInput, diagramID: Int) {
        if pendingRender == input { pendingRender = nil }
        switch result {
        case .success(let result):
            svg = result
            svgInput = input
            error = nil
            markdownDiagramErrors[diagramID] = nil
            if focusedDiagramID == diagramID { focusedDiagramDiagnostic = nil }
        case .failure(let error):
            let diagnostic = SourceDiagnostic(message: error.localizedDescription, source: input.source)
            markdownDiagramErrors[diagramID] = diagnostic
            if focusedDiagramID == diagramID { focusedDiagramDiagnostic = diagnostic }
        }
        remember(result, of: input)
    }

    // MARK: Files

    /// Keeps the renderer choice and the last preview when a reload from disk
    /// replaces the window's model, so the preview does not flash while the
    /// new contents render.
    func adoptViewState(from previous: DiagramDocumentModel) {
        selectedRenderer = previous.selectedRenderer
        systemAppearance = previous.systemAppearance
        lastAppearance = diagramAppearance
        lastTheme = diagramTheme
        if !isMarkdownDocument, !previous.isMarkdownDocument {
            svg = previous.svg; svgInput = previous.svgInput; error = previous.error
            // Reloaded text that matches the preview does not render again.
            rendered = previous.rendered
        }
    }

    /// Follows the window's file after Save As, Rename or Move. Saving under a
    /// Markdown name turns a diagram into a Markdown document, and the reverse.
    /// Saving under a Mermaid or PlantUML name also chooses that renderer.
    func fileURLChanged(_ url: URL?) {
        fileURL = url
        guard let url else { return }
        let kind = DiagramDocument.Kind(url: url)
        guard kind != document.kind else { return }
        document.kind = kind
        if let id = kind.rendererID { selectedRenderer = id }
        clearDiagramFocus()
        renderTask?.cancel(); markdownParseTask?.cancel()
        markdownDiagrams = []; outline = []; parsedSource = nil; pendingParseSource = nil
        error = nil; svg = ""; svgInput = nil; rendered = nil; pendingRender = nil
        renderDocument()
    }
}

extension UserDefaults {
    /// The diagram settings, for key-value observing. Each name is the key
    /// of the setting.
    @objc dynamic var diagramTheme: String? { string(forKey: DiagramTheme.key) }
    @objc dynamic var diagramAppearance: String? { string(forKey: DiagramAppearanceSetting.key) }
    @objc dynamic var diagramThemeFollowsIncreaseContrast: NSNumber? { object(forKey: DiagramTheme.followsIncreaseContrastKey) as? NSNumber }
}
