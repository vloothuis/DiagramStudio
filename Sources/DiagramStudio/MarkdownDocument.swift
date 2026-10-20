import Foundation

struct MarkdownDiagramBlock: Identifiable {
    let id: Int
    let code: String
    let range: NSRange
    /// The whole fenced block, including the fences.
    let blockRange: NSRange
}

struct MarkdownDiagramParser {
    func parse(_ markdown: String) -> [MarkdownDiagramBlock] {
        let pattern = #"(?im)^[\t ]*(`{3,}|~{3,})[\t ]*plantuml(?:[\t ][^\r\n]*)?\r?\n([\s\S]*?)\r?\n[\t ]*\1[\t ]*$"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }
        let nsMarkdown = markdown as NSString
        return regex.matches(in: markdown, range: NSRange(location: 0, length: nsMarkdown.length)).enumerated().compactMap { index, match in
            guard match.numberOfRanges > 2 else { return nil }
            let range = match.range(at: 2)
            return MarkdownDiagramBlock(id: index, code: nsMarkdown.substring(with: range), range: range, blockRange: match.range)
        }
    }
}
