import Foundation
import Testing
@testable import DiagramStudio
@testable import DiagramStudioCore

struct MarkdownDiagramParserTests {
    private func parse(_ markdown: String) -> [MarkdownDiagramBlock] { MarkdownDiagramParser().parse(markdown) }

    @Test func findsBacktickFence() throws {
        let markdown = "Intro\n\n```plantuml\n@startuml\nA -> B\n@enduml\n```\n\nOutro"
        let blocks = parse(markdown)
        #expect(blocks.count == 1)
        let block = try #require(blocks.first)
        #expect(block.id == 0)
        #expect(block.code == "@startuml\nA -> B\n@enduml")
        let text = markdown as NSString
        #expect(text.substring(with: block.range) == block.code)
        #expect(text.substring(with: block.blockRange) == "```plantuml\n@startuml\nA -> B\n@enduml\n```")
    }

    @Test func findsTildeAndLongerFences() {
        let blocks = parse("~~~plantuml\nA -> B\n~~~\n\n````plantuml\nC -> D\n````")
        #expect(blocks.map(\.code) == ["A -> B", "C -> D"])
        #expect(blocks.map(\.id) == [0, 1])
    }

    @Test func closingFenceMustMatchOpeningFence() {
        // A ``` line inside a ```` block does not close it.
        #expect(parse("````plantuml\nA -> B\n```\nC -> D\n````").map(\.code) == ["A -> B\n```\nC -> D"])
        #expect(parse("```plantuml\nA -> B\n~~~").isEmpty)
    }

    @Test func infoStringIsCaseInsensitiveAndAllowsAttributes() {
        #expect(parse("```PlantUML\nA\n```").count == 1)
        #expect(parse("``` plantuml title=x\nA\n```").count == 1)
        #expect(parse("```plantumlx\nA\n```").isEmpty)
    }

    @Test func ignoresOtherLanguages() {
        #expect(parse("```swift\nlet a = 1\n```\n\n```mermaidx\ngraph TD\n```").isEmpty)
    }

    @Test func findsMermaidFencesInOrderWithTheirRenderer() {
        let blocks = parse("```mermaid\ngraph TD\n```\n\n```plantuml\nA -> B\n```\n\n~~~ Mermaid\npie\n~~~")
        #expect(blocks.map(\.code) == ["graph TD", "A -> B", "pie"])
        #expect(blocks.map(\.renderer) == ["mermaid", "plantuml", "mermaid"])
        #expect(blocks.map(\.id) == [0, 1, 2])
    }

    /// Only `plantuml` is recognised; `puml` fences stay plain code blocks.
    @Test func doesNotRecognisePumlInfoString() {
        #expect(parse("```puml\nA -> B\n```").isEmpty)
    }

    @Test func allowsIndentedFences() {
        #expect(parse("  ```plantuml\n  A -> B\n  ```").map(\.code) == ["  A -> B"])
    }

    @Test func ignoresUnterminatedFence() {
        #expect(parse("```plantuml\nA -> B\n").isEmpty)
        #expect(parse("```plantuml\nA -> B").isEmpty)
    }

    @Test func handlesCRLFLineEndings() throws {
        let markdown = "Intro\r\n```plantuml\r\nA -> B\r\nC -> D\r\n```\r\nOutro"
        let block = try #require(parse(markdown).first)
        #expect(block.code == "A -> B\r\nC -> D")
        #expect((markdown as NSString).substring(with: block.blockRange) == "```plantuml\r\nA -> B\r\nC -> D\r\n```")
    }

    @Test func findsEmptyBlocks() throws {
        let markdown = "Intro\n```plantuml\n```\nOutro"
        let block = try #require(parse(markdown).first)
        #expect(block.code == "")
        #expect(block.range == NSRange(location: ("Intro\n```plantuml\n" as NSString).length, length: 0))
        #expect((markdown as NSString).substring(with: block.blockRange) == "```plantuml\n```")
        #expect(parse("```plantuml\n\n```").map(\.code) == [""])
    }

    @Test func rangesUseUTF16Offsets() throws {
        let markdown = "Café 😀\n```plantuml\nA -> B\n```"
        let block = try #require(parse(markdown).first)
        #expect((markdown as NSString).substring(with: block.range) == "A -> B")
        #expect(block.blockRange.location == ("Café 😀\n" as NSString).length)
    }
}
