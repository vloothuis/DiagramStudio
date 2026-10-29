import Foundation
import Testing
@testable import DiagramStudio
@testable import DiagramStudioCore

/// The diagram themes: their bundled files, where the PlantUML theme goes,
/// and the setting.
struct DiagramThemeTests {
    private static let themes = DiagramTheme.allCases.filter { $0 != .classic }

    @Test func everyThemeHasItsFiles() throws {
        for theme in Self.themes {
            let text = try #require(theme.plantUMLText, "\(theme)")
            #expect(text.hasPrefix("' Diagram Studio theme: \(theme.displayName)"), "\(theme)")
            #expect(text.contains("<style>") && text.contains("@media (prefers-color-scheme:dark)") && text.contains("</style>"), "\(theme)")
            // WebKit knows the system fonts only by their generic names.
            let fonts = Set(text.matches(of: #/FontName (.+)/#).map { String($0.output.1) })
            #expect(fonts.isSubset(of: ["system-ui", "ui-monospace", "ui-rounded"]), "\(theme): \(fonts)")
            for appearance in [DiagramAppearance.light, .dark] {
                let json = try #require(theme.mermaidConfiguration(appearance), "\(theme) \(appearance)")
                let config = try #require(try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any])
                #expect(config["theme"] as? String == "base")
                let variables = try #require(config["themeVariables"] as? [String: Any])
                #expect(variables["darkMode"] as? Bool == (appearance == .dark))
                #expect(config["securityLevel"] == nil, "A theme may not change the security level.")
            }
            #expect(theme.identity.hasPrefix("\(theme.rawValue):"))
        }
        #expect(DiagramTheme.classic.plantUMLText == nil)
        #expect(DiagramTheme.classic.mermaidConfiguration(.light) == nil)
        #expect(Set(Self.themes.map(\.identity)).count == Self.themes.count)
    }

    @Test func softPastelIsTheStandardTheme() {
        let defaults = UserDefaults(suiteName: "DiagramThemeTests-\(UUID().uuidString)")!
        #expect(DiagramTheme.chosen(defaults: defaults) == .softPastel)
        #expect(DiagramTheme.chosen(defaults: nil) == .softPastel)
        defaults.set("graphite", forKey: DiagramTheme.key)
        #expect(DiagramTheme.chosen(defaults: defaults) == .graphite)
        defaults.set("classic", forKey: DiagramTheme.key)
        #expect(DiagramTheme.chosen(defaults: defaults) == .classic)
        defaults.set("unknown", forKey: DiagramTheme.key)
        #expect(DiagramTheme.chosen(defaults: defaults) == .softPastel)
    }

    // MARK: Increase Contrast

    @Test func increaseContrastChoosesIncreasedContrast() {
        for chosen in DiagramTheme.allCases {
            #expect(DiagramTheme.effective(chosen: chosen, followsIncreaseContrast: true, systemIncreasesContrast: true) == .increasedContrast, "\(chosen)")
            #expect(DiagramTheme.effective(chosen: chosen, followsIncreaseContrast: true, systemIncreasesContrast: false) == chosen, "\(chosen)")
            #expect(DiagramTheme.effective(chosen: chosen, followsIncreaseContrast: false, systemIncreasesContrast: true) == chosen, "\(chosen)")
            #expect(DiagramTheme.effective(chosen: chosen, followsIncreaseContrast: false, systemIncreasesContrast: false) == chosen, "\(chosen)")
        }
    }

    @Test func followsIncreaseContrastUnlessTurnedOff() throws {
        let defaults = try #require(UserDefaults(suiteName: "DiagramThemeTests-\(UUID().uuidString)"))
        #expect(DiagramTheme.followsIncreaseContrast(defaults: defaults), "On for a new installation.")
        #expect(DiagramTheme.followsIncreaseContrast(defaults: nil), "On when Quick Look cannot read the settings.")
        defaults.set(false, forKey: DiagramTheme.followsIncreaseContrastKey)
        #expect(!DiagramTheme.followsIncreaseContrast(defaults: defaults))
        defaults.set(true, forKey: DiagramTheme.followsIncreaseContrastKey)
        #expect(DiagramTheme.followsIncreaseContrast(defaults: defaults))
    }

    /// The chosen theme stays in the settings while the system increases
    /// contrast, so it comes back afterwards.
    @Test func keepsTheChosenThemeWhileTheSystemIncreasesContrast() throws {
        let defaults = try #require(UserDefaults(suiteName: "DiagramThemeTests-\(UUID().uuidString)"))
        #expect(DiagramTheme.effective(defaults: defaults, systemIncreasesContrast: true) == .increasedContrast)
        #expect(DiagramTheme.effective(defaults: defaults, systemIncreasesContrast: false) == .softPastel)
        defaults.set(DiagramTheme.notes.rawValue, forKey: DiagramTheme.key)
        #expect(DiagramTheme.effective(defaults: defaults, systemIncreasesContrast: true) == .increasedContrast)
        #expect(defaults.string(forKey: DiagramTheme.key) == DiagramTheme.notes.rawValue)
        #expect(DiagramTheme.effective(defaults: defaults, systemIncreasesContrast: false) == .notes)
        defaults.set(false, forKey: DiagramTheme.followsIncreaseContrastKey)
        #expect(DiagramTheme.effective(defaults: defaults, systemIncreasesContrast: true) == .notes)
        #expect(DiagramTheme.effective(defaults: nil, systemIncreasesContrast: true) == .increasedContrast)
    }

    @Test func displayNamesAvoidProductNames() {
        #expect(DiagramTheme.allCases.map(\.displayName) == ["Soft Pastel", "Graphite", "Notes", "Glass", "Code", "Increased Contrast", "Playground", "Classic"])
    }

    // MARK: PlantUML text

    @Test func classicAddsNothing() {
        for source in ["@startuml\nA -> B\n@enduml", "A -> B", "@startmindmap\n* A\n@endmindmap", ""] {
            let themed = DiagramTheme.classic.applied(toPlantUML: source)
            #expect(themed.text == source)
            #expect(themed.insertions.isEmpty)
            #expect(themed.sourceLine(3) == 3)
        }
    }

    @Test func putsTheThemeRightAfterStartUML() throws {
        let theme = try #require(DiagramTheme.softPastel.plantUMLText)
        let count = theme.components(separatedBy: "\n").count
        let source = "' a comment\n@startuml\nskinparam ArrowColor red\n!theme cerulean\n<style>\nroot { FontColor red }\n</style>\nA -> B\n@enduml"
        let themed = DiagramTheme.softPastel.applied(toPlantUML: source)
        #expect(themed.text == "' a comment\n@startuml\n\(theme)\nskinparam ArrowColor red\n!theme cerulean\n<style>\nroot { FontColor red }\n</style>\nA -> B\n@enduml")
        #expect(themed.insertions == [.init(after: 2, count: count)])
        // The diagram's own settings come after the theme, so they win.
        let lines = themed.text.components(separatedBy: "\n")
        #expect(lines.firstIndex(of: "</style>")! < lines.firstIndex(of: "skinparam ArrowColor red")!)
        #expect(lines.firstIndex(of: "skinparam ArrowColor red")! < lines.firstIndex(of: "!theme cerulean")!)
    }

    @Test func findsStartLinesOfEveryForm() {
        #expect(DiagramTheme.startKind(of: "@startuml") == "uml")
        #expect(DiagramTheme.startKind(of: "  @StartUML(id=first)") == "uml")
        #expect(DiagramTheme.startKind(of: "\t@startuml name") == "uml")
        #expect(DiagramTheme.startKind(of: "@startmindmap\r") == "mindmap")
        #expect(DiagramTheme.startKind(of: "@start") == nil)
        #expect(DiagramTheme.startKind(of: "A -> B : @startuml") == nil)
        #expect(DiagramTheme.startKind(of: "@enduml") == nil)
    }

    @Test func givesOtherDiagramKindsOnlyTheStyle() throws {
        let theme = try #require(DiagramTheme.graphite.plantUMLText)
        let style = String(theme[theme.range(of: "<style>")!.lowerBound..<theme.range(of: "</style>")!.upperBound])
        for kind in DiagramTheme.plantUMLStyleOnlyKinds {
            let themed = DiagramTheme.graphite.applied(toPlantUML: "@start\(kind)\nbody\n@end\(kind)")
            #expect(themed.text == "@start\(kind)\n\(style)\nbody\n@end\(kind)", "\(kind)")
        }
        // These do not read a style, and @startcreole would show it as text.
        for kind in ["dot", "ditaa", "math", "latex", "creole", "salt"] {
            let source = "@start\(kind)\nbody\n@end\(kind)"
            #expect(DiagramTheme.graphite.applied(toPlantUML: source).text == source, "\(kind)")
        }
    }

    @Test func putsTheThemeFirstWithoutAStartLine() throws {
        let theme = try #require(DiagramTheme.notes.plantUMLText)
        let themed = DiagramTheme.notes.applied(toPlantUML: "A -> B\nB -> C")
        #expect(themed.text == "\(theme)\nA -> B\nB -> C")
        #expect(themed.insertions == [.init(after: 0, count: theme.components(separatedBy: "\n").count)])
        #expect(themed.sourceLine(themed.insertions[0].count + 2) == 2)
    }

    @Test func themesEachDiagramOfAFile() throws {
        let count = try #require(DiagramTheme.code.plantUMLText).components(separatedBy: "\n").count
        let themed = DiagramTheme.code.applied(toPlantUML: "@startuml\nA -> B\n@enduml\n\n@startuml\nC -> D\n@enduml")
        #expect(themed.insertions == [.init(after: 1, count: count), .init(after: 5, count: count)])
        let lines = themed.text.components(separatedBy: "\n")
        // Each line of the source maps back to itself.
        for (line, text) in ["@startuml", "A -> B", "@enduml", "", "@startuml", "C -> D", "@enduml"].enumerated() {
            let themedLine = try #require(lines.indices.filter { lines[$0] == text }.first { themed.sourceLine($0 + 1) == line + 1 })
            #expect(lines[themedLine] == text)
        }
        #expect(themed.sourceLine(1) == 1)
        #expect(themed.sourceLine(2) == 1, "A line of the theme gives its @startuml line.")
        #expect(themed.sourceLine(count + 2) == 2)
        #expect(themed.sourceLine(count + 6) == 5)
        #expect(themed.sourceLine(2 * count + 7) == 7)
    }

    @Test func keepsWindowsLineEndings() {
        let themed = DiagramTheme.glass.applied(toPlantUML: "@startuml\r\nA -> B\r\n@enduml\r\n")
        #expect(themed.text.hasPrefix("@startuml\r\n' Diagram Studio theme: Glass\n"))
        #expect(themed.text.hasSuffix("\nA -> B\r\n@enduml\r\n"))
    }
}

/// Renders with the themes in the bundled engines, in real web views. The
/// tests stop early when WebKit cannot load the pages.
@MainActor
struct DiagramThemeRenderTests {
    private func plantUML(_ source: String, theme: DiagramTheme, appearance: DiagramAppearance = .light) async throws -> String? {
        do {
            return try await PlantUMLRenderer(cache: RenderCache(directory: nil), theme: { theme }).render(source, appearance: appearance, folder: nil)
        } catch RendererError.engineUnavailable {
            return nil
        }
    }

    private func mermaid(_ source: String, theme: DiagramTheme, appearance: DiagramAppearance = .light) async throws -> String? {
        do {
            return try await MermaidRenderer(cache: RenderCache(directory: nil), theme: { theme }).render(source, appearance: appearance, folder: nil)
        } catch RendererError.engineUnavailable {
            return nil
        }
    }

    @Test func plantUMLUsesTheTheme() async throws {
        guard let classic = try await plantUML("@startuml\nA -> B\n@enduml", theme: .classic),
              let light = try await plantUML("@startuml\nA -> B\n@enduml", theme: .softPastel),
              let dark = try await plantUML("@startuml\nA -> B\n@enduml", theme: .softPastel, appearance: .dark) else { return }
        #expect(!classic.contains("system-ui"))
        #expect(light.contains("system-ui"))
        // Soft Pastel's participants, light and dark.
        #expect(light.contains("#E3F0FF"))
        #expect(dark.contains("#1D3350"))
        #expect(!light.contains("Diagram Studio theme"))
    }

    @Test func plantUMLDiagramSettingsWin() async throws {
        guard let skinparam = try await plantUML("@startuml\nskinparam ParticipantBackgroundColor #FF0000\nA -> B\n@enduml", theme: .softPastel),
              let style = try await plantUML("@startuml\n<style>\nparticipant {\n  BackgroundColor #00FF00\n}\n</style>\nA -> B\n@enduml", theme: .softPastel),
              let ownTheme = try await plantUML("@startuml\n!theme cerulean\nA -> B\n@enduml", theme: .softPastel),
              let classicTheme = try await plantUML("@startuml\n!theme cerulean\nA -> B\n@enduml", theme: .classic) else { return }
        #expect(skinparam.contains("#FF0000") && !skinparam.contains("#E3F0FF"))
        #expect(style.contains("#00FF00") && !style.contains("#E3F0FF"))
        #expect(!ownTheme.contains("#E3F0FF"))
        let fills = { (svg: String) in Set(svg.matches(of: #/fill="(#[0-9A-Fa-f]{6})"/#).map { String($0.output.1) }) }
        #expect(fills(ownTheme) == fills(classicTheme))
    }

    /// The engine first tries the kind of the diagram it rendered last. With
    /// the theme's lines, a sequence diagram after a class diagram once came
    /// out as a class diagram.
    @Test func plantUMLKeepsTheKindAfterAnotherDiagram() async throws {
        guard try await plantUML("@startuml\nclass Foo\nFoo --> Bar\n@enduml", theme: .softPastel) != nil,
              let sequence = try await plantUML("@startuml\nAlice -> Bob : hi\n@enduml", theme: .softPastel) else { return }
        // A class diagram marks each class with a circled C.
        #expect(sequence.contains(">Alice</text>") && !sequence.contains(">C</text>"))
    }

    @Test func plantUMLErrorsNameTheSourceLine() async throws {
        guard try await plantUML("@startuml\nA -> B\n@enduml", theme: .softPastel) != nil else { return }
        for source in ["@startuml\nA -> B\nthis is not plantuml\n@enduml", "A -> B\nthis is not plantuml"] {
            do {
                _ = try await PlantUMLRenderer(cache: RenderCache(directory: nil), theme: { .softPastel }).render(source, appearance: .light, folder: nil)
                Issue.record("No error for \(source)")
            } catch RendererError.renderFailed(let message) {
                let classic: String
                do {
                    _ = try await PlantUMLRenderer(cache: RenderCache(directory: nil), theme: { .classic }).render(source, appearance: .light, folder: nil)
                    classic = ""
                } catch { classic = error.localizedDescription }
                #expect(PlantUMLDiagnostics.lineNumber(in: message) == PlantUMLDiagnostics.lineNumber(in: classic), "\(message) / \(classic)")
                #expect(PlantUMLDiagnostics.lineNumber(in: message) != nil)
            }
        }
    }

    @Test func mermaidUsesTheTheme() async throws {
        guard let classic = try await mermaid("graph TD\nA --> B", theme: .classic),
              let light = try await mermaid("graph TD\nA --> B", theme: .softPastel),
              let dark = try await mermaid("graph TD\nA --> B", theme: .softPastel, appearance: .dark) else { return }
        // Soft Pastel's nodes, light and dark, with the system font, which a
        // directive could not set.
        #expect(light.contains("#E6F6EA") && !classic.contains("#E6F6EA"))
        #expect(dark.contains("#1E3A28"))
        #expect(light.contains("system-ui"))
    }

    /// A diagram that chooses its own Mermaid theme keeps it, and a diagram's
    /// own theme variables apply over the Diagram Studio theme.
    @Test func mermaidDiagramConfigWins() async throws {
        let forestSource = "%%{init: {'theme': 'forest'}}%%\ngraph TD\nA --> B"
        guard let forest = try await mermaid(forestSource, theme: .softPastel),
              let classicForest = try await mermaid(forestSource, theme: .classic),
              let frontMatter = try await mermaid("---\nconfig:\n  theme: neutral\n---\ngraph TD\nA --> B", theme: .softPastel),
              let variables = try await mermaid("%%{init: {'themeVariables': {'mainBkg': '#ff0000'}}}%%\ngraph TD\nA --> B", theme: .softPastel),
              let darkVariables = try await mermaid("%%{init: {'themeVariables': {'mainBkg': '#ff0000'}}}%%\ngraph TD\nA --> B", theme: .softPastel, appearance: .dark) else { return }
        let style = { (svg: String) in svg.replacingOccurrences(of: #"mermaid-[0-9a-f-]+"#, with: "id", options: .regularExpression) }
        #expect(style(forest) == style(classicForest))
        #expect(!forest.contains("#E6F6EA") && !forest.contains("system-ui"))
        #expect(!frontMatter.contains("#E6F6EA") && !frontMatter.contains("system-ui"))
        // The diagram's colour, with the rest of the theme.
        #expect(variables.lowercased().contains("#ff0000") && variables.contains("system-ui") && !variables.contains("#E6F6EA"))
        #expect(darkVariables.lowercased().contains("#ff0000") && darkVariables.contains("system-ui"))
    }

    /// Every shape of a description diagram, alone and holding other
    /// shapes, and the C4 shapes. A top-level `title` rule in a theme once
    /// matched these shapes too, which drew them without fill and outline.
    static let shapeSources = [
        """
        @startuml
        title Shapes
        actor Actor
        usecase Usecase
        storage Storage
        node Node
        cloud Cloud
        database Database
        queue Queue
        stack Stack
        frame Frame
        folder Folder
        file File
        card Card
        agent Agent
        artifact Artifact
        boundary Boundary
        control Control
        entity Entity
        collections Collections
        hexagon Hexagon
        person Person
        rectangle Rectangle
        component Component
        interface Interface
        package Package
        node "Node group" {
          rectangle InNode
        }
        frame "Frame group" {
          card InFrame
        }
        folder "Folder group" {
          file InFolder
        }
        cloud "Cloud group" {
          storage InCloud
        }
        rectangle "Rectangle group" {
          usecase InRectangle
        }
        package "Package group" {
          component InPackage
        }
        Actor --> Usecase
        @enduml
        """,
        """
        @startuml
        !include <C4/C4_Container>
        title C4
        Person(user, "User")
        Person_Ext(guest, "Guest")
        System_Ext(bank, "Bank")
        System_Boundary(shop, "Shop") {
          Container(app, "App", "Swift")
          ContainerDb(db, "Database", "SQLite")
        }
        Rel(user, app, "Uses")
        Rel(app, db, "Reads")
        Rel(app, bank, "Pays")
        @enduml
        """,
    ]

    /// The names of the shapes in a PlantUML SVG that have neither a
    /// visible outline nor a fill other than the backdrop.
    static func invisibleShapes(in svg: String, backdrop: String?) -> [String] {
        let groups = svg.matches(of: #/<g class="(?:entity|cluster)"[^>]*data-qualified-name="([^"]*)"[^>]*>(.*?)</g>/#.dotMatchesNewlines())
        func value(_ name: String, in tag: Substring) -> String? {
            if let match = tag.firstMatch(of: try! Regex("[\\s\"]\(name)=\"([^\"]*)\"")) { return String(match.output[1].substring ?? "") }
            if let match = tag.firstMatch(of: try! Regex("[;\"]\(name):([^;\"]*)")) { return String(match.output[1].substring ?? "") }
            return nil
        }
        func visible(_ colour: String?) -> Bool {
            guard let colour = colour?.lowercased().trimmingCharacters(in: .whitespaces), !colour.isEmpty else { return false }
            if colour == "none" || colour == "transparent" { return false }
            // #RRGGBBAA and #RGBA with zero alpha.
            if colour.hasPrefix("#"), colour.count == 9, colour.hasSuffix("00") { return false }
            if colour.hasPrefix("#"), colour.count == 5, colour.hasSuffix("0") { return false }
            return true
        }
        var names: [String] = []
        for group in groups {
            let shapes = group.output.2.matches(of: #/<(?:rect|ellipse|circle|polygon|polyline|path|line)\b[^>]*>/#).map { $0.output[...] }
            let shown = shapes.contains { tag in
                let stroke = value("stroke", in: tag)
                let width = value("stroke-width", in: tag).flatMap { Double($0.replacingOccurrences(of: "px", with: "")) } ?? 1
                if visible(stroke), width > 0 { return true }
                let fill = value("fill", in: tag)
                guard visible(fill), let fill else { return false }
                return fill.lowercased() != backdrop?.lowercased()
            }
            if !shown { names.append(String(group.output.1)) }
        }
        return names
    }

    @Test func findsInvisibleShapes() {
        let svg = """
        <g class="entity" data-qualified-name="A"><ellipse fill="#00000000" stroke="#A9CBF2" stroke-width="0"/><text>A</text></g>\
        <g class="entity" data-qualified-name="B"><rect fill="none"/></g>\
        <g class="entity" data-qualified-name="C"><rect fill="#FFFFFF"/></g>\
        <g class="entity" data-qualified-name="D"><rect fill="#EAF3FF" stroke="#A9CBF2" stroke-width="0"/></g>\
        <g class="cluster" data-qualified-name="E"><path d="M0 0" style="stroke:#D2D2D7;stroke-width:0.75;" fill="none"/></g>
        """
        #expect(Self.invisibleShapes(in: svg, backdrop: "#FFFFFF") == ["A", "B", "C"])
    }

    /// Every theme draws each PlantUML shape with an outline or a fill, in
    /// both appearances.
    @Test func everyThemeDrawsEveryPlantUMLShape() async throws {
        guard try await plantUML("@startuml\nA -> B\n@enduml", theme: .classic) != nil else { return }
        for theme in DiagramTheme.allCases {
            for appearance in [DiagramAppearance.light, .dark] {
                for (index, source) in Self.shapeSources.enumerated() {
                    guard let svg = try await plantUML(source, theme: theme, appearance: appearance) else { return }
                    let count = svg.matches(of: #/<g class="(?:entity|cluster)"/#).count
                    #expect(count >= (index == 0 ? 30 : 6), "\(theme) \(appearance) shapes \(index): \(count) shapes")
                    let invisible = Self.invisibleShapes(in: svg, backdrop: appearance == .light ? "#FFFFFF" : nil)
                    #expect(invisible.isEmpty, "\(theme) \(appearance) shapes \(index) without fill or outline: \(invisible)")
                }
            }
        }
    }

    /// Every theme renders the common diagram kinds in both engines and
    /// both appearances.
    @Test func everyThemeRenders() async throws {
        guard try await plantUML("@startuml\nA -> B\n@enduml", theme: .classic) != nil else { return }
        let plantUMLSources = [
            "@startuml\nactor User\nparticipant App\nUser -> App : open\nnote right : a note\nalt ok\nApp --> User : done\nend\n@enduml",
            "@startuml\nallowmixing\nclass Order {\n  +id: Int\n}\ninterface Payable\nOrder ..|> Payable\npackage Shop {\n  component Cart\n  database DB\n}\nCart --> DB\n@enduml",
            "@startuml\nstart\n:Load;\nif (ok?) then (yes)\n  :Save;\nelse (no)\n  :Retry;\nendif\nstop\n@enduml",
            "@startmindmap\n* Root\n** A\n** B\n@endmindmap",
            "@startuml\n!include <C4/C4_Container>\nPerson(user, \"User\")\nContainer(app, \"App\", \"Swift\")\nRel(user, app, \"Uses\")\n@enduml",
        ]
        let mermaidSources = [
            "graph TD\nA[Start] --> B{Ok?}\nB -->|yes| C[Done]\nsubgraph S\nC\nend",
            "sequenceDiagram\nAlice->>Bob: Hello\nNote right of Bob: thinks\nBob-->>Alice: Hi",
            "classDiagram\nclass Animal {\n  +name: String\n}\nAnimal <|-- Dog",
            "stateDiagram-v2\n[*] --> Idle\nIdle --> Busy\nBusy --> [*]",
        ]
        for theme in DiagramTheme.allCases {
            for appearance in [DiagramAppearance.light, .dark] {
                for source in plantUMLSources {
                    do { _ = try await plantUML(source, theme: theme, appearance: appearance) } catch { Issue.record("\(theme) \(appearance) PlantUML: \(error.localizedDescription)\n\(source)") }
                }
                for source in mermaidSources {
                    do { _ = try await mermaid(source, theme: theme, appearance: appearance) } catch { Issue.record("\(theme) \(appearance) Mermaid: \(error.localizedDescription)\n\(source)") }
                }
            }
        }
    }
}
