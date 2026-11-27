import Foundation
import JavaScriptCore

/// Renders a Markdown document to HTML with the bundled `document-html.js`,
/// which parses it as Milkdown does. HTML and PDF export and the Quick Look
/// preview use it. Raw HTML in the Markdown is left out, and images follow
/// `ExportImagePolicy`.
package enum DocumentHTML {
    /// What replaces a diagram block: the HTML of a figure, or a paragraph
    /// of text.
    package enum Diagram {
        case figure(String)
        case text(String)
    }

    /// The document's body, with each diagram block replaced by what
    /// `diagram` returns for it.
    /// `comments` are marked in the text; see `markComments` in
    /// document-html.js. Their ranges are in `markdown`.
    package static func body(markdown: String, policy: ExportImagePolicy, comments: [ExportComment] = [],
                             diagram: (MarkdownDiagramBlock) async -> Diagram) async throws -> String {
        var diagrams: [String: String] = [:]
        let nsMarkdown = markdown as NSString
        let (document, map) = await MarkdownDiagramParser().replacingDiagramsMapped(in: markdown) { block in
            // Each diagram becomes a paragraph of its own that holds a key,
            // indented as the fence was, so it stays in a list item.
            let indent = nsMarkdown.substring(with: block.blockRange).prefix { $0 == " " || $0 == "\t" }
            switch await diagram(block) {
            case .figure(let html):
                let key = "DIAGRAMSTUDIO-DIAGRAM-\(block.id + 1)"
                diagrams[key] = html
                return "\n\(indent)\(key)\n"
            case .text(let text):
                return "\n\(indent)\(text)\n"
            }
        }
        return try bodyHTML(markdown: document, policy: policy, diagrams: diagrams, comments: ExportComment.moved(comments, by: map))
    }

    /// Runs the bundled renderer in JavaScriptCore. It has no DOM, network or
    /// file access.
    package static func bodyHTML(markdown: String, policy: ExportImagePolicy, diagrams: [String: String] = [:], comments: [ExportComment] = []) throws -> String {
        guard let url = Bundle.module.url(forResource: "document-html", withExtension: "js", subdirectory: "Document"),
              let script = try? String(contentsOf: url, encoding: .utf8), let context = JSContext() else {
            throw RendererError.renderFailed(String(localized: "The bundled Markdown renderer could not be found."))
        }
        var failure: String?
        context.exceptionHandler = { _, exception in failure = exception?.toString() }
        context.evaluateScript(script)
        let renderer = context.objectForKeyedSubscript("DiagramStudioDocument")
        let sources = renderer?.invokeMethod("imageSources", withArguments: [markdown])?.toArray() as? [String] ?? []
        var images: [String: Any] = [:]
        for source in sources {
            switch policy.decision(for: source) {
            case .keep: images[source] = source
            case .embed(let dataURL): images[source] = dataURL
            case .link: images[source] = ["link": true]
            case .drop: break
            }
        }
        let html = renderer?.invokeMethod("documentHTML", withArguments: [markdown, ["images": images, "diagrams": diagrams, "comments": ExportComment.scriptValue(comments)]])?.toString()
        guard failure == nil, let html else {
            throw RendererError.renderFailed(String(localized: "The Markdown could not be converted to HTML. \(failure ?? "")"))
        }
        return html
    }

    /// The SVG element alone, without an XML declaration or doctype, which
    /// are not allowed inside HTML.
    package static func inlineSVG(_ svg: String) -> String {
        guard let start = svg.range(of: "<svg", options: .caseInsensitive) else { return svg }
        return String(svg[start.lowerBound...])
    }

    /// Text with the characters that HTML treats as markup escaped.
    package static func escaped(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;")
    }

    /// A complete page. `colorScheme` is `light`, or `light dark` for a page
    /// whose style follows the system appearance.
    package static func page(title: String, body: String, style: String = stylesheet, colorScheme: String = "light") -> String {
        // The policy blocks scripts and every resource that is not embedded,
        // also when the file is opened in a browser.
        """
        <!doctype html>
        <html>
        <head>
        <meta charset="utf-8">
        <meta http-equiv="Content-Security-Policy" content="default-src 'none'; img-src data:; style-src 'unsafe-inline'; font-src data:; base-uri 'none'; form-action 'none'">
        <meta name="viewport" content="width=device-width, initial-scale=1">
        <meta name="color-scheme" content="\(colorScheme)">
        <title>\(escaped(title))</title>
        <style>
        \(style)
        </style>
        </head>
        <body>
        <main>
        \(body)
        </main>
        </body>
        </html>

        """
    }

    package static let stylesheet = """
    :root { color-scheme: light; }
    body { margin: 0; background: #fff; color: #1f2328; font: 16px/1.6 -apple-system, BlinkMacSystemFont, "Helvetica Neue", Helvetica, Arial, sans-serif; }
    main { max-width: 48rem; margin: 0 auto; padding: 2.5rem 1.5rem; }
    h1, h2, h3, h4, h5, h6 { line-height: 1.25; margin: 1.5em 0 0.6em; }
    h1 { font-size: 2em; } h2 { font-size: 1.5em; } h3 { font-size: 1.25em; } h4 { font-size: 1em; } h5 { font-size: 0.875em; } h6 { font-size: 0.85em; color: #59636e; }
    h1, h2 { padding-bottom: 0.3em; border-bottom: 1px solid #d1d9e0; }
    main > :first-child { margin-top: 0; }
    p, ul, ol, blockquote, table, pre, figure { margin: 0 0 1em; }
    a { color: #0969da; }
    img { max-width: 100%; }
    hr { border: 0; border-top: 1px solid #d1d9e0; margin: 2em 0; }
    blockquote { margin-left: 0; padding: 0 1em; color: #59636e; border-left: 0.25em solid #d1d9e0; }
    code { font: 0.875em/1.5 ui-monospace, SFMono-Regular, Menlo, monospace; background: #eff1f3; padding: 0.15em 0.35em; border-radius: 4px; }
    pre { background: #f6f8fa; padding: 0.9em 1em; border-radius: 6px; overflow-x: auto; }
    pre code { background: none; padding: 0; white-space: pre; }
    table { border-collapse: collapse; display: block; max-width: 100%; overflow-x: auto; }
    th, td { border: 1px solid #d1d9e0; padding: 0.4em 0.8em; }
    th { background: #f6f8fa; font-weight: 600; }
    .contains-task-list { padding-left: 1.4em; }
    .task-list-item { list-style: none; }
    .task-list-item input { margin: 0 0.5em 0 -1.4em; vertical-align: middle; }
    figure.diagram { margin: 1.5em 0; text-align: center; }
    figure.diagram svg { max-width: 100% !important; height: auto !important; }
    mark.comment { background: #fff3b0; color: inherit; }
    sup.comment-ref { font-size: 0.7em; line-height: 0; }
    sup.comment-ref a { text-decoration: none; }
    section.comments { margin-top: 3em; border-top: 1px solid #d1d9e0; font-size: 0.9em; }
    section.comments blockquote { margin: 0 0 0.3em; }
    section.comments li { margin-bottom: 1em; }
    .comment-back { text-decoration: none; }
    .comment-missing { color: #59636e; font-style: italic; }
    @media print {
      body { font-size: 11pt; -webkit-print-color-adjust: exact; print-color-adjust: exact; }
      main { max-width: none; margin: 0; padding: 0; }
      a { color: inherit; }
      pre code { white-space: pre-wrap; overflow-wrap: anywhere; }
      table { display: table; }
      pre, blockquote, tr, img, figure, section.comments li { break-inside: avoid; }
      h1, h2, h3, h4, h5, h6 { break-after: avoid; }
    }
    """
}
