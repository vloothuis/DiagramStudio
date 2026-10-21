import Foundation

struct MarkdownDiagramBlock: Identifiable {
    let id: Int
    /// The renderer that the fence names, such as `plantuml` or `mermaid`.
    var renderer = "plantuml"
    let code: String
    let range: NSRange
    /// The whole fenced block, including the fences.
    let blockRange: NSRange
}

/// Finds the fenced diagram blocks. The fence's language names the renderer.
struct MarkdownDiagramParser {
    static let languages = ["plantuml", "mermaid"]

    func parse(_ markdown: String) -> [MarkdownDiagramBlock] {
        let pattern = #"(?im)^[\t ]*(`{3,}|~{3,})[\t ]*("# + Self.languages.joined(separator: "|") + #")(?:[\t ][^\r\n]*)?\r?\n([\s\S]*?)\r?\n[\t ]*\1[\t ]*$"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }
        let nsMarkdown = markdown as NSString
        return regex.matches(in: markdown, range: NSRange(location: 0, length: nsMarkdown.length)).enumerated().compactMap { index, match in
            guard match.numberOfRanges > 3 else { return nil }
            let range = match.range(at: 3)
            return MarkdownDiagramBlock(id: index, renderer: nsMarkdown.substring(with: match.range(at: 2)).lowercased(), code: nsMarkdown.substring(with: range), range: range, blockRange: match.range)
        }
    }
}
