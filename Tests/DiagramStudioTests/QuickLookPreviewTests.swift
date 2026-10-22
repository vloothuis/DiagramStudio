import Foundation
import Testing
@testable import DiagramStudioCore

struct QuickLookPreviewTests {
    static let packageDirectory = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

    /// A preview whose renders come from a table of renderer and appearance.
    static func preview(_ renders: [String: QuickLookPreview.Render]) -> QuickLookPreview {
        QuickLookPreview { renderer, _, appearance in renders["\(renderer) \(appearance.rawValue)"] }
    }

    /// The SVG in each data URL of the page, in order.
    static func images(in html: String) -> [String] {
        html.matches(of: #/data:image/svg\+xml;base64,([A-Za-z0-9+\/=]+)/#).compactMap {
            Data(base64Encoded: String($0.output.1)).map { String(decoding: $0, as: UTF8.self) }
        }
    }

    static func svg(_ label: String) -> String {
        #"<svg xmlns="http://www.w3.org/2000/svg" width="40" height="20"><text>\#(label)</text></svg>"#
    }

    @Test func showsLightAndDarkDiagrams() async throws {
        let preview = Self.preview(["mermaid light": .svg(Self.svg("light")), "mermaid dark": .svg(Self.svg("dark"))])
        let html = await preview.html(source: "flowchart LR\n  A --> B", kind: .mermaid, title: "flow.mmd")
        #expect(html.contains(#"<meta name="color-scheme" content="light dark">"#))
        #expect(html.contains("@media (prefers-color-scheme: dark)"))
        #expect(html.contains(#"<picture><source media="(prefers-color-scheme: dark)" srcset="data:image/svg+xml;base64,"#))
        let images = Self.images(in: html)
        #expect(images.count == 2)
        #expect(images.first?.contains("<text>dark</text>") == true)
        #expect(images.last?.contains("<text>light</text>") == true)
        #expect(!html.contains("A --&gt; B"))
    }

    @Test func showsTheOnlyAppearanceOnAPanel() async {
        let light = await Self.preview(["plantuml light": .svg(Self.svg("light"))]).html(source: "@startuml\n@enduml", kind: .plantUML, title: "a.puml")
        #expect(light.contains(#"<img class="light-only" src="data:image/svg+xml;base64,"#))
        let dark = await Self.preview(["plantuml dark": .svg(Self.svg("dark"))]).html(source: "@startuml\n@enduml", kind: .plantUML, title: "a.puml")
        #expect(dark.contains(#"<img class="dark-only" src="data:image/svg+xml;base64,"#))
    }

    @Test func showsPlantUMLSourceWithoutARender() async {
        let html = await Self.preview([:]).html(source: "@startuml\nA -> B: <b>Hi</b> & bye\n@enduml", kind: .plantUML, title: "a.puml")
        #expect(html.contains(QuickLookPreview.openInApp))
        #expect(html.contains("<pre class=\"source\"><code>@startuml\nA -&gt; B: &lt;b&gt;Hi&lt;/b&gt; &amp; bye\n@enduml</code></pre>"))
        #expect(Self.images(in: html).isEmpty)
    }

    @Test func showsWhyADiagramFailed() async {
        let preview = Self.preview(["mermaid light": .failed("Line 2: <Unexpected> end."), "mermaid dark": .failed("Line 2: <Unexpected> end.")])
        let html = await preview.html(source: "flowchart LR\n  A -->", kind: .mermaid, title: "a.mmd")
        #expect(html.contains(#"<p class="note">Line 2: &lt;Unexpected&gt; end.</p>"#))
        #expect(html.contains("A --&gt;"))
        #expect(!html.contains(QuickLookPreview.openInApp))
    }

    @Test func sanitisesDiagrams() async throws {
        let hostile = """
        <svg xmlns="http://www.w3.org/2000/svg" xmlns:xlink="http://www.w3.org/1999/xlink" onload="alert(1)">
        <script>alert(2)</script>
        <image href="https://example.com/track.png"/>
        <a xlink:href="javascript:alert(3)"><text>link</text></a>
        <style>@import url(https://example.com/x.css); text { fill: url(https://example.com/f); }</style>
        </svg>
        """
        let html = await Self.preview(["mermaid light": .svg(hostile), "mermaid dark": .svg(hostile)]).html(source: "x", kind: .mermaid, title: "a.mmd")
        let images = Self.images(in: html)
        #expect(images.count == 2)
        for image in images {
            #expect(image.contains("<text>link</text>"))
            for removed in ["onload", "<script", "alert", "example.com", "@import", "javascript:"] {
                #expect(!image.contains(removed), "\(removed)")
            }
        }
        // Output that is not an SVG image shows the source instead.
        let broken = await Self.preview(["mermaid light": .svg("<html><script>alert(1)</script>"), "mermaid dark": .svg("not svg")]).html(source: "x", kind: .mermaid, title: "a.mmd")
        #expect(Self.images(in: broken).isEmpty)
        #expect(broken.contains(#"<p class="note">The diagram's SVG could not be read.</p>"#))
        #expect(!broken.contains("alert"))
    }

    @Test func rendersMarkdownWithBothDiagramKinds() async throws {
        let markdown = """
        # Notes

        ```mermaid
        flowchart LR
          A --> B
        ```

        - Item

          ```plantuml
          @startuml
          A -> B
          @enduml
          ```

        <script>alert(1)</script>

        ![remote](https://example.com/x.png) ![local](picture.png)
        """
        var requests: [String] = []
        let preview = QuickLookPreview { renderer, source, appearance in
            requests.append("\(renderer) \(appearance.rawValue)")
            return renderer == "mermaid" ? .svg(Self.svg("\(source) \(appearance.rawValue)")) : nil
        }
        let html = await preview.html(source: markdown, kind: .markdown, title: "notes.md")
        #expect(Set(requests) == ["mermaid light", "mermaid dark", "plantuml light", "plantuml dark"])
        #expect(html.contains("<h1>Notes</h1>"))
        #expect(html.contains(#"<figure class="diagram"><picture>"#))
        #expect(Self.images(in: html).count == 2)
        // The PlantUML diagram shows its source in the list item.
        #expect(html.contains(QuickLookPreview.openInApp))
        #expect(html.range(of: #"<li>\s*<p>Item</p>\s*<figure class="diagram"><p class="note">"#, options: .regularExpression) != nil)
        // Raw HTML is left out, remote images become links and local files are not read.
        #expect(!html.contains("<script"))
        #expect(html.contains(#"<a href="https://example.com/x.png">remote</a>"#))
        #expect(!html.contains("picture.png"))
        #expect(html.range(of: #"src="(?!data:)"#, options: .regularExpression) == nil)
        let policy = try ContentSecurityPolicyTests.policy(in: html)
        #expect(policy["default-src"] == "'none'" && policy["img-src"] == "data:")
    }

    @Test func neverFailsOnBadInput() async {
        let preview = Self.preview([:])
        let garbage = String(decoding: Data((0..<2048).map { UInt8(truncatingIfNeeded: $0 * 31) }), as: UTF8.self)
        for kind in [DocumentKind.plantUML, .mermaid, .markdown] {
            for source in ["", garbage, "```mermaid\nunclosed", "<!-- </main> -->"] {
                let html = await preview.html(source: source, kind: kind, title: "</title><script>")
                #expect(html.hasPrefix("<!doctype html>"))
                #expect(!html.contains("<script"))
            }
        }
    }

    @Test func readsTheSizeOfADiagram() async throws {
        let fixtures = Self.packageDirectory.appendingPathComponent("Tests/DiagramStudioTests/Fixtures")
        let plantUML = try QuickLookPreview.size(ofSVG: String(contentsOf: fixtures.appendingPathComponent("plantuml-sequence.svg"), encoding: .utf8))
        #expect(plantUML?.width == 319 && plantUML?.height == 397)
        let mermaid = try QuickLookPreview.size(ofSVG: String(contentsOf: fixtures.appendingPathComponent("mermaid-flowchart.svg"), encoding: .utf8))
        #expect(mermaid?.width == 638 && mermaid?.height == 220)
        // A size in percent takes the view box's aspect ratio.
        let percent = QuickLookPreview.size(ofSVG: #"<svg width="100%" style="max-width: 300px" viewBox="0 0 300 150" height='75'>"#)
        #expect(percent?.width == 150 && percent?.height == 75)
        #expect(QuickLookPreview.size(ofSVG: #"<svg viewBox="-5,-5 40 20">"#)?.width == 40)
        for bad in [#"<svg width="100%" height="100%">"#, #"<svg width="0" height="0">"#, #"<svg viewBox="0 0 x 2">"#, "<html>", ""] {
            #expect(QuickLookPreview.size(ofSVG: bad) == nil, "\(bad)")
        }
        // The style gets numbers only, so an attribute cannot add CSS.
        let html = await Self.preview(["mermaid light": .svg(#"<svg xmlns="http://www.w3.org/2000/svg" width="40;x:url(y)" viewBox="0 0 40 20"/>"#)])
            .html(source: "x", kind: .mermaid, title: "a.mmd")
        #expect(html.contains(#"style="--width: 40.0; --height: 20.0""#))
    }

    @Test func extensionSupportsTheAppsDocumentTypes() throws {
        let url = Self.packageDirectory.appendingPathComponent("Resources/QuickLook/Info.plist")
        let plist = try #require(try PropertyListSerialization.propertyList(from: Data(contentsOf: url), format: nil) as? [String: Any])
        let attributes = try #require((plist["NSExtension"] as? [String: Any])?["NSExtensionAttributes"] as? [String: Any])
        #expect(attributes["QLSupportedContentTypes"] as? [String] == [DocumentKind.plantUML, .mermaid, .markdown].map(\.contentType.identifier))
        #expect(attributes["QLIsDataBasedPreview"] as? Bool == true)
    }

    /// Checks the extension in the app that build-app.sh built, when there is one.
    @Test(.enabled(if: FileManager.default.fileExists(atPath: packageDirectory.appendingPathComponent("Diagram Studio.app").path)))
    func builtExtensionHasItsKeysAndEntitlements() throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/bash")
        process.arguments = ["Scripts/check-quicklook-extension.sh", "Diagram Studio.app"]
        process.currentDirectoryURL = Self.packageDirectory
        let errors = Pipe()
        process.standardError = errors
        try process.run()
        process.waitUntilExit()
        let message = String(decoding: errors.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        #expect(process.terminationStatus == 0, "\(message)")
    }
}
