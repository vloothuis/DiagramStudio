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

    /// The light SVG for a file or another app, with named fonts after the
    /// system font names (`SVGFontFallback`). The preview keeps `render`'s SVG.
    func exportSVG(_ source: String, folder: URL?) async throws -> String {
        SVGFontFallback.namingFallbacks(in: try await render(source, appearance: .light, folder: folder))
    }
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

/// Renders PlantUML in the diagram theme of Settings: with the native
/// engine when the user has it (`PlantUMLNativeSupport`), and otherwise with
/// the bundled in-browser build, `@plantuml/core`, in a hidden web view.
/// Neither has network access. Results are cached under the engine, the
/// theme and the source. PNG and PDF exports are drawn by WebKit from the
/// SVG, as Mermaid's are.
struct PlantUMLRenderer: DiagramRenderer {
    let id = "plantuml"
    let displayName = "PlantUML"
    var cache = RenderCache.shared
    /// The diagram theme of each render, exports included.
    var theme: @Sendable () -> DiagramTheme = { DiagramTheme.current() }
    /// The native engine, or nil to render with the browser engine only.
    var native: PlantUMLNativeSupport? = PlantUMLNativeSupport.shared
    /// PNG exports have two pixels per CSS pixel, which is 192 dpi.
    static let pngScale: CGFloat = 2

    func render(_ source: String, appearance: DiagramAppearance, folder: URL?) async throws -> String {
        let rendered = try await svg(source, appearance: appearance, theme: theme(), folder: folder)
        // The cache keeps what PlantUML wrote, so a stored result is checked as well.
        return try SVGSanitizer.sanitize(String(decoding: rendered.data, as: UTF8.self))
    }

    func cachedRender(_ source: String, appearance: DiagramAppearance) -> String? {
        guard PlantUMLEngine.isCacheable(source) else { return nil }
        let key = PlantUMLEngine.cacheKey(source, format: "svg", appearance: appearance, theme: theme(), engine: engine(for: source))
        return cache.data(for: key).flatMap { try? SVGSanitizer.sanitize(String(decoding: $0, as: UTF8.self)) }
    }

    func renderPNG(_ source: String, folder: URL?) async throws -> Data {
        try await exported(source, format: "png", folder: folder) { try PDFRasterizer.png(fromPDF: $0, scale: Self.pngScale) }
    }

    func renderPDF(_ source: String, folder: URL?) async throws -> Data {
        try await exported(source, format: "pdf", folder: folder) { $0 }
    }

    /// The identity of the engine that renders the source now.
    private func engine(for source: String) -> String {
        native?.nativeIdentity(for: source) ?? PlantUMLEngine.identity
    }

    /// The SVG as PlantUML wrote it, and the identity of the engine that
    /// rendered it. The native engine renders when it is ready and the
    /// source reads no local files. When it cannot render at all, the
    /// browser engine does. Before the native engine is downloaded, the
    /// first render starts the download.
    private func svg(_ source: String, appearance: DiagramAppearance, theme: DiagramTheme, folder: URL?) async throws -> (data: Data, engine: String) {
        if let native {
            if let identity = native.nativeIdentity(for: source) {
                do {
                    let data = try await cached(source, format: "svg", appearance: appearance, theme: theme, engine: identity) {
                        Data(try await native.svg(for: source, appearance: appearance, theme: theme).utf8)
                    }
                    return (data, identity)
                } catch is PlantUMLNativeEngine.Unavailable {
                    // The browser engine renders it below.
                }
            } else {
                await native.prepare()
            }
        }
        let data = try await cached(source, format: "svg", appearance: appearance, theme: theme, engine: PlantUMLEngine.identity) {
            Data(try await PlantUMLEngine.shared.svg(for: source, appearance: appearance, theme: theme, folder: folder).utf8)
        }
        return (data, PlantUMLEngine.identity)
    }

    /// A light export made from the PDF of the SVG. A stored one is found
    /// under the engine that renders the source now. A new one is stored
    /// under the engine that rendered it, which differs when the native
    /// engine could not render.
    private func exported(_ source: String, format: String, folder: URL?, convert: (Data) throws -> Data) async throws -> Data {
        let theme = theme()
        let cacheable = PlantUMLEngine.isCacheable(source)
        if cacheable, let data = cache.data(for: PlantUMLEngine.cacheKey(source, format: format, appearance: .light, theme: theme, engine: engine(for: source))) {
            return data
        }
        let rendered = try await svg(source, appearance: .light, theme: theme, folder: folder)
        let pdfKey = PlantUMLEngine.cacheKey(source, format: "pdf", appearance: .light, theme: theme, engine: rendered.engine)
        let pdf: Data
        if cacheable, let stored = cache.data(for: pdfKey) {
            pdf = stored
        } else {
            pdf = try await PlantUMLEngine.shared.pdf(for: try SVGSanitizer.sanitize(String(decoding: rendered.data, as: UTF8.self)))
            if cacheable { cache.store(pdf, for: pdfKey) }
        }
        let data = try convert(pdf)
        if cacheable { cache.store(data, for: PlantUMLEngine.cacheKey(source, format: format, appearance: .light, theme: theme, engine: rendered.engine)) }
        return data
    }

    /// Uses a stored result for the source, format, appearance, theme and
    /// engine, or renders and stores it. Sources that
    /// `PlantUMLEngine.isCacheable` rejects, such as those with local
    /// includes, always render.
    private func cached(_ source: String, format: String, appearance: DiagramAppearance, theme: DiagramTheme, engine: String, render: () async throws -> Data) async throws -> Data {
        guard PlantUMLEngine.isCacheable(source) else { return try await render() }
        return try await cache.data(for: PlantUMLEngine.cacheKey(source, format: format, appearance: appearance, theme: theme, engine: engine)) { try await render() }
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
