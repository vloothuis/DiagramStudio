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

    /// The bundled dot shows only when the app contains it. The native
    /// image is downloaded, not bundled, and says so.
    @Test func listsTheBundledDotAndTheDownloadedPlantUML() throws {
        let contents = FileManager.default.temporaryDirectory.appendingPathComponent("contents-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: contents) }
        #expect(try !ThirdPartyNotices.load(contents: contents).contains { $0.name == "Graphviz dot" })
        try FileManager.default.createDirectory(at: contents.appendingPathComponent("Helpers"), withIntermediateDirectories: true)
        try Data().write(to: contents.appendingPathComponent("Helpers/dot"))
        let notices = try ThirdPartyNotices.load(contents: contents)
        let dot = try #require(notices.first { $0.name == "Graphviz dot" })
        #expect(dot.bundled && dot.license == "EPL-1.0" && dot.version == PlantUMLNativeEngine.graphvizVersion && dot.group == "PlantUML")
        let plantUML = try #require(notices.first { $0.name == "PlantUML native image" })
        #expect(!plantUML.bundled && plantUML.license.hasPrefix("GPL") && plantUML.version == PlantUMLNativeRelease.version)
        #expect(plantUML.note?.contains("does not include") == true)
        #expect(plantUML.licenseText.contains("GNU GENERAL PUBLIC LICENSE"))
    }

    /// Vale shows only when the app contains it, with the licences of the
    /// Go modules in it.
    @Test func listsTheBundledVale() throws {
        let contents = FileManager.default.temporaryDirectory.appendingPathComponent("contents-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: contents) }
        #expect(try !ThirdPartyNotices.load(contents: contents).contains { $0.name == "Vale" })
        try FileManager.default.createDirectory(at: contents.appendingPathComponent("Helpers"), withIntermediateDirectories: true)
        try Data().write(to: contents.appendingPathComponent("Helpers/vale"))
        let vale = try #require(try ThirdPartyNotices.load(contents: contents).first { $0.name == "Vale" })
        #expect(vale.bundled && vale.license == "MIT" && vale.version == BuiltInVale.version && vale.group == "Vale")
        #expect(vale.usedIn == ["Checks"])
        #expect(vale.licenseText.contains("== github.com/jdkato/go-tree-sitter-julia v0.1.0 =="))
        #expect(vale.licenseText.contains("== Go standard library and runtime =="))
        #expect(vale.note?.contains("https://github.com/vale-cli/vale/tree/v\(BuiltInVale.version)") == true)
    }

    @Test func searchMatchesNamesLicencesAndUses() {
        #expect(ThirdPartyNotices.filter(notices, query: "").count == notices.count)
        #expect(ThirdPartyNotices.filter(notices, query: "  GRAPHVIZ ").map(\.name) == ["Graphviz"])
        #expect(ThirdPartyNotices.filter(notices, query: "epl").map(\.name).contains("Smetana"))
        #expect(ThirdPartyNotices.filter(notices, query: "mermaid diagrams").contains { $0.name == "d3-shape" })
        #expect(ThirdPartyNotices.filter(notices, query: "no such component").isEmpty)
    }

    /// Every component is in one group, each group names its main component,
    /// and each group lists every licence text of its components once.
    @Test func groupsComponentsByWhatShips() throws {
        let catalog = try ThirdPartyNotices.catalog()
        #expect(catalog.groups.map(\.name) == ["Mermaid", "PlantUML", "Milkdown and ProseMirror", "CodeMirror", "unified, remark and micromark", "pandoc", "DOMPurify", "swift-textanchor"]
            || !PandocEngine.isBundled)
        let grouped = catalog.groups.flatMap(\.components)
        #expect(grouped.count == catalog.notices.count && Set(grouped) == Set(catalog.notices.map(\.name)))
        for group in catalog.groups {
            #expect(catalog.notices(in: group).allSatisfy { $0.group == group.name }, "\(group.name)")
            #expect(group.main.map { group.components.contains($0) } == true, "\(group.name) has no main component")
            #expect(group.projectURL != nil, "\(group.name)")
            let licensed = group.licenses.flatMap(\.components)
            #expect(licensed.count == Set(licensed).count, "\(group.name) lists a component twice")
            #expect(Set(licensed) == Set(catalog.notices(in: group).filter { !$0.licenseText.isEmpty }.map(\.name)), "\(group.name)")
            #expect(Set(group.licenses.map(\.text)).count == group.licenses.count, "\(group.name) repeats a text")
        }
        let mermaid = try #require(catalog.groups.first { $0.name == "Mermaid" })
        #expect(["d3-shape", "elkjs", "cytoscape", "@mermaid-js/parser"].allSatisfy { mermaid.components.contains($0) })
        #expect(catalog.version(of: mermaid) == catalog.notice(named: "mermaid")?.version)
        // The 23 MIT texts of the Mermaid bundle that differ only in their
        // copyright lines show once, and their copyright lines show apart.
        let mit = try #require(mermaid.licenses.first { $0.license == "MIT" })
        #expect(mit.components.count > 10 && !mit.text.contains("Copyright (c)"))
        #expect(catalog.copyright(of: mit.components).count >= mit.components.count / 2)
        let plantUML = try #require(catalog.groups.first { $0.name == "PlantUML" })
        #expect(["@plantuml/core", "Graphviz", "Viz.js", "Smetana", "C4-PlantUML"].allSatisfy { plantUML.components.contains($0) })
        #expect(catalog.groups.first { $0.name == "CodeMirror" }?.components.contains("@lezer/highlight") == true)
        #expect(catalog.groups.first { $0.name == "Milkdown and ProseMirror" }?.components.contains("prosemirror-view") == true)
        #expect(catalog.licenses(of: mermaid).first == "ISC")
    }

    /// Without the Pandoc folder the pandoc group is left out too.
    @Test func leavesOutGroupsThatAreNotBundled() throws {
        let resources = FileManager.default.temporaryDirectory.appendingPathComponent("notices-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: resources.appendingPathComponent("Mermaid"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: resources) }
        let catalog = try ThirdPartyNotices.catalog(resources: resources)
        #expect(catalog.groups.map(\.name) == ["Mermaid", "DOMPurify"])
        #expect(catalog.groups.allSatisfy { group in group.licenses.allSatisfy { $0.components.allSatisfy { catalog.notice(named: $0) != nil } } })
    }

    @Test func searchShowsGroupsWithTheirMatches() throws {
        let catalog = try ThirdPartyNotices.catalog()
        #expect(catalog.filtered("").count == catalog.groups.count)
        let graphviz = catalog.filtered(" graphviz")
        #expect(graphviz.map(\.group.name) == ["PlantUML"] && graphviz.first?.notices.map(\.name) == ["Graphviz"])
        // A group's name shows all its components.
        let codeMirror = catalog.filtered("CodeMirror")
        #expect(codeMirror.first { $0.group.name == "CodeMirror" }?.notices.count == catalog.groups.first { $0.name == "CodeMirror" }?.components.count)
        #expect(catalog.filtered("no such component").isEmpty)
    }

    @Test func reflowsHardWrappedLicences() {
        let mit = """
        MIT License

        Permission is hereby granted, free of charge, to any person obtaining a copy
        of this software and associated documentation files (the "Software"), to deal
        in the Software without restriction, including without limitation the rights
        to use, copy, modify, merge, publish, distribute, sublicense, and/or sell non-
        exclusive copies.

        The above copyright notice shall be included in all copies.
        """
        let paragraphs = LicenseText.paragraphs(mit)
        #expect(paragraphs.map(\.lines.count) == [1, 1, 1])
        #expect(paragraphs[1].lines[0].hasPrefix("Permission is hereby granted, free of charge, to any person obtaining a copy of this software"))
        #expect(paragraphs[1].lines[0].hasSuffix("sell non-exclusive copies."))
        #expect(paragraphs.allSatisfy { $0.startsBlock })
    }

    @Test func keepsListsTitlesAndLayout() {
        let text = """
        \t\t    GNU GENERAL PUBLIC LICENSE
        \t\t       Version 2, June 1991

        Redistribution and use in source and binary forms, with or without
        modification, are permitted provided that the following conditions are met:
        1. Redistributions of source code must retain the above copyright notice,
           this list of conditions and the following disclaimer.
        2. Redistributions in binary form must reproduce the above copyright
           notice.

        Name          Version     License
        foo           1.0         MIT
        bar           2.0         ISC

        John Doe
        1 Main Street
        Springfield
        """
        let paragraphs = LicenseText.paragraphs(text)
        #expect(paragraphs.map(\.kind) == [.title, .title, .text, .listItem, .listItem, .preformatted, .text])
        #expect(paragraphs[0].lines == ["GNU GENERAL PUBLIC LICENSE"])
        #expect(paragraphs[3].lines == ["1. Redistributions of source code must retain the above copyright notice, this list of conditions and the following disclaimer."])
        #expect(paragraphs[3].indent == 0 && !paragraphs[3].startsBlock)
        #expect(paragraphs[5].lines[1] == "foo           1.0         MIT")
        // Short lines, such as an address, keep their breaks.
        #expect(paragraphs[6].lines == ["John Doe", "1 Main Street", "Springfield"])
    }

    /// Licences written in Markdown, such as the EPL of elkjs, lose their
    /// marks, and a list with spaces after its markers is no table.
    @Test func readsMarkdownLicences() {
        let text = """
        ## 1. DEFINITIONS

        -   a\\) in the case of the initial Contributor, the initial content
            Distributed under this Agreement, and
        -   b\\) in the case of each subsequent Contributor:
        """
        let paragraphs = LicenseText.paragraphs(text)
        #expect(paragraphs.map(\.kind) == [.title, .listItem, .listItem])
        #expect(paragraphs[0].lines == ["1. DEFINITIONS"])
        #expect(paragraphs[1].lines == ["-   a) in the case of the initial Contributor, the initial content Distributed under this Agreement, and"])
    }

    /// Real licence texts become far fewer lines, and keep all their words.
    @Test func reflowsTheBundledLicences() throws {
        for name in ["pandoc", "Graphviz", "mermaid", "@codemirror/view"] {
            guard let notice = notices.first(where: { $0.name == name }) else { continue }
            let paragraphs = LicenseText.paragraphs(notice.licenseText)
            let lines = paragraphs.reduce(0) { $0 + $1.lines.count }
            #expect(lines * 2 < notice.licenseText.split(separator: "\n").count, "\(name): \(lines) lines")
            let words = { (text: String) in text.split(whereSeparator: \.isWhitespace).joined(separator: " ") }
            #expect(words(paragraphs.flatMap(\.lines).joined(separator: " ")).replacingOccurrences(of: "- ", with: "-")
                == words(notice.licenseText.replacingOccurrences(of: #"(?m)^\s*#+\s"#, with: "", options: .regularExpression)).replacingOccurrences(of: "- ", with: "-"), "\(name)")
        }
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
