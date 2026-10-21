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

    private func key(_ source: String, renderer: String = "plantuml", format: String = "svg", engine: String = "native:/a", appearance: DiagramAppearance = .light) -> RenderCache.Key {
        RenderCache.Key(renderer: renderer, format: format, engine: engine, appearance: appearance, source: source)
    }

    @Test func keyCoversRendererFormatEngineAppearanceAndSource() {
        let base = key("A -> B")
        #expect(base == key("A -> B"))
        #expect(base.sourceHash.count == 64)
        #expect(base.fileName.hasSuffix(".svg"))
        let variants = [key("A -> C"), key("A -> B", renderer: "mermaid"), key("A -> B", format: "png"), key("A -> B", engine: "native:/b"), key("A -> B", appearance: .dark)]
        for variant in variants {
            #expect(variant != base)
            #expect(variant.fileName != base.fileName)
        }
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
