import Foundation

package struct MarkdownDiagramBlock: Identifiable {
    package let id: Int
    /// The renderer that the fence names, such as `plantuml` or `mermaid`.
    package var renderer = "plantuml"
    package let code: String
    package let range: NSRange
    /// The whole fenced block, including the fences.
    package let blockRange: NSRange

    package init(id: Int, renderer: String = "plantuml", code: String, range: NSRange, blockRange: NSRange) {
        self.id = id
        self.renderer = renderer
        self.code = code
        self.range = range
        self.blockRange = blockRange
    }
}

/// Finds the fenced diagram blocks. The fence's language names the renderer.
package struct MarkdownDiagramParser {
    package static let languages = ["plantuml", "mermaid"]

    package init() {}

    package func parse(_ markdown: String) -> [MarkdownDiagramBlock] {
        let pattern = #"(?im)^[\t ]*(`{3,}|~{3,})[\t ]*("# + Self.languages.joined(separator: "|") + #")(?:[\t ][^\r\n]*)?\r?\n([\s\S]*?)\r?\n[\t ]*\1[\t ]*$"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }
        let nsMarkdown = markdown as NSString
        return regex.matches(in: markdown, range: NSRange(location: 0, length: nsMarkdown.length)).enumerated().compactMap { index, match in
            guard match.numberOfRanges > 3 else { return nil }
            let range = match.range(at: 3)
            return MarkdownDiagramBlock(id: index, renderer: nsMarkdown.substring(with: match.range(at: 2)).lowercased(), code: nsMarkdown.substring(with: range), range: range, blockRange: match.range)
        }
    }

    /// The Markdown with each diagram block, fences included, replaced by
    /// the text that `replacement` returns for it.
    package func replacingDiagrams(in markdown: String, with replacement: (MarkdownDiagramBlock) async -> String) async -> String {
        var document = markdown as NSString
        // Replace from the end so the ranges of earlier blocks stay valid.
        for block in parse(markdown).reversed() {
            document = document.replacingCharacters(in: block.blockRange, with: await replacement(block)) as NSString
        }
        return document as String
    }
}
