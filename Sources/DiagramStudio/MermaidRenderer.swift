import AppKit
import DiagramStudioCore

/// Renders Mermaid diagrams with the bundled mermaid.js, without network
/// access. Results are cached like PlantUML's, under the bundled scripts.
struct MermaidRenderer: DiagramRenderer {
    let id = "mermaid"
    let displayName = "Mermaid"
    var cache = RenderCache.shared
    /// PNG exports have two pixels per CSS pixel, which is 192 dpi.
    static let pngScale: CGFloat = 2

    func render(_ source: String, appearance: DiagramAppearance) async throws -> String {
        let data = try await cache.data(for: MermaidEngine.cacheKey(source, format: "svg", appearance: appearance)) {
            Data(try await MermaidEngine.shared.svg(for: source, appearance: appearance).utf8)
        }
        return try SVGSanitizer.sanitize(String(decoding: data, as: UTF8.self))
    }

    func cachedRender(_ source: String, appearance: DiagramAppearance) -> String? {
        cache.data(for: MermaidEngine.cacheKey(source, format: "svg", appearance: appearance)).flatMap { try? SVGSanitizer.sanitize(String(decoding: $0, as: UTF8.self)) }
    }

    func renderPNG(_ source: String) async throws -> Data {
        try await cache.data(for: MermaidEngine.cacheKey(source, format: "png", appearance: .light)) {
            try Self.png(fromPDF: try await renderPDF(source), scale: Self.pngScale)
        }
    }

    func renderPDF(_ source: String) async throws -> Data {
        try await cache.data(for: MermaidEngine.cacheKey(source, format: "pdf", appearance: .light)) {
            try await MermaidEngine.shared.pdf(for: try await render(source, appearance: .light))
        }
    }

    /// Draws the first page of a PDF on white at a scale.
    static func png(fromPDF data: Data, scale: CGFloat) throws -> Data {
        guard let png = try PDFRasterizer.bitmap(fromPDF: data, scale: scale).representation(using: .png, properties: [:]) else {
            throw PDFRasterizer.conversionFailed
        }
        return png
    }
}
