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
    /// no length before the next piece in the same block, or after the
    /// last piece before it. Comments are not put in footnotes. The work
    /// is linear in the size of the tree and the source, plus a binary
    /// search per comment.
    package static func apply(_ comments: [ExportComment], toPandocJSON data: Data, source: String, author: String) throws -> Data {
        guard var root = try JSONSerialization.jsonObject(with: data) as? [String: Any], let blocks = root["blocks"] else {
            throw CocoaError(.coderReadCorrupt)
        }
        let positions = SourcePositions(source)
        var collector = Rewriter(plan: nil, positions: positions)
        _ = collector.rewrite(blocks)
        let plan = Plan(comments: comments, pieces: collector.pieces, blocks: collector.blocks, author: author)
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
        /// Comments of no length that go after a piece.
        var trailing: [Int: [Any]] = [:]

        /// `blocks` has the range of each piece's innermost block, or nil.
        init(comments: [ExportComment], pieces: [NSRange?], blocks: [NSRange?], author: String) {
            let date = ISO8601DateFormatter()
            // The pieces with a place, by their offset. pandoc gives them in
            // the order of the text, so this keeps the tree's order.
            let order = pieces.indices.filter { pieces[$0] != nil }.sorted { (pieces[$0]!.location, $0) < (pieces[$1]!.location, $1) }
            let locations = order.map { pieces[$0]!.location }
            // The furthest end of the pieces so far, which never decreases.
            var reach: [Int] = []
            reach.reserveCapacity(order.count)
            for index in order { reach.append(max(reach.last ?? Int.min, NSMaxRange(pieces[index]!))) }
            /// The first position in `order` where `test` holds; it must hold
            /// from some position on.
            func first(_ values: [Int], _ test: (Int) -> Bool) -> Int {
                var low = 0, high = values.count
                while low < high {
                    let middle = (low + high) / 2
                    if test(values[middle]) { high = middle } else { low = middle + 1 }
                }
                return low
            }
            for comment in comments {
                // Word takes only numbers as ids. The document's own comment spans are
                // removed, so these cannot collide with them.
                let id = String(comment.number)
                let start: [String: Any] = ["t": "Span", "c": [[id, ["comment-start"], [["author", author], ["date", date.string(from: comment.date)]]], WordComments.inlines(comment.text)]]
                let end: [String: Any] = ["t": "Span", "c": [[id, ["comment-end"], [[String]]()], [Any]()]]
                guard let range = comment.range else {
                    if let last = order.last { trailing[last, default: []].append(contentsOf: [start, end]) }
                    continue
                }
                // The pieces that the comment covers: from the first that ends
                // after its start to the last that starts before its end.
                let low = first(reach) { $0 > range.location }
                let high = first(locations) { $0 >= NSMaxRange(range) }
                if low < high {
                    let (a, b) = (order[low], order[high - 1])
                    starts[min(a, b), default: []].append(start)
                    ends[max(a, b), default: []].append(end)
                    continue
                }
                let next = first(locations) { $0 >= range.location }
                if next < order.count, let block = blocks[order[next]], NSLocationInRange(range.location, block) {
                    starts[order[next], default: []].append(contentsOf: [start, end])
                } else if next > 0 {
                    trailing[order[next - 1], default: []].append(contentsOf: [start, end])
                } else if next < order.count {
                    starts[order[next], default: []].append(contentsOf: [start, end])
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
        /// The range of each piece's innermost block with a position.
        var blocks: [NSRange?] = []
        private var inNote = 0
        private var block: [NSRange?] = []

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
            case "Span", "Div": // Not localised: pandoc names
                guard let content = object["c"] as? [Any], content.count == 2, let attr = content[0] as? [Any] else { return [value] }
                let classes = (attr.count > 1 ? attr[1] as? [String] : nil) ?? []
                let pairs = (attr.count > 2 ? attr[2] as? [[String]] : nil) ?? []
                // The document's own comment spans would collide with the app's.
                if type == "Span", classes.contains("comment-start") || classes.contains("comment-end") { return [] }
                let position = pairs.first { $0.first == "data-pos" }?.last
                if pairs.contains(where: { $0.first == "wrapper" }) {
                    let inner = content[1]
                    guard type == "Span", let position, !containsPosition(inner) else {
                        if type == "Div" { block.append(position.flatMap(positions.range)) }
                        defer { if type == "Div" { block.removeLast() } }
                        return (rewrite(inner).first as? [Any]) ?? []
                    }
                    let index = pieces.count
                    pieces.append(inNote > 0 || isBlank(inner) ? nil : positions.range(position))
                    blocks.append(block.last ?? nil)
                    var result: [Any] = plan?.starts[index] ?? []
                    result += (rewrite(inner).first as? [Any]) ?? []
                    result += plan?.ends[index] ?? []
                    result += plan?.trailing[index] ?? []
                    return result
                }
                object["c"] = [cleaned(attr), rewrite(content[1]).first ?? []]
                return [object]
            case "Note": // Not localised: pandoc name
                inNote += 1
                defer { inNote -= 1 }
                object["c"] = rewrite(object["c"] ?? []).first
                return [object]
            default:
                if let content = object["c"] {
                    // A heading or a code block has its position in its attributes.
                    let position = ["Header", "CodeBlock", "Table", "Figure"].contains(type) ? self.position(in: content) : nil // Not localised: pandoc names
                    if let position { block.append(positions.range(position)) }
                    object["c"] = rewriteContent(content)
                    if position != nil { block.removeLast() }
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

        /// The `data-pos` of the attributes in an element's content.
        private func position(in content: Any) -> String? {
            guard let list = content as? [Any], let attr = list.first(where: { ($0 as? [Any]).map(isAttr) ?? false }) as? [Any],
                  let pairs = attr[2] as? [[String]] else { return nil }
            return pairs.first { $0.first == "data-pos" }?.last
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
            return list.allSatisfy { ["Space", "SoftBreak", "LineBreak"].contains(($0 as? [String: Any])?["t"] as? String ?? "") } // Not localised: pandoc names
        }
    }

    /// Converts pandoc's positions, `line:column-line:column`, to UTF-16
    /// offsets. Columns count code points, and a tab moves to the next
    /// multiple of 4. A position may have a file name before `@`, and
    /// several ranges separated by `;`.
    struct SourcePositions {
        private let starts: [Int]
        /// For each line, from `columnStarts`: the UTF-16 offset in the line
        /// of each column from 1, so a position costs no walk of its line.
        private let columns: [Int]
        private let columnStarts: [Int]
        private let lengths: [Int]

        init(_ text: String) {
            var starts: [Int] = [], columns: [Int] = [], columnStarts: [Int] = [], lengths: [Int] = []
            var offset = 0
            for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
                starts.append(offset)
                columnStarts.append(columns.count)
                var current = 1
                var utf16 = 0
                columns.append(0)
                for scalar in line.unicodeScalars {
                    let next = scalar == "\t" ? ((current - 1) / 4 + 1) * 4 + 1 : current + 1
                    utf16 += scalar.utf16.count
                    for _ in current..<next { columns.append(utf16) }
                    current = next
                }
                lengths.append(utf16)
                offset += utf16 + 1
            }
            self.starts = starts
            self.columns = columns
            self.columnStarts = columnStarts
            self.lengths = lengths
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
            guard line <= starts.count else { return starts.last.map { $0 + (lengths.last ?? 0) } }
            let first = columnStarts[line - 1]
            let count = (line < columnStarts.count ? columnStarts[line] : columns.count) - first
            let index = max(column, 1) - 1
            return starts[line - 1] + (index < count ? columns[first + index] : lengths[line - 1])
        }
    }
}
