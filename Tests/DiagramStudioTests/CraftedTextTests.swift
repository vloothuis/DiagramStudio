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

    /// The processor time that `body` takes on this thread. Unlike the time
    /// on the clock, it does not include the time that other work on a busy
    /// machine, such as tests that run in parallel, keeps the thread waiting.
    private static func measure(_ body: () -> Void) -> Duration {
        let start = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
        body()
        return .nanoseconds(Int64(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - start))
    }

    private static func expectFast(_ limit: Duration, _ name: String, _ body: () -> Void) {
        let time = measure(body)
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
    // size. Before, some of these inputs took minutes or hours. A fixed time
    // limit fails on a busy test machine, so these tests check how the time
    // grows instead: a reader that reads each part of the text a few times
    // takes about four times as long for four times the text, and one that
    // backtracks takes 16 times as long or more. Both sizes are timed on
    // the same machine at the same moment, so the speed of the machine and
    // its load cancel out.

    /// The time a reader may take on four times the text, as a multiple of
    /// its time on the text: between linear growth (4) and quadratic (16).
    private static let growthLimit = 10.0
    /// A reader that finishes the larger text within this time passes
    /// without the comparison, because timer noise dominates short times.
    private static let noiseFloor = Duration.milliseconds(50)

    /// Expects `read` to take about linear time on each input: on the input
    /// at four times `size` at most `growthLimit` times as long as at
    /// `size`. A moment of load can slow one run, so a pair that does not
    /// fit is timed again, up to three times, and the best times count.
    private static func expectLinear(_ what: String, size: Int, _ read: (String) -> Void) {
        for ((name, smallText), (_, largeText)) in zip(inputs(size: size), inputs(size: 4 * size)) {
            var smallTime = Duration.seconds(1000), largeTime = Duration.seconds(1000)
            var fits = false
            for _ in 0..<3 where !fits {
                smallTime = min(smallTime, measure { read(smallText) })
                largeTime = min(largeTime, measure { read(largeText) })
                fits = largeTime < noiseFloor || largeTime / max(smallTime, .microseconds(100)) <= growthLimit
            }
            #expect(fits, "\(what) of \(name) took \(largeTime) for \(4 * size) bytes and \(smallTime) for \(size) bytes")
        }
    }

    @Test func readsSpotlightMetadataQuickly() {
        for kind in [DocumentKind.plantUML, .mermaid, .markdown] {
            Self.expectLinear("\(kind) metadata", size: 32 * 1024) { _ = SpotlightMetadata(text: $0, kind: kind) }
        }
    }

    @Test func readsMarkdownQuickly() {
        Self.expectLinear("outline", size: 32 * 1024) { _ = MarkdownOutlineParser().parse($0) }
        Self.expectLinear("diagrams", size: 64 * 1024) { _ = MarkdownDiagramParser().parse($0) }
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
