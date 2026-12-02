import DiagramStudioCore
import Foundation
import Testing
import TextAnchor
@testable import DiagramStudio
@testable import DiagramStudioCore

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
        #expect(html.contains(##"<mark class="comment">brown</mark><sup class="comment-ref"><a href="#comment-1">1</a></sup>"##))
        #expect(html.contains(#"<li id="comment-1"><blockquote>brown</blockquote><p>&lt;b&gt;Bold&lt;/b&gt; idea"#))
        let without = try await HTMLDocumentExporter().html(markdown: markdown, baseDirectory: nil, title: "T")
        #expect(!without.contains("<sup class=\"comment-ref\"") && !without.contains("<section class=\"comments\""))
    }

    @Test func limitsTheQuote() throws {
        let text = String(repeating: "word ", count: 400)
        let long = NSRange(location: 0, length: DocumentComments.maxQuoteLength + 1)
        #expect(CommentAnchoring.anchor(text: text, range: long) == nil)
        guard case .tooLong = CommentSession.anchor(.range(long), in: text) else { Issue.record("A long quote was accepted"); return }
        guard case .tooLong = CommentSession.anchor(.quote(String(repeating: "a", count: 1_001), near: NSRange(location: 0, length: 1)), in: text) else {
            Issue.record("A long quote was accepted"); return
        }
        let anchor = try #require(CommentAnchoring.anchor(text: text, range: NSRange(location: 0, length: DocumentComments.maxQuoteLength)))
        // The sentence around the quote can be a whole paragraph; it is not kept.
        #expect(anchor.containingSentence.isEmpty)
        guard case .found(_, let heading) = CommentSession.anchor(.range(NSRange(location: 5, length: 4)), in: "# Top\n\nword here\n") else {
            Issue.record("A short quote was refused"); return
        }
        #expect(heading == "Top")
    }

    @Test func searchesTheQuoteInItsParagraphOnly() throws {
        let text = "Alpha beta gamma.\nSecond line.\n\nOther alpha beta.\n\nLast."
        let ns = text as NSString
        let second = ns.range(of: "Other")
        #expect(CommentAnchoring.paragraph(around: ns.range(of: "Second"), in: text) == NSRange(location: 0, length: ns.range(of: "\n\nOther").location + 1))
        let found = try #require(CommentAnchoring.anchor(quote: "alpha beta", near: second, text: text))
        #expect(found.range == ns.range(of: "alpha beta", options: .backwards))
        #expect(found.anchor.quote == "alpha beta")
        // The quote is only in another paragraph.
        #expect(CommentAnchoring.anchor(quote: "gamma", near: second, text: text) == nil)
    }

    @Test func storeEnforcesLimitsOnLoad() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appendingPathComponent("c.json")
        let text = "One two three four."
        var long = try comment("two", in: text)
        long.text = String(repeating: "x", count: DocumentComments.maxLength + 1)
        var quote = try comment("three", in: text)
        quote.anchor.quote = String(repeating: "q", count: DocumentComments.maxQuoteLength + 1)
        var context = try comment("one", in: "one " + String(repeating: "p", count: 2_000))
        context.anchor.suffix = String(repeating: "s", count: DocumentComments.maxContextLength + 1)
        let fine = (0..<DocumentComments.maxCount + 5).map { _ in try? comment("four", in: text) }.compactMap { $0 }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        try encoder.encode(DocumentComments(comments: [long, quote, context] + fine)).write(to: file)
        guard case .loaded(let loaded, let dropped) = CommentStore.load(file) else { Issue.record("The file did not load"); return }
        #expect(loaded.comments.count == DocumentComments.maxCount)
        #expect(!loaded.comments.contains { $0.id == long.id || $0.id == quote.id || $0.id == context.id })
        #expect(dropped == 8)
        // A write keeps the file as it was, next to the new one.
        try CommentStore.save(loaded, deleted: [], to: file)
        #expect(FileManager.default.fileExists(atPath: file.appendingPathExtension("broken").path))

        // Malformed files are broken, never a crash.
        for bad in ["", "[]", "{\"comments\": 5}", "{\"comments\": [{\"id\": 1}]}", "{\"version\": \"x\"}", String(repeating: "[", count: 100_000)] {
            try Data(bad.utf8).write(to: file)
            #expect(CommentStore.load(file) == .broken, "\(bad.prefix(20))")
        }
        // So is a file over the size limit, without reading it.
        let handle = try FileHandle(forWritingTo: file)
        try handle.truncate(atOffset: UInt64(DocumentComments.maxFileSize + 1))
        try handle.close()
        #expect(CommentStore.load(file) == .broken)
    }

    @Test func removesFilesOfDocumentsThatAreGoneOrExpired() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = root.appendingPathComponent("Comments"), documents = root.appendingPathComponent("Documents")
        try FileManager.default.createDirectory(at: store, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: documents, withIntermediateDirectories: true)
        let now = Date()
        let old = now.addingTimeInterval(-CommentStore.retention - 60)
        let note = try comment("two", in: "One two three.")
        /// A comments file for `document`, last used at `date`.
        func stored(_ document: URL, at date: Date, record: Bool = true) throws -> URL {
            let file = CommentStore.file(for: document, folder: store)
            try CommentStore.save(DocumentComments(comments: [note]), deleted: [], to: file, document: record ? document : nil)
            CommentStore.touch(file, now: date)
            return file
        }
        let present = documents.appendingPathComponent("present.md")
        try Data("x".utf8).write(to: present)
        let kept = try stored(present, at: old)
        let gone = try stored(documents.appendingPathComponent("deleted.md"), at: now)
        let unknownNew = try stored(root.appendingPathComponent("Unplugged/a.md"), at: now)
        let unknownOld = try stored(root.appendingPathComponent("Unplugged/b.md"), at: old)
        let unnamedNew = try stored(documents.appendingPathComponent("c.md"), at: now, record: false)
        let unnamedOld = try stored(documents.appendingPathComponent("d.md"), at: old, record: false)
        let broken = store.appendingPathComponent("e.json.broken")
        try Data("x".utf8).write(to: broken)
        CommentStore.touch(broken, now: old)
        let other = store.appendingPathComponent("notes.txt")
        try Data("x".utf8).write(to: other)
        CommentStore.touch(other, now: old)

        let removed = Set(CommentStore.removeOrphans(in: store, now: now).map(\.lastPathComponent))
        #expect(removed == Set([gone, unknownOld, unnamedOld, broken].map(\.lastPathComponent)))
        for file in [kept, unknownNew, unnamedNew, other] { #expect(FileManager.default.fileExists(atPath: file.path)) }
        // The file records its document.
        guard case .loaded(let value, _) = CommentStore.load(kept) else { Issue.record("The file did not load"); return }
        #expect(value.document == present.standardizedFileURL.path)
    }

    @Test func lineColumnsInOnePass() throws {
        let text = "a😀b\nsecond line\n\n\tlast"
        let ns = text as NSString
        let ranges: [UUID: NSRange] = [UUID(): ns.range(of: "b"), UUID(): ns.range(of: "second"), UUID(): ns.range(of: "😀b\nsec"),
                                       UUID(): ns.range(of: "last"), UUID(): NSRange(location: 2, length: 1), UUID(): NSRange(location: 0, length: 0)]
        let found = CommentAnchoring.lineColumns(of: ranges, in: text)
        for (id, range) in ranges {
            let expected = ReviewAnchoring.lineColumns(of: range, in: text)
            #expect(found[id].map { [$0.line, $0.column, $0.endLine, $0.endColumn] } == expected.map { [$0.line, $0.column, $0.endLine, $0.endColumn] })
        }
    }

    @Test func locatesWithinTheBudget() throws {
        // A quote that occurs very often: textanchor would score every place.
        let text = String(repeating: "a b ", count: 50_000)
        let note = try comment("a b", in: text)
        #expect(CommentAnchoring.locate([note], in: text)[note.id] == NSRange(location: 0, length: 3))
        // Without a budget, an edited passage is not looked for; one with its context still is.
        let unique = "# Title\n\nThe quick brown fox jumps over the lazy dog.\n"
        let fox = try comment("brown fox", in: unique)
        let edited = unique.replacingOccurrences(of: "The quick", with: "A slow")
        #expect(CommentAnchoring.locate([fox], in: edited, budget: .zero)[fox.id] == nil)
        #expect(CommentAnchoring.locate([fox], in: edited)[fox.id] == (edited as NSString).range(of: "brown fox"))
        #expect(CommentAnchoring.locate([fox], in: unique, budget: .zero)[fox.id] == (unique as NSString).range(of: "brown fox"))
    }

    @Test func wordCommentsOfNoLengthStayInTheirBlock() throws {
        // A paragraph, a code block and a paragraph, as pandoc gives them.
        let source = "One two.\n\n```\ncode\n```\n\nThree four.\n"
        let json = Self.pandocJSON([
            .para(line: 1, words: [(1, "One"), (5, "two.")]),
            .code(lines: 3...5),
            .para(line: 7, words: [(1, "Three"), (7, "four.")]),
        ])
        let ns = source as NSString
        let comments = [
            ExportComment(number: 1, range: ns.range(of: "code"), quote: "code", text: "In code", date: Date()),
            ExportComment(number: 2, range: NSRange(location: ns.range(of: " four").location, length: 1), quote: " ", text: "Space", date: Date()),
        ]
        let output = try WordComments.apply(comments, toPandocJSON: json, source: source, author: "A")
        let root = try #require(JSONSerialization.jsonObject(with: output) as? [String: Any])
        // The comment in the code block goes after the paragraph before it,
        // the one on a space before the next word of its paragraph.
        #expect(flatten(root["blocks"]!).joined(separator: " ") == "One two. start:1 end:1 Three start:2 end:2 four.")
    }

    @Test func contextSearchFindsEveryPlace() {
        // Small alphabets, so texts repeat and keys collide.
        var generator = SystemRandomNumberGenerator()
        for _ in 0..<200 {
            let text = (0..<Int.random(in: 0...300, using: &generator)).map { _ in UInt16.random(in: 97...99, using: &generator) }
            let patterns = (0..<20).map { _ in (0..<Int.random(in: 1...40, using: &generator)).map { _ in UInt16.random(in: 97...99, using: &generator) } }
            let found = ContextSearch.places(of: patterns, in: text, limit: 2)
            for (pattern, places) in zip(patterns, found) {
                var expected: [Int] = []
                if pattern.count <= text.count {
                    for start in 0...(text.count - pattern.count) where expected.count < 2 && text[start..<(start + pattern.count)].elementsEqual(pattern) {
                        expected.append(start)
                    }
                }
                #expect(places == expected)
            }
        }
    }

    /// The largest input in its worst form: 500 comments with the longest
    /// text and quote on a paragraph of about 1 MB on one line, of many
    /// words, so pandoc gives many pieces on one line, and with one key
    /// for every context. Anchoring and the comment marks must stay fast,
    /// and the output in proportion to the input.
    @Test @MainActor func largestInputExportsInBoundedTime() async throws {
        var words: [String] = [], offsets: [Int] = []
        var length = 0
        while length < 1_000_000 {
            let word = "w\(words.count)" + String(repeating: "x", count: 24)
            words.append(word)
            offsets.append(length)
            length += word.utf16.count + 1
        }
        let markdown = words.joined(separator: " ") + "\n"
        let ns = markdown as NSString
        let body = String(repeating: "Note ", count: DocumentComments.maxLength / 5)
        /// 500 comments with the longest quote, overlapping, spread over `count` words.
        func comments(over count: Int) -> [DocumentComment] {
            (0..<DocumentComments.maxCount).map { index in
                let start = offsets[index * count / DocumentComments.maxCount]
                let end = min(start + DocumentComments.maxQuoteLength, ns.length - 1)
                // As textanchor makes it, without reading the whole text each time.
                let anchor = Anchor(quote: ns.substring(with: NSRange(location: start, length: end - start)),
                                    prefix: ns.substring(with: NSRange(location: max(0, start - 50), length: min(50, start))),
                                    suffix: ns.substring(with: NSRange(location: end, length: min(50, ns.length - end))))
                return DocumentComment(text: body, heading: "", anchor: anchor)
            }
        }
        let all = comments(over: words.count)
        let input = markdown.utf8.count + all.reduce(0) { $0 + $1.text.utf8.count + $1.quote.utf8.count }
        let clock = ContinuousClock()

        // Word: anchoring and the comment spans on the whole text.
        var started = clock.now
        let located = ExportComment.prepare(all, in: markdown)
        #expect(located.allSatisfy { $0.range != nil })
        let json = Self.pandocJSON([.para(line: 1, words: words.map { (0, $0) })])
        let output = try WordComments.apply(located, toPandocJSON: json, source: markdown, author: "Writer")
        let wordTime = clock.now - started
        #expect(wordTime < .seconds(20), "Word export took \(wordTime)")
        // Each comment's text is in it once, as pandoc nodes.
        #expect(output.count < json.count + input * 10)
        #expect(String(decoding: output, as: UTF8.self).components(separatedBy: "\"comment-start\"").count - 1 == DocumentComments.maxCount)

        // HTML: JavaScriptCore renders a long text slowly with or without
        // comments, so this uses the first 100 KB and compares.
        let part = ns.substring(to: offsets.firstIndex { $0 > 100_000 }.map { offsets[$0] } ?? ns.length)
        let few = comments(over: offsets.firstIndex { $0 > 100_000 - DocumentComments.maxQuoteLength - 100 } ?? words.count)
        started = clock.now
        let plain = try await HTMLDocumentExporter().html(markdown: part, baseDirectory: nil, title: "T")
        let plainTime = clock.now - started
        started = clock.now
        let html = try await HTMLDocumentExporter().html(markdown: part, baseDirectory: nil, title: "T", comments: few)
        let htmlTime = clock.now - started
        #expect(htmlTime < plainTime * 2 + .seconds(5), "HTML export took \(htmlTime), without comments \(plainTime)")
        #expect(html.components(separatedBy: "<sup class=\"comment-ref\">").count - 1 == DocumentComments.maxCount)
        let fewInput = few.reduce(0) { $0 + $1.text.utf8.count + $1.quote.utf8.count }
        #expect(html.utf8.count < plain.utf8.count + fewInput * 2)
    }

    enum Block {
        /// A paragraph on one line: each word's column, or 0 to count from `source`.
        case para(line: Int, words: [(Int, String)])
        case code(lines: ClosedRange<Int>)
    }

    /// pandoc's JSON with `+sourcepos` for simple blocks, written by hand:
    /// a wrapper span with a position for each word and space.
    static func pandocJSON(_ blocks: [Block]) -> Data {
        var parts: [String] = []
        func span(_ line: Int, _ from: Int, _ to: Int, _ inline: String) -> String {
            #"{"t":"Span","c":[["",[],[["wrapper","1"],["data-pos","\#(line):\#(from)-\#(line):\#(to)"]]],[\#(inline)]]}"#
        }
        for block in blocks {
            switch block {
            case let .para(line, words):
                var inlines: [String] = []
                var column = 1
                for (index, (given, word)) in words.enumerated() {
                    if index > 0 {
                        inlines.append(span(line, column, column + 1, #"{"t":"Space"}"#))
                        column += 1
                    }
                    if given > 0 { column = given }
                    let end = column + word.unicodeScalars.count
                    inlines.append(span(line, column, end, #"{"t":"Str","c":"\#(word)"}"#))
                    column = end
                }
                parts.append(#"{"t":"Div","c":[["",[],[["wrapper","1"],["data-pos","\#(line):1-\#(line + 1):1"]]],[{"t":"Para","c":[\#(inlines.joined(separator: ","))]}]]}"#)
            case let .code(lines):
                parts.append(#"{"t":"Div","c":[["",[],[["wrapper","1"],["data-pos","\#(lines.lowerBound):1-\#(lines.upperBound + 1):1"]]],[{"t":"CodeBlock","c":[["",[],[]],"code"]}]]}"#)
            }
        }
        return Data(#"{"pandoc-api-version":[1,23,1,2],"meta":{},"blocks":[\#(parts.joined(separator: ","))]}"#.utf8)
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

    @Test func rejectsRangesOutsideTheText() {
        let text = "Some text here."
        #expect(CommentAnchoring.anchor(text: text, range: NSRange(location: -3, length: 5)) == nil)
        if case .notFound = CommentSession.anchor(.range(NSRange(location: -3, length: 5)), in: text) {} else { Issue.record("anchored") }
        if case .notFound = CommentSession.anchor(.range(NSRange(location: 10, length: 50)), in: text) {} else { Issue.record("anchored") }
    }

    @Test func readsOnlyRegularFiles() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let target = folder.appendingPathComponent("target.json")
        try Data(#"{"comments":[]}"#.utf8).write(to: target)
        let link = folder.appendingPathComponent("c.json")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)
        #expect(CommentStore.load(link) == .broken)
    }

    @Test func exportsKeepSeparatorsAndMarkupAsText() throws {
        let text = "a\u{2028}b\u{85}c `x` *y* $(rm) <w:p/> --> ]]>\nnext"
        let nodes = WordComments.inlines(text)
        let types = Set(nodes.compactMap { ($0 as? [String: Any])?["t"] as? String })
        #expect(types.isSubset(of: ["Str", "Space", "LineBreak"]))
        let words = nodes.compactMap { ($0 as? [String: Any])?["c"] as? String }
        #expect(words.joined(separator: " ").replacingOccurrences(of: "next", with: "") .contains("a\u{2028}b\u{85}c"))
        let json = try JSONSerialization.data(withJSONObject: nodes)
        #expect(try JSONSerialization.jsonObject(with: json) as? NSArray == nodes as NSArray)
        let html = ExportComment.htmlSection([ExportComment(number: 1, range: nil, quote: "q\u{2028}<i>", text: text, date: Date())], title: "C", notFound: "N")
        #expect(!html.contains("<w:p/>") && !html.contains("<i>") && !html.contains("-->"))
        #expect(html.contains("&lt;w:p/&gt;"))
    }
}
