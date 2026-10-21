import Foundation
import Testing
@testable import DiagramStudio
import DiagramStudioCore

struct ThirdPartyNoticesTests {
    private let notices = (try? ThirdPartyNotices.load()) ?? []

    @Test func loadsTheBundledNotices() throws {
        let notices = try ThirdPartyNotices.load()
        #expect(notices.count > 100)
        #expect(Set(notices.map(\.id)).count == notices.count)
        for name in ["mermaid", "@plantuml/core", "Viz.js", "Graphviz", "Expat", "@milkdown/crepe", "prosemirror-search", "@codemirror/view", "dompurify", "micromark", "C4-PlantUML", "DomainStory-PlantUML"] {
            #expect(notices.contains { $0.name == name && $0.bundled }, "\(name) is missing")
        }
    }

    @Test func everyBundledComponentHasItsLicence() {
        for notice in notices where notice.bundled {
            #expect(!notice.license.isEmpty, "\(notice.name) has no licence name")
            #expect(notice.licenseText.count > 200, "\(notice.name) has no licence text")
            #expect(!notice.usedIn.isEmpty, "\(notice.name) has no use")
        }
    }

    @Test func everyComponentLinksToItsProject() {
        for notice in notices {
            #expect(notice.projectURL != nil, "\(notice.name) has no web page: \(notice.url)")
        }
    }

    @Test func notesSayWhereTheSourceOfGraphvizIs() throws {
        let graphviz = try #require(notices.first { $0.name == "Graphviz" })
        #expect(graphviz.license == "EPL-1.0")
        #expect(graphviz.note?.contains("https://gitlab.com/graphviz/graphviz") == true)
        #expect(graphviz.licenseText.hasPrefix("Eclipse Public License - v 1.0"))
    }

    @Test func pandocIsDownloadedNotIncluded() throws {
        let pandoc = try #require(notices.first { $0.name == "pandoc" })
        #expect(!pandoc.bundled)
        #expect(pandoc.license == "GPL-2.0-or-later")
        #expect(pandoc.note?.contains("does not include pandoc") == true)
    }

    @Test func searchMatchesNamesLicencesAndUses() {
        #expect(ThirdPartyNotices.filter(notices, query: "").count == notices.count)
        #expect(ThirdPartyNotices.filter(notices, query: "  GRAPHVIZ ").map(\.name) == ["Graphviz"])
        #expect(ThirdPartyNotices.filter(notices, query: "epl").map(\.name).contains("Smetana"))
        #expect(ThirdPartyNotices.filter(notices, query: "mermaid diagrams").contains { $0.name == "d3-shape" })
        #expect(ThirdPartyNotices.filter(notices, query: "no such component").isEmpty)
    }

    @Test func failsForAMissingOrBrokenFile() throws {
        #expect(throws: (any Error).self) { try ThirdPartyNotices.load(from: nil) }
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("notices-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: file) }
        try Data(#"{"components": [{"name": "x"}]}"#.utf8).write(to: file)
        #expect(throws: DecodingError.self) { try ThirdPartyNotices.load(from: file) }
    }

    /// The About panel's link opens the Acknowledgements window.
    @Test func creditsLinkToTheWindow() throws {
        let credits = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Resources/Credits.rtf")
        let text = try String(contentsOf: credits, encoding: .utf8)
        #expect(text.contains("diagramstudio://\(AcknowledgementsView.urlHost)"))
        let plist = try #require(NSDictionary(contentsOf: credits.deletingLastPathComponent().appendingPathComponent("Info.plist")))
        let types = try #require(plist["CFBundleURLTypes"] as? [[String: Any]])
        #expect(types.contains { ($0["CFBundleURLSchemes"] as? [String])?.contains("diagramstudio") == true })
    }
}
