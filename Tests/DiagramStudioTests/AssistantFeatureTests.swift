import DiagramStudioCore
import Foundation
import Testing
@testable import DiagramStudio

struct AssistantPromptTests {
    @Test func parsesAndFillsPromptFiles() {
        let sections = AssistantPromptFiles.parse("## system\nYou fix {{engine}}.\n## user\n{{source}}\n")
        #expect(sections["system"] == "You fix {{engine}}.")
        #expect(sections["user"] == "{{source}}")
        // One pass: a value that holds a placeholder stays as it is.
        #expect(AssistantPromptFiles.fill("{{a}} and {{b}}", ["a": "{{b}}", "b": "two"]) == "{{b}} and two")
        #expect(AssistantPromptFiles.fill("{{missing}}", [:]) == "{{missing}}")
    }

    @Test func everyFeatureHasItsPrompt() throws {
        for name in ["fix-diagram", "describe-diagram", "finding-hint", "finding-rewrites", "suggest-words", "sentence-help",
                     "plan-points", "plan-coverage", "checker", "ghost-text", "review", "review-again", "diagram-action"] {
            let sections = try #require(AssistantPromptFiles.sections(name), "\(name)")
            #expect(sections["system"]?.isEmpty == false, "\(name)")
            #expect(sections["user"]?.isEmpty == false, "\(name)")
        }
        #expect(AssistantPromptFiles.sections("fix-diagram")?["retry"] != nil)
        #expect(AssistantPromptFiles.sections("sentence-help")?["answer"] != nil)
    }

    @Test func asksForTheTextsLanguage() throws {
        let dutch = try AssistantPrompts.request("suggest-words", ["sentence": "Het werkt.", "text": "werkt"], language: .init(code: "nl"))
        #expect(dutch.instructions.contains("The text is in Dutch."))
        #expect(dutch.instructions.contains("B1"))
        #expect(dutch.messages.first?.text.contains("“werkt”") == true)
        let english = try AssistantPrompts.request("suggest-words", ["sentence": "It works.", "text": "works"], language: .init(code: "en"))
        #expect(english.instructions.contains("The text is in English."))
        #expect(!english.instructions.contains("B1"))
        let unknown = try AssistantPrompts.request("suggest-words", ["sentence": "", "text": ""], language: .init(code: "und"))
        #expect(!unknown.instructions.contains("The text is in"))
    }

    @Test func findsTheSentenceOfARange() {
        let paragraph = "The first sentence is short. The second one has the word. A third ends it."
        let word = (paragraph as NSString).range(of: "word")
        #expect(AssistantPrompts.sentence(in: paragraph, from: word.location, to: NSMaxRange(word)) == "The second one has the word.")
        // A cursor at the end belongs to the last sentence.
        #expect(AssistantPrompts.sentence(in: paragraph, from: paragraph.utf16.count, to: paragraph.utf16.count) == "A third ends it.")
        // A selection over two sentences gives both.
        let from = (paragraph as NSString).range(of: "short").location
        #expect(AssistantPrompts.sentence(in: paragraph, from: from, to: word.location) == "The first sentence is short. The second one has the word.")
    }
}

struct AssistantReplyTests {
    @Test func readsCodeFromAFence() {
        #expect(AssistantReplies.code(in: "Here it is:\n```mermaid\nflowchart TD\n  A --> B\n```\nDone.") == "flowchart TD\n  A --> B")
        #expect(AssistantReplies.code(in: "  @startuml\nA -> B\n@enduml\n") == "@startuml\nA -> B\n@enduml")
    }

    @Test func readsJSONWithTextAround() {
        let options = AssistantReplies.options(in: "Sure!\n```json\n[{\"text\": \"quick\", \"note\": \"neutral\"}, {\"text\": \"quick\"}, {\"text\": \" \"}]\n```",
                                               noteKey: "note")
        #expect(options.map(\.text) == ["quick"])
        #expect(options.first?.note == "neutral")
        // Some models wrap the list in an object.
        #expect(AssistantReplies.objects(in: "{\"options\": [{\"text\": \"a\"}, {\"text\": \"b\"}]}").count == 2)
        #expect(AssistantReplies.objects(in: "Words: [{\"text\": \"a\"}] and more").count == 1)
        #expect(AssistantReplies.objects(in: "no JSON here").isEmpty)
    }

    @Test func plainAnswersLoseQuotes() {
        #expect(AssistantReplies.plain("“and then the tests”") == "and then the tests")
        #expect(AssistantReplies.plain("\"so that\"\n") == "so that")
    }
}

struct LineDiffTests {
    @Test func marksChangedLines() {
        let lines = LineDiff.lines(from: "a\nb\nc\nd", to: "a\nB\nc\nd\ne")
        #expect(lines.map(\.kind) == [.kept, .removed, .added, .kept, .kept, .added])
        #expect(lines.filter { $0.kind == .added }.map(\.text) == ["B", "e"])
        #expect(lines.filter { $0.kind == .removed }.map(\.text) == ["b"])
        #expect(Set(lines.map(\.id)).count == lines.count)
    }

    @Test func keepsTheEndingOfTheOldText() {
        #expect(LineDiff.keepingEnding(of: "a\nb\n", "a\nB") == "a\nB\n")
        #expect(LineDiff.keepingEnding(of: "a\nb", "a\nB\n\n") == "a\nB")
    }

    @Test func sameTextKeepsEachLine() {
        #expect(LineDiff.lines(from: "x\ny", to: "x\ny").allSatisfy { $0.kind == .kept })
    }
}

@MainActor
struct AssistantDiagramLoopTests {
    final class Calls: @unchecked Sendable {
        var requests: [AssistantRequest] = []
        var answers: [String]
        init(_ answers: [String]) { self.answers = answers }
    }

    private func loop(_ calls: Calls, renders: @escaping (String) -> Bool) -> AssistantDiagramLoop {
        AssistantDiagramLoop(send: { request in
            calls.requests.append(request)
            return calls.answers.removeFirst()
        }, render: { source in
            guard renders(source) else { throw RendererError.renderFailed("Syntax error in \(source)") }
            return "<svg/>"
        })
    }

    @Test func sendsTheErrorBackUntilItRenders() async throws {
        let calls = Calls(["```\nbad\n```", "```\ngood\n```"])
        let result = try await loop(calls, renders: { $0 == "good" }).run(AssistantRequest(instructions: "i", prompt: "p")) { "Error: \($0)" }
        #expect(result == .init(source: "good", svg: "<svg/>", attempts: 2))
        let second = try #require(calls.requests.last)
        #expect(second.messages.map(\.role) == [.user, .assistant, .user])
        #expect(second.messages.last?.text.contains("Syntax error in bad") == true)
    }

    @Test func givesUpAfterItsTries() async {
        let calls = Calls(["one", "two", "three"])
        await #expect(throws: AssistantDiagramLoop.Failure.self) {
            try await loop(calls, renders: { _ in false }).run(AssistantRequest(instructions: "i", prompt: "p")) { $0 }
        }
        #expect(calls.requests.count == 3)
    }

    @Test func theSameCodeIsNoFix() async {
        let calls = Calls(["A -> B", "A -> B", "  A -> B  "])
        await #expect(throws: AssistantDiagramLoop.Failure.unchanged) {
            try await loop(calls, renders: { _ in false }).run(AssistantRequest(instructions: "i", prompt: "p"), original: "A -> B") { $0 }
        }
    }
}

struct AssistantCheckerTests {
    let markdown = """
    ---
    title: Notes
    ---
    # Heading

    The service sends it to the queue.
    It retries later.

    ```mermaid
    flowchart TD
    ```

    | a | b |

    Another paragraph here.
    """

    @Test func readsProseParagraphsOnly() {
        let paragraphs = AssistantChecker.paragraphs(of: markdown)
        #expect(paragraphs.map(\.text) == ["The service sends it to the queue.\nIt retries later.", "Another paragraph here."])
        #expect(paragraphs.map(\.line) == [6, 15])
        #expect(paragraphs[0].hash == AssistantChecker.hash(paragraphs[0].text))
    }

    @Test func splitsLongDocumentsIntoBatches() {
        let paragraphs = (1...5).map { AssistantChecker.Paragraph(line: $0, text: String(repeating: "a", count: 40), hash: "\($0)") }
        #expect(AssistantChecker.batches(paragraphs, limit: 100).map(\.count) == [2, 2, 1])
        #expect(AssistantChecker.prompt(Array(paragraphs.prefix(2))).hasPrefix("[1] aaaa"))
    }

    @Test func placesFindingsAtTheirQuotes() {
        let paragraphs = AssistantChecker.paragraphs(of: markdown)
        let answer = """
        [{"paragraph": 1, "quote": "It retries", "kind": "unclear", "message": "What does “it” refer to?"},
         {"paragraph": 2, "quote": "not in the text", "kind": "claim", "message": "Gone."},
         {"paragraph": 9, "quote": "x", "kind": "claim", "message": "No such paragraph."}]
        """
        let cache = AssistantChecker.findings(in: answer, for: paragraphs)
        // Each paragraph of the batch has an entry, so it is not sent again.
        #expect(cache.count == 2)
        #expect(cache[paragraphs[1].hash] == [])
        let findings = AssistantChecker.documentFindings(paragraphs, cache: cache)
        #expect(findings.count == 1)
        #expect(findings.first?.line == 7)
        #expect(findings.first?.column == 1)
        #expect(findings.first?.endColumn == 10)
        #expect(findings.first?.severity == .note)
        #expect(findings.first?.rule == nil)
    }
}
