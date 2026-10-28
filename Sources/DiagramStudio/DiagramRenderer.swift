import Foundation
import DiagramStudioCore

/// Renderer plugins take source text and return SVG. Add another diagram family
/// by implementing this protocol and registering it in RendererRegistry.
///
/// `folder` is the folder of the document that the diagram belongs to.
/// PlantUML reads included files from it and below it. It is nil for text
/// without a saved document, such as Services and Shortcuts text input, and
/// then nothing can be included.
protocol DiagramRenderer {
    var id: String { get }
    var displayName: String { get }
    func render(_ source: String, appearance: DiagramAppearance, folder: URL?) async throws -> String
    /// A stored result for the source, so a preview can show it without waiting.
    func cachedRender(_ source: String, appearance: DiagramAppearance) -> String?
    /// The diagram as a light PNG or PDF, for export.
    func renderPNG(_ source: String, folder: URL?) async throws -> Data
    func renderPDF(_ source: String, folder: URL?) async throws -> Data
}

extension DiagramRenderer {
    func cachedRender(_ source: String, appearance: DiagramAppearance) -> String? { nil }
    func renderPNG(_ source: String, folder: URL?) async throws -> Data { throw RendererError.renderFailed(String(localized: "\(displayName) cannot export PNG.")) }
    func renderPDF(_ source: String, folder: URL?) async throws -> Data { throw RendererError.renderFailed(String(localized: "\(displayName) cannot export PDF.")) }
}

/// The Diagram appearance choice in Settings. It applies to the preview and
/// to the diagrams in Markdown documents.
enum DiagramAppearanceSetting: String, CaseIterable, Identifiable {
    case system, light, dark

    static let key = "diagramAppearance"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .system: return String(localized: "Match System")
        case .light: return String(localized: "Light")
        case .dark: return String(localized: "Dark")
        }
    }

    static func current(defaults: UserDefaults = .standard) -> DiagramAppearanceSetting {
        defaults.string(forKey: key).flatMap(DiagramAppearanceSetting.init(rawValue:)) ?? .system
    }

    /// The appearance to render in, given the window's appearance.
    func resolved(system: DiagramAppearance) -> DiagramAppearance {
        switch self {
        case .system: return system
        case .light: return .light
        case .dark: return .dark
        }
    }
}

/// Renders PlantUML with the bundled in-browser build, `@plantuml/core`, in
/// a hidden web view, without network access, in the diagram theme of
/// Settings. Results are cached under the bundled files and the theme. PNG
/// and PDF exports are drawn by WebKit from the SVG, as Mermaid's are.
struct PlantUMLRenderer: DiagramRenderer {
    let id = "plantuml"
    let displayName = "PlantUML"
    var cache = RenderCache.shared
    /// The diagram theme of each render, exports included.
    var theme: @Sendable () -> DiagramTheme = { DiagramTheme.current() }
    /// PNG exports have two pixels per CSS pixel, which is 192 dpi.
    static let pngScale: CGFloat = 2

    func render(_ source: String, appearance: DiagramAppearance, folder: URL?) async throws -> String {
        let theme = theme()
        let data = try await cached(source, format: "svg", appearance: appearance, theme: theme) {
            Data(try await PlantUMLEngine.shared.svg(for: source, appearance: appearance, theme: theme, folder: folder).utf8)
        }
        // The cache keeps what PlantUML wrote, so a stored result is checked as well.
        return try SVGSanitizer.sanitize(String(decoding: data, as: UTF8.self))
    }

    func cachedRender(_ source: String, appearance: DiagramAppearance) -> String? {
        guard PlantUMLEngine.isCacheable(source) else { return nil }
        let key = PlantUMLEngine.cacheKey(source, format: "svg", appearance: appearance, theme: theme())
        return cache.data(for: key).flatMap { try? SVGSanitizer.sanitize(String(decoding: $0, as: UTF8.self)) }
    }

    func renderPNG(_ source: String, folder: URL?) async throws -> Data {
        try await cached(source, format: "png", theme: theme()) {
            try PDFRasterizer.png(fromPDF: try await renderPDF(source, folder: folder), scale: Self.pngScale)
        }
    }

    func renderPDF(_ source: String, folder: URL?) async throws -> Data {
        try await cached(source, format: "pdf", theme: theme()) {
            try await PlantUMLEngine.shared.pdf(for: try await render(source, appearance: .light, folder: folder))
        }
    }

    /// Uses a stored result for the source, format, appearance and theme, or
    /// renders and stores it. Sources that `PlantUMLEngine.isCacheable`
    /// rejects, such as those with local includes, always render.
    private func cached(_ source: String, format: String, appearance: DiagramAppearance = .light, theme: DiagramTheme, render: () async throws -> Data) async throws -> Data {
        guard PlantUMLEngine.isCacheable(source) else { return try await render() }
        return try await cache.data(for: PlantUMLEngine.cacheKey(source, format: format, appearance: appearance, theme: theme)) { try await render() }
    }
}

struct RendererRegistry {
    private let renderers: [String: any DiagramRenderer]

    init(renderers: [any DiagramRenderer] = [PlantUMLRenderer(), MermaidRenderer()]) {
        self.renderers = Dictionary(uniqueKeysWithValues: renderers.map { ($0.id, $0) })
    }

    var ids: [String] { Array(renderers.keys).sorted() }
    func renderer(for id: String) -> (any DiagramRenderer)? { renderers[id] }
    func displayName(for id: String) -> String { renderers[id]?.displayName ?? id }
}
