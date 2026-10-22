import Foundation

/// Builds the page that the Quick Look extension shows for a PlantUML,
/// Mermaid or Markdown file. The page follows the system appearance: each
/// diagram is included light and dark when both are available, and the page
/// shows the one that matches. Diagrams are sanitised and shown as images
/// with data URLs, so they cannot run scripts or affect the page. The page
/// loads nothing. A diagram without a render shows its source instead.
///
/// A diagram file's preview scales the diagram to fit the window, up to
/// `maximumScale`. A Markdown preview keeps its page, and shrinks diagrams
/// that are wider than the page. The page has no scripts, so the style does
/// the fitting, with the diagram's size from its SVG.
package struct QuickLookPreview {
    /// A diagram in one appearance: its SVG, or why it could not be rendered.
    package enum Render {
        case svg(String)
        case failed(String)
    }

    package static let openInApp = String(localized: "Open in Diagram Studio to render this diagram.")
    /// How far a diagram file's preview enlarges a small diagram.
    package static let maximumScale = 3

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
            body = await figure(renderer: renderer, source: source, className: "diagram file") // Not localised
        } else {
            do {
                body = try await DocumentHTML.body(markdown: source, policy: ExportImagePolicy(baseDirectory: nil)) { block in
                    .figure(await diagram(renderer: block.renderer, source: block.code))
                }
            } catch {
                body = "<pre class=\"source\"><code>\(DocumentHTML.escaped(source))</code></pre>"
            }
        }
        return DocumentHTML.page(title: title, body: body, style: Self.stylesheet, colorScheme: "light dark") // Not localised
    }

    private func figure(renderer: String, source: String, className: String) async -> String {
        "<figure class=\"\(className)\">\(await diagram(renderer: renderer, source: source))</figure>"
    }

    /// The diagram's images, or its source with a note.
    private func diagram(renderer: String, source: String) async -> String {
        let lightRender = await render(renderer, source, .light)
        let darkRender = await render(renderer, source, .dark)
        let light = image(lightRender)
        let dark = image(darkRender)
        // Both appearances have the same size, so the first one sets it.
        let size = [lightRender, darkRender].lazy.compactMap { render -> String? in
            guard case .svg(let svg) = render, let size = Self.size(ofSVG: svg) else { return nil }
            return " style=\"--width: \(size.width); --height: \(size.height)\""
        }.first ?? ""
        switch (light, dark) {
        case (.svg(let light), .svg(let dark)):
            return "<picture><source media=\"(prefers-color-scheme: dark)\" srcset=\"\(dark)\"><img src=\"\(light)\" alt=\"\"\(size)></picture>"
        case (.svg(let light), _):
            return "<img class=\"light-only\" src=\"\(light)\" alt=\"\"\(size)>"
        case (_, .svg(let dark)):
            return "<img class=\"dark-only\" src=\"\(dark)\" alt=\"\"\(size)>"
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

    /// The size in CSS pixels that the SVG asks for: its `width` and
    /// `height`, completed or replaced by the size of its `viewBox`. Nil when
    /// it has neither, such as a size in percent without a view box.
    package static func size(ofSVG svg: String) -> (width: Double, height: Double)? {
        guard let tag = svg.firstMatch(of: #/<svg\b[^>]*>/#.ignoresCase())?.output else { return nil }
        func attribute(_ name: String) -> String? {
            for match in tag.matches(of: #/\s([\w:-]+)\s*=\s*(?:"([^"]*)"|'([^']*)')/#) where match.output.1.lowercased() == name.lowercased() {
                return String(match.output.2 ?? match.output.3 ?? "").trimmingCharacters(in: .whitespaces)
            }
            return nil
        }
        func pixels(_ value: String?) -> Double? {
            guard var value else { return nil }
            if value.lowercased().hasSuffix("px") { value.removeLast(2) }
            return Double(value).flatMap { $0 > 0 && $0.isFinite ? $0 : nil }
        }
        let box = attribute("viewBox")?.split(whereSeparator: { $0 == " " || $0 == "," }).compactMap { Double($0) } ?? []
        let boxSize = box.count == 4 && box[2] > 0 && box[3] > 0 && box[2].isFinite && box[3].isFinite ? (width: box[2], height: box[3]) : nil
        switch (pixels(attribute("width")), pixels(attribute("height"))) {
        case (let width?, let height?): return (width, height)
        case (let width?, nil): return boxSize.map { (width, width * $0.height / $0.width) }
        case (nil, let height?): return boxSize.map { (height * $0.width / $0.height, height) }
        case (nil, nil): return boxSize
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
    /* A diagram at its own size, or narrower when the page is narrower. */
    /* --panel is the padding of a panel behind the diagram. */
    figure.diagram img[style] { width: calc(var(--width) * 1px); max-width: calc(100% - 2 * var(--panel, 0px)); aspect-ratio: var(--width) / var(--height); }
    /* A diagram file fills the window less a margin, keeps its aspect ratio
       and is centred. */
    html:has(figure.file img[style]) { overflow: hidden; }
    main:has(> figure.file img[style]) { box-sizing: border-box; height: 100vh; display: flex; }
    figure.diagram.file:has(img[style]) { margin: auto; }
    figure.file img[style] {
      display: block; max-width: none;
      width: min(100vw - 3rem - 2 * var(--panel, 0px), (100vh - 3rem - 2 * var(--panel, 0px)) * var(--width) / var(--height), var(--width) * \(maximumScale) * 1px);
    }
    figure.diagram .note { color: #59636e; font-size: 0.875em; }
    figure.diagram pre.source { text-align: left; }
    @media (prefers-color-scheme: light) {
      img.dark-only { --panel: 0.75rem; background: #1e1e1e; padding: var(--panel); border-radius: 6px; }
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
      img.light-only { --panel: 0.75rem; background: #fff; padding: var(--panel); border-radius: 6px; }
    }
    """
}
