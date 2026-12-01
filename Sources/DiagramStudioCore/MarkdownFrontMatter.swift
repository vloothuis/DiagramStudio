import Foundation

/// YAML front matter between `---` lines, or TOML front matter between
/// `+++` lines, at the very start of a Markdown file, after an optional byte
/// order mark. The rules are those of micromark-extension-frontmatter, which
/// the Markdown editor and HTML export use: the first line is the opening
/// fence, the next line with the same fence closes it, and spaces or tabs may
/// follow a fence. Without a closing fence there is no front matter.
package struct MarkdownFrontMatter: Equatable {
    package enum Kind: String {
        case yaml, toml
    }

    package let kind: Kind
    /// From the start of the text to the end of the closing fence, with the
    /// line break after it, in UTF-16 offsets.
    package let range: NSRange
    /// The lines between the fences.
    package let content: String

    package init?(_ markdown: String) {
        let text = markdown as NSString
        var location = 0
        var opening: String?
        var contentStart = 0
        while location < text.length {
            let lineRange = text.lineRange(for: NSRange(location: location, length: 0))
            location = NSMaxRange(lineRange)
            var line = Self.withoutLineBreak(text.substring(with: lineRange))
            guard let fence = opening else {
                // The opening line may start with a byte order mark, and needs a line break after it.
                let hasLineBreak = line.utf16.count < lineRange.length
                if line.hasPrefix("\u{FEFF}") { line.removeFirst() }
                guard let fence = Self.fence(line), hasLineBreak else { return nil }
                opening = fence
                contentStart = location
                continue
            }
            if Self.fence(line) == fence {
                kind = fence == "---" ? .yaml : .toml
                range = NSRange(location: 0, length: location)
                content = Self.withoutLineBreak(text.substring(with: NSRange(location: contentStart, length: lineRange.location - contentStart)))
                return
            }
        }
        return nil
    }

    /// The fence of a fence line: three dashes or plus signs, and nothing
    /// after them but spaces and tabs.
    private static func fence(_ line: String) -> String? {
        for fence in ["---", "+++"] where line.hasPrefix(fence) && line.dropFirst(3).allSatisfy({ $0 == " " || $0 == "\t" }) {
            return fence
        }
        return nil
    }

    private static func withoutLineBreak(_ line: String) -> String {
        var line = line
        while line.last?.isNewline == true { line.removeLast() }
        return line
    }

    /// The `title`, without quotes: `title: …` in YAML or `title = …` in
    /// TOML, on a line that is not indented. Nil when it is empty.
    package var title: String? {
        for line in content.components(separatedBy: .newlines) {
            switch kind {
            case .yaml:
                if let title = MarkdownOutlineParser.frontMatterTitle(line) { return title }
            case .toml:
                guard line.hasPrefix("title"), line.dropFirst(5).drop(while: { $0 == " " || $0 == "\t" }).first == "=" else { continue }
                let value = line.drop { $0 != "=" }.dropFirst().trimmingCharacters(in: .whitespaces)
                    .trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
                return value.isEmpty ? nil : value
            }
        }
        return nil
    }

    /// The value of a top-level `key: value` line in YAML front matter,
    /// without quotes, or nil when it is missing or empty. It reads text only:
    /// there is no YAML parser, so tags, anchors and aliases do nothing. Only
    /// the first 64 KB are read, and the value is cut to 200 characters.
    package func value(forKey key: String) -> String? {
        guard kind == .yaml else { return nil }
        let prefix = key + ":"
        for line in String(content.prefix(65_536)).components(separatedBy: .newlines) where line.hasPrefix(prefix) {
            let value = line.dropFirst(prefix.count).trimmingCharacters(in: .whitespaces)
                .trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
            return value.isEmpty ? nil : String(value.prefix(200))
        }
        return nil
    }

    /// The Markdown after the front matter, or all of it when it has none.
    package static func body(of markdown: String) -> String {
        guard let frontMatter = MarkdownFrontMatter(markdown) else { return markdown }
        return (markdown as NSString).substring(from: NSMaxRange(frontMatter.range))
    }
}
