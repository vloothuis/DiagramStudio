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

    /// pandoc is included with the GPL, and the notes of copyleft components
    /// say where their source code is published.
    @Test(.enabled(if: PandocEngine.isBundled)) func pandocIsIncludedWithItsSource() throws {
        let pandoc = try #require(notices.first { $0.name == "pandoc" })
        #expect(pandoc.bundled && pandoc.version == "3.10" && pandoc.folders == ["Pandoc"])
        #expect(pandoc.license == "GPL-2.0-or-later")
        #expect(pandoc.usedIn == ["Word and OpenDocument export"])
        #expect(pandoc.licenseText.contains("GNU GENERAL PUBLIC LICENSE") && pandoc.licenseText.contains("Version 2, June 1991"))
        let wrapper = try #require(notices.first { $0.name == "pandoc-wasm" })
        #expect(wrapper.license == "MIT" && wrapper.folders == ["Pandoc"])
        #expect(notices.contains { $0.name == "@bjorn3/browser_wasi_shim" && $0.license == "MIT OR Apache-2.0" })
        for name in ["pandoc", "Graphviz", "elkjs"] {
            let note = try #require(notices.first { $0.name == name }?.note)
            #expect(!note.contains("{sourceURL}") && note.contains("https://"), "\(name)")
        }
        let note = try #require(pandoc.note)
        let start = try #require(note.range(of: "available from ")).upperBound
        let sourceURL = note[start...].prefix { $0 != "," }
        #expect(sourceURL.hasPrefix("https://"))
        #expect(notices.first { $0.name == "Graphviz" }?.note?.contains(sourceURL) == true)
    }

    /// Without the Pandoc folder, as in the App Store build, the notices of
    /// pandoc and its loader are left out, and the others stay.
    @Test func leavesOutComponentsThatAreNotBundled() throws {
        let resources = FileManager.default.temporaryDirectory.appendingPathComponent("notices-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: resources.appendingPathComponent("Mermaid"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: resources) }
        let notices = try ThirdPartyNotices.load(resources: resources)
        #expect(notices.contains { $0.name == "mermaid" } && notices.contains { $0.name == "elkjs" })
        #expect(!notices.contains { $0.name == "pandoc" || $0.name == "pandoc-wasm" || $0.name == "Graphviz" })
        #expect(notices.allSatisfy { $0.folders.contains("Mermaid") || $0.folders.isEmpty })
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
