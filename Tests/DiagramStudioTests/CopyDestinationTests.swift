import AppKit
import Foundation
import Testing
@testable import DiagramStudio
@testable import DiagramStudioCore

struct CopyDestinationTests {
    @Test func githubKeepsMermaidAndReplacesPlantUML() {
        let markdown = "# Title\n\n```mermaid\ngraph TD; A-->B\n```\n\n```plantuml\n@startuml\nA -> B\n@enduml\n```\n\nEnd\n"
        let output = GitHubMarkdown.convert(markdown)
        #expect(output.contains("```mermaid\ngraph TD; A-->B\n```"))
        #expect(output.contains("</summary>\n\n```plantuml\n@startuml"))
        #expect(output.contains("> [!NOTE]"))
        #expect(output.contains("<details>"))
        #expect(output.contains("A -> B"))
        #expect(output.hasPrefix("# Title") && output.hasSuffix("End\n"))
    }

    @Test func githubFenceIsLongerThanBackticksInSource() {
        let note = GitHubMarkdown.note(for: "A -> B : ````code````")
        #expect(note.contains("`````plantuml\n"))
    }

    @Test func githubKeepsIndentInLists() {
        let output = GitHubMarkdown.convert("- item\n\n  ```plantuml\n  A -> B\n  ```\n")
        #expect(output.contains("\n  <details>"))
    }

    @Test func diagramFileForGitHub() async throws {
        let mermaid = try #require(DiagramSource("graph TD; A-->B", renderer: "mermaid"))
        let item = try await CopyForDestination.item(for: .diagram(mermaid), destination: .github, registry: RendererRegistry())
        #expect(item.string(forType: .string) == "```mermaid\ngraph TD; A-->B\n```\n")
        let plantuml = try #require(DiagramSource("A -> B", renderer: "plantuml"))
        let note = try await CopyForDestination.item(for: .diagram(plantuml), destination: .github, registry: RendererRegistry())
        #expect(note.string(forType: .string)?.contains("<details>") == true)
    }

    @Test func imagesOfMarkdownNeedADiagram() async {
        await #expect(throws: CopyForDestinationError.self) {
            _ = try await CopyForDestination.item(for: .markdown("Text", folder: nil), destination: .png, registry: RendererRegistry())
        }
    }

    @Test func imageTagEscapesAlt() {
        let tag = CopyForDestination.imageTag(Data(), alt: "\"><script>")
        #expect(!tag.contains("<script>"))
    }

    @Test func storeRemembersPerPathAndLimits() throws {
        let defaults = try #require(UserDefaults(suiteName: "CopyDestinationTests-\(UUID())"))
        let store = CopyDestinationStore(defaults: defaults)
        let a = URL(fileURLWithPath: "/tmp/a.md"), b = URL(fileURLWithPath: "/tmp/b.md")
        #expect(store.destination(for: a) == .github)
        store.remember(.slack, for: a)
        store.remember(.svg, for: b)
        #expect(store.destination(for: a) == .slack)
        #expect(store.destination(for: b) == .svg)
        // Untitled documents get the last pick.
        #expect(store.destination(for: nil) == .svg)
        for index in 0..<CopyDestinationStore.limit { store.remember(.png, for: URL(fileURLWithPath: "/tmp/\(index).md")) }
        #expect((defaults.array(forKey: CopyDestinationStore.pathsKey)?.count ?? 0) == CopyDestinationStore.limit)
        #expect(store.destination(for: a) == .png)
    }

    @Test func onlyMermaidRendersOnGitHub() {
        #expect(CopyDestination.github.rendersSource(of: "mermaid"))
        #expect(!CopyDestination.github.rendersSource(of: "plantuml"))
    }
}
