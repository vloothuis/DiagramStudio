import Foundation
import Testing
@testable import DiagramStudio
@testable import DiagramStudioCore

struct MarkdownOutlineTests {
    private func parse(_ markdown: String) -> [MarkdownOutlineItem] { MarkdownOutlineParser().parse(markdown) }
    private func titles(_ markdown: String) -> [String] { parse(markdown).map(\.title) }

    @Test func findsATXHeadingsWithLevels() {
        let items = parse("# One\n\nText\n\n## Two ##\n### Three\n####### Seven\n#NoSpace\n    # Indented code")
        #expect(items.map(\.title) == ["One", "Two", "Three"])
        #expect(items.map(\.level) == [1, 2, 3])
        #expect(items.map(\.index) == [0, 1, 2])
        #expect(items.allSatisfy { $0.kind == .heading })
    }

    @Test func keepsHashesThatAreNotAClosingSequence() {
        #expect(titles("# C#\n## Issue #12 ##") == ["C#", "Issue #12"])
        #expect(titles("#\n## ##").map(\.isEmpty) == [true, true])
    }

    @Test func findsSetextHeadings() {
        let items = parse("Title\n=====\n\nFirst line\nsecond line\n---\n\nText")
        #expect(items.map(\.title) == ["Title", "First line second line"])
        #expect(items.map(\.level) == [1, 2])
    }

    @Test func thematicBreaksAndListsAreNotSetextHeadings() {
        #expect(parse("Text\n\n---\n\nMore").isEmpty)
        #expect(parse("- item\n---").isEmpty)
        #expect(parse("- item\nlazy line\n---").isEmpty)
        #expect(parse("> quote\n---").isEmpty)
        #expect(parse("| a |\n|---|").isEmpty)
    }

    @Test func ignoresHeadingsInCodeFences() {
        let markdown = "# Before\n\n```swift\n# not a heading\nText\n---\n```\n\n~~~~\n## nor this\n~~~\n~~~~~\n\n# After"
        #expect(titles(markdown) == ["Before", "After"])
    }

    @Test func anUnclosedFenceRunsToTheEnd() {
        #expect(titles("# Before\n```\n# Inside") == ["Before"])
    }

    @Test func findsHeadingsInBlockQuotes() {
        #expect(titles("> # Quoted\n> > ## Nested") == ["Quoted", "Nested"])
    }

    @Test func showsHeadingsAsPlainText() {
        #expect(titles("# **Bold** and *italic* `code`\n## A [link](https://example.com) here\n## snake_case and _emphasis_\n## Escaped \\*star\\*") == [
            "Bold and italic code", "A link here", "snake_case and emphasis", "Escaped *star*",
        ])
    }

    @Test func placesDiagramsInTheirSections() {
        let markdown = "```plantuml\nA -> B\n```\n\n# Design\n\n```plantuml\n@startuml\ntitle Login flow\nA -> B\n@enduml\n```\n\n## Details\n\n```plantuml\nC -> D\n```"
        let items = parse(markdown)
        #expect(items.map(\.title) == ["Diagram 1", "Design", "Login flow", "Details", "Diagram 3"])
        #expect(items.map(\.kind) == [.diagram, .heading, .diagram, .heading, .diagram])
        #expect(items.map(\.index) == [0, 0, 1, 1, 2])
        #expect(items.map(\.level) == [1, 1, 2, 2, 3])
    }

    @Test func readsDiagramTitles() {
        #expect(MarkdownOutlineParser.diagramTitle(in: "@startuml\n  Title   Order flow \nA -> B") == "Order flow")
        #expect(MarkdownOutlineParser.diagramTitle(in: "title: Colon") == "Colon")
        #expect(MarkdownOutlineParser.diagramTitle(in: "title\n  Block title\nend title") == "Block title")
        #expect(MarkdownOutlineParser.diagramTitle(in: "titles are not titles\nA -> B") == nil)
        #expect(MarkdownOutlineParser.diagramTitle(in: "A -> B") == nil)
    }

    @Test func readsMermaidTitles() {
        #expect(MarkdownOutlineParser.mermaidTitle(in: "---\ntitle: \"Order flow\"\nconfig:\n  theme: dark\n---\nflowchart TD") == "Order flow")
        #expect(MarkdownOutlineParser.mermaidTitle(in: "gantt\n    title Release plan\n    dateFormat YYYY-MM-DD") == "Release plan")
        #expect(MarkdownOutlineParser.mermaidTitle(in: "pie showData title Pets\n\"Dogs\" : 3") == "Pets")
        #expect(MarkdownOutlineParser.mermaidTitle(in: "---\nconfig: {}\n---\ngraph TD\nA[title x] --> B") == nil)
        #expect(MarkdownOutlineParser.mermaidTitle(in: "graph TD\nA --> B") == nil)
        #expect(MarkdownOutlineParser.mermaidTitle(in: "pie titles title Share  ") == "Share")
        #expect(MarkdownOutlineParser.mermaidTitle(in: "pies title Share\ntitle   \ntitle Next") == "Next")
    }

    @Test func listsMermaidDiagramsWithTheirTitles() {
        let items = parse("# Plan\n\n```mermaid\n---\ntitle: Flow\n---\ngraph TD\n```\n\n```mermaid\ngraph LR\n```\n\n```plantuml\ntitle Seq\n```")
        #expect(items.map(\.title) == ["Plan", "Flow", "Diagram 2", "Seq"])
        #expect(items.map(\.index) == [0, 0, 1, 2])
    }

    @Test func otherCodeBlocksAreNotDiagrams() {
        #expect(parse("```swift\ntitle Something\n```").isEmpty)
    }

    @Test func rangesCoverHeadingLinesAndDiagramBlocks() throws {
        let markdown = "Café 😀\n\n# Head\r\n\nPara\nline\n===\n\n```plantuml\nA -> B\n```\n"
        let text = markdown as NSString
        let items = parse(markdown)
        #expect(items.count == 3)
        #expect(text.substring(with: items[0].range) == "# Head")
        #expect(text.substring(with: items[1].range) == "Para\nline\n===")
        #expect(text.substring(with: items[2].range) == "```plantuml\nA -> B\n```")
    }

    @Test func itemIDsAreStableAndDistinct() {
        let items = parse("# A\n\n```plantuml\nA\n```")
        #expect(items.map(\.id) == ["heading-0", "diagram-0"])
    }

    @Test func mapsItemsToEditorTargets() throws {
        let items = parse("# Intro\n\n```plantuml\ntitle Flow\nA -> B\n```\n\n## \"Quoted\" step")
        #expect(items.map(\.target) == [
            MarkdownOutlineTarget(kind: "heading", index: 0, level: 1, text: "Intro"),
            MarkdownOutlineTarget(kind: "diagram", index: 0, level: 2, text: "Flow"),
            MarkdownOutlineTarget(kind: "heading", index: 1, level: 2, text: "\"Quoted\" step"),
        ])
        // The web editor receives the target as a JavaScript object literal.
        let json = try #require(items[2].target.json)
        let decoded = try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any]
        #expect(decoded?["kind"] as? String == "heading")
        #expect(decoded?["index"] as? Int == 1)
        #expect(decoded?["level"] as? Int == 2)
        #expect(decoded?["text"] as? String == "\"Quoted\" step")
    }
}
