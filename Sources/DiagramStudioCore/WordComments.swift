import Foundation

/// Puts comments in pandoc's JSON tree as the spans that pandoc's Word
/// writer turns into Word comments: `comment-start` and `comment-end`. The
/// tree must come from `commonmark_x+sourcepos`, which wraps each piece of
/// text in a span with its position in the Markdown. Those wrappers and
/// positions are removed. See docs/comments-design.md.
package enum WordComments {
    package static let reader = "commonmark_x+sourcepos"

    /// The tree with the comments in it. `source` is the text that pandoc
    /// read. A comment that covers no piece of text becomes a comment of
    /// no length at the next piece, or after the last one. Comments are
    /// not put in footnotes.
    package static func apply(_ comments: [ExportComment], toPandocJSON data: Data, source: String, author: String) throws -> Data {
        guard var root = try JSONSerialization.jsonObject(with: data) as? [String: Any], let blocks = root["blocks"] else {
            throw CocoaError(.coderReadCorrupt)
        }
        let positions = SourcePositions(source)
        var collector = Rewriter(plan: nil, positions: positions)
        _ = collector.rewrite(blocks)
        let plan = Plan(comments: comments, pieces: collector.pieces, author: author)
        var writer = Rewriter(plan: plan, positions: positions)
        root["blocks"] = writer.rewrite(blocks).first ?? []
        return try JSONSerialization.data(withJSONObject: root)
    }

    /// The pandoc inlines of a comment's text: words, spaces and a line
    /// break for each new line. Never Markdown or raw OpenXML.
    static func inlines(_ text: String) -> [Any] {
        var result: [Any] = []
        for (index, line) in text.split(separator: "\n", omittingEmptySubsequences: false).enumerated() {
            if index > 0 { result.append(["t": "LineBreak"]) }
            for (offset, word) in line.split(separator: " ", omittingEmptySubsequences: true).enumerated() {
                if offset > 0 { result.append(["t": "Space"]) }
                result.append(["t": "Str", "c": String(word)])
            }
        }
        return result
    }

    /// Where each comment starts and ends: before or after a piece of text,
    /// by the piece's number in the tree's order.
    struct Plan {
        var starts: [Int: [Any]] = [:]
        var ends: [Int: [Any]] = [:]
        /// Comments of no length that go after the last piece.
        var trailing: [Int: [Any]] = [:]

        init(comments: [ExportComment], pieces: [NSRange?], author: String) {
            let date = ISO8601DateFormatter()
            for comment in comments {
                // Word takes only numbers as ids. The document's own comment spans are
                // removed, so these cannot collide with them.
                let id = String(comment.number)
                let start: [String: Any] = ["t": "Span", "c": [[id, ["comment-start"], [["author", author], ["date", date.string(from: comment.date)]]], WordComments.inlines(comment.text)]]
                let end: [String: Any] = ["t": "Span", "c": [[id, ["comment-end"], [[String]]()], [Any]()]]
                let covered = pieces.indices.filter { index in
                    guard let piece = pieces[index], let range = comment.range else { return false }
                    return piece.location < NSMaxRange(range) && NSMaxRange(piece) > range.location
                }
                if let first = covered.first, let last = covered.last {
                    starts[first, default: []].append(start)
                    ends[last, default: []].append(end)
                } else if let next = pieces.indices.first(where: { pieces[$0].map { $0.location >= (comment.range?.location ?? Int.max) } ?? false }) {
                    starts[next, default: []].append(contentsOf: [start, end])
                } else if let last = pieces.indices.last(where: { pieces[$0] != nil }) {
                    trailing[last, default: []].append(contentsOf: [start, end])
                }
            }
        }
    }

    /// Walks the tree in order. Without a plan it records the pieces of
    /// text; with one it writes the comments and removes the wrappers.
    struct Rewriter {
        let plan: Plan?
        let positions: SourcePositions
        /// The range of each piece, or nil for a piece in a footnote,
        /// which comments leave out.
        var pieces: [NSRange?] = []
        private var inNote = 0

        init(plan: Plan?, positions: SourcePositions) {
            self.plan = plan
            self.positions = positions
        }

        /// The value rewritten. A wrapper becomes its content, so the
        /// result is a list that replaces the value in its parent list.
        mutating func rewrite(_ value: Any) -> [Any] {
            if let list = value as? [Any] { return [list.flatMap { rewrite($0) }] }
            guard var object = value as? [String: Any], let type = object["t"] as? String else { return [value] }
            switch type {
            case "Span", "Div":
                guard let content = object["c"] as? [Any], content.count == 2, let attr = content[0] as? [Any] else { return [value] }
                let classes = (attr.count > 1 ? attr[1] as? [String] : nil) ?? []
                let pairs = (attr.count > 2 ? attr[2] as? [[String]] : nil) ?? []
                // The document's own comment spans would collide with the app's.
                if type == "Span", classes.contains("comment-start") || classes.contains("comment-end") { return [] }
                let position = pairs.first { $0.first == "data-pos" }?.last
                if pairs.contains(where: { $0.first == "wrapper" }) {
                    let inner = content[1]
                    guard type == "Span", let position, !containsPosition(inner) else { return (rewrite(inner).first as? [Any]) ?? [] }
                    let index = pieces.count
                    pieces.append(inNote > 0 || isBlank(inner) ? nil : positions.range(position))
                    var result: [Any] = plan?.starts[index] ?? []
                    result += (rewrite(inner).first as? [Any]) ?? []
                    result += plan?.ends[index] ?? []
                    result += plan?.trailing[index] ?? []
                    return result
                }
                object["c"] = [cleaned(attr), rewrite(content[1]).first ?? []]
                return [object]
            case "Note":
                inNote += 1
                defer { inNote -= 1 }
                object["c"] = rewrite(object["c"] ?? []).first
                return [object]
            default:
                if let content = object["c"] {
                    object["c"] = rewriteContent(content)
                }
                return [object]
            }
        }

        /// The content of an element: attributes lose their positions.
        private mutating func rewriteContent(_ content: Any) -> Any {
            guard let list = content as? [Any] else { return rewrite(content).first ?? content }
            // A list of elements, such as a paragraph's inlines, takes the
            // content of wrappers in their place; other lists are tuples.
            if list.allSatisfy({ ($0 as? [String: Any])?["t"] is String }) { return rewrite(list).first ?? list }
            return list.map { item -> Any in
                if let attr = item as? [Any], isAttr(attr) { return cleaned(attr) }
                return rewrite(item).first ?? item
            }
        }

        private func isAttr(_ value: [Any]) -> Bool {
            value.count == 3 && value[0] is String && value[1] is [String] && value[2] is [[String]]
        }

        private func cleaned(_ attr: [Any]) -> [Any] {
            guard attr.count == 3, let pairs = attr[2] as? [[String]] else { return attr }
            return [attr[0], attr[1], pairs.filter { $0.first != "data-pos" && $0.first != "wrapper" }]
        }

        /// Whether a wrapper with a position is inside the value.
        private func containsPosition(_ value: Any) -> Bool {
            if let list = value as? [Any] { return list.contains(where: containsPosition) }
            guard let object = value as? [String: Any] else { return false }
            if object["t"] as? String == "Span", let content = object["c"] as? [Any], let attr = content.first as? [Any],
               attr.count == 3, let pairs = attr[2] as? [[String]], pairs.contains(where: { $0.first == "data-pos" }) { return true }
            return object["c"].map(containsPosition) ?? false
        }

        /// A piece of only spaces or line breaks: a comment does not start
        /// or end on it.
        private func isBlank(_ value: Any) -> Bool {
            guard let list = value as? [Any] else { return false }
            return list.allSatisfy { ["Space", "SoftBreak", "LineBreak"].contains(($0 as? [String: Any])?["t"] as? String ?? "") }
        }
    }

    /// Converts pandoc's positions, `line:column-line:column`, to UTF-16
    /// offsets. Columns count code points, and a tab moves to the next
    /// multiple of 4. A position may have a file name before `@`, and
    /// several ranges separated by `;`.
    struct SourcePositions {
        private let lines: [Substring]
        private let starts: [Int]

        init(_ text: String) {
            lines = text.split(separator: "\n", omittingEmptySubsequences: false)
            var starts: [Int] = []
            var offset = 0
            for line in lines {
                starts.append(offset)
                offset += line.utf16.count + 1
            }
            self.starts = starts
        }

        func range(_ value: String) -> NSRange? {
            let text = value.split(separator: "@").last.map(String.init) ?? value
            let parts = text.split(separator: ";")
            guard let first = parts.first, let last = parts.last else { return nil }
            let startPoint = first.split(separator: "-").first, endPoint = last.split(separator: "-").last
            guard let startPoint, let endPoint, let start = offset(startPoint), let end = offset(endPoint), end >= start else { return nil }
            return NSRange(location: start, length: end - start)
        }

        private func offset(_ point: Substring) -> Int? {
            let numbers = point.split(separator: ":").compactMap { Int($0) }
            guard numbers.count == 2 else { return nil }
            let (line, column) = (numbers[0], numbers[1])
            guard line >= 1 else { return nil }
            guard line <= lines.count else { return starts.last.map { $0 + (lines.last?.utf16.count ?? 0) } }
            var current = 1
            var utf16 = 0
            for scalar in lines[line - 1].unicodeScalars {
                if current >= column { break }
                current = scalar == "\t" ? ((current - 1) / 4 + 1) * 4 + 1 : current + 1
                utf16 += scalar.utf16.count
            }
            return starts[line - 1] + utf16
        }
    }
}
