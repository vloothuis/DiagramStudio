import Foundation
import Testing
@testable import DiagramStudio
@testable import DiagramStudioCore

@MainActor
struct AgentDraftsTests {
    private func defaults() -> UserDefaults {
        let name = "AgentDraftsTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        return defaults
    }

    @Test func newestFirstArchiveAndLimit() {
        let store = defaults()
        let drafts = AgentDrafts(defaults: store)
        drafts.add(URL(fileURLWithPath: "/tmp/a.md"))
        drafts.add(URL(fileURLWithPath: "/tmp/b.md"))
        drafts.add(URL(fileURLWithPath: "/tmp/a.md"))
        #expect(drafts.active.map(\.name) == ["a.md", "b.md"])
        drafts.archive("/tmp/a.md")
        #expect(AgentDrafts(defaults: store).active.map(\.name) == ["b.md"])
        drafts.add(URL(fileURLWithPath: "/tmp/a.md"))
        #expect(drafts.active.count == 2)
        for index in 0..<50 { drafts.add(URL(fileURLWithPath: "/tmp/\(index).md")) }
        #expect(drafts.drafts.count == AgentDrafts.limit)
        drafts.archiveAll()
        #expect(AgentDrafts(defaults: store).drafts.isEmpty)
    }

    @Test func frontMatterValueIsPlainAndBounded() {
        let text = "---\ntitle: X\ncopy: 'slack'\nnested:\n  copy: png\nlong: \(String(repeating: "y", count: 500))\n---\n"
        let frontMatter = MarkdownFrontMatter(text)
        #expect(frontMatter?.value(forKey: "copy") == "slack")
        #expect(frontMatter?.value(forKey: "long")?.count == 200)
        #expect(frontMatter?.value(forKey: "missing") == nil)
        #expect(MarkdownFrontMatter("---\nanchor: &a !!python/object x\n---\n")?.value(forKey: "anchor") == "&a !!python/object x")
        #expect(MarkdownFrontMatter("+++\ncopy = \"slack\"\n+++\n")?.value(forKey: "copy") == nil)
    }
}
