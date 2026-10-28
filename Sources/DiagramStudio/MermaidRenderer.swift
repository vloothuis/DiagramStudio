import AppKit
import DiagramStudioCore

/// Renders Mermaid diagrams with the bundled mermaid.js, without network
/// access, in the diagram theme of Settings. Results are cached like
/// PlantUML's, under the bundled scripts and the theme. Mermaid diagrams
/// cannot include files, so `folder` is not used.
struct MermaidRenderer: DiagramRenderer {
    let id = "mermaid"
    let displayName = "Mermaid" // Not localised: a name
    var cache = RenderCache.shared
    /// The diagram theme of each render, exports included.
    var theme: @Sendable () -> DiagramTheme = { DiagramTheme.current() }
    /// PNG exports have two pixels per CSS pixel, which is 192 dpi.
    static let pngScale: CGFloat = 2

    func render(_ source: String, appearance: DiagramAppearance, folder: URL?) async throws -> String {
        let theme = theme()
        let data = try await cache.data(for: MermaidEngine.cacheKey(source, format: "svg", appearance: appearance, theme: theme)) {
            Data(try await MermaidEngine.shared.svg(for: source, appearance: appearance, theme: theme).utf8)
        }
        return try SVGSanitizer.sanitize(String(decoding: data, as: UTF8.self))
    }

    func cachedRender(_ source: String, appearance: DiagramAppearance) -> String? {
        cache.data(for: MermaidEngine.cacheKey(source, format: "svg", appearance: appearance, theme: theme())).flatMap { try? SVGSanitizer.sanitize(String(decoding: $0, as: UTF8.self)) }
    }

    func renderPNG(_ source: String, folder: URL?) async throws -> Data {
        try await cache.data(for: MermaidEngine.cacheKey(source, format: "png", appearance: .light, theme: theme())) {
            try PDFRasterizer.png(fromPDF: try await renderPDF(source, folder: folder), scale: Self.pngScale)
        }
    }

    func renderPDF(_ source: String, folder: URL?) async throws -> Data {
        try await cache.data(for: MermaidEngine.cacheKey(source, format: "pdf", appearance: .light, theme: theme())) {
            try await MermaidEngine.shared.pdf(for: try await render(source, appearance: .light, folder: folder))
        }
    }
}
