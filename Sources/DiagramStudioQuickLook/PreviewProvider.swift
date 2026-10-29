import AppKit
import DiagramStudioCore
import Foundation
import QuickLookUI

/// Previews PlantUML, Mermaid and Markdown files in Finder. Quick Look shows
/// the page that `QuickLookPreview` builds. It shows the diagrams that the
/// app has rendered, from the app's render cache, which its entitlements let
/// it read. `QuickLookRenderer` renders the other diagrams with the bundled
/// engines, in the app's diagram theme.
@objc(PreviewProvider)
final class PreviewProvider: QLPreviewProvider, QLPreviewingController {
    /// Larger files show as plain text, because rendering them would take too long.
    static let maximumSize = 2 << 20
    /// Quick Look waits a limited time for a preview. Diagrams that are not
    /// rendered by then show their source.
    static let renderTime: Duration = .seconds(6)
    /// The extension's identifier is the app's identifier with one more part.
    static let appIdentifier = (Bundle.main.bundleIdentifier ?? "").split(separator: ".").dropLast().joined(separator: ".")
    /// The app's render cache. In the sandbox the home folder is the
    /// extension's container, so the path starts from the user's own home folder.
    static let cache: RenderCache? = {
        guard let home = getpwuid(getuid())?.pointee.pw_dir else { return nil }
        let caches = URL(fileURLWithPath: String(cString: home)).appendingPathComponent("Library/Caches", isDirectory: true)
        return RenderCache(directory: RenderCache.directory(inCaches: caches, bundleIdentifier: appIdentifier), memoryLimit: 8 << 20)
    }()

    /// The app's effective diagram theme. The extension may read the app's
    /// settings, and uses the standard theme when it cannot. It reads the
    /// system's Increase Contrast setting for each preview, because the
    /// extension's process can stay open across a change.
    static var theme: DiagramTheme {
        DiagramTheme.effective(defaults: UserDefaults(suiteName: appIdentifier),
                               systemIncreasesContrast: NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast)
    }

    func providePreview(for request: QLFilePreviewRequest) async throws -> QLPreviewReply {
        let url = request.fileURL
        let data = try Data(contentsOf: url, options: .mappedIfSafe)
        guard data.count <= Self.maximumSize else {
            let reply = QLPreviewReply(dataOfContentType: .plainText, contentSize: CGSize(width: 800, height: 800)) { _ in data }
            reply.stringEncoding = .utf8
            return reply
        }
        let kind = DocumentKind(url: url)
        let renderer = await QuickLookRenderer(cache: Self.cache, mermaid: QuickLookRenderer.mermaid, plantUML: QuickLookRenderer.plantUML, deadline: .now + Self.renderTime, theme: Self.theme)
        let html = await QuickLookPreview(render: renderer.render).html(source: String(decoding: data, as: UTF8.self), kind: kind, title: url.lastPathComponent)
        let size = kind == .markdown ? CGSize(width: 820, height: 1000) : CGSize(width: 900, height: 700)
        return QLPreviewReply(dataOfContentType: .html, contentSize: size) { _ in Data(html.utf8) }
    }
}
