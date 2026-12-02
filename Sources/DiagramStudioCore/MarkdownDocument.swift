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

    /// An opening fence line with its newline, such as "```plantuml\n". It
    /// starts after a line break, so the info strings of two openings never
    /// overlap.
    private static let opening = Pattern(#"(?i)(?<![^\r\n])[\t ]*+(`{3,}|~{3,})[\t ]*+("# + languages.joined(separator: "|") + #")(?:[\t ][^\r\n]*)?\r?\n"#)
    /// A line with only a fence, which can close a block.
    private static let closing = Pattern(#"(?m)^[\t ]*+(`{3,}|~{3,})[\t ]*+$"#)

    /// A block is an opening line, the code, a line break and a closing line
    /// with the same fence. One pattern for the whole block takes quadratic
    /// time when many fences are not closed. So the openings and closings are
    /// found first, and each opening takes the first closing after its code
    /// starts. Blocks do not overlap.
    package func parse(_ markdown: String) -> [MarkdownDiagramBlock] {
        let text = markdown as NSString
        // The closings of each fence, in order, after a newline.
        var closings: [String: [NSRange]] = [:]
        for match in Self.closing.matches(in: markdown) where match.range.location > 0 && text.character(at: match.range.location - 1) == 0x0A {
            closings[text.substring(with: match.range(at: 1)), default: []].append(match.range)
        }
        var next: [String: Int] = [:]
        var blocks: [MarkdownDiagramBlock] = []
        // A fence in front matter is part of its text.
        var end = MarkdownFrontMatter(markdown).map { NSMaxRange($0.range) } ?? 0
        for match in Self.opening.matches(in: markdown) where match.range.location >= end {
            let fence = text.substring(with: match.range(at: 1))
            let codeStart = NSMaxRange(match.range)
            let candidates = closings[fence] ?? []
            var index = next[fence] ?? 0
            // The code may be empty. The closing may then follow the opening
            // line directly, as in a fence that was just typed.
            while index < candidates.count, candidates[index].location < codeStart { index += 1 }
            next[fence] = index
            guard index < candidates.count else { continue }
            let closing = candidates[index]
            var codeEnd = max(codeStart, closing.location - 1)
            if codeEnd > codeStart, text.character(at: codeEnd - 1) == 0x0D { codeEnd -= 1 }
            let range = NSRange(location: codeStart, length: codeEnd - codeStart)
            let blockRange = NSRange(location: match.range.location, length: NSMaxRange(closing) - match.range.location)
            blocks.append(MarkdownDiagramBlock(id: blocks.count, renderer: text.substring(with: match.range(at: 2)).lowercased(),
                                               code: text.substring(with: range), range: range, blockRange: blockRange))
            end = NSMaxRange(blockRange)
        }
        return blocks
    }

    /// The Markdown with each diagram block, fences included, replaced by
    /// the text that `replacement` returns for it.
    package func replacingDiagrams(in markdown: String, with replacement: (MarkdownDiagramBlock) async -> String) async -> String {
        await replacingDiagramsMapped(in: markdown, with: replacement).text
    }

    /// The Markdown with each diagram block replaced, and the map of the
    /// replacements, which moves offsets of `markdown` into the result.
    package func replacingDiagramsMapped(in markdown: String, with replacement: (MarkdownDiagramBlock) async -> String) async -> (text: String, map: OffsetMap) {
        var document = markdown as NSString
        var edits: [OffsetMap.Edit] = []
        // Replace from the end so the ranges of earlier blocks stay valid.
        for block in parse(markdown).reversed() {
            let text = await replacement(block)
            document = document.replacingCharacters(in: block.blockRange, with: text) as NSString
            edits.insert(OffsetMap.Edit(range: block.blockRange, length: (text as NSString).length), at: 0)
        }
        return (document as String, OffsetMap(edits: edits))
    }
}
