import AppKit
import Foundation
import Testing
import WebKit
@testable import DiagramStudioCore

/// Lays out the Quick Look page in a real web view at several window sizes.
@MainActor
struct QuickLookLayoutTests {
    final class Loader: NSObject, WKNavigationDelegate {
        var continuation: CheckedContinuation<Void, any Error>?
        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { continuation?.resume(); continuation = nil }
        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: any Error) { continuation?.resume(throwing: error); continuation = nil }
        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: any Error) { continuation?.resume(throwing: error); continuation = nil }
    }

    struct Layout {
        var x, y, width, height, pageWidth, pageHeight, scrollWidth, scrollHeight: Double
    }

    static func svg(width: Int, height: Int) -> String {
        #"<svg xmlns="http://www.w3.org/2000/svg" width="\#(width)px" height="\#(height)px" viewBox="0 0 \#(width) \#(height)" preserveAspectRatio="none"><rect width="\#(width)" height="\#(height)" fill="rgb(74,144,217)"/><circle cx="\#(width / 2)" cy="\#(height / 2)" r="\#(min(width, height) / 3)" fill="white"/></svg>"#
    }

    /// The diagram image's frame on a page of `size`. With the environment
    /// variable QUICKLOOK_SNAPSHOTS set to a folder, it also writes a PNG of
    /// the page there.
    static func layout(_ html: String, size: CGSize, appearance: NSAppearance.Name = .aqua, name: String) async throws -> Layout {
        let webView = WKWebView(frame: CGRect(origin: .zero, size: size))
        webView.appearance = NSAppearance(named: appearance)
        let loader = Loader()
        webView.navigationDelegate = loader
        try await withCheckedThrowingContinuation { continuation in
            loader.continuation = continuation
            webView.loadHTMLString(html, baseURL: nil)
        }
        let values = try await webView.callAsyncJavaScript("""
            const image = document.querySelector('figure.diagram img')
            await image.decode()
            const frame = image.getBoundingClientRect()
            const page = document.scrollingElement
            return { x: frame.x, y: frame.y, width: frame.width, height: frame.height, pageWidth: innerWidth, pageHeight: innerHeight, scrollWidth: page.scrollWidth, scrollHeight: page.scrollHeight }
            """, contentWorld: .page) as? [String: Any] ?? [:]
        if let folder = ProcessInfo.processInfo.environment["QUICKLOOK_SNAPSHOTS"] {
            let image = try await webView.takeSnapshot(configuration: nil)
            if let tiff = image.tiffRepresentation, let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) {
                let suffix = appearance == .darkAqua ? "-dark" : ""
                try png.write(to: URL(fileURLWithPath: folder).appendingPathComponent("\(name)-\(Int(size.width))x\(Int(size.height))\(suffix).png"))
            }
        }
        func number(_ key: String) -> Double { (values[key] as? NSNumber)?.doubleValue ?? -1 }
        return Layout(x: number("x"), y: number("y"), width: number("width"), height: number("height"),
                      pageWidth: number("pageWidth"), pageHeight: number("pageHeight"),
                      scrollWidth: number("scrollWidth"), scrollHeight: number("scrollHeight"))
    }

    static func diagramFile(width: Int, height: Int, darkOnly: Bool = false) async -> String {
        let svg = svg(width: width, height: height)
        let renders: [String: QuickLookPreview.Render] = darkOnly ? ["plantuml dark": .svg(svg)] : ["plantuml light": .svg(svg), "plantuml dark": .svg(svg)]
        return await QuickLookPreviewTests.preview(renders).html(source: "@startuml\n@enduml", kind: .plantUML, title: "a.puml")
    }

    /// A diagram file fills the window less the margin, keeps its aspect
    /// ratio, is centred and does not scroll, in light and dark.
    @Test(arguments: [(900, 700), (500, 800), (1400, 500), (2400, 1600)])
    func fitsADiagramFileToTheWindow(width: Int, height: Int) async throws {
        let html = await Self.diagramFile(width: 800, height: 400)
        for appearance in [NSAppearance.Name.aqua, .darkAqua] {
            let layout = try await Self.layout(html, size: CGSize(width: width, height: height), appearance: appearance, name: "fit")
            let margin = 24.0
            let expected = min(layout.pageWidth - 2 * margin, (layout.pageHeight - 2 * margin) * 2, 800 * Double(QuickLookPreview.maximumScale))
            #expect(abs(layout.width - expected) < 1, "\(layout)")
            #expect(abs(layout.width / layout.height - 2) < 0.01, "\(layout)")
            #expect(abs(layout.x + layout.width / 2 - layout.pageWidth / 2) < 1, "\(layout)")
            #expect(abs(layout.y + layout.height / 2 - layout.pageHeight / 2) < 1, "\(layout)")
            #expect(layout.scrollWidth <= layout.pageWidth && layout.scrollHeight <= layout.pageHeight, "\(layout)")
        }
    }

    /// A small diagram grows to at most `maximumScale`.
    @Test func capsTheScaleOfASmallDiagram() async throws {
        let html = await Self.diagramFile(width: 60, height: 40)
        let layout = try await Self.layout(html, size: CGSize(width: 900, height: 700), name: "small")
        #expect(abs(layout.width - 60 * Double(QuickLookPreview.maximumScale)) < 1, "\(layout)")
        #expect(abs(layout.x + layout.width / 2 - 450) < 1 && abs(layout.y + layout.height / 2 - 350) < 1, "\(layout)")
    }

    /// A diagram on a panel fits with its panel.
    @Test func fitsADiagramOnAPanel() async throws {
        let html = await Self.diagramFile(width: 800, height: 400, darkOnly: true)
        let layout = try await Self.layout(html, size: CGSize(width: 900, height: 700), name: "panel")
        #expect(layout.width <= 900 - 48 + 0.5 && layout.width > 840, "\(layout)")
        #expect(layout.scrollWidth <= layout.pageWidth && layout.scrollHeight <= layout.pageHeight, "\(layout)")
    }

    /// A Markdown page keeps a small diagram at its size and shrinks a wide
    /// one to the page.
    @Test func keepsMarkdownDiagramsInThePage() async throws {
        for (width, expected) in [(300, 300.0), (2000, 768.0)] {
            let preview = QuickLookPreviewTests.preview(["mermaid light": .svg(Self.svg(width: width, height: 200)), "mermaid dark": .svg(Self.svg(width: width, height: 200))])
            let html = await preview.html(source: "# Notes\n\n```mermaid\nflowchart LR\n  A --> B\n```\n", kind: .markdown, title: "notes.md")
            let layout = try await Self.layout(html, size: CGSize(width: 1000, height: 800), name: "markdown-\(width)")
            #expect(abs(layout.width - expected) < 1, "\(layout)")
            #expect(abs(layout.height - expected * 200 / Double(width)) < 1, "\(layout)")
            #expect(layout.scrollWidth <= layout.pageWidth, "\(layout)")
        }
    }
}
