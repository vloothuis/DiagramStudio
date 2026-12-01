import DiagramStudioCore
import Foundation
import Testing
@testable import DiagramStudio

struct DiagramActionTests {
    @Test func parsesTitledCandidates() {
        let answer = """
        ### Left to right
        ```mermaid
        flowchart LR
          A --> B
        ```

        ### Top to bottom
        ```mermaid
        flowchart TB
          A --> B
        ```
        **Same again**
        ```
        flowchart LR
          A --> B
        ```
        ```
        ```
        """
        let parsed = DiagramCandidates.parse(answer)
        #expect(parsed.map(\.title) == ["Left to right", "Top to bottom"])
        #expect(parsed.first?.code == "flowchart LR\n  A --> B")
    }

    @Test func keepsAtMostThreeCandidates() {
        let answer = (1...5).map { "## \($0)\n```\ngraph TD\nA\($0)\n```" }.joined(separator: "\n")
        #expect(DiagramCandidates.parse(answer).count == DiagramCandidates.limit)
        let long = "```\n" + String(repeating: "x", count: DiagramCandidates.maxLength + 1) + "\n```"
        #expect(DiagramCandidates.parse(long).isEmpty)
    }

    @Test func selectsWholeLines() throws {
        let text = "@startuml\nA -> B\nB -> C\n@enduml\n"
        // From inside "A -> B" to inside "B -> C".
        let range = try #require(DiagramCandidates.lineRange(in: text, anchor: 12, head: 18))
        #expect((text as NSString).substring(with: range) == "A -> B\nB -> C")
        // A selection that ends at the start of a line leaves that line out.
        let line = try #require(DiagramCandidates.lineRange(in: text, anchor: 10, head: 17))
        #expect((text as NSString).substring(with: line) == "A -> B")
        #expect(DiagramCandidates.lineRange(in: text, anchor: 5, head: 5) == nil)
        #expect(DiagramCandidates.lineRange(in: text, anchor: 0, head: (text as NSString).length) == nil)
        #expect(DiagramCandidates.lineRange(in: text, anchor: 3, head: 40) == nil)
    }

    @Test func splicesTheCandidate() throws {
        let text = "@startuml\nA -> B\nB -> C\n@enduml\n"
        let range = try #require(DiagramCandidates.lineRange(in: text, anchor: 12, head: 18))
        #expect(DiagramCandidates.splice(text, range: range, with: "A -> C\n") == "@startuml\nA -> C\n@enduml\n")
        #expect(DiagramCandidates.splice(text, range: nil, with: "@startuml\nX\n@enduml") == "@startuml\nX\n@enduml\n")
        // Emoji count as two UTF-16 units, as in the editor.
        let emoji = "graph TD\n😀 --> B\nC\n"
        let second = try #require(DiagramCandidates.lineRange(in: emoji, anchor: 10, head: 11))
        #expect(DiagramCandidates.splice(emoji, range: second, with: "D") == "graph TD\nD\nC\n")
        #expect(DiagramCandidates.sameCode("A\n\n  B ", "A\nB"))
    }

    @Test func customActionsAreLimitedAndStored() throws {
        let defaults = try #require(UserDefaults(suiteName: "DiagramActionTests-\(UUID().uuidString)"))
        let long = CustomDiagramAction(name: String(repeating: "n", count: 100), instruction: " Do it. ")
        let empty = CustomDiagramAction(name: "Empty", instruction: "  ")
        let valid = CustomDiagramAction.valid([long, empty])
        #expect(valid.count == 1)
        #expect(valid.first?.name.count == CustomDiagramAction.maxName)
        #expect(valid.first?.instruction == "Do it.")
        CustomDiagramAction.save([long, empty], to: defaults)
        #expect(CustomDiagramAction.load(defaults) == [long, empty])
        let action = DiagramAction(valid[0])
        #expect(action.kind == .custom && action.title == valid[0].name && !action.wholeDiagram)
        #expect(DiagramAction.alternatives.wholeDiagram)
    }

    @Test func promptHoldsTheTaskAndTheSelection() throws {
        let request = try AssistantPrompts.request("diagram-action", ["engine": "Mermaid", "fence": "mermaid", "count": "3", "scope": "Scope.",
                                                                      "instruction": "Simplify.", "source": "graph TD\nA-->B", "selection": "SEL"], language: nil)
        #expect(request.instructions.contains("Give 3 different candidates"))
        let user = try #require(request.messages.first?.text)
        #expect(user.contains("Task: Simplify.") && user.contains("```mermaid\ngraph TD\nA-->B\n```") && user.contains("SEL"))
    }
}
