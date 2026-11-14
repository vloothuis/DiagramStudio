import Foundation

/// A heading or a diagram in the outline of a Markdown document.
package struct MarkdownOutlineItem: Identifiable, Equatable {
    package enum Kind: Equatable {
        case heading
        case diagram
    }

    package let kind: Kind
    /// The position among the headings, or the diagram's block ID. The web
    /// editor counts heading nodes and diagram cards in the same order.
    package let index: Int
    /// The heading level, 1 to 6. A diagram is one level below its section.
    package let level: Int
    package let title: String
    /// The heading lines or the whole fenced diagram block, in UTF-16 offsets.
    package let range: NSRange

    package var id: String { "\(kind == .heading ? "heading" : "diagram")-\(index)" }

    /// What the web editor needs to find the item and scroll to it.
    package var target: MarkdownOutlineTarget {
        MarkdownOutlineTarget(kind: kind == .heading ? "heading" : "diagram", index: index, level: level, text: title)
    }
}

/// An outline item as the web editor's `revealOutlineItem` expects it. The
/// index finds the node; the text and level find a heading again when the
/// editor counts headings differently, for example in a list item.
package struct MarkdownOutlineTarget: Codable, Equatable, Sendable {
    package let kind: String
    package let index: Int
    package let level: Int
    package let text: String

    package var json: String? {
        guard let data = try? JSONEncoder().encode(self) else { return nil }
        return String(data: data, encoding: .utf8)
    }
}

/// Finds the headings and diagrams of a Markdown document, line by line.
/// It reads ATX headings (`# Title`), also in block quotes, and Setext
/// headings (a paragraph underlined with `=` or `-`). Lines in code fences
/// and in front matter are not headings.
package struct MarkdownOutlineParser {
    package init() {}

    package func parse(_ markdown: String, diagrams: [MarkdownDiagramBlock]? = nil) -> [MarkdownOutlineItem] {
        let text = markdown as NSString
        var headings: [MarkdownOutlineItem] = []
        var fence: (character: Character, length: Int)?
        // The lines of the current paragraph, which a Setext underline makes a heading.
        var paragraph: (start: Int, lines: [String])?
        // After a list item, block quote or table, the following lines up to a
        // blank line belong to it, so they do not start a paragraph.
        var inOtherBlock = false
        // The editor shows front matter as a block of its own.
        var location = MarkdownFrontMatter(markdown).map { NSMaxRange($0.range) } ?? 0
        while location < text.length {
            let lineRange = text.lineRange(for: NSRange(location: location, length: 0))
            location = NSMaxRange(lineRange)
            var line = text.substring(with: lineRange)
            while line.last?.isNewline == true { line.removeLast() }
            let contentRange = NSRange(location: lineRange.location, length: (line as NSString).length)

            if let open = fence {
                if Self.closesFence(line, character: open.character, length: open.length) { fence = nil }
                continue
            }
            if let opening = Self.fenceOpening(line) {
                fence = opening
                paragraph = nil
                continue
            }
            if line.trimmingCharacters(in: .whitespaces).isEmpty {
                paragraph = nil
                inOtherBlock = false
                continue
            }
            if let (level, title) = Self.atxHeading(Self.removingBlockQuoteMarkers(line)) {
                headings.append(MarkdownOutlineItem(kind: .heading, index: headings.count, level: level, title: title, range: contentRange))
                paragraph = nil
                continue
            }
            if let current = paragraph, let level = Self.setextLevel(line) {
                let title = Self.plainText(current.lines.map { $0.trimmingCharacters(in: .whitespaces) }.joined(separator: " "))
                let range = NSRange(location: current.start, length: NSMaxRange(contentRange) - current.start)
                headings.append(MarkdownOutlineItem(kind: .heading, index: headings.count, level: level, title: title, range: range))
                paragraph = nil
                continue
            }
            if !Self.startsParagraph(line) {
                paragraph = nil
                inOtherBlock = true
            } else if paragraph != nil {
                // Appending in place keeps a long paragraph linear.
                paragraph?.lines.append(line)
            } else if !inOtherBlock {
                paragraph = (contentRange.location, [line])
            }
        }
        return Self.merging(headings, with: diagrams ?? MarkdownDiagramParser().parse(markdown))
    }

    /// Puts the diagrams between the headings, one level below the section they are in.
    private static func merging(_ headings: [MarkdownOutlineItem], with diagrams: [MarkdownDiagramBlock]) -> [MarkdownOutlineItem] {
        var items: [MarkdownOutlineItem] = []
        var remaining = headings[...]
        for block in diagrams {
            while let heading = remaining.first, heading.range.location < block.blockRange.location {
                items.append(heading)
                remaining.removeFirst()
            }
            let level = min((items.last { $0.kind == .heading }?.level ?? 0) + 1, 6)
            let title = (block.renderer == "mermaid" ? mermaidTitle(in: block.code) : diagramTitle(in: block.code)) ?? String(localized: "Diagram \(block.id + 1)")
            items.append(MarkdownOutlineItem(kind: .diagram, index: block.id, level: level, title: title, range: block.blockRange))
        }
        return items + remaining
    }

    /// The text of a PlantUML `title` line, or of the first line of a `title` … `end title` block.
    package static func diagramTitle(in code: String) -> String? {
        var inTitleBlock = false
        for rawLine in code.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if inTitleBlock {
                if line.lowercased().hasPrefix("end") { return nil }
                if !line.isEmpty { return line }
                continue
            }
            let lowered = line.lowercased()
            guard lowered.hasPrefix("title") else { continue }
            let rest = line.dropFirst("title".count)
            if rest.isEmpty { inTitleBlock = true; continue }
            guard rest.first == " " || rest.first == "\t" || rest.first == ":" else { continue }
            let title = rest.drop { $0 == ":" }.trimmingCharacters(in: .whitespaces)
            if !title.isEmpty { return title }
        }
        return nil
    }

    /// The `title` of a Mermaid diagram's front matter, or of a `title` line
    /// as in Gantt charts, or after `pie`. The lines are read with string
    /// checks, not patterns, so long lines stay fast.
    package static func mermaidTitle(in code: String) -> String? {
        let lines = code.components(separatedBy: .newlines)
        if lines.first?.trimmingCharacters(in: .whitespaces) == "---" {
            for line in lines.dropFirst() {
                if line.trimmingCharacters(in: .whitespaces) == "---" { break }
                if let title = frontMatterTitle(line) { return title }
            }
        }
        for line in lines {
            if let title = titleLine(line) { return title }
        }
        return nil
    }

    /// The value of a `title:` line in front matter, without quotes, or nil when it is empty.
    package static func frontMatterTitle(_ line: String) -> String? {
        guard line.hasPrefix("title:") else { return nil }
        let title = line.dropFirst("title:".count).trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
        return title.isEmpty ? nil : title
    }

    /// The text after `title` at the start of a line, or after `pie` and
    /// other words, as in `pie showData title Pets`.
    private static func titleLine(_ line: String) -> String? {
        let text = line.drop { $0.isWhitespace }
        // `title` and a space, and then the title.
        let title = { (rest: Substring) -> Substring? in
            guard rest.hasPrefix("title"), rest.dropFirst("title".count).first?.isWhitespace == true else { return nil }
            return rest.dropFirst("title".count)
        }
        var value = title(text)
        if value == nil, text.hasPrefix("pie"), !(text.dropFirst(3).first.map(isWordCharacter) ?? false) {
            // The first `title` after a space.
            var rest = text.dropFirst(3)
            while value == nil, let space = rest.firstIndex(where: \.isWhitespace) {
                rest = rest[rest.index(after: space)...]
                value = title(rest)
            }
        }
        guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else { return nil }
        return trimmed
    }

    private static func isWordCharacter(_ character: Character) -> Bool {
        character.isLetter || character.isNumber || character == "_"
    }

    private static func leadingSpaces(_ line: String) -> Int {
        line.prefix { $0 == " " }.count
    }

    private static func fenceOpening(_ line: String) -> (character: Character, length: Int)? {
        guard leadingSpaces(line) <= 3 else { return nil }
        let trimmed = line.drop { $0 == " " }
        guard let character = trimmed.first, character == "`" || character == "~" else { return nil }
        let length = trimmed.prefix { $0 == character }.count
        guard length >= 3 else { return nil }
        // A backtick fence's info string cannot contain backticks.
        if character == "`", trimmed.dropFirst(length).contains("`") { return nil }
        return (character, length)
    }

    private static func closesFence(_ line: String, character: Character, length: Int) -> Bool {
        guard leadingSpaces(line) <= 3 else { return false }
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        return trimmed.count >= length && trimmed.allSatisfy { $0 == character }
    }

    private static func removingBlockQuoteMarkers(_ line: String) -> String {
        var rest = Substring(line)
        while leadingSpaces(String(rest)) <= 3, rest.drop(while: { $0 == " " }).first == ">" {
            rest = rest.drop { $0 == " " }.dropFirst()
            if rest.first == " " { rest = rest.dropFirst() }
        }
        return String(rest)
    }

    private static func atxHeading(_ line: String) -> (Int, String)? {
        guard leadingSpaces(line) <= 3 else { return nil }
        let trimmed = line.drop { $0 == " " }
        let level = trimmed.prefix { $0 == "#" }.count
        guard (1...6).contains(level) else { return nil }
        let rest = trimmed.dropFirst(level)
        guard rest.isEmpty || rest.first == " " || rest.first == "\t" else { return nil }
        var title = rest.trimmingCharacters(in: .whitespaces)
        // An optional closing sequence of # characters after a space is not part of the title.
        let closing = title.reversed().prefix { $0 == "#" }.count
        if closing == title.count {
            title = ""
        } else if closing > 0, title.dropLast(closing).last == " " {
            title = String(title.dropLast(closing)).trimmingCharacters(in: .whitespaces)
        }
        return (level, plainText(title))
    }

    private static func setextLevel(_ line: String) -> Int? {
        guard leadingSpaces(line) <= 3 else { return nil }
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard let character = trimmed.first, trimmed.allSatisfy({ $0 == character }) else { return nil }
        if character == "=" { return 1 }
        if character == "-" { return 2 }
        return nil
    }

    /// Whether a line can start a paragraph, rather than a list item, block
    /// quote, table, thematic break or indented code.
    private static func startsParagraph(_ line: String) -> Bool {
        guard leadingSpaces(line) <= 3 else { return false }
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        if trimmed.hasPrefix(">") || trimmed.hasPrefix("|") || trimmed.hasPrefix("<") { return false }
        if trimmed.range(of: #"^([-+*]|\d{1,9}[.)])(\s|$)"#, options: .regularExpression) != nil { return false }
        if trimmed.range(of: #"^([-*_])(\s*\1){2,}$"#, options: .regularExpression) != nil { return false }
        return true
    }

    /// Removes the common inline Markdown markup, so the outline shows the text the editor shows.
    package static func plainText(_ markdown: String) -> String {
        var text = markdown
        // Links and images show their text. Neither part holds a `[`, so a
        // heading of many `[` or `[a](` does not take quadratic time.
        text = text.replacingOccurrences(of: #"!?\[([^\[\]]*)\]\([^)\[]*\)"#, with: "$1", options: .regularExpression)
        // Escaped characters stay. Underscores inside words, as in snake_case, are not emphasis.
        text = text.replacingOccurrences(of: #"(?<!\\)(\*\*|~~|\*|`|(?<![A-Za-z0-9])__?|__?(?![A-Za-z0-9]))"#, with: "", options: .regularExpression)
        text = text.replacingOccurrences(of: #"\\([!-/:-@\[-`{-~])"#, with: "$1", options: .regularExpression)
        return text.trimmingCharacters(in: .whitespaces)
    }
}
