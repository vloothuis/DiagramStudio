import DiagramStudioCore
import Foundation
import Testing
import TextAnchor
@testable import DiagramStudio

struct ReviewerTests {
    @Test func readsAndWritesAReviewerFile() throws {
        let text = """
        ---
        name: Security Reviewer
        audience: "The CISO: of a customer"
        goal: Decide whether to approve
        strictness: strict
        model: strong
        ---
        ## focus
        - Which data leaves the system

        ## reference
        Our policy.
        """
        let reviewer = try #require(Reviewer(text: text, source: .user))
        #expect(reviewer.name == "Security Reviewer")
        #expect(reviewer.audience == "The CISO: of a customer")
        #expect(reviewer.strictness == .strict)
        #expect(reviewer.model == .strong)
        #expect(reviewer.focus == "- Which data leaves the system")
        #expect(reviewer.reference == "Our policy.")
        // The text it writes reads back the same.
        let again = try #require(Reviewer(text: reviewer.text, source: .user))
        #expect(again == reviewer)
        #expect(again.hash == reviewer.hash)
        #expect(Reviewer(text: "## focus\n- x", source: .user) == nil)
        #expect(Reviewer.fileName(for: "A/B: C") == "AB C.md")
    }

    @Test func theStartersAllRead() {
        let starters = ReviewerLibrary.reviewers(in: ReviewerLibrary.startersFolder, source: .starter)
        #expect(starters.map(\.name) == ["Decision Maker", "Domain Expert", "Editor", "First-time Reader", "Security Reviewer"])
        #expect(starters.allSatisfy { !$0.focus.isEmpty && !$0.audience.isEmpty })
    }

    @Test func aStrongerSourceWinsByName() {
        let merged = ReviewerLibrary.merge([
            Reviewer(name: "Editor", source: .starter), Reviewer(name: "editor", goal: "mine", source: .user),
            Reviewer(name: "Legal", source: .project), Reviewer(name: "Alpha", source: .starter),
        ])
        #expect(merged.map(\.name) == ["Legal", "editor", "Alpha"])
        #expect(merged[1].goal == "mine")
    }

    @Test func findsTheProjectFolder() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let docs = root.appendingPathComponent("docs/design")
        try FileManager.default.createDirectory(at: docs, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: root.appendingPathComponent(".git"), withIntermediateDirectories: true)
        let document = docs.appendingPathComponent("plan.md")
        #expect(ReviewerLibrary.projectFolder(for: document)?.standardizedFileURL.path == root.standardizedFileURL.path)
        let project = try #require(ReviewerLibrary.projectFolder(for: document))
        #expect(ReviewStore.projectFile(for: document, project: project)?.path.hasSuffix(".diagramstudio/reviews/docs/design/plan.md.json") == true)
        // A linked folder that leads out of the project gets no review file.
        let outside = root.appendingPathComponent("../\(UUID().uuidString)").standardizedFileURL
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: outside) }
        try FileManager.default.createSymbolicLink(at: root.appendingPathComponent(".diagramstudio"), withDestinationURL: outside)
        #expect(ReviewStore.projectFile(for: document, project: project) == nil)
        // A dangling link too.
        try FileManager.default.removeItem(at: root.appendingPathComponent(".diagramstudio"))
        try FileManager.default.createSymbolicLink(at: root.appendingPathComponent(".diagramstudio"), withDestinationURL: outside.appendingPathComponent("missing"))
        #expect(ReviewStore.projectFile(for: document, project: project) == nil)
    }
}

struct ReviewAnchoringTests {
    static let text = """
    # Design

    Intro text.

    ## Sign-in

    The session lasts 90 days. Users sign in with a passkey.

    ### Tokens

    Tokens expire after an hour.

    ## Rollout

    The session lasts 90 days for everyone.
    """

    @Test func sectionsRunToTheNextHeadingOfTheSameLevel() throws {
        let outline = ReviewOutline(Self.text)
        #expect(outline.sections.map(\.title) == ["Design", "Sign-in", "Tokens", "Rollout"])
        #expect(outline.listing == "1. Design\n  2. Sign-in\n    3. Tokens\n  4. Rollout")
        let signIn = try #require(outline.section(number: 2))
        let body = (Self.text as NSString).substring(with: signIn.range)
        #expect(body.contains("Tokens expire"))
        #expect(!body.contains("Rollout"))
        #expect(outline.section(titled: "rollout")?.number == 4)
    }

    @Test func aQuoteMustBeInItsSection() throws {
        let outline = ReviewOutline(Self.text)
        // The same words are in two sections; each finds its own.
        let rollout = try #require(ReviewAnchoring.anchor(quote: "The session lasts 90 days", in: outline.section(number: 4), of: Self.text))
        let range = try #require(rollout.resolve(in: Self.text).utf16Range)
        #expect(range.lowerBound > (Self.text as NSString).range(of: "## Rollout").location)
        #expect(ReviewAnchoring.anchor(quote: "Tokens expire after an hour", in: outline.section(number: 4), of: Self.text) == nil)
        // Other white space still matches.
        #expect(ReviewAnchoring.anchor(quote: "Users sign in\nwith  a passkey", in: outline.section(number: 2), of: Self.text) != nil)
    }

    @Test func locationsFollowEditsAndGoOutdated() throws {
        let outline = ReviewOutline(Self.text)
        var quoted = ReviewComment(round: 1, reviewer: "A", heading: "Sign-in", kind: "claim", severity: .major, message: "Why 90 days?", quote: "lasts 90 days")
        quoted.anchor = ReviewAnchoring.anchor(quote: "lasts 90 days", in: outline.section(number: 2), of: Self.text)
        let section = ReviewComment(round: 1, reviewer: "B", heading: "Rollout", kind: "gap", severity: .minor, message: "Say when.")
        let whole = ReviewComment(round: 1, reviewer: "B", heading: "", kind: "structure", severity: .note, message: "Add a summary.")
        let edited = "Preface.\n\n" + Self.text
        let moved = ReviewAnchoring.locate([quoted, section, whole], in: edited)
        guard case .text(let range) = moved[quoted.id] else { Issue.record("not found"); return }
        #expect((edited as NSString).substring(with: range) == "lasts 90 days")
        guard case .heading = moved[section.id] else { Issue.record("no heading"); return }
        #expect(moved[whole.id] == .document)
        let rewritten = Self.text.replacingOccurrences(of: "The session lasts 90 days. Users", with: "Users")
        guard case .outdated(let heading) = ReviewAnchoring.locate([quoted], in: rewritten)[quoted.id] else { Issue.record("not outdated"); return }
        #expect(heading != nil)
    }

    /// A suggestion that keeps its quote and adds to it. Once accepted it
    /// is not offered again, also when the writer changes the new text.
    @Test func anAcceptedSuggestionThatKeepsItsQuoteStaysAddressed() throws {
        let quote = "Tokens expire after an hour."
        var comment = ReviewComment(round: 1, reviewer: "A", heading: "Tokens", kind: "gap", severity: .minor, message: "Say how to renew.", quote: quote)
        comment.anchor = ReviewAnchoring.anchor(quote: quote, in: ReviewOutline(Self.text).section(number: 3), of: Self.text)
        comment.suggestion = quote + "\n\n- The app **renews** them.\n- Sign in again otherwise."
        var review = Review()
        review.comments = [comment]
        var accepted = AcceptedSuggestions()
        /// What the session does when the text changed.
        func follow(_ text: String) {
            let locations = ReviewAnchoring.locate(review.comments, in: text)
            let accepts = accepted.changes(in: text)
            _ = review.followAccepts(undone: accepts.undone, redone: accepts.redone)
            _ = review.followEdits(edited: ReviewAnchoring.edited(review.comments, locations: locations, in: text), located: [comment.id])
        }
        /// What the session does on Accept.
        func accept(from before: String, to after: String) {
            accepted.record([comment.id], before: before, after: after)
            review.comments[0].status = .addressed
            review.comments[0].edit = nil
            follow(after)
        }

        follow(Self.text)
        #expect(review.comments[0].status == .open)

        // Accepted, as the Markdown editor writes the list. The quote is
        // still in the text, and the comment stays addressed.
        let after = Self.text.replacingOccurrences(of: quote, with: quote + "\n\n* The app **renews** them.\n* Sign in again otherwise.")
        accept(from: Self.text, to: after)
        #expect(review.comments[0].status == .addressed)

        // The writer rewrites the new text: it no longer has the suggestion.
        let rewritten = after.replacingOccurrences(of: "The app **renews** them.", with: "Renewal is automatic.")
        follow(rewritten)
        #expect(review.comments[0].status == .addressed)
        follow(rewritten + "\nMore text.\n")
        #expect(review.comments[0].status == .addressed)

        // Undo back to the accept keeps it; Undo of the accept opens the
        // comment again, and Redo addresses it again.
        follow(after)
        #expect(review.comments[0].status == .addressed)
        follow(Self.text)
        #expect(review.comments[0].status == .open)
        #expect(review.comments[0].suggestion != nil)
        follow(after)
        #expect(review.comments[0].status == .addressed)

        // Other white space is the same text.
        follow(Self.text.replacingOccurrences(of: "\n\n", with: "\n\n\n"))
        #expect(review.comments[0].status == .open)

        // Once the writer sets the status, Undo and Redo leave it alone.
        accept(from: Self.text, to: after)
        accepted.forget(comment.id)
        follow(Self.text)
        #expect(review.comments[0].status == .addressed)
    }

    @Test func anAcceptedSuggestionThatChangesItsQuoteFollowsUndo() throws {
        var comment = ReviewComment(round: 1, reviewer: "A", heading: "Sign-in", kind: "claim", severity: .major, message: "Why 90 days?", quote: "lasts 90 days")
        comment.anchor = ReviewAnchoring.anchor(quote: "lasts 90 days", in: ReviewOutline(Self.text).section(number: 2), of: Self.text)
        comment.suggestion = "lasts 30 days"
        var review = Review()
        review.comments = [comment]
        var accepted = AcceptedSuggestions()
        func follow(_ text: String) {
            let locations = ReviewAnchoring.locate(review.comments, in: text)
            let accepts = accepted.changes(in: text)
            _ = review.followAccepts(undone: accepts.undone, redone: accepts.redone)
            _ = review.followEdits(edited: ReviewAnchoring.edited(review.comments, locations: locations, in: text), located: [comment.id])
        }
        let after = Self.text.replacingOccurrences(of: "lasts 90 days", with: "lasts 30 days")
        accepted.record([comment.id], before: Self.text, after: after)
        review.comments[0].status = .addressed
        follow(after)
        #expect(review.comments[0].status == .addressed)
        follow(Self.text)
        #expect(review.comments[0].status == .open)
        #expect(review.comments[0].edit == nil)
        follow(after)
        #expect(review.comments[0].status == .addressed)

        // An accept that changes nothing is not recorded.
        var none = AcceptedSuggestions()
        none.record([comment.id], before: Self.text, after: Self.text)
        #expect(none.changes(in: Self.text).undone.isEmpty)
    }

    @Test func anEditOfTheQuoteAddressesTheComment() throws {
        let outline = ReviewOutline(Self.text)
        var quoted = ReviewComment(round: 1, reviewer: "A", heading: "Sign-in", kind: "claim", severity: .major, message: "Why 90 days?", quote: "lasts 90 days")
        quoted.anchor = ReviewAnchoring.anchor(quote: "lasts 90 days", in: outline.section(number: 2), of: Self.text)
        let section = ReviewComment(round: 1, reviewer: "B", heading: "Sign-in", kind: "gap", severity: .minor, message: "Say why.")
        var review = Review()
        review.comments = [quoted, section]
        let ids = Set(review.comments.map(\.id))
        func edited(_ text: String) -> Set<UUID> {
            ReviewAnchoring.edited(review.comments, locations: ReviewAnchoring.locate(review.comments, in: text), in: text)
        }

        func follow(_ text: String) -> Bool {
            let changed = edited(text)
            return review.followEdits(edited: changed, located: ids)
        }

        // An edit elsewhere and other white space change nothing.
        #expect(edited("Preface.\n\n" + Self.text).isEmpty)
        #expect(edited(Self.text.replacingOccurrences(of: "lasts 90 days", with: "lasts\n90  days")).isEmpty)
        #expect(!follow(Self.text))

        // An edit of the quote addresses its comment, not the section's.
        let changed = Self.text.replacingOccurrences(of: "lasts 90 days", with: "lasts 30 days")
        #expect(edited(changed) == [quoted.id])
        #expect(follow(changed))
        #expect(review.comments.map(\.status) == [.addressed, .open])
        #expect(review.comments[0].edit == .addressed)

        // Undo opens it again.
        #expect(follow(Self.text))
        #expect(review.comments[0].status == .open)
        #expect(review.comments[0].edit == nil)

        // Removing the passage addresses it too.
        let removed = Self.text.replacingOccurrences(of: "The session lasts 90 days. Users", with: "Users")
        #expect(edited(removed) == [quoted.id])
        #expect(follow(removed))
        #expect(review.comments[0].status == .addressed)

        // A comment that the writer reopened stays open while its text is edited.
        review.comments[0].status = .open
        review.comments[0].edit = .kept
        #expect(!follow(removed))
        #expect(review.comments[0].status == .open)

        // A comment that the writer marked or dismissed is left alone.
        review.comments[0].status = .dismissed
        review.comments[0].edit = nil
        #expect(!follow(Self.text))
        #expect(!follow(changed))
        #expect(review.comments[0].status == .dismissed)
    }

    @Test func overlappingCommentsMakeAThread() {
        let a = ReviewComment(round: 1, reviewer: "A", heading: "Sign-in", kind: "claim", severity: .major, message: "a")
        let b = ReviewComment(round: 1, reviewer: "B", heading: "Sign-in", kind: "claim", severity: .minor, message: "b")
        let c = ReviewComment(round: 1, reviewer: "C", heading: "Sign-in", kind: "gap", severity: .note, message: "c")
        let d = ReviewComment(round: 1, reviewer: "A", heading: "Sign-in", kind: "gap", severity: .note, message: "d")
        let e = ReviewComment(round: 1, reviewer: "B", heading: "Sign-in", kind: "gap", severity: .note, message: "e")
        let locations: [UUID: ReviewAnchoring.Location] = [
            a.id: .text(NSRange(location: 10, length: 10)), b.id: .text(NSRange(location: 15, length: 10)),
            c.id: .text(NSRange(location: 40, length: 5)), d.id: .heading(NSRange(location: 0, length: 5)), e.id: .heading(NSRange(location: 0, length: 5)),
        ]
        let threads = ReviewAnchoring.threads([a, b, c, d, e], locations: locations)
        #expect(threads.map { $0.map(\.message) } == [["a", "b"], ["c"], ["d", "e"]])
    }

    @Test func linesAndColumnsCountCodePoints() throws {
        let text = "# T\n\nAn 😀 emoji here.\n"
        let range = (text as NSString).range(of: "emoji")
        let position = try #require(ReviewAnchoring.lineColumns(of: range, in: text))
        #expect(position.line == 3)
        #expect(position.column == 6)
        #expect(position.endLine == 3)
        #expect(position.endColumn == 10)
    }
}

struct ReviewAnswerTests {
    @Test func readsAVerdictAndComments() throws {
        let text = ReviewAnchoringTests.text
        let outline = ReviewOutline(text)
        let object: [String: Any] = [
            "verdict": "Not Ready", "summary": " Needs work. ", "points": ["One", "", "Two", "Three", "Four"],
            "comments": [
                ["heading": 2, "quote": "lasts 90 days", "kind": "Claim", "severity": "major", "message": "Why?", "related": [4, 9]],
                ["heading": "4", "kind": "gap", "message": "When?", "quote": "not in the text"],
                ["heading": 0, "message": "Add a summary."],
                ["heading": 12, "message": "Gone."],
                ["heading": 2],
            ],
        ]
        let result = try #require(ReviewAnswer.read(object, reviewer: "A", round: 1, outline: outline, text: text))
        #expect(result.verdict.verdict == .notReady)
        #expect(result.verdict.summary == "Needs work.")
        #expect(result.verdict.points == ["One", "Two", "Three"])
        #expect(result.comments.map(\.message) == ["Why?", "When?", "Add a summary."])
        #expect(result.comments[0].kind == "claim")
        #expect(result.comments[0].related == ["Rollout"])
        #expect(result.comments[0].anchor != nil)
        #expect(result.comments[1].quoteNotFound)
        #expect(result.comments[1].severity == .minor)
        #expect(result.comments[2].heading.isEmpty)
        #expect(ReviewAnswer.read(["verdict": "maybe"], reviewer: "A", round: 1, outline: outline, text: text) == nil)
    }

    @Test func keepsASuggestionOnlyForAFoundQuote() throws {
        let text = ReviewAnchoringTests.text
        let object: [String: Any] = ["verdict": "changes", "comments": [
            ["heading": 2, "quote": "lasts 90 days", "message": "Say 30.", "suggestion": " lasts 30 days "],
            ["heading": 4, "quote": "not in the text", "message": "x", "suggestion": "y"],
            ["heading": 4, "message": "No quote.", "suggestion": "z"],
            ["heading": 2, "quote": "lasts 90 days", "message": "Same.", "suggestion": "lasts 90 days"],
        ]]
        let result = try #require(ReviewAnswer.read(object, reviewer: "A", round: 1, outline: ReviewOutline(text), text: text))
        #expect(result.comments.map(\.suggestion) == ["lasts 30 days", nil, nil, nil])
    }

    @Test func readsUpdatesOfReviewAgain() throws {
        let object: [String: Any] = ["verdict": "ready", "updates": [
            ["comment": 1, "status": "resolved"], ["comment": 2, "status": "still-open", "reason": "Not yet."], ["comment": 3, "status": "odd"],
        ]]
        let result = try #require(ReviewAnswer.read(object, reviewer: "A", round: 2, outline: ReviewOutline(""), text: ""))
        #expect(result.updates == [.init(comment: 1, status: .resolved, reason: nil), .init(comment: 2, status: .open, reason: "Not yet.")])
    }
}

struct ReviewStoreTests {
    @Test func savesAndLoadsAReview() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let text = ReviewAnchoringTests.text
        var review = Review()
        review.rounds = [ReviewRound(number: 1, date: Date(timeIntervalSince1970: 1_800_000_000), kind: .full, provider: "Anthropic", model: "m",
                                     verdicts: [ReviewVerdict(reviewer: "A", verdict: .changes, summary: "S")])]
        var comment = ReviewComment(round: 1, reviewer: "A", heading: "Sign-in", kind: "claim", severity: .major, message: "Why?", quote: "lasts 90 days")
        comment.anchor = ReviewAnchoring.anchor(quote: "lasts 90 days", in: ReviewOutline(text).section(number: 2), of: text)
        review.comments = [comment]
        let file = folder.appendingPathComponent("docs/a.md.json")
        try ReviewStore.save(review, to: file)
        #expect(ReviewStore.load(file) == review)
        // The anchor is stored in textanchor's JSON.
        let json = try String(contentsOf: file, encoding: .utf8)
        #expect(json.contains("\"heading_context\""))
        #expect(!json.contains("Tokens expire"))
        let one = ReviewStore.supportFile(for: URL(fileURLWithPath: "/a/b.md"), folder: folder)
        #expect(one == ReviewStore.supportFile(for: URL(fileURLWithPath: "/a/./b.md"), folder: folder))
        #expect(one != ReviewStore.supportFile(for: URL(fileURLWithPath: "/a/c.md"), folder: folder))
    }

    @Test func aReviewIsDoneWhenAllAreReadyAndNothingIsOpen() {
        var review = Review()
        #expect(!review.isDone)
        review.rounds = [ReviewRound(number: 1, date: Date(), kind: .full, provider: "", model: "", verdicts: [ReviewVerdict(reviewer: "A", verdict: .changes, summary: "")]),
                         ReviewRound(number: 2, date: Date(), kind: .again, provider: "", model: "", verdicts: [ReviewVerdict(reviewer: "A", verdict: .ready, summary: "")])]
        #expect(review.latestVerdicts.map(\.verdict) == [.ready])
        review.comments = [ReviewComment(round: 1, reviewer: "A", heading: "", kind: "gap", severity: .minor, message: "m")]
        #expect(!review.isDone)
        review.comments[0].status = .resolved
        #expect(review.isDone)
    }
}

struct ReviewRepeatTests {
    private func comment(_ round: Int, _ message: String, quote: String? = nil, heading: String = "Sessions", reviewer: String = "Editor") -> ReviewComment {
        ReviewComment(round: round, reviewer: reviewer, heading: heading, kind: "gap", severity: .minor, message: message, quote: quote)
    }

    @Test func aRepeatUpdatesTheEarlierComment() {
        var review = Review()
        let quoted = comment(1, "The text does not say why a session lasts 90 days.", quote: "The session lasts 90 days")
        let section = comment(1, "This section has no owner, no cost and no deadline for the decision.")
        review.add([quoted, section])
        review.comments[0].status = .addressed
        review.comments[0].edit = .addressed

        var again = comment(2, "Still no reason for the 90 days of a session.", quote: "session lasts 90 days.")
        again.suggestion = "session lasts 90 days, as the policy asks."
        review.add([again,
                    comment(2, "The section has no owner and no deadline for the decision.", heading: "sessions"),
                    comment(2, "The diagram shows a step that the text does not have."),
                    comment(2, "Still no reason for the 90 days of a session.", quote: "The session lasts 90 days", reviewer: "Decision Maker")])

        #expect(review.comments.map(\.id).prefix(2) == [quoted.id, section.id])
        #expect(review.comments.map(\.round) == [1, 1, 2, 2])
        // The reviewer read the edited text and still has the comment.
        #expect(review.comments[0].status == .open)
        #expect(review.comments[0].edit == nil)
        #expect(review.comments[0].message == "Still no reason for the 90 days of a session.")
        #expect(review.comments[0].suggestion == again.suggestion)
        #expect(review.comments[1].message == "The section has no owner and no deadline for the decision.")
        // Another finding and another reviewer are new comments.
        #expect(review.comments[3].reviewer == "Decision Maker")
    }

    @Test func aRepeatOfADismissedCommentIsDropped() {
        var review = Review()
        review.add([comment(1, "Say why a session lasts 90 days.", quote: "lasts 90 days"),
                    comment(1, "Name the owner of the sessions.", quote: "lasts 90 days")])
        review.comments[0].status = .dismissed
        review.comments[1].status = .resolved
        review.add([comment(2, "Say why a session lasts 90 days.", quote: "lasts 90 days")])
        #expect(review.comments.count == 2)
        #expect(review.comments[0].status == .dismissed)
        // A resolved comment is finished: the same problem is a new comment.
        review.add([comment(3, "Name the owner of the sessions.", quote: "lasts 90 days")])
        #expect(review.comments.map(\.round) == [1, 1, 3])
    }

    @Test func twoCommentsAboutOneQuoteStayTwo() {
        var review = Review()
        let first = [comment(1, "Say why a session lasts 90 days.", quote: "lasts 90 days"),
                     comment(1, "The policy in section 4 says 30 days for a session.", quote: "lasts 90 days")]
        review.add(first)
        review.add([comment(2, "Section 4 says 30 days for a session, not 90.", quote: "lasts 90 days"),
                    comment(2, "Say why a session lasts 90 days and not less.", quote: "lasts 90 days")])
        #expect(review.comments.map(\.id) == first.map(\.id))
        #expect(review.comments[0].message == "Say why a session lasts 90 days and not less.")
        // The edits of Suggest Fix have their comment's round and message.
        var fix = comment(1, "Say why a session lasts 90 days.", quote: "Users sign in again")
        fix.suggestion = "Users sign in again after 90 days"
        review.comments.append(fix)
        let merged = review.mergeRepeats()
        #expect(!merged)
        #expect(review.comments.count == 3)
    }

    @Test func aStoredReviewLosesItsRepeats() {
        var review = Review()
        review.comments = [comment(1, "Say why a session lasts 90 days.", quote: "lasts 90 days"),
                           comment(2, "Say why a session lasts 90 days, please.", quote: "lasts 90 days"),
                           comment(2, "The diagram shows a step that the text does not have."),
                           comment(3, "Why does a session last 90 days? Say why.", quote: "lasts 90 days")]
        review.comments[2].status = .addressed
        let ids = review.comments.map(\.id)
        let merged = review.mergeRepeats()
        #expect(merged)
        #expect(review.comments.map(\.id) == [ids[0], ids[2]])
        #expect(review.comments[0].message == "Why does a session last 90 days? Say why.")
        #expect(review.comments[1].status == .addressed)
        let again = review.mergeRepeats()
        #expect(!again)
    }
}

struct ReviewRequestTests {
    @Test @MainActor func buildsAFullReviewAndReviewAgain() throws {
        let text = "---\ntitle: Private\n---\n" + ReviewAnchoringTests.text
        let outline = ReviewOutline(text)
        let reviewer = Reviewer(name: "Editor", audience: "Managers", goal: "Decide", strictness: .gentle, focus: "- Plain words")
        let full = try ReviewSession.request(.full, reviewer: reviewer, earlier: [], outline: outline, text: text, language: nil).get()
        #expect(full.instructions.contains("Your name: Editor"))
        #expect(full.instructions.contains("Strictness: gentle"))
        #expect(full.instructions.contains("- Plain words"))
        #expect(!full.instructions.contains("{{"))
        let prompt = full.messages[0].text
        #expect(prompt.contains("2. Sign-in"))
        #expect(prompt.contains("Tokens expire"))
        #expect(!prompt.contains("title: Private"))
        #expect(full.instructions.contains("\"suggestion\""))
        #expect(full.instructions.contains("Most comments have no suggestion."))
        let edits = try ReviewSession.request(.full, reviewer: reviewer, earlier: [], outline: outline, text: text, language: nil, suggestsEdits: true).get()
        #expect(edits.instructions.contains("propose the edits"))
        #expect(!edits.instructions.contains("Most comments have no suggestion."))
        #expect(!edits.instructions.contains("{{"))
        #expect(full.maxTokens == 16_000)
        #expect(try ReviewSession.request(.full, reviewer: reviewer, earlier: [], outline: outline, text: text, language: nil, provider: .claudeCode).get().maxTokens == 32_000)

        let whole = ReviewComment(round: 2, reviewer: "Editor", heading: "", kind: "structure", severity: .major, message: "Say who signs in.")
        let fix = try ReviewSession.fixRequest(for: whole, reviewer: reviewer, outline: outline, text: text, language: nil).get()
        #expect(fix.instructions.contains("Your name: Editor"))
        #expect(!fix.instructions.contains("{{"))
        #expect(fix.messages[0].text.contains("Say who signs in."))
        #expect(fix.messages[0].text.contains("Tokens expire"))
        #expect(!fix.messages[0].text.contains("title: Private"))
        let answer: [String: Any] = ["edits": [["heading": 99, "quote": "Tokens expire", "suggestion": "Sessions end"],
                                               ["heading": 0, "quote": "not in the text at all", "suggestion": "x"],
                                               ["quote": "Tokens expire", "suggestion": "Tokens expire"]], "note": " Needs facts. "]
        let fixes = ReviewAnswer.fixes(answer, for: whole, outline: outline, text: text)
        #expect(fixes.map(\.suggestion) == ["Sessions end"])
        #expect(fixes.first?.message == "Say who signs in.")
        #expect(fixes.first?.anchor != nil)
        #expect(fixes.first?.round == 2)
        #expect(ReviewAnswer.fixNote(answer) == "Needs facts.")

        var dismissed = ReviewComment(round: 1, reviewer: "Editor", heading: "Rollout", kind: "gap", severity: .minor, message: "Say when.")
        dismissed.status = .dismissed
        dismissed.reason = "Out of scope."
        let again = try ReviewSession.request(.again, reviewer: reviewer, earlier: [dismissed], outline: outline, text: text, language: nil).get()
        #expect(again.instructions.contains("Most comments have no suggestion."))
        #expect(!again.instructions.contains("{{"))
        let user = again.messages[0].text
        #expect(user.contains("1. [dismissed] Section “Rollout”. Say when. The writer dismissed it: Out of scope."))
        #expect(user.contains("for everyone"))
        #expect(!user.contains("Tokens expire"))
    }
}
