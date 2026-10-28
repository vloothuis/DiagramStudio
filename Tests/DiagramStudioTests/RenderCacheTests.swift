import Foundation
import Testing
@testable import DiagramStudio
@testable import DiagramStudioCore

struct RenderCacheTests {
    /// A temporary cache folder that is removed afterwards.
    private final class Folder {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("RenderCacheTests-\(UUID().uuidString)", isDirectory: true)
        deinit { try? FileManager.default.removeItem(at: url) }

        func files() -> [String] {
            ((try? FileManager.default.contentsOfDirectory(atPath: url.path)) ?? []).sorted()
        }

        func setDate(_ date: Date, of key: RenderCache.Key) throws {
            try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: url.appendingPathComponent(key.fileName).path)
        }
    }

    private func key(_ source: String, renderer: String = "plantuml", format: String = "svg", engine: String = "native:/a", appearance: DiagramAppearance = .light, theme: String = DiagramTheme.classic.identity) -> RenderCache.Key {
        RenderCache.Key(renderer: renderer, format: format, engine: engine, appearance: appearance, theme: theme, source: source)
    }

    @Test func keyCoversRendererFormatEngineAppearanceThemeAndSource() {
        let base = key("A -> B")
        #expect(base == key("A -> B"))
        #expect(base.sourceHash.count == 64)
        #expect(base.fileName.hasSuffix(".svg"))
        let variants = [key("A -> C"), key("A -> B", renderer: "mermaid"), key("A -> B", format: "png"), key("A -> B", engine: "native:/b"), key("A -> B", appearance: .dark), key("A -> B", theme: DiagramTheme.graphite.identity)]
        for variant in variants {
            #expect(variant != base)
            #expect(variant.fileName != base.fileName)
        }
    }

    /// Each theme has its own results, in both engines and every format.
    @Test func engineKeysIncludeTheTheme() {
        for format in ["svg", "png", "pdf"] {
            let plantUML = Set(DiagramTheme.allCases.map { PlantUMLEngine.cacheKey("A -> B", format: format, appearance: .light, theme: $0).fileName })
            let mermaid = Set(DiagramTheme.allCases.map { MermaidEngine.cacheKey("graph TD", format: format, appearance: .light, theme: $0).fileName })
            #expect(plantUML.count == DiagramTheme.allCases.count)
            #expect(mermaid.count == DiagramTheme.allCases.count)
        }
        #expect(PlantUMLEngine.cacheKey("A", format: "svg", appearance: .light, theme: .code) == PlantUMLEngine.cacheKey("A", format: "svg", appearance: .light, theme: .code))
        #expect(DiagramTheme.softPastel.identity.hasPrefix("softPastel:"))
        #expect(DiagramTheme.classic.identity == "classic")
    }

    /// The renderers store each theme's results apart, so a theme change
    /// does not show an old render.
    @Test func renderersReadTheCacheOfTheirTheme() {
        let cache = RenderCache(directory: nil)
        let source = "@startuml\nA -> B\n@enduml"
        cache.store(Data("<svg xmlns=\"http://www.w3.org/2000/svg\"><g id=\"notes\"/></svg>".utf8), for: PlantUMLEngine.cacheKey(source, format: "svg", appearance: .light, theme: .notes))
        cache.store(Data("<svg xmlns=\"http://www.w3.org/2000/svg\"><g id=\"glass\"/></svg>".utf8), for: MermaidEngine.cacheKey("graph TD", format: "svg", appearance: .dark, theme: .glass))
        #expect(PlantUMLRenderer(cache: cache, theme: { .notes }).cachedRender(source, appearance: .light)?.contains("notes") == true)
        #expect(PlantUMLRenderer(cache: cache, theme: { .classic }).cachedRender(source, appearance: .light) == nil)
        #expect(MermaidRenderer(cache: cache, theme: { .glass }).cachedRender("graph TD", appearance: .dark)?.contains("glass") == true)
        #expect(MermaidRenderer(cache: cache, theme: { .softPastel }).cachedRender("graph TD", appearance: .dark) == nil)
    }

    @Test func evictsTheLeastRecentlyUsedEntryFromMemory() {
        let cache = RenderCache(directory: nil, entryLimit: 2)
        cache.store(Data("a".utf8), for: key("a"))
        cache.store(Data("b".utf8), for: key("b"))
        _ = cache.data(for: key("a"))
        cache.store(Data("c".utf8), for: key("c"))
        #expect(cache.data(for: key("a")) == Data("a".utf8))
        #expect(cache.data(for: key("b")) == nil)
        #expect(cache.data(for: key("c")) == Data("c".utf8))
    }

    @Test func keepsMemoryWithinItsByteLimit() {
        let cache = RenderCache(directory: nil, memoryLimit: 10)
        cache.store(Data(count: 6), for: key("a"))
        cache.store(Data(count: 6), for: key("b"))
        cache.store(Data(count: 11), for: key("too large"))
        #expect(cache.data(for: key("a")) == nil)
        #expect(cache.data(for: key("b")) == Data(count: 6))
        #expect(cache.data(for: key("too large")) == nil)
    }

    @Test func readsResultsBackFromDisk() async throws {
        let folder = Folder()
        let svg = Data("<svg>A</svg>".utf8)
        RenderCache(directory: folder.url).store(svg, for: key("A"))
        #expect(folder.files() == [key("A").fileName])

        // A new cache, as after a restart, finds the result without rendering.
        let restarted = RenderCache(directory: folder.url)
        #expect(restarted.diskSize() == svg.count)
        let data = try await restarted.data(for: key("A")) { Issue.record("rendered again"); return Data() }
        #expect(data == svg)

        restarted.clear()
        #expect(folder.files().isEmpty)
        #expect(restarted.data(for: key("A")) == nil)
    }

    @Test func removesTheLeastRecentlyUsedFilesBeyondTheDiskLimit() throws {
        let folder = Folder()
        let cache = RenderCache(directory: folder.url, diskLimit: 25)
        cache.store(Data(count: 10), for: key("a"))
        cache.store(Data(count: 10), for: key("b"))
        try folder.setDate(Date(timeIntervalSinceNow: -20), of: key("a"))
        try folder.setDate(Date(timeIntervalSinceNow: -10), of: key("b"))
        // Reading the oldest file from disk marks it as recently used.
        #expect(RenderCache(directory: folder.url).data(for: key("a")) != nil)
        cache.store(Data(count: 10), for: key("c"))
        #expect(folder.files() == [key("a").fileName, key("c").fileName].sorted())
        #expect(cache.diskSize() == 20)
    }

    @Test func doesNotStoreFailures() async throws {
        let folder = Folder()
        let cache = RenderCache(directory: folder.url)
        await #expect(throws: RendererError.self) {
            try await cache.data(for: key("A")) { throw RendererError.engineUnavailable("The renderer is missing.") }
        }
        #expect(cache.data(for: key("A")) == nil)
        #expect(folder.files().isEmpty)

        var renders = 0
        for _ in 0..<2 { _ = try await cache.data(for: key("A")) { renders += 1; return Data("<svg/>".utf8) } }
        #expect(renders == 1)
    }
}
