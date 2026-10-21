import DiagramStudioCore
import Foundation
import QuickLookUI

/// Previews PlantUML, Mermaid and Markdown files in Finder. Quick Look shows
/// the page that `QuickLookPreview` builds. The extension runs in the App
/// Sandbox, so it cannot run PlantUML. It shows the diagrams that the app has
/// rendered, from the app's render cache, which its entitlements let it read.
/// It renders Mermaid diagrams that are not in the cache with the bundled
/// mermaid.js.
@objc(PreviewProvider)
final class PreviewProvider: QLPreviewProvider, QLPreviewingController {
    /// Larger files show as plain text, because rendering them would take too long.
    static let maximumSize = 2 << 20
    /// Quick Look waits a limited time for a preview. Mermaid diagrams that
    /// are not rendered by then show their source.
    static let renderTime: Duration = .seconds(6)

    func providePreview(for request: QLFilePreviewRequest) async throws -> QLPreviewReply {
        let url = request.fileURL
        let data = try Data(contentsOf: url, options: .mappedIfSafe)
        guard data.count <= Self.maximumSize else {
            let reply = QLPreviewReply(dataOfContentType: .plainText, contentSize: CGSize(width: 800, height: 800)) { _ in data }
            reply.stringEncoding = .utf8
            return reply
        }
        let kind = DocumentKind(url: url)
        let renderer = PreviewRenderer(deadline: .now + Self.renderTime)
        let html = await QuickLookPreview(render: renderer.render).html(source: String(decoding: data, as: UTF8.self), kind: kind, title: url.lastPathComponent)
        let size = kind == .markdown ? CGSize(width: 820, height: 1000) : CGSize(width: 900, height: 700)
        return QLPreviewReply(dataOfContentType: .html, contentSize: size) { _ in Data(html.utf8) }
    }
}

/// Finds the render of a diagram for the preview.
struct PreviewRenderer {
    /// The extension's identifier is the app's identifier with one more part.
    static let appIdentifier = (Bundle.main.bundleIdentifier ?? "").split(separator: ".").dropLast().joined(separator: ".")
    /// The app's render cache. In the sandbox the home folder is the
    /// extension's container, so the path starts from the user's own home folder.
    static let cache: RenderCache? = {
        guard let home = getpwuid(getuid())?.pointee.pw_dir else { return nil }
        let caches = URL(fileURLWithPath: String(cString: home)).appendingPathComponent("Library/Caches", isDirectory: true)
        return RenderCache(directory: RenderCache.directory(inCaches: caches, bundleIdentifier: appIdentifier), memoryLimit: 8 << 20)
    }()
    @MainActor static let mermaid = MermaidEngine(timeout: .seconds(5))

    let deadline: ContinuousClock.Instant
    /// The app's PlantUML engine, which is part of the key of its renders.
    /// The app's settings are shared with the extension for reading.
    let plantUML = UserDefaults(suiteName: appIdentifier).flatMap { try? PlantUMLEngine.current(defaults: $0) }

    func render(renderer: String, source: String, appearance: DiagramAppearance) async -> QuickLookPreview.Render? {
        switch renderer {
        case "plantuml":
            guard let key = plantUML?.cacheKey(source, format: "svg", appearance: appearance) else { return nil }
            return Self.cache?.data(for: key).map { .svg(String(decoding: $0, as: UTF8.self)) }
        case "mermaid":
            if let data = Self.cache?.data(for: MermaidEngine.cacheKey(source, format: "svg", appearance: appearance)) {
                return .svg(String(decoding: data, as: UTF8.self))
            }
            guard ContinuousClock.now < deadline else { return nil }
            do {
                return .svg(try await Self.mermaid.svg(for: source, appearance: appearance))
            } catch {
                return .failed(error.localizedDescription)
            }
        default:
            return nil
        }
    }
}
