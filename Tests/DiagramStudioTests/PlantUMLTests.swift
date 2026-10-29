import AppKit
import Foundation
import Testing
@testable import DiagramStudio
@testable import DiagramStudioCore

struct PlantUMLDiagnosticsTests {
    private let fallback = "The diagram source could not be rendered. Check the highlighted source."

    private func summary(_ text: String) -> String { PlantUMLDiagnostics.summary(from: Data(text.utf8)) }
    private func include(_ file: String) -> String {
        "Could not include ‘\(file)’. Only files in the document's folder or below it can be included, and only when the document is saved."
    }

    @Test func extractsSyntaxErrorWithLine() {
        let html = "<html><head><style>p { color: red }</style><script>alert(1)</script></head><body><p>Welcome to PlantUML!</p><p>Syntax Error? (Assumed diagram type: sequence) on line 3</p></body></html>"
        #expect(summary(html) == "Line 3: Syntax Error? (Assumed diagram type: sequence) on line 3. Check the highlighted diagram source.")
    }

    @Test func extractsSyntaxErrorWithoutLine() {
        #expect(summary("Syntax error") == "Syntax error. Check the highlighted diagram source.")
    }

    @Test func doesNotDoubleTrailingPeriod() {
        #expect(summary("Syntax error.") == "Syntax error. Check the highlighted diagram source.")
    }

    /// The error image that PlantUML's server returns: the welcome text, the
    /// failing line in "[From string (line N)]" and the error text in red.
    @Test func extractsErrorTextFromErrorImage() {
        let svg = """
            <svg><g><text fill="#000">Welcome to PlantUML!</text><text fill="#000">[From string (line 3) ]</text>\
            <text fill="#33FF02">@startuml</text><text fill="#33FF02">Bob -&gt; Alice: line 9</text>\
            <text fill="#33FF02" text-decoration="wavy underline">!if %f()</text>\
            <text x="9.6" fill="#F00" font-size="14">Unknown built-in function &quot;f&quot;</text></g></svg>
            """
        #expect(summary(svg) == "Line 3: Unknown built-in function \"f\". Check the highlighted diagram source.")
        #expect(summary(svg.replacingOccurrences(of: "Unknown built-in function &quot;f&quot;", with: "cannot include missing.puml"))
            == "Line 3: \(include("missing.puml"))")
    }

    /// The error image of the browser build, as it rendered a syntax error.
    @Test func recognisesTheBrowserErrorImage() {
        let svg = """
            <svg><g><text fill="#000000">PlantUML version $version$</text>\
            <text fill="#000000">[From textarea (line 3) ]</text><text fill="#33FF02">@startuml</text>\
            <text fill="#33FF02" text-decoration="wavy underline">A -&gt;</text>\
            <text fill="#FF0000"> Syntax Error? (Assumed diagram type: sequence)</text></g></svg>
            """
        #expect(PlantUMLDiagnostics.errorImageSummary(svg) == "Line 3: Syntax Error? (Assumed diagram type: sequence). Check the highlighted diagram source.")
    }

    /// A diagram can show the marker text or red text. Only both together
    /// mark an error image.
    @Test func doesNotTakeADiagramForAnErrorImage() {
        #expect(PlantUMLDiagnostics.errorImageSummary(##"<svg><text fill="#000000">[From textarea (line 3) ]</text></svg>"##) == nil)
        #expect(PlantUMLDiagnostics.errorImageSummary(##"<svg><text fill="#FF0000">Warning</text></svg>"##) == nil)
        #expect(PlantUMLDiagnostics.errorImageSummary(##"<svg><text fill="#FF0000">[From textarea]</text></svg>"##) == nil)
    }

    @Test func explainsAMissingStandardLibrary() {
        #expect(summary("<p>Error line 2 in file: x</p><p>cannot include &lt;awslib/AWSCommon&gt;</p>")
            == "Line 2: Could not include ‘<awslib/AWSCommon>’. Diagram Studio does not bundle this part of PlantUML's standard library.")
    }

    @Test func editorMessageLeavesOutLineAndAdvice() {
        #expect(PlantUMLDiagnostics.editorMessage(for: "Line 3: Syntax error. Check the highlighted diagram source.") == "Syntax error.")
        #expect(PlantUMLDiagnostics.editorMessage(for: "Syntax error on line 2") == "Syntax error on line 2")
    }

    @Test func extractsIncludeError() {
        #expect(summary("<p>Error line 2 in file: x</p><p>cannot include &quot;missing.puml&quot;</p>")
            == "Line 2: \(include("\"missing.puml\""))")
    }

    @Test func decodesEntitiesAndCollapsesWhitespace() {
        #expect(summary("syntax&nbsp;error\n\n  near &lt;b&gt; &amp; &#39;x&#39;") == "syntax error near <b> & 'x'. Check the highlighted diagram source.")
    }

    @Test func fallsBackForUnknownOrEmptyText() {
        #expect(summary("") == fallback)
        #expect(summary("<html><body>   </body></html>") == fallback)
        #expect(summary("Something else went wrong") == fallback)
        #expect(PlantUMLDiagnostics.summary(from: Data([0xFF, 0xFE, 0xFD])) == fallback)
    }

    @Test func findsLineNumber() {
        #expect(PlantUMLDiagnostics.lineNumber(in: "Error on LINE 12 here") == 12)
        #expect(PlantUMLDiagnostics.lineNumber(in: "No number") == nil)
        #expect(PlantUMLDiagnostics.lineNumber(in: "pipeline 4") == nil)
    }
}

/// A temporary folder of files, removed afterwards.
private final class Folder {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("PlantUMLTests-\(UUID().uuidString)", isDirectory: true)

    init() throws { try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true) }

    deinit { try? FileManager.default.removeItem(at: url) }

    @discardableResult
    func write(_ path: String, _ text: String) throws -> URL {
        try write(path, Data(text.utf8))
    }

    @discardableResult
    func write(_ path: String, _ data: Data) throws -> URL {
        let file = url.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: file)
        return file
    }

    func link(_ path: String, to destination: String) throws {
        try FileManager.default.createSymbolicLink(atPath: url.appendingPathComponent(path).path, withDestinationPath: destination)
    }
}

struct PlantUMLFileLoaderTests {
    private func refusal(_ loader: PlantUMLFileLoader, _ path: String, from: String? = nil) -> PlantUMLFileLoader.Refusal? {
        do {
            _ = try loader.file(path, from: from)
            return nil
        } catch {
            return error as? PlantUMLFileLoader.Refusal
        }
    }

    @Test func readsFilesInTheFolderAndBelowIt() throws {
        let folder = try Folder()
        try folder.write("common.puml", "A -> B")
        try folder.write("parts/style.puml", "skinparam x y")
        try folder.write("parts/inner/nested.puml", "C -> D")
        let loader = PlantUMLFileLoader(folder: folder.url)
        #expect(try loader.file("common.puml", from: nil) == .init(id: "common.puml", text: "A -> B"))
        #expect(try loader.file("./parts/style.puml", from: nil).id == "parts/style.puml")
        // A nested include is relative to the file that includes it.
        #expect(try loader.file("inner/nested.puml", from: "parts/style.puml").text == "C -> D")
        #expect(try loader.file("../common.puml", from: "parts/style.puml").id == "common.puml")
    }

    @Test func refusesEverythingWithoutAFolder() {
        let loader = PlantUMLFileLoader(folder: nil)
        #expect(refusal(loader, "common.puml") == .noFolder)
        #expect(refusal(loader, "/etc/hosts") == .noFolder)
    }

    @Test func refusesPathsOutsideTheFolder() throws {
        let parent = try Folder()
        try parent.write("secret.txt", "secret")
        try parent.write("doc/common.puml", "A -> B")
        let loader = PlantUMLFileLoader(folder: parent.url.appendingPathComponent("doc"))
        #expect(refusal(loader, "../secret.txt") == .outsideFolder)
        #expect(refusal(loader, "common.puml/../../secret.txt") == .outsideFolder)
        #expect(refusal(loader, "../secret.txt", from: "common.puml") == .outsideFolder)
        #expect(refusal(loader, parent.url.appendingPathComponent("secret.txt").path) == .outsideFolder)
        #expect(refusal(loader, "/etc/hosts") == .outsideFolder)
        #expect(refusal(loader, "~/.zshrc") == .outsideFolder)
        #expect(refusal(loader, "common.puml", from: "/etc/hosts") == .outsideFolder)
    }

    @Test func refusesURLs() throws {
        let folder = try Folder()
        let loader = PlantUMLFileLoader(folder: folder.url)
        for path in ["https://example.com/a.puml", "http://localhost/a", "file:///etc/hosts", "C:/a.puml", "data:text/plain,A"] {
            #expect(refusal(loader, path) == .outsideFolder)
        }
    }

    @Test func refusesSymbolicLinksThatLeaveTheFolder() throws {
        let parent = try Folder()
        try parent.write("secret.txt", "secret")
        try parent.write("doc/common.puml", "A -> B")
        try parent.link("doc/escape.puml", to: parent.url.appendingPathComponent("secret.txt").path)
        try parent.link("doc/outside", to: parent.url.path)
        try parent.link("doc/inside.puml", to: "common.puml")
        let loader = PlantUMLFileLoader(folder: parent.url.appendingPathComponent("doc"))
        #expect(refusal(loader, "escape.puml") == .outsideFolder)
        #expect(refusal(loader, "outside/secret.txt") == .outsideFolder)
        #expect(try loader.file("inside.puml", from: nil) == .init(id: "common.puml", text: "A -> B"))
    }

    /// The folder itself can be reached through a symbolic link, as /tmp is.
    @Test func acceptsAFolderPathWithSymbolicLinks() throws {
        let parent = try Folder()
        try parent.write("doc/common.puml", "A -> B")
        try parent.link("alias", to: parent.url.appendingPathComponent("doc").path)
        let loader = PlantUMLFileLoader(folder: parent.url.appendingPathComponent("alias"))
        #expect(try loader.file("common.puml", from: nil).text == "A -> B")
    }

    @Test func refusesMissingFilesFoldersAndBinaryFiles() throws {
        let folder = try Folder()
        try folder.write("parts/a.puml", "A")
        try folder.write("image.png", Data([0x89, 0x50, 0x4E, 0x47, 0, 1]))
        try folder.write("latin1.txt", Data([0x41, 0xE9, 0x42]))
        let loader = PlantUMLFileLoader(folder: folder.url)
        #expect(refusal(loader, "missing.puml") == .notFound)
        #expect(refusal(loader, "parts") == .notFound)
        #expect(refusal(loader, "image.png") == .notText)
        #expect(refusal(loader, "latin1.txt") == .notText)
        #expect(refusal(loader, "") == .outsideFolder)
    }

    @Test func limitsTheSizeOfFiles() throws {
        let folder = try Folder()
        try folder.write("large.puml", String(repeating: "a", count: PlantUMLFileLoader.maximumFileSize + 1))
        try folder.write("small.puml", "A")
        let loader = PlantUMLFileLoader(folder: folder.url)
        #expect(refusal(loader, "large.puml") == .tooLarge)
        for _ in 0..<PlantUMLFileLoader.maximumFiles { _ = try loader.file("small.puml", from: nil) }
        #expect(refusal(loader, "small.puml") == .tooLarge)
    }

    @Test func limitsTheTotalSize() throws {
        let folder = try Folder()
        try folder.write("part.puml", String(repeating: "a", count: PlantUMLFileLoader.maximumFileSize))
        let loader = PlantUMLFileLoader(folder: folder.url)
        let fits = PlantUMLFileLoader.maximumTotalSize / PlantUMLFileLoader.maximumFileSize
        for _ in 0..<fits { _ = try loader.file("part.puml", from: nil) }
        #expect(refusal(loader, "part.puml") == .tooLarge)
    }
}

struct PlantUMLPageTests {
    @Test func servesOnlyBundledFiles() throws {
        let folder = try #require(PlantUMLEngine.folder)
        let file = { (url: String) in PlantUMLPageSchemeHandler.file(for: URL(string: url), in: folder)?.lastPathComponent }
        #expect(file("diagramstudio-plantuml://app/index.html") == "index.html")
        #expect(file("diagramstudio-plantuml://app/plantuml.js") == "plantuml.js")
        #expect(file("diagramstudio-plantuml://app/c4.min.js") == "c4.min.js")
        #expect(file("diagramstudio-plantuml://app/../Mermaid/index.html") == nil)
        #expect(file("diagramstudio-plantuml://app/%2E%2E/Mermaid/index.html") == nil)
        #expect(file("diagramstudio-plantuml://app/sub/index.html") == nil)
        #expect(file("diagramstudio-plantuml://other/index.html") == nil)
        #expect(file("https://app/index.html") == nil)
        #expect(file("diagramstudio-plantuml://app/missing.js") == nil)
    }

    @Test func identityNamesTheBundledFiles() {
        #expect(PlantUMLEngine.identity.hasPrefix("plantuml-web:"))
        #expect(PlantUMLEngine.identity.count > "plantuml-web:".count)
    }

    @Test func cachesOnlySourcesThatReadNothingElse() {
        #expect(PlantUMLEngine.isCacheable("@startuml\nA -> B\n@enduml"))
        #expect(PlantUMLEngine.isCacheable("@startuml\n!include <C4/C4_Container>\n@enduml"))
        #expect(PlantUMLEngine.isCacheable("@startuml\n!theme cerulean\n@enduml"))
        #expect(!PlantUMLEngine.isCacheable("@startuml\n!include common.puml\n@enduml"))
        #expect(!PlantUMLEngine.isCacheable("@startuml\n!include_once common.puml\n@enduml"))
        #expect(!PlantUMLEngine.isCacheable("@startuml\n!includesub parts.puml!PART\n@enduml"))
        #expect(!PlantUMLEngine.isCacheable("@startuml\n!includeurl https://example.com/a.puml\n@enduml"))
        #expect(!PlantUMLEngine.isCacheable("@startuml\n!theme mine from themes\n@enduml"))
        #expect(!PlantUMLEngine.isCacheable("@startuml\ntitle %date(\"yyyy\")\n@enduml"))
        #expect(!PlantUMLEngine.isCacheable("@startuml\nA : <img:logo.png>\n@enduml"))
        #expect(!PlantUMLEngine.isCacheable("@startjson\n%load_json(\"a.json\")\n@endjson"))
    }
}

/// Renders with the bundled engine in a web view.
@MainActor
struct PlantUMLRendererTests {
    private let renderer = PlantUMLRenderer(cache: RenderCache(directory: nil))

    private func renderOrSkip(_ source: String, appearance: DiagramAppearance = .light, folder: URL? = nil) async throws -> String? {
        do {
            return try await renderer.render(source, appearance: appearance, folder: folder)
        } catch RendererError.engineUnavailable {
            return nil
        }
    }

    private func failure(_ source: String, folder: URL? = nil) async -> String? {
        do {
            _ = try await renderer.render(source, appearance: .light, folder: folder)
            return nil
        } catch RendererError.renderFailed(let message) {
            return message
        } catch {
            return error.localizedDescription
        }
    }

    @Test func rendersStandaloneSVG() async throws {
        guard let svg = try await renderOrSkip("@startuml\nAlice -> Bob : hello\n@enduml") else { return }
        #expect(svg.contains("<svg"))
        #expect(svg.contains("Alice") && svg.contains("hello"))
        #expect(try XMLDocument(xmlString: svg).rootElement()?.name == "svg")
    }

    @Test func rendersDarkDiagrams() async throws {
        guard let light = try await renderOrSkip("@startuml\nA -> B\n@enduml"),
              let dark = try await renderOrSkip("@startuml\nA -> B\n@enduml", appearance: .dark) else { return }
        #expect(light != dark)
    }

    @Test func reportsSyntaxErrorsWithTheSourceLine() async throws {
        guard try await renderOrSkip("@startuml\nA -> B\n@enduml") != nil else { return }
        let message = await failure("@startuml\nA -> B\nthis is not plantuml\n@enduml")
        #expect(message?.hasPrefix("Line 3: ") == true)
        #expect(message.flatMap(PlantUMLDiagnostics.lineNumber(in:)) == 3)
    }

    /// The first render of a new page can include files.
    @Test func includesFilesInTheFirstRenderOfAPage() async throws {
        let folder = try Folder()
        try folder.write("common.puml", "Alice -> Bob : included")
        let engine = PlantUMLEngine(timeout: .seconds(10))
        do {
            let svg = try await engine.svg(for: "@startuml\n!include common.puml\n@enduml", appearance: .light, folder: folder.url)
            #expect(svg.contains("included"))
        } catch RendererError.engineUnavailable {
            return
        }
    }

    @Test func includesFilesFromTheDocumentsFolderOnly() async throws {
        guard try await renderOrSkip("@startuml\nA -> B\n@enduml") != nil else { return }
        let parent = try Folder()
        try parent.write("secret.puml", "Secret -> Leak")
        try parent.write("doc/parts/actors.puml", "!include ../common.puml\nAlice -> Bob : included")
        try parent.write("doc/common.puml", "skinparam shadowing false")
        let folder = parent.url.appendingPathComponent("doc")
        let source = "@startuml\n!include parts/actors.puml\n@enduml"
        let svg = try await renderer.render(source, appearance: .light, folder: folder)
        #expect(svg.contains("included"))

        let outside = await failure("@startuml\n!include ../secret.puml\n@enduml", folder: folder)
        #expect(outside?.contains("Could not include") == true)
        let untitled = await failure(source, folder: nil)
        #expect(untitled?.hasPrefix("Line 2: Could not include") == true)
    }

    @Test func includesTheBundledStandardLibrary() async throws {
        guard let svg = try await renderOrSkip("@startuml\n!include <C4/C4_Container>\nPerson(user, \"Customer\")\nSystem(shop, \"Shop\")\nRel(user, shop, \"Uses\")\n@enduml") else { return }
        #expect(svg.contains("Customer") && svg.contains("Shop"))
    }

    @Test func exportsPNGAndPDF() async throws {
        let source = "@startuml\nAlice -> Bob : hello\n@enduml"
        guard let svg = try await renderOrSkip(source) else { return }
        let width = try #require(svg.firstMatch(of: #/width="(\d+)(px)?"/#).flatMap { Int($0.output.1) })
        let pdf = try await renderer.renderPDF(source, folder: nil)
        #expect(pdf.starts(with: Data("%PDF".utf8)))
        let png = try await renderer.renderPNG(source, folder: nil)
        #expect(DocumentExporter.pngWidth(png) == width * 2)
    }

    @Test func rendersOneAtATime() async throws {
        guard try await renderOrSkip("@startuml\nA -> B\n@enduml") != nil else { return }
        let svgs = try await withThrowingTaskGroup(of: (Int, String).self) { group in
            for index in 0..<6 {
                group.addTask { @MainActor in (index, try await renderer.render("@startuml\nA -> B : message \(index)\n@enduml", appearance: .light, folder: nil)) }
            }
            return try await group.reduce(into: [Int: String]()) { $0[$1.0] = $1.1 }
        }
        for index in 0..<6 { #expect(svgs[index]?.contains("message \(index)") == true) }
    }

    /// The engine runs in a worker, which has a small stack. The page
    /// renders the diagrams that need more.
    @Test func rendersDiagramsThatNeedALargerStack() async throws {
        guard let svg = try await renderOrSkip("@startuml\nnote as N\n<:smile:> deep\nend note\n@enduml") else { return }
        #expect(svg.contains("deep"))
    }

    /// A worker's text and images match a render on the page: bitmaps are
    /// PNG data, and spaces-only text has no height.
    @Test func rendersBitmapsInTheWorker() async throws {
        guard let svg = try await renderOrSkip("@startuml\n!include <C4/C4_Container>\nPerson(user, \"Customer\")\n@enduml") else { return }
        let base64 = try #require(svg.firstMatch(of: #/data:image/png;base64,([A-Za-z0-9+\/=]+)/#).map { String($0.output.1) })
        let image = try #require(Data(base64Encoded: base64).flatMap(NSBitmapImageRep.init(data:)))
        #expect(image.pixelsWide > 0 && image.pixelsHigh > 0)
    }

    /// A render that does not finish in time stops the worker, and the next
    /// render uses a new one. The timeout is an engine error, not a source
    /// error, so the app tries the diagram again later.
    @Test func stopsARenderThatHangs() async throws {
        let engine = PlantUMLEngine(timeout: .seconds(2))
        // Graphviz takes many seconds to lay out this graph.
        let links = (0..<6000).map { "C\($0 % 1000) --> C\(($0 * 7919 + 13) % 1000)" }
        let hang = "@startuml\n\(links.joined(separator: "\n"))\n@enduml"
        do {
            _ = try await engine.svg(for: hang, appearance: .light, folder: nil)
            Issue.record("The render did not time out.")
        } catch RendererError.engineUnavailable(let message) {
            #expect(message.contains("did not finish rendering within 2 seconds"))
        }
        let svg = try await engine.svg(for: "@startuml\nA -> B : after\n@enduml", appearance: .light, folder: nil)
        #expect(svg.contains("after"))
    }

    /// A worn worker is replaced only when the engine is idle, so the swap
    /// does not slow down a render while the user edits. Renders that come
    /// right after the swap wait for the new worker.
    @Test func replacesTheWorkerWhenIdle() async throws {
        let engine = PlantUMLEngine(rendersPerWorker: 2, swapDelay: .seconds(1))
        func render(_ index: Int) async throws {
            let svg = try await engine.svg(for: "@startuml\nA -> B : render \(index)\n@enduml", appearance: .light, folder: nil)
            #expect(svg.contains("render \(index)"))
        }
        do {
            // Past the budget, below the hard limit: no swap between renders.
            for index in 0..<3 { try await render(index) }
            #expect(engine.workerReplacements == 0)

            let deadline = ContinuousClock.now + .seconds(10)
            while engine.workerReplacements == 0, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(50)) }
            #expect(engine.workerReplacements == 1)

            try await withThrowingTaskGroup(of: Void.self) { group in
                for index in 3..<6 { group.addTask { @MainActor in try await render(index) } }
                try await group.waitForAll()
            }
            // Three renders on the new worker are below the hard limit.
            #expect(engine.workerReplacements == 1)
        } catch RendererError.engineUnavailable {
            return
        }
    }

    /// A worker that is never idle is replaced at the hard limit, twice the
    /// budget, while renders wait. The waiting renders still succeed.
    @Test func replacesABusyWorkerAtTheHardLimit() async throws {
        let engine = PlantUMLEngine(rendersPerWorker: 2, swapDelay: .seconds(60))
        #expect(engine.maximumRendersPerWorker == 4)
        do {
            let svgs = try await withThrowingTaskGroup(of: (Int, String).self) { group in
                for index in 0..<7 {
                    group.addTask { @MainActor in (index, try await engine.svg(for: "@startuml\nA -> B : busy \(index)\n@enduml", appearance: .light, folder: nil)) }
                }
                return try await group.reduce(into: [Int: String]()) { $0[$1.0] = $1.1 }
            }
            for index in 0..<7 { #expect(svgs[index]?.contains("busy \(index)") == true) }
            #expect(engine.workerReplacements == 1)
        } catch RendererError.engineUnavailable {
            return
        }
    }
}
