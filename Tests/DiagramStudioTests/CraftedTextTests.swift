import Foundation
import Testing
@testable import DiagramStudioCore

/// Crafted text that made the patterns that read diagram and Markdown text
/// backtrack for minutes or hours. Each reader must now finish quickly.
@Suite(.serialized)
struct CraftedTextTests {
    private static let megabyte = 1 << 20

    /// Text of about `size` bytes that repeats `part`.
    private static func repeated(_ part: String, size: Int = megabyte, before: String = "", after: String = "") -> String {
        before + String(repeating: part, count: size / part.utf8.count) + after
    }

    /// Long lines without the end that a pattern looks for, many lines, and nested brackets.
    private static func inputs(size: Int) -> [(name: String, text: String)] {
        [
            ("words and spaces", repeated("a ", size: size, before: "@startuml\n")),
            ("spaces", repeated(" ", size: size, before: "@startuml\n", after: "x")),
            ("word characters", repeated("a", size: size)),
            ("words and dashes", repeated("a-", size: size)),
            ("dashes", repeated("-", size: size)),
            ("blank lines", repeated("\n", size: size)),
            ("lines of spaces", repeated(" \n", size: size)),
            ("open brackets", repeated("[\n", size: size)),
            ("nested parentheses", repeated("(", size: size / 2) + repeated(")", size: size / 2)),
            ("arrows to parentheses", repeated("-(", size: size)),
            ("comments", repeated("/''/", size: size)),
            ("tags", repeated("<a:", size: size)),
            ("arrow colours", repeated("-[", size: size)),
            ("link texts", repeated("-- ", size: size, before: "graph TD\n")),
            ("node data", repeated("@{", size: size, before: "graph TD\n")),
            ("message without arrow", repeated(" ", size: size, before: "sequenceDiagram\nA", after: "x")),
            ("entity without brace", repeated(" ", size: size, before: "erDiagram\na", after: "x")),
            ("title with spaces", repeated(" ", size: size, before: "gantt\ntitle x", after: "y")),
            ("pie titles", repeated("title ", size: size, before: "pie ")),
            ("heading links", repeated("[a](", size: size, before: "# ")),
            ("unclosed fences", repeated("```plantuml\n", size: size)),
        ]
    }

    private static func expectFast(_ limit: Duration, _ name: String, _ body: () -> Void) {
        let time = ContinuousClock().measure(body)
        #expect(time < limit, "\(name) took \(time)")
    }

    @Test func findsTheKindQuickly() {
        for (name, text) in Self.inputs(size: Self.megabyte) {
            for renderer in ["plantuml", "mermaid"] {
                Self.expectFast(.milliseconds(100), "\(renderer) kind of \(name)") {
                    _ = DiagramDescription.kind(source: text, renderer: renderer)
                }
            }
        }
    }

    /// A description reads at most 256 KB, in about 0.5 seconds at most in a
    /// debug build. The app finds it off the main actor.
    @Test func describesQuickly() {
        for (name, text) in Self.inputs(size: Self.megabyte) {
            for renderer in ["plantuml", "mermaid"] {
                Self.expectFast(.seconds(3), "\(renderer) description of \(name)") {
                    _ = DiagramDescription(source: text, renderer: renderer)
                }
            }
        }
    }

    // The readers below read all the text, so their time grows with its
    // size. The sizes and limits leave room for a busy test machine. Before,
    // some of these inputs took minutes or hours.

    @Test func readsSpotlightMetadataQuickly() {
        for (name, text) in Self.inputs(size: 64 * 1024) {
            for kind in [DocumentKind.plantUML, .mermaid, .markdown] {
                Self.expectFast(.seconds(1), "\(kind) metadata of \(name)") { _ = SpotlightMetadata(text: text, kind: kind) }
            }
        }
    }

    @Test func readsMarkdownQuickly() {
        for (name, text) in Self.inputs(size: 64 * 1024) {
            Self.expectFast(.seconds(1), "outline of \(name)") { _ = MarkdownOutlineParser().parse(text) }
        }
        for (name, text) in Self.inputs(size: 256 * 1024) {
            Self.expectFast(.milliseconds(500), "diagrams of \(name)") { _ = MarkdownDiagramParser().parse(text) }
        }
    }

    @Test func checksSourcesAndImagesQuickly() {
        let size = 256 * 1024
        let inputs = Self.inputs(size: size) + [
            ("includes", Self.repeated("a", size: size, before: "!include")),
            ("themes", Self.repeated("!theme ", size: size)),
            ("error sources", Self.repeated("[From ", size: size)),
            ("URLs", Self.repeated("url(", size: size)),
            ("quoted image sets", Self.repeated("\"", size: size, before: "image-set(")),
        ]
        for (name, text) in inputs {
            Self.expectFast(.milliseconds(500), "cache check of \(name)") {
                _ = PlantUMLEngine.isCacheable(text)
                _ = PlantUMLEngine.readsFiles(text)
            }
            Self.expectFast(.milliseconds(500), "error image of \(name)") { _ = PlantUMLDiagnostics.errorImageSummary(text) }
            Self.expectFast(.milliseconds(500), "CSS of \(name)") { _ = SVGSanitizer.cleanCSS(text) }
        }
    }

    @Test func removesUnclosedURLs() {
        #expect(SVGSanitizer.cleanCSS("fill:url(https://x") == "fill:none")
        #expect(SVGSanitizer.cleanCSS("background:image-set(\"https://x\" 1x") == "background:none")
        #expect(SVGSanitizer.cleanCSS("fill:url(#a") == "fill:url(#a")
    }
}
