import Foundation

/// Finds the render of a diagram for the Quick Look preview. It takes the
/// app's result from the render cache when there is one. Otherwise it renders
/// the diagram with the bundled engines, until `deadline`. Quick Look gives
/// the extension only the previewed file, so a PlantUML diagram cannot
/// include other files; the bundled standard library still works. It uses
/// the app's diagram theme, so the preview looks as in the app.
package struct QuickLookRenderer {
    package static let readsFiles = String(localized: "This diagram uses other files, which Quick Look cannot read. Open it in Diagram Studio to render it.")

    /// Engines suited to Quick Look. It waits a limited time for a preview,
    /// and stops extensions that use much memory. Renders fail sooner than in
    /// the app, the worker is replaced more often, and the page closes soon
    /// after the last preview.
    @MainActor package static let mermaid = MermaidEngine(timeout: .seconds(5))
    @MainActor package static let plantUML = PlantUMLEngine(timeout: .seconds(5), rendersPerWorker: 10, idleTime: .seconds(10))

    let cache: RenderCache?
    let mermaid: MermaidEngine
    let plantUML: PlantUMLEngine
    let deadline: ContinuousClock.Instant
    let theme: DiagramTheme

    package init(cache: RenderCache?, mermaid: MermaidEngine, plantUML: PlantUMLEngine, deadline: ContinuousClock.Instant, theme: DiagramTheme) {
        self.cache = cache
        self.mermaid = mermaid
        self.plantUML = plantUML
        self.deadline = deadline
        self.theme = theme
    }

    /// The diagram's render, why it failed, or nil when there was no time.
    package func render(renderer: String, source: String, appearance: DiagramAppearance) async -> QuickLookPreview.Render? {
        switch renderer {
        case "plantuml":
            // Includes are not served, so a diagram that needs them shows
            // its source with a note, and the other diagrams still render.
            if PlantUMLEngine.readsFiles(source) { return .failed(Self.readsFiles) }
            // The app's result from either engine, the native one first,
            // which the app uses by default on Apple Silicon.
            if PlantUMLEngine.isCacheable(source) {
                let native = PlantUMLNativeEngine.identity(version: PlantUMLNativeRelease.version, hasDot: true)
                for engine in [native, PlantUMLEngine.identity] {
                    if let data = cache?.data(for: PlantUMLEngine.cacheKey(source, format: "svg", appearance: appearance, theme: theme, engine: engine)) {
                        return .svg(String(decoding: data, as: UTF8.self))
                    }
                }
            }
            return await rendered { try await plantUML.svg(for: source, appearance: appearance, theme: theme, folder: nil) }
        case "mermaid":
            if let data = cache?.data(for: MermaidEngine.cacheKey(source, format: "svg", appearance: appearance, theme: theme)) {
                return .svg(String(decoding: data, as: UTF8.self))
            }
            return await rendered { try await mermaid.svg(for: source, appearance: appearance, theme: theme) }
        default:
            return nil
        }
    }

    private func rendered(_ render: () async throws -> String) async -> QuickLookPreview.Render? {
        guard ContinuousClock.now < deadline else { return nil }
        do {
            return .svg(try await render())
        } catch {
            return .failed(error.localizedDescription)
        }
    }
}
