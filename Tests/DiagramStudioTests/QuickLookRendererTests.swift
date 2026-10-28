import Foundation
import Testing
@testable import DiagramStudioCore

/// The renders of the Quick Look preview: from the cache, with the bundled
/// engines in a real web view, and without includes.
@MainActor
struct QuickLookRendererTests {
    private let plantUML = PlantUMLEngine(timeout: .seconds(5), rendersPerWorker: 10, idleTime: .seconds(10))

    private func renderer(cache: RenderCache? = nil, time: Duration = .seconds(60), theme: DiagramTheme = .classic) -> QuickLookRenderer {
        QuickLookRenderer(cache: cache, mermaid: MermaidEngine(timeout: .seconds(15)), plantUML: plantUML, deadline: .now + time, theme: theme)
    }

    /// Whether WebKit can load the PlantUML page here. The tests stop early when it cannot.
    private func engineRuns() async -> Bool {
        do {
            _ = try await plantUML.svg(for: "@startuml\nA -> B\n@enduml", appearance: .light, folder: nil)
            return true
        } catch {
            return false
        }
    }

    @Test func findsSourcesThatReadFiles() {
        for source in ["!include common.puml", "!include_once ../common.puml", "!includesub parts.puml!PART", "!includeurl https://example.com/a.puml",
                       "!include /etc/hosts", "!import lib.zip", "!theme mine from themes", "A : <img:logo.png>", "%load_json(\"a.json\")", "  !INCLUDE $file"] {
            #expect(PlantUMLEngine.readsFiles("@startuml\n\(source)\n@enduml"), "\(source)")
        }
        for source in ["!include <C4/C4_Container>", "!theme cerulean", "title %date(\"yyyy\")", "A -> B : include this"] {
            #expect(!PlantUMLEngine.readsFiles("@startuml\n\(source)\n@enduml"), "\(source)")
        }
    }

    /// A diagram with includes gets a note without a render, so no file is asked for.
    @Test func explainsIncludesWithoutRendering() async {
        let renderer = renderer(time: .zero)
        for appearance in [DiagramAppearance.light, .dark] {
            guard case .failed(let message) = await renderer.render(renderer: "plantuml", source: "@startuml\n!include common.puml\n@enduml", appearance: appearance) else {
                Issue.record("No note for the include.")
                continue
            }
            #expect(message == QuickLookRenderer.readsFiles)
        }
    }

    @Test func usesTheCacheFirst() async {
        let cache = RenderCache(directory: nil)
        let source = "@startuml\nA -> B\n@enduml"
        cache.store(Data("<svg>cached plantuml</svg>".utf8), for: PlantUMLEngine.cacheKey(source, format: "svg", appearance: .dark, theme: .classic))
        cache.store(Data("<svg>cached mermaid</svg>".utf8), for: MermaidEngine.cacheKey("graph LR\n  A --> B", format: "svg", appearance: .light, theme: .classic))
        // After the deadline only the cache answers.
        let renderer = renderer(cache: cache, time: .zero)
        guard case .svg(let svg) = await renderer.render(renderer: "plantuml", source: source, appearance: .dark) else {
            Issue.record("The cached PlantUML render was not used.")
            return
        }
        #expect(svg.contains("cached plantuml"))
        guard case .svg(let mermaid) = await renderer.render(renderer: "mermaid", source: "graph LR\n  A --> B", appearance: .light) else {
            Issue.record("The cached Mermaid render was not used.")
            return
        }
        #expect(mermaid.contains("cached mermaid"))
        #expect(await renderer.render(renderer: "plantuml", source: source, appearance: .light) == nil)
    }

    /// The preview reads the app's results for the app's theme only.
    @Test func readsTheCacheOfItsTheme() async {
        let cache = RenderCache(directory: nil)
        let source = "@startuml\nA -> B\n@enduml"
        cache.store(Data("<svg>graphite</svg>".utf8), for: PlantUMLEngine.cacheKey(source, format: "svg", appearance: .light, theme: .graphite))
        cache.store(Data("<svg>graphite mermaid</svg>".utf8), for: MermaidEngine.cacheKey("graph LR\n  A --> B", format: "svg", appearance: .light, theme: .graphite))
        guard case .svg(let svg) = await renderer(cache: cache, time: .zero, theme: .graphite).render(renderer: "plantuml", source: source, appearance: .light) else {
            Issue.record("The cached render of the theme was not used.")
            return
        }
        #expect(svg.contains("graphite"))
        guard case .svg(let mermaid) = await renderer(cache: cache, time: .zero, theme: .graphite).render(renderer: "mermaid", source: "graph LR\n  A --> B", appearance: .light) else {
            Issue.record("The cached Mermaid render of the theme was not used.")
            return
        }
        #expect(mermaid.contains("graphite mermaid"))
        #expect(await renderer(cache: cache, time: .zero, theme: .softPastel).render(renderer: "plantuml", source: source, appearance: .light) == nil)
        #expect(await renderer(cache: cache, time: .zero, theme: .classic).render(renderer: "mermaid", source: "graph LR\n  A --> B", appearance: .light) == nil)
    }

    @Test func rendersAPlantUMLFile() async throws {
        guard await engineRuns() else { return }
        let html = await QuickLookPreview(render: renderer().render).html(source: "@startuml\nAlice -> Bob : hello\n@enduml", kind: .plantUML, title: "a.puml")
        let images = QuickLookPreviewTests.images(in: html)
        #expect(images.count == 2)
        #expect(images.allSatisfy { $0.contains("Alice") && $0.contains("hello") })
        #expect(images.first != images.last)
        #expect(!html.contains(QuickLookPreview.openInApp))
    }

    /// Each diagram of a Markdown file renders or fails on its own.
    @Test func rendersMarkdownDiagramsOneByOne() async throws {
        guard await engineRuns() else { return }
        let markdown = """
        # Notes

        ```plantuml
        @startuml
        Alice -> Bob : first
        @enduml
        ```

        ```plantuml
        @startuml
        !include common.puml
        Alice -> Bob : included
        @enduml
        ```

        ```plantuml
        @startuml
        Alice -> Bob : broken
        this is not plantuml
        @enduml
        ```

        ```plantuml
        @startuml
        !include <C4/C4_Container>
        Person(user, "Customer")
        @enduml
        ```

        ```mermaid
        flowchart LR
          Start --> Stop
        ```
        """
        let html = await QuickLookPreview(render: renderer().render).html(source: markdown, kind: .markdown, title: "notes.md")
        let images = QuickLookPreviewTests.images(in: html)
        #expect(images.filter { $0.contains("first") }.count == 2)
        #expect(images.filter { $0.contains("Customer") }.count == 2)
        #expect(images.contains { $0.contains("Start") })
        #expect(!images.contains { $0.contains("included") || $0.contains("broken") })
        #expect(html.contains("<p class=\"note\">\(DocumentHTML.escaped(QuickLookRenderer.readsFiles))</p>"))
        #expect(html.contains("<p class=\"note\">Line 3: "))
        #expect(html.contains("this is not plantuml"))
        #expect(!html.contains(QuickLookPreview.openInApp))
    }

    /// A diagram that the engine cannot finish in time fails with a note.
    @Test func reportsARenderThatHangs() async throws {
        guard await engineRuns() else { return }
        let links = (0..<6000).map { "C\($0 % 1000) --> C\(($0 * 7919 + 13) % 1000)" }
        let hang = "@startuml\n\(links.joined(separator: "\n"))\n@enduml"
        let start = ContinuousClock.now
        guard case .failed(let message) = await renderer().render(renderer: "plantuml", source: hang, appearance: .light) else {
            Issue.record("The render did not fail.")
            return
        }
        #expect(message.contains("within 5 seconds") || message.contains("renderer"))
        #expect(ContinuousClock.now - start < .seconds(12))
    }
}
