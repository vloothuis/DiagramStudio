import Foundation
import Testing
@testable import DiagramStudio
@testable import DiagramStudioCore

/// The native PlantUML engine: which engine renders, its cache keys, the
/// fallback to the browser engine, and the download. Nothing here uses the
/// network. The tests that run the real engine need its path in
/// `DIAGRAMSTUDIO_PLANTUML_NATIVE`, and a `dot` in `DIAGRAMSTUDIO_DOT`.
@MainActor
struct PlantUMLNativeTests {
    /// A temporary folder that is removed afterwards.
    final class Folder {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("PlantUMLNativeTests-\(UUID().uuidString)", isDirectory: true)
        init() { try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true) }
        deinit { try? FileManager.default.removeItem(at: url) }
    }

    private static func defaults() -> UserDefaults {
        let name = "PlantUMLNativeTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        return defaults
    }

    /// Puts an executable program of the pinned version into `root`.
    private static func installFake(_ script: String, in root: URL) throws {
        let folder = root.appendingPathComponent(PlantUMLNativeRelease.version, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let program = folder.appendingPathComponent("plantuml")
        try Data(script.utf8).write(to: program)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: program.path)
    }

    /// A zip file like PlantUML's release: one file named `plantuml`.
    private static func fakeRelease(in folder: URL, contents: String = "#!/bin/sh\nexit 0\n") throws -> URL {
        let content = folder.appendingPathComponent("content", isDirectory: true)
        try FileManager.default.createDirectory(at: content, withIntermediateDirectories: true)
        try Data(contents.utf8).write(to: content.appendingPathComponent("plantuml"))
        let zip = folder.appendingPathComponent("release.zip")
        let ditto = Process()
        ditto.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        ditto.arguments = ["-c", "-k", content.path, zip.path]
        try ditto.run()
        ditto.waitUntilExit()
        #expect(ditto.terminationStatus == 0)
        return zip
    }

    /// A fetch that copies a local file, as if it were downloaded.
    private static func localFetch(_ file: URL) -> PlantUMLNativeSupport.Fetch {
        { _, progress in
            progress(0.5)
            let copy = FileManager.default.temporaryDirectory.appendingPathComponent("PlantUMLNativeTests-\(UUID().uuidString).zip")
            try FileManager.default.copyItem(at: file, to: copy)
            progress(1)
            return copy
        }
    }

    // MARK: Engine choice

    @Test func nativeRendersOnlyWhenChosenReadyAndNotReadingFiles() {
        let source = "@startuml\nA -> B\n@enduml"
        #expect(PlantUMLEngineKind.choose(setting: .native, nativeReady: true, source: source) == .native)
        #expect(PlantUMLEngineKind.choose(setting: .native, nativeReady: false, source: source) == .browser)
        #expect(PlantUMLEngineKind.choose(setting: .builtIn, nativeReady: true, source: source) == .browser)
        #expect(PlantUMLEngineKind.choose(setting: .native, nativeReady: true, source: "@startuml\n!include other.puml\n@enduml") == .browser)
        #expect(PlantUMLEngineKind.choose(setting: .native, nativeReady: true, source: "@startuml\n!include <C4/C4_Container>\n@enduml") == .native)
    }

    @Test func nativeIsTheStandardOnAppleSilicon() {
        let defaults = Self.defaults()
        #if arch(arm64)
        #expect(PlantUMLEngineSetting.standard == .native)
        #expect(PlantUMLEngineSetting.chosen(defaults: defaults) == .native)
        defaults.set(PlantUMLEngineSetting.builtIn.rawValue, forKey: PlantUMLEngineSetting.key)
        #expect(PlantUMLEngineSetting.chosen(defaults: defaults) == .builtIn)
        #else
        #expect(PlantUMLEngineSetting.chosen(defaults: defaults) == .builtIn)
        #endif
    }

    @Test func unsupportedMacsUseTheBuiltInEngine() {
        let folder = Folder()
        let support = PlantUMLNativeSupport(root: folder.url, defaults: Self.defaults(), isSupported: false, fetch: { _, _ in Issue.record("downloaded"); throw CancellationError() })
        #expect(support.status == .unsupported)
        #expect(support.setting == .builtIn)
        support.prepare()
        #expect(support.status == .unsupported)
        #expect(support.nativeIdentity(for: "A -> B") == nil)
    }

    @Test func builtInSettingDoesNotDownload() {
        let folder = Folder()
        let defaults = Self.defaults()
        defaults.set(PlantUMLEngineSetting.builtIn.rawValue, forKey: PlantUMLEngineSetting.key)
        let support = PlantUMLNativeSupport(root: folder.url, defaults: defaults, isSupported: true, fetch: { _, _ in Issue.record("downloaded"); throw CancellationError() })
        support.prepare()
        #expect(support.status == .notDownloaded)
    }

    // MARK: Cache keys

    @Test func cacheKeysDifferByEngine() {
        let native = PlantUMLNativeEngine.identity(version: PlantUMLNativeRelease.version, hasDot: true)
        let browser = PlantUMLEngine.cacheKey("A -> B", format: "svg", appearance: .light, theme: .classic)
        #expect(browser == PlantUMLEngine.cacheKey("A -> B", format: "svg", appearance: .light, theme: .classic, engine: PlantUMLEngine.identity))
        #expect(PlantUMLEngine.cacheKey("A -> B", format: "svg", appearance: .light, theme: .classic, engine: native).fileName != browser.fileName)
        #expect(native != PlantUMLNativeEngine.identity(version: PlantUMLNativeRelease.version, hasDot: false))
        #expect(native != PlantUMLNativeEngine.identity(version: "1.2026.8", hasDot: true))
    }

    @Test func cachedRenderUsesTheKeyOfTheChosenEngine() throws {
        let folder = Folder()
        try Self.installFake("#!/bin/sh\nexit 1\n", in: folder.url)
        let defaults = Self.defaults()
        let support = PlantUMLNativeSupport(root: folder.url, defaults: defaults, isSupported: true, dot: nil)
        #expect(support.status == .ready)
        let cache = RenderCache(directory: nil)
        let source = "@startuml\nA -> B\n@enduml"
        let svg = { (id: String) in Data("<svg xmlns=\"http://www.w3.org/2000/svg\"><g id=\"\(id)\"/></svg>".utf8) }
        cache.store(svg("native"), for: PlantUMLEngine.cacheKey(source, format: "svg", appearance: .light, theme: .classic, engine: support.identity))
        cache.store(svg("browser"), for: PlantUMLEngine.cacheKey(source, format: "svg", appearance: .light, theme: .classic))
        let renderer = PlantUMLRenderer(cache: cache, theme: { .classic }, native: support)
        #expect(renderer.cachedRender(source, appearance: .light)?.contains("native") == true)
        defaults.set(PlantUMLEngineSetting.builtIn.rawValue, forKey: PlantUMLEngineSetting.key)
        #expect(renderer.cachedRender(source, appearance: .light)?.contains("browser") == true)
        #expect(PlantUMLRenderer(cache: cache, theme: { .classic }, native: nil).cachedRender(source, appearance: .light)?.contains("browser") == true)
    }

    @Test func quickLookUsesTheAppsNativeResult() async {
        let cache = RenderCache(directory: nil)
        let source = "@startuml\nA -> B\n@enduml"
        let native = PlantUMLNativeEngine.identity(version: PlantUMLNativeRelease.version, hasDot: true)
        cache.store(Data("<svg id=\"native\"/>".utf8), for: PlantUMLEngine.cacheKey(source, format: "svg", appearance: .light, theme: .classic, engine: native))
        let renderer = QuickLookRenderer(cache: cache, mermaid: QuickLookRenderer.mermaid, plantUML: QuickLookRenderer.plantUML, deadline: .now + .seconds(5), theme: .classic)
        guard case .svg(let svg) = await renderer.render(renderer: "plantuml", source: source, appearance: .light) else { Issue.record("no SVG"); return }
        #expect(svg == "<svg id=\"native\"/>")
    }

    // MARK: Fallback

    /// A native engine that cannot start renders with the browser engine,
    /// and after three failures in a row the app stops trying.
    @Test func renderFallsBackToTheBrowserEngine() async throws {
        let folder = Folder()
        try Self.installFake("#!/bin/sh\nexit 1\n", in: folder.url)
        let support = PlantUMLNativeSupport(root: folder.url, defaults: Self.defaults(), isSupported: true, dot: nil)
        let renderer = PlantUMLRenderer(cache: RenderCache(directory: nil), theme: { .classic }, native: support)
        let svg = try await renderer.render("@startuml\nAlice -> Bob\n@enduml", appearance: .light, folder: nil)
        #expect(svg.contains("Alice"))
        #expect(support.lastFallback != nil)
        for _ in 0..<2 { _ = try await renderer.render("@startuml\nAlice -> Bob\n@enduml", appearance: .light, folder: nil) }
        guard case .failed = support.status else { Issue.record("still \(support.status)"); return }
        #expect(support.nativeIdentity(for: "A -> B") == nil)
    }

    /// A source error from the native engine is shown, not hidden by a
    /// render with the browser engine.
    @Test func sourceErrorsAreNotFallbacks() throws {
        let request = PlantUMLNativeEngine.frame("@startuml\nA -> B\nfoo bar baz\n@enduml")
        #expect(throws: RendererError.self) {
            try PlantUMLNativeEngine.result(of: "ERROR\n2\nSyntax Error?\n", request: request, sourceLine: { $0 })
        }
        do {
            _ = try PlantUMLNativeEngine.result(of: "ERROR\n2\nSyntax Error?\n", request: request, sourceLine: { $0 })
        } catch RendererError.renderFailed(let message) {
            #expect(message.hasPrefix(PlantUMLDiagnostics.linePrefix(line: 3)))
            #expect(message.contains("Syntax Error?"))
        }
    }

    /// A fake PlantUML that answers each diagram twice. The process is out
    /// of step, so the render fails and the next render gets a new process,
    /// instead of the second reply going to the next diagram.
    @Test func secondReplyStopsTheProcess() async throws {
        let folder = Folder()
        // The sandbox starts no interpreter, so the fake is a C program.
        let code = """
        #include <stdio.h>
        #include <string.h>
        int main(int argc, char **argv) {
            const char *marker = "";
            for (int i = 1; i + 1 < argc; i++) if (strcmp(argv[i], "-pipedelimitor") == 0) marker = argv[i + 1];
            char line[4096];
            int n = 0;
            while (fgets(line, sizeof line, stdin)) {
                if (strncmp(line, "@end", 4) == 0) {
                    n++;
                    printf("<svg><text>first%d</text></svg>\\n%s\\n<svg><text>second%d</text></svg>\\n%s\\n", n, marker, n, marker);
                    fflush(stdout);
                }
            }
            return 0;
        }
        """
        let source = folder.url.appendingPathComponent("fake.c")
        try Data(code.utf8).write(to: source)
        let binary = folder.url.appendingPathComponent(PlantUMLNativeRelease.version, isDirectory: true)
        try FileManager.default.createDirectory(at: binary, withIntermediateDirectories: true)
        let cc = Process()
        cc.executableURL = URL(fileURLWithPath: "/usr/bin/cc")
        cc.arguments = ["-o", binary.appendingPathComponent("plantuml").path, source.path]
        try cc.run()
        cc.waitUntilExit()
        try #require(cc.terminationStatus == 0)
        let programs = PlantUMLNativeEngine.Programs(plantUML: folder.url.appendingPathComponent("\(PlantUMLNativeRelease.version)/plantuml"), dot: nil, profile: try #require(PlantUMLNativeEngine.profile))
        let engine = PlantUMLNativeEngine { programs }
        defer { engine.stopAll() }
        var results: [String] = []
        for _ in 0..<2 {
            do {
                results.append(try await engine.svg(for: "A -> B", appearance: .light))
            } catch let error as PlantUMLNativeEngine.Unavailable {
                results.append("unavailable: \(error.message)")
            }
        }
        // Never "second1" for the second render.
        #expect(!results.contains { $0.contains("second") }, "\(results)")
        #expect(results.allSatisfy { $0.contains("first1") || $0.contains("out of step") }, "\(results)")
        #expect(engine.processStarts == 2)
    }

    // MARK: Requests

    @Test func requestsAreOneBlock() {
        #expect(PlantUMLNativeEngine.frame("A -> B") == .init(text: "@startuml\nA -> B\n@enduml\n", startLine: 0))
        #expect(PlantUMLNativeEngine.frame("@startuml\nA -> B") == .init(text: "@startuml\nA -> B\n@enduml\n", startLine: 1))
        #expect(PlantUMLNativeEngine.frame("' note\n@startmindmap\n* A\n@endmindmap\n@startuml\nB\n@enduml").text == "@startmindmap\n* A\n@endmindmap\n")
        #expect(PlantUMLNativeEngine.frame("' note\n@startmindmap\n* A\n@endmindmap").startLine == 2)
    }

    /// Each request has exactly one line that PlantUML's pipe mode reads as
    /// a start, its first, and one that it reads as an end, its last. The
    /// pipe splits lines at `\n`, `\r\n` and a lone `\r`, and needs `@start`
    /// and `@end` in column 1 and in lower case.
    @Test(arguments: [
        "@startuml\r\nA -> B\r\n@enduml\r\n",
        "@startuml\rA -> B\r@enduml\r@startuml\rC -> D\r@enduml",
        "@startuml\nA -> B\r@enduml\r@startuml\nC -> D\n@enduml\n",
        "@startuml\nA -> B\n   \t@enduml\n@startuml\nC -> D\n@enduml\n",
        "@startuml\nA -> B\n@ENDUML\nC -> D\n@enduml\n",
        "@startuml\nA -> B\n\u{0B}@enduml\n\u{01}@startuml\nC -> D\n@enduml\n",
        "@startuml\nA -> B\n@enduml\n@startuml\nC -> D\n@enduml\n@startmindmap\n* E\n@endmindmap\n",
        "@startuml\nA -> B\n@startmindmap\n* C\n@endmindmap\n",
        "  @startuml\nA -> B\n  @enduml\n",
        "@STARTUML\nA -> B\n@ENDUML\n",
        "@startuml\nA -> B\u{2028}@enduml\n",
    ])
    func requestsHaveOneStartAndOneEnd(source: String) {
        let request = PlantUMLNativeEngine.frame(source)
        #expect(!request.text.contains("\r"))
        let lines = request.text.components(separatedBy: "\n").dropLast()
        let kind = "uml"
        #expect(lines.first == "@start\(kind)")
        #expect(lines.last == "@end\(kind)")
        #expect(lines.filter { $0.hasPrefix("@start") }.count == 1)
        #expect(lines.filter { $0.hasPrefix("@end") }.count == 1)
        #expect(lines.dropFirst().dropLast().allSatisfy { line in
            let trimmed = line.unicodeScalars.drop { $0.value <= 0x20 || $0.properties.isWhitespace }
            let head = String(String.UnicodeScalarView(trimmed)).lowercased()
            return !head.hasPrefix("@end") && !head.hasPrefix("@start")
        })
        #expect(request.text.contains("A -> B"))
        #expect(!request.text.contains("C -> D"))
    }

    @Test func requestsKeepTheLinesOfTheSource() {
        #expect(PlantUMLNativeEngine.frame("@startuml\r\nA -> B\r\n@enduml\r\n") == .init(text: "@startuml\nA -> B\n@enduml\n", startLine: 1))
        #expect(PlantUMLNativeEngine.frame("' a\r' b\r  @startuml diagram.svg\rA -> B\r@enduml") == .init(text: "@startuml diagram.svg\nA -> B\n@enduml\n", startLine: 3))
        #expect(PlantUMLNativeEngine.normalizedLineBreaks("a\r\nb\rc\nd") == "a\nb\nc\nd")
    }

    @Test func replyIsTheSVG() throws {
        let request = PlantUMLNativeEngine.frame("A -> B")
        #expect(try PlantUMLNativeEngine.result(of: "<?xml version=\"1.0\"?><svg><g/></svg>\n", request: request, sourceLine: { $0 }) == "<svg><g/></svg>")
        #expect(throws: RendererError.self) { try PlantUMLNativeEngine.result(of: "", request: request, sourceLine: { $0 }) }
    }

    @Test func graphvizVersionMatchesTheBuildScript() throws {
        let script = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Scripts/build-graphviz.sh")
        let text = try String(contentsOf: script, encoding: .utf8)
        #expect(text.contains("\nversion=\(PlantUMLNativeEngine.graphvizVersion)\n"))
    }

    @Test func profileIsBundled() {
        #expect(PlantUMLNativeEngine.profile.map { FileManager.default.fileExists(atPath: $0.path) } == true)
    }

    // MARK: Download

    @Test func installChecksBothDigests() throws {
        let folder = Folder()
        let zip = try Self.fakeRelease(in: folder.url)
        let root = folder.url.appendingPathComponent("root", isDirectory: true)
        let archive = try PlantUMLNativeRelease.sha256(of: zip)
        let program = try PlantUMLNativeRelease.sha256(of: folder.url.appendingPathComponent("content/plantuml"))
        #expect(throws: PlantUMLNativeRelease.InstallError.digestMismatch) {
            try PlantUMLNativeRelease.install(archive: zip, into: root, archiveDigest: String(repeating: "0", count: 64), programDigest: program)
        }
        #expect(throws: PlantUMLNativeRelease.InstallError.programMismatch) {
            try PlantUMLNativeRelease.install(archive: zip, into: root, archiveDigest: archive, programDigest: String(repeating: "0", count: 64))
        }
        #expect(PlantUMLNativeRelease.installedProgram(in: root) == nil)
        #expect(((try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? []).isEmpty)

        // An older version goes when the pinned one is installed.
        try FileManager.default.createDirectory(at: root.appendingPathComponent("1.2020.1"), withIntermediateDirectories: true)
        let installed = try PlantUMLNativeRelease.install(archive: zip, into: root, archiveDigest: archive, programDigest: program)
        #expect(PlantUMLNativeRelease.installedProgram(in: root) == installed)
        #expect(try FileManager.default.contentsOfDirectory(atPath: root.path) == [PlantUMLNativeRelease.version])
    }

    @Test func pinnedDigestsAreSHA256() {
        for digest in [PlantUMLNativeRelease.archiveDigest, PlantUMLNativeRelease.programDigest] {
            #expect(digest.count == 64 && digest.allSatisfy(\.isHexDigit))
        }
        #expect(PlantUMLNativeRelease.url.absoluteString.contains(PlantUMLNativeRelease.version))
        #expect(PlantUMLNativeRelease.url.host == "github.com")
    }

    @Test func downloadInstallsAVerifiedRelease() async throws {
        let folder = Folder()
        let zip = try Self.fakeRelease(in: folder.url)
        let root = folder.url.appendingPathComponent("root", isDirectory: true)
        let digests = (try PlantUMLNativeRelease.sha256(of: zip), try PlantUMLNativeRelease.sha256(of: folder.url.appendingPathComponent("content/plantuml")))
        let support = PlantUMLNativeSupport(root: root, defaults: Self.defaults(), isSupported: true, dot: nil, fetch: Self.localFetch(zip), digests: digests, checksInstall: false)
        #expect(support.status == .notDownloaded)
        #expect(support.nativeIdentity(for: "A -> B") == nil)
        support.prepare()
        #expect(support.status.isDownloading)
        await support.waitForDownload()
        #expect(support.status == .ready)
        #expect(support.nativeIdentity(for: "A -> B") == support.identity)
        #expect(support.installedSize > 0)

        support.remove()
        #expect(support.status == .notDownloaded)
        #expect(support.setting == .builtIn)
        #expect(!FileManager.default.fileExists(atPath: root.path))
    }

    @Test func downloadThatFailsItsCheckIsNotUsed() async throws {
        let folder = Folder()
        let zip = try Self.fakeRelease(in: folder.url)
        let root = folder.url.appendingPathComponent("root", isDirectory: true)
        let support = PlantUMLNativeSupport(root: root, defaults: Self.defaults(), isSupported: true, dot: nil, fetch: Self.localFetch(zip),
                                            digests: (PlantUMLNativeRelease.archiveDigest, PlantUMLNativeRelease.programDigest), checksInstall: false)
        support.prepare()
        await support.waitForDownload()
        #expect(support.status == .failed(PlantUMLNativeRelease.InstallError.digestMismatch.localizedDescription))
        #expect(support.nativeIdentity(for: "A -> B") == nil)
        #expect(PlantUMLNativeRelease.installedProgram(in: root) == nil)
        // A failed download waits for Try Again.
        support.prepare()
        #expect(!support.status.isDownloading)
    }

    @Test func downloadErrorsAreShown() async {
        let folder = Folder()
        let support = PlantUMLNativeSupport(root: folder.url, defaults: Self.defaults(), isSupported: true, dot: nil,
                                            fetch: { _, _ in throw URLError(.notConnectedToInternet) }, checksInstall: false)
        support.prepare()
        await support.waitForDownload()
        guard case .failed(let reason) = support.status else { Issue.record("status \(support.status)"); return }
        #expect(!reason.isEmpty)
    }

    // MARK: The real engine

    private nonisolated static var realPrograms: PlantUMLNativeEngine.Programs? {
        let environment = ProcessInfo.processInfo.environment
        guard let plantUML = environment["DIAGRAMSTUDIO_PLANTUML_NATIVE"], let profile = PlantUMLNativeEngine.profile else { return nil }
        return PlantUMLNativeEngine.Programs(plantUML: URL(fileURLWithPath: plantUML), dot: environment["DIAGRAMSTUDIO_DOT"].map(URL.init(fileURLWithPath:)), profile: profile)
    }

    @Test(.enabled(if: realPrograms != nil)) func realEngineRendersAndReportsErrors() async throws {
        let programs = Self.realPrograms
        let engine = PlantUMLNativeEngine { programs }
        defer { engine.stopAll() }
        let svg = try await engine.svg(for: "@startuml\nAlice -> Bob : hello\n@enduml", appearance: .light, theme: .softPastel)
        #expect(svg.hasPrefix("<svg") && svg.contains("Alice"))
        let dark = try await engine.svg(for: "@startuml\nclass Car\nCar --> Wheel\n@enduml", appearance: .dark)
        #expect(dark.contains("Wheel"))
        do {
            _ = try await engine.svg(for: "@startuml\nAlice -> Bob\nthis is not plantuml (\n@enduml", appearance: .light, theme: .softPastel)
            Issue.record("no error")
        } catch RendererError.renderFailed(let message) {
            #expect(message.hasPrefix(PlantUMLDiagnostics.linePrefix(line: 3)))
        }
        // The process still renders after an error.
        #expect(try await engine.svg(for: "A -> B", appearance: .light).contains("<svg"))
    }

    /// Sources with odd line breaks, end lines and several blocks, each
    /// followed by a plain diagram: every reply belongs to its own diagram,
    /// and the process stays in step.
    @Test(.enabled(if: realPrograms != nil)) func realEngineRepliesStayInStep() async throws {
        let programs = Self.realPrograms
        let engine = PlantUMLNativeEngine(timeout: .seconds(20)) { programs }
        defer { engine.stopAll() }
        let sources = [
            "@startuml\r\nAlpha1 -> Beta1\r\n@enduml\r\n",
            "@startuml\rAlpha2 -> Beta2\r@enduml\r@startuml\rGamma -> Delta\r@enduml",
            "@startuml\nAlpha3 -> Beta3\r@enduml\r@startuml\nGamma -> Delta\n@enduml\n",
            "@startuml\nAlpha4 -> Beta4\n   \t@enduml\n@startuml\nGamma -> Delta\n@enduml\n",
            "@startuml\nAlpha5 -> Beta5\n@ENDUML\nGamma -> Delta\n@enduml\n",
            "@startuml\nAlpha6 -> Beta6\n@enduml\n@startuml\nGamma -> Delta\n@enduml\n",
            "@startuml\nAlpha7 -> Beta7\n@startmindmap\n* Gamma\n@endmindmap\n",
            "  @startuml\nAlpha8 -> Beta8\n  @enduml\n",
            "@startuml\nAlpha9 -> Beta9 : label\u{2028}@enduml\n",
        ]
        for (index, source) in sources.enumerated() {
            let svg: String
            do {
                svg = try await engine.svg(for: source, appearance: .light)
            } catch RendererError.renderFailed where source.contains("\u{2028}") {
                // PlantUML's parser rejects U+2028, but its pipe does not
                // split lines there, so the next reply is still in step.
                svg = "Alpha\(index + 1)"
            } catch {
                Issue.record("source \(index + 1): \(error)")
                continue
            }
            #expect(svg.contains("Alpha\(index + 1)"), "source \(index + 1)")
            #expect(!svg.contains("Gamma"), "source \(index + 1)")
            let plain = try await engine.svg(for: "@startuml\nPlain\(index) -> Other\(index)\n@enduml", appearance: .light)
            #expect(plain.contains("Plain\(index)"), "after source \(index + 1)")
        }
        #expect(engine.processStarts == 1)
    }

    @Test(.enabled(if: realPrograms?.dot != nil)) func realEngineUsesTheBundledDot() async throws {
        let programs = Self.realPrograms
        let engine = PlantUMLNativeEngine { programs }
        defer { engine.stopAll() }
        let svg = try await engine.svg(for: "@startuml\ntestdot\n@enduml", appearance: .light)
        #expect(svg.contains(PlantUMLNativeEngine.graphvizVersion))
    }
}
