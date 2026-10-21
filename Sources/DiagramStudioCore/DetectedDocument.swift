import Foundation

/// Text from another app, such as a selection that a service receives, and
/// the kind of document it looks like.
///
/// The rules, in order:
/// - A single PlantUML or Mermaid fence is that diagram, without the fences.
/// - Other text with diagram fences is Markdown.
/// - A line that starts with `@start`, such as `@startuml`, makes PlantUML.
/// - A first line that starts with a Mermaid diagram keyword, such as
///   `graph` or `sequenceDiagram`, makes Mermaid. Blank lines, `%%` comments
///   and directives, and front matter between `---` lines come before it.
/// - A first line that is a Markdown heading makes Markdown.
/// - Anything else is PlantUML, which adds `@startuml` itself.
package struct DetectedDocument: Equatable {
    package let kind: DocumentKind
    package let text: String

    /// The words that start a Mermaid diagram.
    package static let mermaidKeywords: Set<String> = [
        "architecture", "architecture-beta", "block", "block-beta", "C4Component", "C4Container", "C4Context",
        "C4Deployment", "C4Dynamic", "classDiagram", "classDiagram-v2", "erDiagram", "flowchart", "flowchart-elk",
        "gantt", "gitGraph", "graph", "info", "journey", "kanban", "mindmap", "packet", "packet-beta", "pie",
        "quadrantChart", "radar-beta", "requirementDiagram", "sankey", "sankey-beta", "sequenceDiagram",
        "stateDiagram", "stateDiagram-v2", "timeline", "treemap-beta", "xychart", "xychart-beta", "zenuml",
    ]

    package init(kind: DocumentKind, text: String) {
        self.kind = kind
        self.text = text
    }

    /// Finds out the kind of the text.
    package init(text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let blocks = MarkdownDiagramParser().parse(trimmed)
        if blocks.count == 1, let block = blocks.first, block.blockRange.length == (trimmed as NSString).length {
            kind = block.renderer == "mermaid" ? .mermaid : .plantUML
            self.text = block.code
        } else if !blocks.isEmpty {
            (kind, self.text) = (.markdown, text)
        } else if trimmed.contains(#/(?m)^[ \t]*@start\w+/#) {
            (kind, self.text) = (.plantUML, text)
        } else if let line = Self.firstLine(of: trimmed) {
            let word = line.prefix { !$0.isWhitespace && $0 != ";" && $0 != ":" }
            if Self.mermaidKeywords.contains(String(word)) { kind = .mermaid }
            else if line.contains(#/^#{1,6}[ \t]/#) { kind = .markdown }
            else { kind = .plantUML }
            self.text = text
        } else {
            (kind, self.text) = (.plantUML, text)
        }
    }

    /// The renderer and the source of the diagram to render: the diagram
    /// itself, or the first diagram of Markdown. Nil for Markdown without
    /// diagrams.
    package var diagram: (renderer: String, source: String)? {
        if let renderer = kind.rendererID { return (renderer, text) }
        return MarkdownDiagramParser().parse(text).first.map { ($0.renderer, $0.code) }
    }

    /// The first line that is not blank, a Mermaid comment or directive, or
    /// front matter.
    private static func firstLine(of text: String) -> Substring? {
        var lines = text.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces)[...] }[...]
        if lines.first == "---", let end = lines.dropFirst().firstIndex(of: "---") {
            lines = lines[(end + 1)...]
        }
        return lines.first { !$0.isEmpty && !$0.hasPrefix("%%") }
    }
}
