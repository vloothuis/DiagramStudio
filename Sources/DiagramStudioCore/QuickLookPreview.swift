import Foundation

/// Builds the page that the Quick Look extension shows for a PlantUML,
/// Mermaid or Markdown file. The page follows the system appearance: each
/// diagram is included light and dark when both are available, and the page
/// shows the one that matches. Diagrams are sanitised and shown as images
/// with data URLs, so they cannot run scripts or affect the page. The page
/// loads nothing. A diagram without a render shows its source instead.
package struct QuickLookPreview {
    /// A diagram in one appearance: its SVG, or why it could not be rendered.
    package enum Render {
        case svg(String)
        case failed(String)
    }

    package static let openInApp = "Open in Diagram Studio to render this diagram."

    /// The diagram for a renderer, source and appearance, or nil when no
    /// render is available, such as a PlantUML diagram that the app has not
    /// rendered yet.
    package var render: (_ renderer: String, _ source: String, _ appearance: DiagramAppearance) async -> Render?

    package init(render: @escaping (_ renderer: String, _ source: String, _ appearance: DiagramAppearance) async -> Render?) {
        self.render = render
    }

    package func html(source: String, kind: DocumentKind, title: String) async -> String {
        let body: String
        if let renderer = kind.rendererID {
            body = await figure(renderer: renderer, source: source, className: "diagram file")
        } else {
            do {
                body = try await DocumentHTML.body(markdown: source, policy: ExportImagePolicy(baseDirectory: nil)) { block in
                    .figure(await diagram(renderer: block.renderer, source: block.code))
                }
            } catch {
                body = "<pre class=\"source\"><code>\(DocumentHTML.escaped(source))</code></pre>"
            }
        }
        return DocumentHTML.page(title: title, body: body, style: Self.stylesheet, colorScheme: "light dark")
    }

    private func figure(renderer: String, source: String, className: String) async -> String {
        "<figure class=\"\(className)\">\(await diagram(renderer: renderer, source: source))</figure>"
    }

    /// The diagram's images, or its source with a note.
    private func diagram(renderer: String, source: String) async -> String {
        let light = await image(render(renderer, source, .light))
        let dark = await image(render(renderer, source, .dark))
        switch (light, dark) {
        case (.svg(let light), .svg(let dark)):
            return "<picture><source media=\"(prefers-color-scheme: dark)\" srcset=\"\(dark)\"><img src=\"\(light)\" alt=\"\"></picture>"
        case (.svg(let light), _):
            return "<img class=\"light-only\" src=\"\(light)\" alt=\"\">"
        case (_, .svg(let dark)):
            return "<img class=\"dark-only\" src=\"\(dark)\" alt=\"\">"
        case (.failed(let message), _), (_, .failed(let message)):
            return Self.sourceBlock(source, note: message)
        default:
            return Self.sourceBlock(source, note: Self.openInApp)
        }
    }

    /// The render with its SVG sanitised and made a data URL.
    private func image(_ render: Render?) -> Render? {
        guard case .svg(let svg) = render else { return render }
        do {
            return .svg("data:image/svg+xml;base64," + Data(try SVGSanitizer.sanitize(svg).utf8).base64EncodedString())
        } catch {
            return .failed(error.localizedDescription)
        }
    }

    private static func sourceBlock(_ source: String, note: String) -> String {
        "<p class=\"note\">\(DocumentHTML.escaped(note))</p><pre class=\"source\"><code>\(DocumentHTML.escaped(source))</code></pre>"
    }

    /// The export style, with dark colours when the system is dark.
    static let stylesheet = DocumentHTML.stylesheet + """

    :root { color-scheme: light dark; }
    main:has(> figure.file) { max-width: none; padding: 1.5rem; }
    figure.diagram img { max-width: 100%; height: auto; }
    figure.diagram .note { color: #59636e; font-size: 0.875em; }
    figure.diagram pre.source { text-align: left; }
    @media (prefers-color-scheme: light) {
      img.dark-only { background: #1e1e1e; padding: 0.75em; border-radius: 6px; }
    }
    @media (prefers-color-scheme: dark) {
      body { background: #1e1e1e; color: #e6edf3; }
      h6, blockquote, figure.diagram .note { color: #9198a1; }
      h1, h2 { border-bottom-color: #3d444d; }
      hr { border-top-color: #3d444d; }
      blockquote { border-left-color: #3d444d; }
      th, td { border-color: #3d444d; }
      a { color: #4493f8; }
      code { background: #2f353d; }
      pre, th { background: #262c33; }
      img.light-only { background: #fff; padding: 0.75em; border-radius: 6px; }
    }
    """
}
