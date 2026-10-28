import AppKit
import Foundation
import Testing
@testable import DiagramStudio
@testable import DiagramStudioCore

struct MermaidDiagnosticsTests {
    @Test func leavesOutTheMarkerAndHeadingOfParseErrors() {
        let message = "Parse error on line 2:\ngraph TD A--\n-----------^\nExpecting 'AMP', 'COLON', got 'EOF'"
        #expect(MermaidDiagnostics.summary(message: message, line: 2, source: "graph TD\nA--") == "Line 2: Expecting 'AMP', 'COLON', got 'EOF'.")
    }

    @Test func readsTheLineFromTheMessage() {
        let message = "Parsing failed: Lexer error on line 3, column 10: unexpected character: ->x<- at offset: 35, skipped 1 characters."
        #expect(MermaidDiagnostics.summary(message: message, line: nil, source: "pie\n\"A\" : 1\n\"B\" : x") == "Line 3: unexpected character: ->x<- at offset: 35, skipped 1 characters.")
    }

    @Test func keepsMessagesWithoutALine() {
        #expect(MermaidDiagnostics.summary(message: "No diagram type detected matching given configuration for text: graphx", line: nil, source: "graphx") == "No diagram type detected matching given configuration for text: graphx.")
        #expect(MermaidDiagnostics.summary(message: "", line: nil, source: "") == MermaidDiagnostics.fallback)
    }

    /// Mermaid removes front matter, directives and comments before it parses,
    /// so its line numbers are changed to lines of the source.
    @Test func mapsLinesToTheSource() {
        let frontMatter = "---\ntitle: Hello\n---\ngraph TD\nA --> B\nB --> --> C"
        #expect(MermaidDiagnostics.summary(message: "Parse error on line 3:\nx\n-^\nExpecting 'A'", line: 3, source: frontMatter) == "Line 6: Expecting 'A'.")
        #expect(MermaidDiagnostics.parsedLineNumbers("%%{init: {'theme': 'forest'}}%%\ngraph TD\nA --> B") == [2, 3])
        #expect(MermaidDiagnostics.parsedLineNumbers("graph TD\n\n%% comment\nA --> B\n%%{init: {}}%%\nB") == [1, 4, 5, 6])
        #expect(MermaidDiagnostics.parsedLineNumbers("\r\n\r\ngraph TD\r\nA") == [3, 4])
    }
}

/// Renders with the bundled mermaid.js in a real web view. The tests stop
/// early when WebKit cannot load the page, for example without a window server.
@MainActor
struct MermaidRendererTests {
    private let renderer = MermaidRenderer(cache: RenderCache(directory: nil))

    private func renderOrSkip(_ source: String, appearance: DiagramAppearance = .light) async throws -> String? {
        do {
            return try await renderer.render(source, appearance: appearance, folder: nil)
        } catch RendererError.engineUnavailable {
            return nil
        }
    }

    @Test func rendersStandaloneSVG() async throws {
        guard let svg = try await renderOrSkip("graph TD\nA[Start] --> B[Done<br>now]") else { return }
        #expect(svg.hasPrefix("<svg"))
        #expect(svg.range(of: #"width="\d+""#, options: .regularExpression) != nil)
        #expect(svg.range(of: #"height="\d+""#, options: .regularExpression) != nil)
        // The SVG is XML, so it also loads as an image file.
        #expect(!svg.contains("<br>"))
        #expect(try XMLDocument(xmlString: svg).rootElement()?.name == "svg")
    }

    @Test func usesTheDarkThemeUnlessTheSourceChoosesOne() async throws {
        guard let light = try await renderOrSkip("graph TD\nA --> B"),
              let dark = try await renderOrSkip("graph TD\nA --> B", appearance: .dark),
              let forest = try await renderOrSkip("%%{init: {'theme': 'forest'}}%%\ngraph TD\nA --> B", appearance: .dark),
              let lightForest = try await renderOrSkip("%%{init: {'theme': 'forest'}}%%\ngraph TD\nA --> B") else { return }
        let style = { (svg: String) in svg.replacingOccurrences(of: #"mermaid-[0-9a-f-]+"#, with: "id", options: .regularExpression) }
        #expect(style(light) != style(dark))
        #expect(style(forest) == style(lightForest))
    }

    @Test func reportsParseErrorsWithTheSourceLine() async throws {
        do {
            _ = try await renderer.render("---\ntitle: Broken\n---\ngraph TD\nA --> B\nB --> --> C", appearance: .light, folder: nil)
            Issue.record("The broken diagram rendered.")
        } catch RendererError.renderFailed(let message) {
            #expect(message.hasPrefix("Line 6: "))
            #expect(PlantUMLDiagnostics.lineNumber(in: message) == 6)
        } catch RendererError.engineUnavailable {
            return
        }
    }

    @Test func removesScriptsAndKeepsLabels() async throws {
        guard let svg = try await renderOrSkip("flowchart LR\nA[\"<img src=x onerror=alert(1)>Label <b>bold</b>\"] --> B[\"<a href='javascript:alert(2)'>link</a>\"]\nclick A \"javascript:alert(3)\"") else { return }
        #expect(!svg.contains("alert") && !svg.contains("onerror") && !svg.contains("javascript"))
        #expect(svg.contains("<foreignObject") && svg.contains("Label") && svg.contains("<b>bold</b>"))
    }

    @Test func exportsPNGAtTwiceTheSVGSize() async throws {
        guard let svg = try await renderOrSkip("graph TD\nA --> B") else { return }
        let width = try #require(svg.firstMatch(of: #/width="(\d+)"/#).flatMap { Int($0.output.1) })
        let png = try await renderer.renderPNG("graph TD\nA --> B", folder: nil)
        #expect(DocumentExporter.pngWidth(png) == width * 2)
        let pdf = try await renderer.renderPDF("graph TD\nA --> B", folder: nil)
        #expect(pdf.starts(with: Data("%PDF".utf8)))
    }

    /// A flowchart that takes mermaid.js a while to lay out.
    private static func largeFlowchart(nodes: Int, tag: String) -> String {
        "flowchart TD\n" + (0..<nodes).map { "  \(tag)\($0)[Node \($0)] --> \(tag)\(($0 * 7 + 3) % nodes)\n  \(tag)\($0) --> \(tag)\(($0 * 13 + 5) % nodes)" }.joined(separator: "\n")
    }

    /// The page renders one diagram at a time. Each render gets the whole
    /// timeout once it starts, so diagrams that wait behind others, as while
    /// the user types, do not run out of time, and a render that did run out
    /// of time does not stop the next one.
    @Test func timesEachRenderFromItsStart() async throws {
        let engine = MermaidEngine(timeout: .seconds(3))
        do {
            _ = try await engine.svg(for: "graph TD\nA --> B", appearance: .light)
        } catch RendererError.engineUnavailable {
            return
        }
        let sources = (0..<24).map { Self.largeFlowchart(nodes: 30, tag: "n\($0)x") }
        let results = await withTaskGroup(of: (any Error)?.self) { group in
            for source in sources {
                group.addTask { @MainActor in
                    do { _ = try await engine.svg(for: source, appearance: .light); return nil } catch { return error }
                }
            }
            return await group.reduce(into: [String]()) { if let error = $1 { $0.append(error.localizedDescription) } }
        }
        #expect(results.isEmpty, "\(results.count) renders failed: \(results.first ?? "")")
    }

    /// A render that runs out of time is not an error in the diagram, so the
    /// app does not keep it as the diagram's result and tries again.
    @Test func reportsATimeoutAsAnEngineError() async throws {
        let engine = MermaidEngine(timeout: .milliseconds(1))
        do {
            _ = try await engine.svg(for: Self.largeFlowchart(nodes: 100, tag: "t"), appearance: .light)
            Issue.record("The render did not time out.")
        } catch RendererError.engineUnavailable(let message) {
            #expect(message.hasPrefix("Mermaid did not finish rendering within"))
        }
    }
}
