import CryptoKit
import Foundation
import TextAnchor

/// The review of one document: its rounds and the reviewers' comments.
/// It is stored as JSON next to the document or in Application Support;
/// see `ReviewStore` and docs/review-design.md.
package struct Review: Codable, Equatable, Sendable {
    package var version = 1
    /// The hash of each reviewer's file at its last round, by name.
    package var reviewers: [String: String] = [:]
    package var rounds: [ReviewRound] = []
    package var comments: [ReviewComment] = []

    package init() {}

    /// The verdict of each reviewer in its last round, in the order of
    /// that round.
    package var latestVerdicts: [ReviewVerdict] {
        var seen = Set<String>()
        var result: [ReviewVerdict] = []
        for round in rounds.reversed() {
            for verdict in round.verdicts where !seen.contains(verdict.reviewer) {
                seen.insert(verdict.reviewer)
                result.append(verdict)
            }
        }
        return result.sorted { $0.reviewer.localizedStandardCompare($1.reviewer) == .orderedAscending }
    }

    /// Follows the writer's edits. An open comment whose quoted text was
    /// edited becomes addressed. A comment that an edit addressed opens
    /// again when its text is as the reviewer read it, as after Undo.
    /// `edited` has the comments of `located` whose quoted text changed;
    /// see `ReviewAnchoring.edited`. Returns whether a comment changed.
    package mutating func followEdits(edited: Set<UUID>, located: Set<UUID>) -> Bool {
        var changed = false
        for index in comments.indices where located.contains(comments[index].id) {
            let before = comments[index]
            if edited.contains(before.id) {
                if before.status == .open, before.edit == nil {
                    comments[index].status = .addressed
                    comments[index].edit = .addressed
                }
            } else if before.edit == .addressed, before.status == .addressed {
                comments[index].status = .open
                comments[index].edit = nil
            } else if before.edit != nil {
                comments[index].edit = nil
            }
            changed = changed || comments[index] != before
        }
        return changed
    }

    /// Follows Undo and Redo of accepted suggestions; see
    /// `AcceptedSuggestions`. A comment of `undone` opens again, and an
    /// open comment of `redone` becomes addressed. An accepted comment has
    /// no edit mark, as one that the writer marked, so later edits leave
    /// it alone: a suggestion that keeps its quote, or whose text the
    /// writer changes after accepting, is not offered again. Returns
    /// whether a comment changed.
    package mutating func followAccepts(undone: Set<UUID>, redone: Set<UUID>) -> Bool {
        var changed = false
        for index in comments.indices where comments[index].suggestion != nil {
            let before = comments[index]
            if undone.contains(before.id), before.status == .addressed {
                comments[index].status = .open
                comments[index].edit = nil
            } else if redone.contains(before.id), before.status == .open {
                comments[index].status = .addressed
                comments[index].edit = nil
            }
            changed = changed || comments[index] != before
        }
        return changed
    }

    /// Adds the comments of one round. A full review raises a reviewer's
    /// earlier comments again when they still apply, in other words. Such
    /// a repeat does not become a second comment: the earlier comment
    /// takes its text, location and status, and keeps its id and round.
    /// A repeat of a dismissed comment is dropped. Resolved and withdrawn
    /// comments are finished, so a comment like them is a new one.
    package mutating func add(_ new: [ReviewComment]) {
        // An earlier comment takes one repeat per round at most, so two
        // comments about the same quote stay two.
        var taken = Set<UUID>()
        for comment in new {
            var best: (index: Int, similarity: Double)?
            for index in comments.indices where !taken.contains(comments[index].id) {
                guard let similarity = comment.similarity(asRepeatOf: comments[index]), similarity > best?.similarity ?? -1 else { continue }
                best = (index, similarity)
            }
            guard let index = best?.index else {
                comments.append(comment)
                continue
            }
            let earlier = comments[index]
            taken.insert(earlier.id)
            guard earlier.status != .dismissed else { continue }
            var merged = comment
            merged.id = earlier.id
            merged.round = earlier.round
            if merged.suggestion == nil, merged.quote == earlier.quote { merged.suggestion = earlier.suggestion }
            comments[index] = merged
        }
    }

    /// Merges the repeats that a stored review has from before `add`
    /// merged them. Returns whether a comment went away.
    package mutating func mergeRepeats() -> Bool {
        let all = comments
        comments = []
        for round in Set(all.map(\.round)).sorted() { add(all.filter { $0.round == round }) }
        guard comments.count != all.count else {
            comments = all
            return false
        }
        return true
    }

    /// Whether every reviewer says the document is ready and no comment is
    /// open.
    package var isDone: Bool {
        !rounds.isEmpty && latestVerdicts.allSatisfy { $0.verdict == .ready } && !comments.contains { $0.status == .open }
    }
}

package struct ReviewRound: Codable, Equatable, Sendable {
    package enum Kind: String, Codable, Sendable { case full, again }

    package var number: Int
    package var date: Date
    package var kind: Kind
    package var provider: String
    package var model: String
    package var verdicts: [ReviewVerdict]

    package init(number: Int, date: Date, kind: Kind, provider: String, model: String, verdicts: [ReviewVerdict] = []) {
        self.number = number
        self.date = date
        self.kind = kind
        self.provider = provider
        self.model = model
        self.verdicts = verdicts
    }
}

package struct ReviewVerdict: Codable, Equatable, Sendable {
    package enum Verdict: String, Codable, Sendable {
        case ready, changes, notReady = "not-ready"
    }

    package var reviewer: String
    package var verdict: Verdict
    package var summary: String
    package var points: [String]

    package init(reviewer: String, verdict: Verdict, summary: String, points: [String] = []) {
        self.reviewer = reviewer
        self.verdict = verdict
        self.summary = summary
        self.points = points
    }
}

package struct ReviewComment: Codable, Equatable, Identifiable, Sendable {
    package enum Severity: String, Codable, CaseIterable, Sendable { case major, minor, note }

    package enum Status: String, Codable, CaseIterable, Sendable {
        /// Waits for the writer.
        case open
        /// The writer changed the text.
        case addressed
        /// The writer decided not to change it, with an optional reason.
        case dismissed
        /// The reviewer agrees that it is fixed.
        case resolved
        /// The reviewer took it back.
        case withdrawn

        /// Whether the next round sends it to the reviewer.
        package var isActive: Bool { self == .open || self == .addressed || self == .dismissed }
    }

    package var id = UUID()
    package var round: Int
    package var reviewer: String
    /// The section's heading text, or empty for the whole document.
    package var heading: String
    package var kind: String
    package var severity: Severity
    package var message: String
    package var question: String?
    /// The headings of related sections.
    package var related: [String]
    /// The words that the reviewer quoted, as it quoted them.
    package var quote: String?
    /// Where the quote is, or nil when it has no quote or was not found.
    package var anchor: Anchor?
    /// Text that the reviewer suggests in place of the quote, for a small
    /// edit. Only comments with a quote that was found have one.
    package var suggestion: String?
    package var status = Status.open
    /// The writer's reason to dismiss, or the reviewer's to keep it open.
    package var reason: String?
    /// What an edit of the quoted text did to the comment, or nil when
    /// its status does not come from an edit.
    package var edit: EditMark?

    package enum EditMark: String, Codable, Sendable {
        /// The writer edited the quoted text, which made the comment
        /// addressed. It opens again when the text is as it was.
        case addressed
        /// The quoted text is edited, but the writer or the reviewer keeps
        /// the comment open. Edits do not mark it as addressed again.
        case kept
    }

    package init(round: Int, reviewer: String, heading: String, kind: String, severity: Severity, message: String,
                 question: String? = nil, related: [String] = [], quote: String? = nil, anchor: Anchor? = nil) {
        self.round = round
        self.reviewer = reviewer
        self.heading = heading
        self.kind = kind
        self.severity = severity
        self.message = message
        self.question = question
        self.related = related
        self.quote = quote
        self.anchor = anchor
    }

    /// A quote that the reviewer gave but that is not in its section.
    package var quoteNotFound: Bool { quote != nil && anchor == nil }

    /// How much the message is like that of `earlier`, from 0 to 1, when
    /// this comment repeats it; nil when it does not. A repeat comes from
    /// the same reviewer in a later round, about the same section, while
    /// the earlier comment is active. With quotes, both must be about the
    /// same passage. Without quotes, only the messages tell, so they must
    /// be more alike. A reviewer words a repeat anew, so the messages are
    /// compared by the words that they share.
    package func similarity(asRepeatOf earlier: ReviewComment) -> Double? {
        guard earlier.round < round, earlier.status.isActive, earlier.reviewer == reviewer,
              earlier.heading.caseInsensitiveCompare(heading) == .orderedSame else { return nil }
        let own = Set(Self.words(message).filter { $0.count > 2 })
        let other = Set(Self.words(earlier.message).filter { $0.count > 2 })
        let union = own.union(other).count
        let similarity = union == 0 ? 1 : Double(own.intersection(other).count) / Double(union)
        switch (quote, earlier.quote) {
        case (let quote?, let earlierQuote?):
            return Self.samePassage(quote, earlierQuote) && similarity >= 0.2 ? similarity : nil
        case (nil, nil):
            return similarity >= 0.4 ? similarity : nil
        default:
            return nil
        }
    }

    private static func words(_ text: String) -> [String] {
        text.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init)
    }

    /// Whether two quotes have the same words, or share four words in a
    /// row, as when the reviewer quotes a little more or less of a sentence.
    private static func samePassage(_ a: String, _ b: String) -> Bool {
        let a = words(a), b = words(b)
        let count = min(4, a.count, b.count)
        guard count > 0 else { return false }
        let runs = Set((0...(a.count - count)).map { Array(a[$0..<($0 + count)]) })
        return (0...(b.count - count)).contains { runs.contains(Array(b[$0..<($0 + count)])) }
    }
}

// MARK: Sections

/// The headings of a Markdown text, numbered from 1 as a request sends
/// them, with the range of each section in UTF-16 offsets.
package struct ReviewOutline: Equatable, Sendable {
    package struct Section: Equatable, Sendable {
        package var number: Int
        package var level: Int
        package var title: String
        /// The heading's lines.
        package var heading: NSRange
        /// From the heading to the next heading of the same or a higher level.
        package var range: NSRange
        /// What the editor's `revealOutlineItem` takes.
        package var target: MarkdownOutlineTarget
    }

    package var sections: [Section]
    package var length: Int

    package init(_ text: String) {
        let headings = MarkdownOutlineParser().parse(text).filter { $0.kind == .heading }
        let length = (text as NSString).length
        sections = headings.enumerated().map { offset, item in
            let end = headings[(offset + 1)...].first { $0.level <= item.level }?.range.location ?? length
            return Section(number: offset + 1, level: item.level, title: item.title, heading: item.range,
                           range: NSRange(location: item.range.location, length: end - item.range.location), target: item.target)
        }
        self.length = length
    }

    package func section(number: Int) -> Section? { sections.first { $0.number == number } }

    /// The first section with a heading text, ignoring case.
    package func section(titled title: String) -> Section? {
        sections.first { $0.title == title } ?? sections.first { $0.title.caseInsensitiveCompare(title) == .orderedSame }
    }

    /// The outline as a request sends it: one numbered line per heading,
    /// indented by level.
    package var listing: String {
        sections.map { String(repeating: "  ", count: max($0.level - 1, 0)) + "\($0.number). \($0.title)" }.joined(separator: "\n") // Not localised: prompt text
    }
}

// MARK: Accepted suggestions

/// The suggestions that the writer accepted while the document is open,
/// with the text before and after each accept. The text tells Undo and
/// Redo of an accept apart from other edits: after Undo the document is
/// as it was before the accept. The words at a comment's quote cannot
/// tell, because a suggestion may keep its quote and add to it.
package struct AcceptedSuggestions: Sendable {
    private struct Record: Sendable {
        var before: Int
        var after: Int
    }

    private var records: [UUID: Record] = [:]

    package init() {}

    /// A text's words, so other white space is the same text.
    private static func fingerprint(_ text: String) -> Int {
        var hasher = Hasher()
        for word in text.split(whereSeparator: \.isWhitespace) { hasher.combine(word) }
        return hasher.finalize()
    }

    /// Records one accept of the suggestions of `ids`, which changed the
    /// document from `before` to `after`.
    package mutating func record(_ ids: [UUID], before: String, after: String) {
        let record = Record(before: Self.fingerprint(before), after: Self.fingerprint(after))
        guard record.before != record.after else { return }
        for id in ids { records[id] = record }
    }

    /// Forgets a comment, such as one whose status the writer set.
    package mutating func forget(_ id: UUID) {
        records[id] = nil
    }

    /// The comments whose accept `text` shows as undone, and as done again.
    package func changes(in text: String) -> (undone: Set<UUID>, redone: Set<UUID>) {
        guard !records.isEmpty else { return ([], []) }
        let now = Self.fingerprint(text)
        return (Set(records.filter { $0.value.before == now }.keys), Set(records.filter { $0.value.after == now }.keys))
    }
}

// MARK: Anchoring

/// Ties reviewers' comments to the text with swift-textanchor.
package enum ReviewAnchoring {
    /// Finds a quote in a section. The match must lie in the section, so
    /// the search runs over its text only. Returns the anchor for the
    /// whole text, or nil when the section does not have the quote.
    package static func anchor(quote: String, in section: ReviewOutline.Section?, of text: String) -> Anchor? {
        let scope = section?.range ?? NSRange(location: 0, length: (text as NSString).length)
        return anchor(quote: quote, in: scope, headingContext: section?.title ?? "", of: text)?.anchor
    }

    /// Finds a quote in a range of the text, and searches that range only.
    /// Returns the anchor for the whole text and the range it found.
    package static func anchor(quote: String, in scope: NSRange, headingContext: String, of text: String) -> (anchor: Anchor, range: NSRange)? {
        let quote = quote.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !quote.isEmpty, NSMaxRange(scope) <= (text as NSString).length else { return nil }
        let part = (text as NSString).substring(with: scope)
        let result = Anchor(quote: quote, headingContext: headingContext).resolve(in: part)
        guard let found = result.utf16Range else { return nil }
        let range = NSRange(location: scope.location + found.lowerBound, length: found.count)
        guard let anchor = try? Anchor(document: text, utf16Range: range.location..<NSMaxRange(range)) else { return nil }
        return (anchor, range)
    }

    /// Where a comment is now.
    package enum Location: Equatable, Sendable {
        /// Its quote, in UTF-16 offsets.
        case text(NSRange)
        /// Its section's heading: a comment without a quote, or one whose
        /// quote was not found.
        case heading(NSRange)
        /// The text that its anchor pointed to is gone; the heading, when
        /// the section is still there.
        case outdated(NSRange?)
        /// The whole document, or a section that is gone.
        case document
    }

    /// Resolves every comment's location in `text`, preparing the text once.
    package static func locate(_ comments: [ReviewComment], in text: String) -> [UUID: Location] {
        let outline = ReviewOutline(text)
        let document = comments.contains { $0.anchor != nil } ? AnchorDocument(text) : nil
        var result: [UUID: Location] = [:]
        for comment in comments {
            let section = comment.heading.isEmpty ? nil : outline.section(titled: comment.heading)
            let heading = section?.heading
            if let anchor = comment.anchor, let document {
                let found = document.resolve(anchor).utf16Range.map { NSRange(location: $0.lowerBound, length: $0.count) }
                // The same words elsewhere are not the passage that the
                // comment is about: it must stay in its section.
                if let found, comment.heading.isEmpty || section.map({ NSIntersectionRange($0.range, found) == found }) == true {
                    result[comment.id] = .text(found)
                } else {
                    result[comment.id] = .outdated(heading)
                }
            } else {
                result[comment.id] = heading.map(Location.heading) ?? .document
            }
        }
        return result
    }

    /// The comments whose quoted text is not as the reviewer read it: the
    /// words at the anchor changed, or the anchor is outdated. Other white
    /// space, as after rewrapping a paragraph, is not a change. Comments
    /// without an anchor are never in the result, because no passage
    /// tells whether an edit was about them.
    package static func edited(_ comments: [ReviewComment], locations: [UUID: Location], in text: String) -> Set<UUID> {
        func words(_ text: String) -> [Substring] { text.split(whereSeparator: \.isWhitespace) }
        var result = Set<UUID>()
        for comment in comments {
            guard let anchor = comment.anchor else { continue }
            switch locations[comment.id] {
            case .text(let range):
                guard NSMaxRange(range) <= (text as NSString).length else { continue }
                if words((text as NSString).substring(with: range)) != words(anchor.quote) { result.insert(comment.id) }
            case .outdated:
                result.insert(comment.id)
            case .heading, .document, nil:
                break
            }
        }
        return result
    }

    /// Comments about the same text, from more than one reviewer: comments
    /// whose ranges overlap, or that are about the same section without a
    /// quote. Each group keeps the order of `comments`; groups are in the
    /// order of their first comment.
    package static func threads(_ comments: [ReviewComment], locations: [UUID: Location]) -> [[ReviewComment]] {
        var groups: [[ReviewComment]] = []
        var ranges: [NSRange?] = []
        var keys: [String?] = []
        for comment in comments {
            var range: NSRange?
            var key: String?
            switch locations[comment.id] {
            case .text(let r): range = r
            case .heading, .document, nil: key = comment.heading.lowercased()
            case .outdated: key = nil
            }
            let match = groups.indices.first { index in
                if let range, let other = ranges[index] {
                    return NSIntersectionRange(range, other).length > 0 || range == other
                }
                if let key, let other = keys[index] { return key == other }
                return false
            }
            if let match {
                groups[match].append(comment)
                if let range, let other = ranges[match] { ranges[match] = NSUnionRange(range, other) }
            } else {
                groups.append([comment])
                ranges.append(range)
                keys.append(key)
            }
        }
        return groups
    }

    /// The 1-based line and column, in Unicode code points, of a UTF-16
    /// offset, and of the last character of a range, as the editor's
    /// findings take them.
    package static func lineColumns(of range: NSRange, in text: String) -> (line: Int, column: Int, endLine: Int, endColumn: Int)? {
        let utf16 = text.utf16
        guard range.length > 0, NSMaxRange(range) <= utf16.count,
              let start = utf16.index(utf16.startIndex, offsetBy: range.location, limitedBy: utf16.endIndex),
              let end = utf16.index(start, offsetBy: range.length, limitedBy: utf16.endIndex),
              let startScalar = start.samePosition(in: text.unicodeScalars),
              let endScalar = end.samePosition(in: text.unicodeScalars) else { return nil }
        let scalars = text.unicodeScalars
        let last = scalars.index(before: endScalar)
        func position(_ index: String.UnicodeScalarView.Index) -> (Int, Int) {
            var line = 1
            var lineStart = scalars.startIndex
            var cursor = scalars.startIndex
            while cursor < index {
                if scalars[cursor] == "\n" {
                    line += 1
                    lineStart = scalars.index(after: cursor)
                }
                cursor = scalars.index(after: cursor)
            }
            return (line, scalars.distance(from: lineStart, to: index) + 1)
        }
        let (line, column) = position(startScalar)
        let (endLine, endColumn) = position(last)
        return (line, column, endLine, endColumn)
    }
}

// MARK: Answers

/// Reads a reviewer's JSON answer. See `review.md` and `review-again.md`.
package enum ReviewAnswer {
    package struct Update: Equatable, Sendable {
        package var comment: Int
        package var status: ReviewComment.Status
        package var reason: String?

        package init(comment: Int, status: ReviewComment.Status, reason: String?) {
            self.comment = comment
            self.status = status
            self.reason = reason
        }
    }

    package struct Result: Equatable, Sendable {
        package var verdict: ReviewVerdict
        package var comments: [ReviewComment]
        package var updates: [Update]
    }

    /// The verdict, comments and updates of an answer, or nil when it has
    /// no verdict. Comments with a heading that the outline does not have
    /// are dropped; quotes are anchored in their section.
    package static func read(_ object: [String: Any], reviewer: String, round: Int, outline: ReviewOutline, text: String,
                             commentLimit: Int = 40) -> Result? {
        guard let verdictText = object["verdict"] as? String,
              let verdict = ReviewVerdict.Verdict(rawValue: verdictText.lowercased().replacingOccurrences(of: " ", with: "-")) else { return nil }
        let summary = (object["summary"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let points = (object["points"] as? [Any] ?? []).compactMap { ($0 as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }.prefix(3)
        var comments: [ReviewComment] = []
        for item in (object["comments"] as? [[String: Any]] ?? []).prefix(commentLimit) {
            guard let message = clean(item["message"]) else { continue }
            let number = int(item["heading"])
            let section = number.flatMap(outline.section(number:))
            if let number, number != 0, section == nil { continue }
            let related = (item["related"] as? [Any] ?? []).compactMap { int($0).flatMap(outline.section(number:))?.title }
            let quote = clean(item["quote"])
            var comment = ReviewComment(round: round, reviewer: reviewer, heading: section?.title ?? "",
                                        kind: clean(item["kind"])?.lowercased() ?? "note",
                                        severity: clean(item["severity"]).flatMap { ReviewComment.Severity(rawValue: $0.lowercased()) } ?? .minor,
                                        message: message, question: clean(item["question"]), related: related, quote: quote)
            if let quote { comment.anchor = ReviewAnchoring.anchor(quote: quote, in: section, of: text) }
            if comment.anchor != nil, let suggestion = clean(item["suggestion"]), suggestion != quote { comment.suggestion = suggestion }
            comments.append(comment)
        }
        let updates = (object["updates"] as? [[String: Any]] ?? []).compactMap { item -> Update? in
            guard let number = int(item["comment"]), let status = clean(item["status"]) else { return nil }
            let value: ReviewComment.Status? = switch status.lowercased() {
            case "resolved": .resolved
            case "withdrawn": .withdrawn
            case "still-open", "open", "still open": .open // Not localised: prompt text
            default: nil
            }
            return value.map { Update(comment: number, status: $0, reason: clean(item["reason"])) }
        }
        return Result(verdict: ReviewVerdict(reviewer: reviewer, verdict: verdict, summary: summary, points: Array(points)),
                      comments: comments, updates: updates)
    }

    /// The edits of a Suggest Fix answer, as comments that carry them: each
    /// has the message of `comment` and a suggestion for its quote. Edits
    /// whose quote is not in the text, or that change nothing, are dropped.
    package static func fixes(_ object: [String: Any], for comment: ReviewComment, outline: ReviewOutline, text: String,
                              limit: Int = 12) -> [ReviewComment] {
        var result: [ReviewComment] = []
        for item in (object["edits"] as? [[String: Any]] ?? []).prefix(limit) {
            guard let quote = clean(item["quote"]), let suggestion = (item["suggestion"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                  suggestion != quote else { continue }
            let section = int(item["heading"]).flatMap(outline.section(number:))
            // A wrong section number must not lose the edit.
            guard let anchor = ReviewAnchoring.anchor(quote: quote, in: section, of: text)
                    ?? (section == nil ? nil : ReviewAnchoring.anchor(quote: quote, in: nil, of: text)) else { continue }
            var fix = ReviewComment(round: comment.round, reviewer: comment.reviewer, heading: section?.title ?? "", kind: comment.kind,
                                    severity: comment.severity, message: comment.message, quote: quote, anchor: anchor)
            fix.suggestion = suggestion
            result.append(fix)
        }
        return result
    }

    /// The note of a Suggest Fix answer: why no edit can fix the comment.
    package static func fixNote(_ object: [String: Any]) -> String? { clean(object["note"]) }

    private static func clean(_ value: Any?) -> String? {
        guard let text = (value as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return nil }
        return text
    }

    private static func int(_ value: Any?) -> Int? {
        if let number = value as? Int { return number }
        if let number = value as? Double { return Int(number) }
        if let text = value as? String { return Int(text.trimmingCharacters(in: .whitespaces)) }
        return nil
    }
}

// MARK: Requests

/// The parts of a review request that come from the document and the
/// reviewer. The prompt files `review.md` and `review-again.md` hold the rest.
package enum ReviewRequestText {
    /// The text that a review sends: the document without its front matter.
    package static func body(of text: String) -> String {
        MarkdownFrontMatter.body(of: text)
    }

    /// The reviewer's part of the instructions.
    package static func reviewer(_ reviewer: Reviewer) -> String {
        var lines = ["Your name: \(reviewer.name)"] // Not localised: prompt text
        if !reviewer.audience.isEmpty { lines.append("The reader: \(reviewer.audience)") } // Not localised: prompt text
        if !reviewer.goal.isEmpty { lines.append("What the reader must be able to do after reading: \(reviewer.goal)") } // Not localised: prompt text
        let strictness = switch reviewer.strictness { // Not localised: prompt text
        case .gentle: "Strictness: gentle. Leave out small problems; report only what a reader would trip over."
        case .normal: "Strictness: normal. Report problems that a careful editor would raise." // Not localised: prompt text
        case .strict: "Strictness: strict. Report every problem that matters for the reader and the goal, small ones too." // Not localised: prompt text
        }
        lines.append(strictness)
        if !reviewer.focus.isEmpty { lines.append("Look for:\n\(reviewer.focus)") } // Not localised: prompt text
        if !reviewer.reference.isEmpty { lines.append("Reference text that you may use:\n<reference>\n\(reviewer.reference)\n</reference>") } // Not localised: prompt text
        return lines.joined(separator: "\n\n")
    }

    /// The comments of an earlier round for Review Again, numbered from 1,
    /// with the numbers that the answer's updates use.
    package static func earlier(_ comments: [ReviewComment]) -> String {
        comments.enumerated().map { offset, comment in
            var line = "\(offset + 1). [\(comment.status.rawValue)] " // Not localised: prompt text
            if !comment.heading.isEmpty { line += "Section “\(comment.heading)”. " } // Not localised: prompt text
            if let quote = comment.quote { line += "Quote: “\(quote)”. " } // Not localised: prompt text
            line += comment.message
            if let reason = comment.reason, comment.status == .dismissed { line += " The writer dismissed it: \(reason)" } // Not localised: prompt text
            return line
        }.joined(separator: "\n")
    }

    /// The text of the sections that comments are about, for Review Again.
    /// Comments about the whole document send the whole text.
    package static func sections(for comments: [ReviewComment], outline: ReviewOutline, text: String) -> String {
        if comments.contains(where: { $0.heading.isEmpty }) { return body(of: text) }
        let ranges = Set(comments.compactMap { outline.section(titled: $0.heading)?.range }.map { [$0.location, $0.length] })
            .map { NSRange(location: $0[0], length: $0[1]) }.sorted { $0.location < $1.location }
        var merged: [NSRange] = []
        for range in ranges {
            if let last = merged.last, NSMaxRange(last) >= range.location { merged[merged.count - 1] = NSUnionRange(last, range) } else { merged.append(range) }
        }
        return merged.map { (text as NSString).substring(with: $0) }.joined(separator: "\n\n[…]\n\n")
    }
}

// MARK: Storage

/// Where reviews are stored: in the project's `.diagramstudio/reviews/`,
/// or in Application Support.
package enum ReviewStore {
    package static var supportFolder: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Diagram Studio/Reviews", isDirectory: true) // Not localised: file name
    }

    /// The file of a document's review in its project, named after the
    /// document's path in the project, such as `docs/design.md.json`.
    package static func projectFile(for document: URL, project: URL) -> URL? {
        let documentPath = document.standardizedFileURL.path
        let projectPath = project.standardizedFileURL.path + "/"
        guard documentPath.hasPrefix(projectPath) else { return nil }
        let relative = String(documentPath.dropFirst(projectPath.count))
        let file = project.appendingPathComponent(".diagramstudio/reviews", isDirectory: true).appendingPathComponent(relative + ".json")
        return isInside(file, project) ? file : nil
    }

    /// Whether a file is in the project with no symbolic link on the way.
    /// A cloned project could link `.diagramstudio` or a folder in it
    /// elsewhere, also to a place that does not exist yet, and a review
    /// must not be written there. Links are looked at, not followed.
    package static func isInside(_ file: URL, _ project: URL) -> Bool {
        let root = project.standardizedFileURL.path
        let path = file.standardizedFileURL.path
        guard path.hasPrefix(root + "/") else { return false }
        var current = URL(fileURLWithPath: root, isDirectory: true)
        for component in path.dropFirst(root.count + 1).split(separator: "/") {
            guard component != "..", component != "." else { return false }
            current.appendPathComponent(String(component))
            // attributesOfItem does not follow a link, so a dangling one shows too.
            guard let type = (try? FileManager.default.attributesOfItem(atPath: current.path))?[.type] as? FileAttributeType else { break }
            if type == .typeSymbolicLink { return false }
        }
        return true
    }

    /// The file of a document's review in Application Support, by a hash
    /// of its path. A copy or a move of the file loses it.
    package static func supportFile(for document: URL, folder: URL = supportFolder) -> URL {
        let digest = SHA256.hash(data: Data(document.standardizedFileURL.path.utf8)).prefix(12).map { String(format: "%02x", $0) }.joined() // Not localised: file name
        return folder.appendingPathComponent(digest + ".json")
    }

    package static func load(_ url: URL) -> Review? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try? decoder.decode(Review.self, from: data)
    }

    package static func save(_ review: Review, to url: URL) throws {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try encoder.encode(review).write(to: url, options: .atomic)
    }
}
