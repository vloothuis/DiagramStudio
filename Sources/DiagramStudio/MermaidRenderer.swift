import AppKit
import DiagramStudioCore

/// Renders Mermaid diagrams with the bundled mermaid.js, without network
/// access. Results are cached like PlantUML's, under the bundled scripts.
/// Mermaid diagrams cannot include files, so `folder` is not used.
struct MermaidRenderer: DiagramRenderer {
    let id = "mermaid"
    let displayName = "Mermaid" // Not localised: a name
    var cache = RenderCache.shared
    /// PNG exports have two pixels per CSS pixel, which is 192 dpi.
    static let pngScale: CGFloat = 2

    func render(_ source: String, appearance: DiagramAppearance, folder: URL?) async throws -> String {
        let data = try await cache.data(for: MermaidEngine.cacheKey(source, format: "svg", appearance: appearance)) {
            Data(try await MermaidEngine.shared.svg(for: source, appearance: appearance).utf8)
        }
        return try SVGSanitizer.sanitize(String(decoding: data, as: UTF8.self))
    }

    func cachedRender(_ source: String, appearance: DiagramAppearance) -> String? {
        cache.data(for: MermaidEngine.cacheKey(source, format: "svg", appearance: appearance)).flatMap { try? SVGSanitizer.sanitize(String(decoding: $0, as: UTF8.self)) }
    }

    func renderPNG(_ source: String, folder: URL?) async throws -> Data {
        try await cache.data(for: MermaidEngine.cacheKey(source, format: "png", appearance: .light)) {
            try PDFRasterizer.png(fromPDF: try await renderPDF(source, folder: folder), scale: Self.pngScale)
        }
    }

    func renderPDF(_ source: String, folder: URL?) async throws -> Data {
        try await cache.data(for: MermaidEngine.cacheKey(source, format: "pdf", appearance: .light)) {
            try await MermaidEngine.shared.pdf(for: try await render(source, appearance: .light, folder: folder))
        }
    }
}
