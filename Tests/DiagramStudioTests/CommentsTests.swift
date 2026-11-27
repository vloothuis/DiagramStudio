import DiagramStudioCore
import Foundation
import Testing
@testable import DiagramStudio

struct CommentsTests {
    private func comment(_ quote: String, in text: String, note: String = "Note") throws -> DocumentComment {
        let range = (text as NSString).range(of: quote)
        let anchor = try #require(CommentAnchoring.anchor(text: text, range: range))
        return DocumentComment(text: note, heading: CommentAnchoring.heading(at: range.location, in: text), anchor: anchor)
    }

    @Test func followsTheTextAndKeepsAcrossHeadingRenames() throws {
        let text = "# Intro\n\nThe quick brown fox jumps.\n"
        let note = try comment("brown fox", in: text)
        #expect(note.heading == "Intro")
        let edited = "# Introduction\n\nA new line.\n\nThe quick brown fox jumps.\n"
        let range = try #require(CommentAnchoring.locate([note], in: edited)[note.id])
        #expect((edited as NSString).substring(with: range) == "brown fox")
        #expect(CommentAnchoring.locate([note], in: "# Intro\n\nSomething else entirely.\n")[note.id] == nil)
    }

    @Test func numbersOpenCommentsInDocumentOrder() throws {
        let text = "First part. Second part. Third part."
        var resolved = try comment("Third", in: text)
        resolved.isResolved = true
        let comments = [try comment("Second", in: text, note: "B"), try comment("First", in: text, note: "A"), resolved]
        let export = ExportComment.prepare(comments, in: text)
        #expect(export.map(\.text) == ["A", "B"])
        #expect(export.map(\.number) == [1, 2])
        #expect(export[0].range == NSRange(location: 0, length: 5))
    }

    @Test func movesOffsetsPastReplacements() {
        // "ab[cdef]gh" with "cdef" (2..<6) replaced by "XY".
        let map = OffsetMap(edits: [.init(range: NSRange(location: 2, length: 4), length: 2)])
        #expect(map.offset(1) == 1)
        #expect(map.offset(2) == 2)
        #expect(map.offset(4) == 2)
        #expect(map.offset(4, end: true) == 4)
        #expect(map.offset(7) == 5)
        #expect(map.range(NSRange(location: 3, length: 4)) == NSRange(location: 2, length: 3))
    }

    @Test func replacingDiagramsRecordsTheMap() async {
        let markdown = "Before\n\n```mermaid\ngraph TD\n```\n\nAfter"
        let (text, map) = await MarkdownDiagramParser().replacingDiagramsMapped(in: markdown) { _ in "IMG" }
        #expect(text == "Before\n\nIMG\n\nAfter")
        let after = (markdown as NSString).range(of: "After")
        #expect((text as NSString).substring(with: map.range(after)) == "After")
    }

    @Test func storeMergesWindowsAndKeepsBrokenFiles() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("c.json")
        let text = "One two three four."
        let one = try comment("two", in: text), two = try comment("four", in: text)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data("not json".utf8).write(to: file)
        #expect(CommentStore.load(file) == .broken)
        try CommentStore.save(DocumentComments(comments: [one]), deleted: [], to: file)
        #expect(FileManager.default.fileExists(atPath: file.appendingPathExtension("broken").path))
        // Another window adds a comment; this one deletes its own.
        try CommentStore.save(DocumentComments(comments: [one, two]), deleted: [], to: file)
        let merged = try CommentStore.save(DocumentComments(comments: [two]), deleted: [one.id], to: file)
        #expect(merged.comments.map(\.id) == [two.id])
        let kept = try CommentStore.save(DocumentComments(comments: []), deleted: [], to: file)
        #expect(kept.comments.map(\.id) == [two.id])
        try CommentStore.save(DocumentComments(comments: []), deleted: [two.id], to: file)
        #expect(CommentStore.load(file) == .missing)
    }

    @Test func htmlListEscapesText() {
        let html = ExportComment.htmlSection([ExportComment(number: 1, range: nil, quote: "<b>", text: "a & b\n<script>", date: Date())],
                                             title: "Comments", notFound: "Text not found")
        #expect(html.contains("<blockquote>&lt;b&gt;</blockquote>"))
        #expect(html.contains("a &amp; b<br>&lt;script&gt;"))
        #expect(html.contains("Text not found"))
        #expect(!html.contains("<script>"))
    }

    @Test func wordCommentsWrapPiecesAndRemovePositions() throws {
        let source = try String(contentsOf: try #require(Bundle.module.url(forResource: "sourcepos", withExtension: "md", subdirectory: "Fixtures")), encoding: .utf8)
        let json = try Data(contentsOf: try #require(Bundle.module.url(forResource: "sourcepos", withExtension: "json", subdirectory: "Fixtures")))
        let ns = source as NSString
        // From inside "bold" to the end of "and": snaps to whole pieces. The
        // second comment is in the footnote's text and moves out of it.
        let comments = [
            ExportComment(number: 1, range: NSRange(location: ns.range(of: "old").location, length: ns.range(of: "and").location + 3 - ns.range(of: "old").location),
                          quote: "old** and", text: "Check\nthis <w:t>", date: Date(timeIntervalSince1970: 0)),
            ExportComment(number: 2, range: ns.range(of: "A note"), quote: "A note", text: "In note", date: Date(timeIntervalSince1970: 0)),
            ExportComment(number: 3, range: nil, quote: "gone", text: "Lost", date: Date(timeIntervalSince1970: 0)),
        ]
        let output = try WordComments.apply(comments, toPandocJSON: json, source: source, author: "Writer")
        let text = String(decoding: output, as: UTF8.self)
        #expect(!text.contains("data-pos"))
        #expect(!text.contains("wrapper"))
        #expect(text.contains("\"1\""))
        #expect(text.contains("{\"t\":\"Str\",\"c\":\"<w:t>\"}") || text.contains("\"c\":\"<w:t>\""))
        #expect(text.contains("\"t\":\"LineBreak\""))
        #expect(text.contains("\"Writer\""))

        // The order of starts, ends and words in the paragraph.
        let root = try #require(JSONSerialization.jsonObject(with: output) as? [String: Any])
        let blocks = try #require(root["blocks"] as? [[String: Any]])
        let para = try #require(blocks.first { $0["t"] as? String == "Para" })
        let summary = flatten(para["c"]!)
        #expect(summary.joined(separator: " ") == "Say start:1 bold and end:1 x link .")
        // The comment in the footnote has no place there: it goes after the last text of the body.
        let all = flatten(root["blocks"]!)
        let second = try #require(all.firstIndex(of: "start:2"))
        #expect(all[second + 1] == "end:2")
        // A comment whose passage is gone still gets a place.
        #expect(all.contains("start:3"))
    }

    @Test(.enabled(if: DocumentExporter.isIncluded && PandocEngine.isBundled))
    @MainActor func exportsWordComments() async throws {
        let markdown = "+++\ntitle = \"T\"\n+++\n# Head\n\nThe quick brown fox.\n\nAnother line.\n"
        let note = try comment("quick brown", in: markdown, note: "Look here")
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("comments-\(UUID().uuidString).docx")
        defer { try? FileManager.default.removeItem(at: url) }
        try await DocumentExporter().export(markdown: markdown, baseDirectory: nil, format: .docx, to: url, comments: [note], author: "Writer")
        let data = try Data(contentsOf: url)
        let comments = try PandocEngineTests.unzip(data, file: "word/comments.xml")
        #expect(comments.contains(#"w:author="Writer""#) && comments.contains("Look here"))
        let document = try PandocEngineTests.unzip(data, file: "word/document.xml")
        let start = try #require(document.range(of: #"<w:commentRangeStart w:id="1""#)), end = try #require(document.range(of: #"<w:commentRangeEnd w:id="1""#))
        let covered = String(document[start.upperBound..<end.lowerBound])
        #expect(covered.contains("quick") && covered.contains("brown") && !covered.contains("fox"))
    }

    @Test @MainActor func exportsHTMLComments() async throws {
        let markdown = "# Head\n\nThe quick brown fox.\n"
        let note = try comment("brown", in: markdown, note: "<b>Bold</b> idea")
        let html = try await HTMLDocumentExporter().html(markdown: markdown, baseDirectory: nil, title: "T", comments: [note])
        #expect(html.contains(##"<mark class="comment" data-comments="1">brown</mark><sup class="comment-ref"><a href="#comment-1">1</a></sup>"##))
        #expect(html.contains(#"<li id="comment-1"><blockquote>brown</blockquote><p>&lt;b&gt;Bold&lt;/b&gt; idea"#))
        let without = try await HTMLDocumentExporter().html(markdown: markdown, baseDirectory: nil, title: "T")
        #expect(!without.contains("<sup class=\"comment-ref\"") && !without.contains("<section class=\"comments\""))
    }

    /// The words and comment marks of a pandoc value, in order.
    private func flatten(_ value: Any) -> [String] {
        if let list = value as? [Any] { return list.flatMap(flatten) }
        guard let object = value as? [String: Any], let type = object["t"] as? String else { return [] }
        if type == "Str" { return [object["c"] as? String ?? ""] }
        if type == "Span", let content = object["c"] as? [Any], let attr = content.first as? [Any], let classes = attr[1] as? [String] {
            if classes.contains("comment-start") { return ["start:\(attr[0])"] }
            if classes.contains("comment-end") { return ["end:\(attr[0])"] }
        }
        return object["c"].map(flatten) ?? []
    }
}
