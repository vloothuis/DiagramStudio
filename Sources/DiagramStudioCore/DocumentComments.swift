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
    /// The path of the document, so that the files of documents that are
    /// gone can be removed. Files of earlier versions do not have it.
    package var document: String?
    package var comments: [DocumentComment] = []

    /// Limits, so a hostile file or a runaway script cannot make anchoring,
    /// export or reading the file slow. Lengths count characters.
    package static let maxCount = 500
    /// The comment's own text.
    package static let maxLength = 10_000
    /// The selected text that a comment is about.
    package static let maxQuoteLength = 1_000
    /// The text around the quote and the headings. textanchor keeps about
    /// 50 bytes on each side; this leaves room for long headings.
    package static let maxContextLength = 1_000
    /// The size of a comments file: the limits above with JSON escapes.
    package static let maxFileSize = 32 * 1024 * 1024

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
        if result.document == nil { result.document = stored.document }
        return result
    }
}

extension DocumentComment {
    /// Whether every part of the comment is within the limits.
    package var isWithinLimits: Bool {
        let limit = DocumentComments.maxContextLength
        return text.count <= DocumentComments.maxLength && quote.count <= DocumentComments.maxQuoteLength
            && heading.count <= limit && anchor.prefix.count <= limit && anchor.suffix.count <= limit
            && anchor.headingContext.count <= limit && anchor.containingSentence.count <= limit
    }
}

// MARK: Anchoring

package enum CommentAnchoring {
    /// The longest time that `locate` spends in textanchor's own search,
    /// which can be slow on a large document with many similar passages.
    /// Comments that it has no time for are not found.
    package static let searchBudget: Duration = .seconds(2)
    /// textanchor is not asked about a quote that may occur more often
    /// than this: it scores every place.
    package static let maxCandidates = 100

    /// The anchor of a range of `text`, in UTF-16 offsets. Nil for an empty
    /// range and for a quote longer than `DocumentComments.maxQuoteLength`.
    package static func anchor(text: String, range: NSRange) -> Anchor? {
        guard range.location >= 0, range.length > 0, NSMaxRange(range) <= (text as NSString).length,
              (text as NSString).substring(with: range).count <= DocumentComments.maxQuoteLength,
              var anchor = try? Anchor(document: text, utf16Range: range.location..<NSMaxRange(range)) else { return nil }
        return trimmed(anchor: &anchor)
    }

    /// The anchor and range of the passage like `quote` in the paragraph
    /// of `text` around `near`, for a selection whose exact range the
    /// editor could not tell. The search does not leave the paragraph, so
    /// the same words elsewhere do not get the comment.
    package static func anchor(quote: String, near: NSRange, text: String) -> (anchor: Anchor, range: NSRange)? {
        guard quote.count <= DocumentComments.maxQuoteLength else { return nil }
        let scope = paragraph(around: near, in: text)
        guard scope.length > 0, let found = ReviewAnchoring.anchor(quote: quote, in: scope, headingContext: "", of: text),
              (text as NSString).substring(with: found.range).count <= DocumentComments.maxQuoteLength else { return nil }
        var anchor = found.anchor
        return (trimmed(anchor: &anchor), found.range)
    }

    /// The anchor without the sentence around the quote, which resolving
    /// does not use and which can be a whole paragraph, and with the
    /// heading cut to the limit.
    private static func trimmed(anchor: inout Anchor) -> Anchor {
        anchor.containingSentence = ""
        anchor.headingContext = String(anchor.headingContext.prefix(DocumentComments.maxContextLength))
        return anchor
    }

    /// The paragraph that holds `range`: the lines around it up to a blank
    /// line, or the start or end of the text.
    package static func paragraph(around range: NSRange, in text: String) -> NSRange {
        let ns = text as NSString
        guard range.location >= 0, NSMaxRange(range) <= ns.length, ns.length > 0 else { return NSRange(location: 0, length: 0) }
        let isBlank = { (line: NSRange) in ns.substring(with: line).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        var start = ns.lineRange(for: NSRange(location: min(range.location, ns.length - 1), length: 0))
        while start.location > 0 {
            let previous = ns.lineRange(for: NSRange(location: start.location - 1, length: 0))
            if isBlank(previous) { break }
            start = previous
        }
        var end = ns.lineRange(for: NSRange(location: max(NSMaxRange(range) - 1, range.location), length: 0))
        while NSMaxRange(end) < ns.length {
            let next = ns.lineRange(for: NSRange(location: NSMaxRange(end), length: 0))
            if isBlank(next) { break }
            end = next
        }
        return NSRange(location: start.location, length: NSMaxRange(end) - start.location)
    }

    /// Where each comment's passage is in `text`. A comment that is not in
    /// the result is outdated: its passage is gone. Comments do not keep to
    /// their section, so a renamed heading does not lose them.
    ///
    /// A passage whose stored context, the quote with the text around it,
    /// is in the text once is found by a plain search. Others go to
    /// textanchor, which also finds edited passages, as long as `budget`
    /// lasts and the quote does not occur more than `maxCandidates` times;
    /// otherwise the first place of the context is taken, if there is one.
    /// Stops early when the task is cancelled.
    package static func locate(_ comments: [DocumentComment], in text: String, budget: Duration = searchBudget) -> [UUID: NSRange] {
        guard !comments.isEmpty else { return [:] }
        let ns = text as NSString
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: budget)
        let contexts = comments.map { Array(($0.anchor.prefix + $0.anchor.quote + $0.anchor.suffix).utf16) }
        let places = ContextSearch.places(of: contexts, in: Array(text.utf16), limit: 2)
        var document: AnchorDocument?
        var result: [UUID: NSRange] = [:]
        for (index, comment) in comments.enumerated() {
            if Task.isCancelled { break }
            let anchor = comment.anchor
            let found = places[index].first.map {
                NSRange(location: $0 + (anchor.prefix as NSString).length, length: (anchor.quote as NSString).length)
            }
            if places[index].count == 1 {
                result[comment.id] = found
                continue
            }
            guard clock.now < deadline, mayOccur(anchor.quote, in: ns, atMost: maxCandidates) else {
                result[comment.id] = found
                continue
            }
            let prepared = document ?? AnchorDocument(text)
            document = prepared
            if let range = prepared.resolve(anchor).utf16Range {
                result[comment.id] = NSRange(location: range.lowerBound, length: range.count)
            } else {
                result[comment.id] = found
            }
        }
        return result
    }

    /// Whether `quote` can occur at most `limit` times in `text`. textanchor
    /// compares text with runs of white space made one space, so its matches
    /// are counted by the longest word of the quote, which each match holds
    /// as it is.
    static func mayOccur(_ quote: String, in text: NSString, atMost limit: Int) -> Bool {
        guard let word = quote.split(whereSeparator: { $0.isWhitespace }).max(by: { $0.utf16.count < $1.utf16.count }) else { return false }
        var count = 0
        var searched = NSRange(location: 0, length: text.length)
        while true {
            let found = text.range(of: String(word), options: .literal, range: searched)
            if found.location == NSNotFound { return true }
            count += 1
            if count > limit { return false }
            searched = NSRange(location: found.location + 1, length: text.length - found.location - 1)
        }
    }

    /// The heading of the section that holds an offset, or empty.
    package static func heading(at offset: Int, in text: String) -> String {
        let title = ReviewOutline(text).sections.last { $0.range.location <= offset && offset < NSMaxRange($0.range) }?.title ?? ""
        return String(title.prefix(DocumentComments.maxContextLength))
    }

    /// The 1-based line and column, in Unicode code points, of the start
    /// and of the last character of each range, as the editor's findings
    /// take them, in one pass over the text. A range that is empty, out of
    /// the text or not on scalar boundaries is left out.
    package static func lineColumns(of ranges: [UUID: NSRange], in text: String) -> [UUID: LineColumns] {
        var starts = Set<Int>(), ends = Set<Int>()
        for range in ranges.values where range.length > 0 {
            starts.insert(range.location)
            ends.insert(NSMaxRange(range))
        }
        var atStart: [Int: (Int, Int)] = [:], atEnd: [Int: (Int, Int)] = [:]
        var offset = 0, line = 1, column = 1
        for scalar in text.unicodeScalars {
            let length = scalar.utf16.count
            if starts.contains(offset) { atStart[offset] = (line, column) }
            if ends.contains(offset + length) { atEnd[offset + length] = (line, column) }
            offset += length
            if scalar == "\n" { line += 1; column = 1 } else { column += 1 }
        }
        var result: [UUID: LineColumns] = [:]
        for (id, range) in ranges where range.length > 0 {
            guard let start = atStart[range.location], let end = atEnd[NSMaxRange(range)] else { continue }
            result[id] = LineColumns(line: start.0, column: start.1, endLine: end.0, endColumn: end.1)
        }
        return result
    }

    package struct LineColumns: Equatable, Sendable {
        package var line: Int
        package var column: Int
        package var endLine: Int
        package var endColumn: Int
    }
}

/// Finds where each of many texts occurs in one long text, in one pass.
/// Each text has a key: the window of `keyLength` UTF-16 units in it with
/// the most different units, so a run such as "xxxx" is not a key. At each
/// offset of the long text, the hash of the window there picks the texts
/// whose key it is, and a hash of the whole text checks each of them. The
/// hashes come from hashes of the long text's prefixes, so a check costs
/// the same for any length. They are modulo the prime 2^61 - 1 with a
/// random base, so a crafted document cannot make them collide. Every
/// match is compared in full.
enum ContextSearch {
    static let keyLength = 16
    private static let prime: UInt64 = (1 << 61) - 1

    /// Up to `limit` start offsets of each of `patterns` in `text`, in
    /// order. After `checkLimit` checks, as for many patterns whose keys
    /// are everywhere in a repetitive text, the search stops, so a pattern
    /// may get fewer places than it has.
    static func places(of patterns: [[UInt16]], in text: [UInt16], limit: Int, checkLimit: Int = 5_000_000) -> [[Int]] {
        var result = [[Int]](repeating: [], count: patterns.count)
        let base = UInt64.random(in: 1_000...(prime - 1))
        let longest = patterns.map(\.count).max() ?? 0
        var powers = [UInt64](repeating: 1, count: longest + 1)
        for index in powers.indices.dropFirst() { powers[index] = multiply(powers[index - 1], base) }
        func hash<C: Collection>(_ units: C) -> UInt64 where C.Element == UInt16 {
            units.reduce(0) { add(multiply($0, base), UInt64($1)) }
        }
        // By the length of the key, which is shorter only for short
        // patterns, then by the key's hash: each pattern and its key's offset.
        var keyed: [Int: [UInt64: [(pattern: Int, offset: Int)]]] = [:]
        var wholes = [UInt64](repeating: 0, count: patterns.count)
        for (index, pattern) in patterns.enumerated() where !pattern.isEmpty && pattern.count <= text.count {
            let length = min(keyLength, pattern.count)
            let offset = stride(from: 0, through: pattern.count - length, by: 8).max { a, b in
                Set(pattern[a..<(a + length)]).count < Set(pattern[b..<(b + length)]).count
            } ?? 0
            wholes[index] = hash(pattern)
            keyed[length, default: [:]][hash(pattern[offset..<(offset + length)]), default: []].append((index, offset))
        }
        guard !keyed.isEmpty else { return result }
        // prefixes[i] is the hash of text[0..<i].
        var prefixes = [UInt64](repeating: 0, count: text.count + 1)
        for (index, unit) in text.enumerated() { prefixes[index + 1] = add(multiply(prefixes[index], base), UInt64(unit)) }
        func hash(at start: Int, length: Int) -> UInt64 {
            let shifted = multiply(prefixes[start], powers[length])
            let end = prefixes[start + length]
            return end >= shifted ? end - shifted : end + prime - shifted
        }
        var checks = 0
        for (length, var keys) in keyed.sorted(by: { $0.key > $1.key }) {
            for position in 0...(text.count - length) where checks < checkLimit {
                let key = hash(at: position, length: length)
                guard let waiting = keys[key] else { continue }
                var finished = false
                for (index, offset) in waiting {
                    checks += 1
                    let pattern = patterns[index], start = position - offset
                    guard start >= 0, start + pattern.count <= text.count, hash(at: start, length: pattern.count) == wholes[index],
                          text[start..<(start + pattern.count)].elementsEqual(pattern) else { continue }
                    result[index].append(start)
                    if result[index].count >= limit { finished = true }
                }
                if finished {
                    let rest = waiting.filter { result[$0.pattern].count < limit }
                    keys[key] = rest.isEmpty ? nil : rest
                    if keys.isEmpty { break }
                }
            }
        }
        return result
    }

    private static func add(_ a: UInt64, _ b: UInt64) -> UInt64 {
        let sum = a + b
        return sum >= prime ? sum - prime : sum
    }

    /// a * b modulo 2^61 - 1, for a and b below it.
    private static func multiply(_ a: UInt64, _ b: UInt64) -> UInt64 {
        let (high, low) = a.multipliedFullWidth(by: b)
        let sum = (low & prime) + ((low >> 61) | (high << 3))
        let folded = (sum & prime) + (sum >> 61)
        return folded >= prime ? folded - prime : folded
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

    /// How long a comments file is kept when the app cannot tell whether
    /// its document is still there. Opening the document resets it.
    package static let retention: TimeInterval = 180 * 24 * 60 * 60

    package static func file(for document: URL, folder: URL = supportFolder) -> URL {
        ReviewStore.supportFile(for: document, folder: folder)
    }

    package enum Loaded: Equatable {
        case missing
        /// The comments, and how many were left out because they were over
        /// the limits.
        case loaded(DocumentComments, dropped: Int)
        /// The file is there but is too large or does not decode.
        case broken
    }

    package static func load(_ url: URL) -> Loaded {
        guard FileManager.default.fileExists(atPath: url.path) else { return .missing }
        // attributesOfItem does not follow a symbolic link; accept only a
        // regular file, so the size checked is the size read.
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
              attributes[.type] as? FileAttributeType == .typeRegular,
              let size = attributes[.size] as? Int,
              size <= DocumentComments.maxFileSize else { return .broken }
        guard let data = try? Data(contentsOf: url) else { return .missing }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard var comments = try? decoder.decode(DocumentComments.self, from: data) else { return .broken }
        let kept = comments.comments.filter(\.isWithinLimits).prefix(DocumentComments.maxCount)
        let dropped = comments.comments.count - kept.count
        comments.comments = Array(kept)
        return .loaded(comments, dropped: dropped)
    }

    /// Writes the comments, merged with what the file has now. A file that
    /// does not decode, or that had comments over the limits, is kept next
    /// to it with the extension `.broken`. No comments remove the file.
    /// `document` is recorded, so `removeOrphans` can tell when it is gone.
    @discardableResult
    package static func save(_ comments: DocumentComments, deleted: Set<UUID>, to url: URL, document: URL? = nil) throws -> DocumentComments {
        let stored: DocumentComments?
        switch load(url) {
        case .loaded(let value, let dropped):
            stored = value
            if dropped > 0 { try keepBroken(url) }
        case .missing: stored = nil
        case .broken:
            stored = nil
            try keepBroken(url)
        }
        var merged = comments.merged(withStored: stored, deleted: deleted)
        if let document { merged.document = document.standardizedFileURL.path }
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

    private static func keepBroken(_ url: URL) throws {
        let backup = url.appendingPathExtension("broken")
        try? FileManager.default.removeItem(at: backup)
        try FileManager.default.copyItem(at: url, to: backup)
    }

    /// Marks a comments file as used now, for `retention`.
    package static func touch(_ url: URL, now: Date = Date()) {
        try? FileManager.default.setAttributes([.modificationDate: now], ofItemAtPath: url.path)
    }

    /// Removes the comments files whose document is gone, and the files
    /// that were not used for `retention` when the app cannot tell. A
    /// document is gone when its folder is there but the document is not.
    /// When the folder is not there either, as for a disk that is not
    /// connected, or when the file does not name its document, only the
    /// retention applies. Returns the removed files. Runs at launch, off
    /// the main thread.
    @discardableResult
    package static func removeOrphans(in folder: URL = supportFolder, now: Date = Date()) -> [URL] {
        let manager = FileManager.default
        guard let files = try? manager.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey, .isRegularFileKey],
                                                           options: [.skipsHiddenFiles]) else { return [] }
        var removed: [URL] = []
        for file in files where ["json", "broken"].contains(file.pathExtension) {
            guard let values = try? file.resourceValues(forKeys: [.contentModificationDateKey, .isRegularFileKey]),
                  values.isRegularFile == true else { continue }
            let expired = (values.contentModificationDate ?? .distantPast) < now.addingTimeInterval(-retention)
            var gone = false
            if file.pathExtension == "json", case .loaded(let stored, _) = load(file), let path = stored.document {
                let document = URL(fileURLWithPath: path)
                // A file that names another document's path is not trusted.
                if Self.file(for: document, folder: folder).lastPathComponent == file.lastPathComponent {
                    var isFolder: ObjCBool = false
                    let folderThere = manager.fileExists(atPath: document.deletingLastPathComponent().path, isDirectory: &isFolder) && isFolder.boolValue
                    if manager.fileExists(atPath: document.path) { continue }
                    gone = folderThere
                }
            }
            if gone || expired, (try? manager.removeItem(at: file)) != nil { removed.append(file) }
        }
        return removed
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
