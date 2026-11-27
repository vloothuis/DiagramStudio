import Foundation
import TextAnchor

/// A note that the writer adds to a passage of a Markdown document. The
/// text of the document does not change. See docs/comments-design.md.
package struct DocumentComment: Codable, Equatable, Identifiable, Sendable {
    package var id = UUID()
    package var created: Date
    package var modified: Date
    /// What the writer wrote.
    package var text: String
    /// The heading of the passage's section, for display only.
    package var heading: String
    /// Where the passage is; its quote is the passage's text.
    package var anchor: Anchor
    package var isResolved = false

    package init(text: String, heading: String, anchor: Anchor, date: Date = Date()) {
        self.text = text
        self.heading = heading
        self.anchor = anchor
        created = date
        modified = date
    }

    package var quote: String { anchor.quote }
}

/// The comments of one document, as stored.
package struct DocumentComments: Codable, Equatable, Sendable {
    package var version = 1
    package var comments: [DocumentComment] = []

    /// Limits, so a hostile file or a runaway script cannot make anchoring slow.
    package static let maxCount = 500
    package static let maxLength = 10_000

    package init(comments: [DocumentComment] = []) { self.comments = comments }

    /// This window's comments, with the comments that another window added
    /// to the file since. This window's own changes win, and comments that
    /// it deleted stay deleted.
    package func merged(withStored stored: DocumentComments?, deleted: Set<UUID>) -> DocumentComments {
        guard let stored else { return self }
        var result = self
        let own = Set(comments.map(\.id))
        result.comments += stored.comments.filter { !own.contains($0.id) && !deleted.contains($0.id) }
        result.comments = Array(result.comments.prefix(Self.maxCount))
        return result
    }
}

// MARK: Anchoring

package enum CommentAnchoring {
    /// The anchor of a range of `text`, in UTF-16 offsets.
    package static func anchor(text: String, range: NSRange) -> Anchor? {
        guard range.length > 0, NSMaxRange(range) <= (text as NSString).length else { return nil }
        return try? Anchor(document: text, utf16Range: range.location..<NSMaxRange(range))
    }

    /// The anchor of the first passage of `text` like `quote`, for a
    /// selection whose range the editor could not tell.
    package static func anchor(quote: String, text: String) -> Anchor? {
        ReviewAnchoring.anchor(quote: quote, in: nil, of: text)
    }

    /// Where each comment's passage is in `text`. A comment that is not in
    /// the result is outdated: its passage is gone. Comments do not keep to
    /// their section, so a renamed heading does not lose them.
    package static func locate(_ comments: [DocumentComment], in text: String) -> [UUID: NSRange] {
        guard !comments.isEmpty else { return [:] }
        let document = AnchorDocument(text)
        var result: [UUID: NSRange] = [:]
        for comment in comments {
            if let found = document.resolve(comment.anchor).utf16Range {
                result[comment.id] = NSRange(location: found.lowerBound, length: found.count)
            }
        }
        return result
    }

    /// The heading of the section that holds an offset, or empty.
    package static func heading(at offset: Int, in text: String) -> String {
        ReviewOutline(text).sections.last { $0.range.location <= offset && offset < NSMaxRange($0.range) }?.title ?? ""
    }
}

// MARK: Storage

/// Comments are kept in Application Support, not in the project folder:
/// they are personal notes, and a project folder is often in Git.
package enum CommentStore {
    package static var supportFolder: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Diagram Studio/Comments", isDirectory: true) // Not localised: file name
    }

    package static func file(for document: URL, folder: URL = supportFolder) -> URL {
        ReviewStore.supportFile(for: document, folder: folder)
    }

    package enum Loaded: Equatable {
        case missing
        case loaded(DocumentComments)
        /// The file is there but does not decode.
        case broken
    }

    package static func load(_ url: URL) -> Loaded {
        guard let data = try? Data(contentsOf: url) else { return .missing }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard var comments = try? decoder.decode(DocumentComments.self, from: data) else { return .broken }
        comments.comments = Array(comments.comments.prefix(DocumentComments.maxCount))
        return .loaded(comments)
    }

    /// Writes the comments, merged with what the file has now. A file that
    /// does not decode is kept next to it, with the extension `.broken`.
    /// No comments remove the file.
    @discardableResult
    package static func save(_ comments: DocumentComments, deleted: Set<UUID>, to url: URL) throws -> DocumentComments {
        let stored: DocumentComments?
        switch load(url) {
        case .loaded(let value): stored = value
        case .missing: stored = nil
        case .broken:
            stored = nil
            let backup = url.appendingPathExtension("broken")
            try? FileManager.default.removeItem(at: backup)
            try FileManager.default.copyItem(at: url, to: backup)
        }
        let merged = comments.merged(withStored: stored, deleted: deleted)
        if merged.comments.isEmpty {
            if FileManager.default.fileExists(atPath: url.path) { try FileManager.default.removeItem(at: url) }
            return merged
        }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try encoder.encode(merged).write(to: url, options: .atomic)
        return merged
    }
}

// MARK: Export

/// A comment as an export shows it: numbered in document order, with its
/// range in the Markdown that the export reads, or nil when its passage is
/// not there.
package struct ExportComment: Equatable, Sendable {
    package var number: Int
    package var range: NSRange?
    package var quote: String
    package var text: String
    package var date: Date

    package init(number: Int, range: NSRange?, quote: String, text: String, date: Date) {
        self.number = number
        self.range = range
        self.quote = quote
        self.text = text
        self.date = date
    }

    /// The open comments of `comments`, located in `markdown` and numbered
    /// in document order. Comments whose passage is gone come last.
    package static func prepare(_ comments: [DocumentComment], in markdown: String) -> [ExportComment] {
        let open = comments.filter { !$0.isResolved }
        let locations = CommentAnchoring.locate(open, in: markdown)
        let sorted = open.enumerated().sorted { a, b in
            switch (locations[a.element.id], locations[b.element.id]) {
            case let (x?, y?): return x.location != y.location ? x.location < y.location : a.offset < b.offset
            case (.some, nil): return true
            case (nil, .some): return false
            case (nil, nil): return a.offset < b.offset
            }
        }
        return sorted.enumerated().map { index, item in
            ExportComment(number: index + 1, range: locations[item.element.id], quote: item.element.quote,
                          text: item.element.text, date: item.element.modified)
        }
    }

    /// The comments with their ranges moved by `map`.
    package static func moved(_ comments: [ExportComment], by map: OffsetMap) -> [ExportComment] {
        comments.map { comment in
            var moved = comment
            moved.range = comment.range.map(map.range)
            return moved
        }
    }

    /// The comments as `document-html.js` takes them.
    package static func scriptValue(_ comments: [ExportComment]) -> [[String: Any]] {
        comments.compactMap { comment in
            comment.range.map { ["number": comment.number, "from": $0.location, "to": NSMaxRange($0)] }
        }
    }

    /// The list at the end of an HTML export.
    package static func htmlSection(_ comments: [ExportComment], title: String, notFound: String) -> String {
        guard !comments.isEmpty else { return "" }
        let items = comments.map { comment in
            let back = comment.range == nil ? "<span class=\"comment-missing\">\(DocumentHTML.escaped(notFound))</span>"
                : "<a href=\"#comment-ref-\(comment.number)\" class=\"comment-back\">↩</a>"
            let text = comment.text.split(separator: "\n", omittingEmptySubsequences: false).map { DocumentHTML.escaped(String($0)) }.joined(separator: "<br>")
            return "<li id=\"comment-\(comment.number)\"><blockquote>\(DocumentHTML.escaped(comment.quote))</blockquote><p>\(text) \(back)</p></li>"
        }
        return "<section class=\"comments\">\n<h2>\(DocumentHTML.escaped(title))</h2>\n<ol>\n\(items.joined(separator: "\n"))\n</ol>\n</section>"
    }
}

/// Moves UTF-16 offsets of a text into the text after some of its ranges
/// were replaced, as diagram blocks are replaced by images.
package struct OffsetMap: Equatable, Sendable {
    package struct Edit: Equatable, Sendable {
        /// The replaced range in the original text.
        package var range: NSRange
        /// The length of the replacement.
        package var length: Int

        package init(range: NSRange, length: Int) {
            self.range = range
            self.length = length
        }
    }

    /// In the order of the text, not overlapping.
    package var edits: [Edit]

    package init(edits: [Edit] = []) { self.edits = edits.sorted { $0.range.location < $1.range.location } }

    /// An offset in the new text. An offset inside a replaced range goes
    /// to the start of its replacement, or to its end for `end`.
    package func offset(_ offset: Int, end: Bool = false) -> Int {
        var shift = 0
        for edit in edits {
            if NSMaxRange(edit.range) <= offset {
                shift += edit.length - edit.range.length
            } else if edit.range.location < offset {
                return edit.range.location + shift + (end ? edit.length : 0)
            } else {
                break
            }
        }
        return offset + shift
    }

    package func range(_ range: NSRange) -> NSRange {
        let start = offset(range.location), end = max(start, offset(NSMaxRange(range), end: true))
        return NSRange(location: start, length: end - start)
    }
}
