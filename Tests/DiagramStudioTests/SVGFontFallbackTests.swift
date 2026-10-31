import AppKit
import Foundation
import Testing
@testable import DiagramStudio
@testable import DiagramStudioCore

private struct FontStubRenderer: DiagramRenderer {
    let id = "plantuml"
    let displayName = "Stub"
    var svg = #"<svg xmlns="http://www.w3.org/2000/svg" width="10" height="10"><text font-family="system-ui">A</text></svg>"#
    func render(_ source: String, appearance: DiagramAppearance, folder: URL?) async throws -> String { svg }
}

/// Named fonts after the system font names in exported SVG.
struct SVGFontFallbackTests {
    static let sans = #"system-ui, -apple-system, "SF Pro Text", "Helvetica Neue", Helvetica, Arial, sans-serif"#
    static let mono = #"ui-monospace, "SF Mono", Menlo, Consolas, "DejaVu Sans Mono", monospace"#

    @Test func extendsSystemFontLists() {
        #expect(SVGFontFallback.fontList("system-ui") == Self.sans)
        #expect(SVGFontFallback.fontList("ui-monospace") == Self.mono)
        #expect(SVGFontFallback.fontList(#"ui-rounded"#) == #"ui-rounded, "SF Pro Rounded", system-ui, -apple-system, "SF Pro Text", "Helvetica Neue", Helvetica, Arial, sans-serif"#)
        #expect(SVGFontFallback.fontList("ui-serif") == #"ui-serif, "New York", Georgia, "Times New Roman", serif"#)
        // The Mermaid themes' lists keep their order of system names.
        #expect(SVGFontFallback.fontList(#"-apple-system,system-ui,"Helvetica Neue",sans-serif"#)
                == #"-apple-system, system-ui, "SF Pro Text", "Helvetica Neue", Helvetica, Arial, sans-serif"#)
        #expect(SVGFontFallback.fontList("ui-monospace, Menlo, monospace") == Self.mono)
        #expect(SVGFontFallback.fontList(" 'system-ui' ") == Self.sans)
        // An extended list stays as it is.
        #expect(SVGFontFallback.fontList(Self.sans) == nil)
        #expect(SVGFontFallback.fontList(Self.mono) == nil)
    }

    @Test(arguments: [
        "Inter", "Courier", #""Comic Sans MS", system-ui"#, "system-ui, Inter, sans-serif", // a font of the diagram
        "sans-serif", "monospace", #""trebuchet ms",verdana,arial,sans-serif"#, // Classic
        "system-ui, serif", "ui-monospace, sans-serif", // a generic family of another kind
        "", "  ", "system-ui,", ",system-ui", #""system-ui"#, #"system-ui""#, #""a"b, system-ui"#, #"sys\74 em-ui"#, "inherit", "var(--font)",
    ])
    func keepsOtherLists(value: String) {
        #expect(SVGFontFallback.fontList(value) == nil)
    }

    @Test func extendsAttributesStylesAndStyleSheets() throws {
        let svg = #"""
        <svg xmlns="http://www.w3.org/2000/svg"><style>#d{font-family:-apple-system,system-ui,"Helvetica Neue",sans-serif;font-size:14px}#d .x{font-family: ui-monospace !important}:root{--mermaid-font-family:system-ui;}#d .y{font-family:Inter}</style><text font-family="system-ui">A</text><text style="fill:red;font-family:ui-monospace">B</text><text font-family="Courier">C</text><text font-family="sans-serif">D</text></svg>
        """#
        let extended = SVGFontFallback.namingFallbacks(in: svg)
        let document = try XMLDocument(xmlString: extended, options: [])
        let root = try #require(document.rootElement())
        let style = try #require(root.elements(forName: "style").first?.stringValue)
        #expect(style.contains(#"#d{font-family:-apple-system, system-ui, "SF Pro Text", "Helvetica Neue", Helvetica, Arial, sans-serif;font-size:14px}"#))
        #expect(style.contains("#d .x{font-family:\(Self.mono) !important}"))
        #expect(style.contains(":root{--mermaid-font-family:system-ui;}"))
        #expect(style.contains("#d .y{font-family:Inter}"))
        let texts = root.elements(forName: "text")
        #expect(texts[0].attribute(forName: "font-family")?.stringValue == Self.sans)
        #expect(texts[1].attribute(forName: "style")?.stringValue == "fill:red;font-family:\(Self.mono)")
        #expect(texts[2].attribute(forName: "font-family")?.stringValue == "Courier")
        #expect(texts[3].attribute(forName: "font-family")?.stringValue == "sans-serif")
        // The quotes in an attribute are written as entities, and the SVG is still sanitised.
        #expect(extended.contains(#"font-family="system-ui, -apple-system, &quot;SF Pro Text&quot;"#))
        #expect(try SVGSanitizer.sanitize(extended) == extended)
        #expect(SVGFontFallback.namingFallbacks(in: extended) == extended)
    }

    @Test func keepsSVGsItCannotReadOrDoesNotChange() {
        for svg in [
            #"<svg xmlns="http://www.w3.org/2000/svg"><text font-family="system-ui">A</text>"#, // not closed
            #"<svg xmlns="http://www.w3.org/2000/svg" font-family="system-ui""#,
            #"<html><body style="font-family:system-ui"></body></html>"#, // not an SVG
            #"<svg xmlns="http://www.w3.org/2000/svg"><text font-family="Inter">ui-rounded</text></svg>"#,
            #"<svg   xmlns="http://www.w3.org/2000/svg" ><text font-family="sans-serif">A</text></svg>"#,
            "", "system-ui",
        ] {
            #expect(SVGFontFallback.namingFallbacks(in: svg) == svg, "\(svg)")
        }
    }

    // MARK: Engines

    private func plantUML(_ source: String, theme: DiagramTheme) async throws -> String? {
        do {
            return try await PlantUMLRenderer(cache: RenderCache(directory: nil), theme: { theme }).render(source, appearance: .light, folder: nil)
        } catch RendererError.engineUnavailable { return nil }
    }

    private func mermaid(_ source: String, theme: DiagramTheme) async throws -> String? {
        do {
            return try await MermaidRenderer(cache: RenderCache(directory: nil), theme: { theme }).render(source, appearance: .light, folder: nil)
        } catch RendererError.engineUnavailable { return nil }
    }

    @Test func plantUMLExportsNameFonts() async throws {
        let source = "@startuml\nA -> B : hi\n@enduml"
        guard let pastel = try await plantUML(source, theme: .softPastel),
              let code = try await plantUML(source, theme: .code),
              let named = try await plantUML("@startuml\nskinparam defaultFontName Courier\nA -> B : hi\n@enduml", theme: .softPastel),
              let classic = try await plantUML(source, theme: .classic) else { return }
        // The preview's SVG keeps the system name alone.
        #expect(pastel.contains(#"font-family="system-ui""#) && !pastel.contains("SF Pro Text"))
        let exported = SVGFontFallback.namingFallbacks(in: pastel)
        #expect(exported.contains(#"font-family="system-ui, -apple-system, &quot;SF Pro Text&quot;, &quot;Helvetica Neue&quot;, Helvetica, Arial, sans-serif""#))
        #expect(!exported.contains(#"font-family="system-ui""#))
        let codeExported = SVGFontFallback.namingFallbacks(in: code)
        #expect(codeExported.contains(#"font-family="ui-monospace, &quot;SF Mono&quot;, Menlo, Consolas, &quot;DejaVu Sans Mono&quot;, monospace""#))
        #expect(!codeExported.contains(#"font-family="ui-monospace""#))
        // The diagram's own font is kept.
        #expect(named.contains(#"font-family="Courier""#))
        #expect(SVGFontFallback.namingFallbacks(in: named).contains(#"font-family="Courier""#))
        #expect(SVGFontFallback.namingFallbacks(in: classic) == classic)
    }

    @Test func mermaidExportsNameFonts() async throws {
        let source = "graph TD\nA --> B"
        guard let pastel = try await mermaid(source, theme: .softPastel),
              let code = try await mermaid("sequenceDiagram\nA->>B: hi", theme: .code),
              let named = try await mermaid("%%{init: {'themeVariables': {'fontFamily': 'Avenir Next'}}}%%\ngraph TD\nA --> B", theme: .softPastel),
              let classic = try await mermaid(source, theme: .classic) else { return }
        #expect(!pastel.contains("SF Pro Text"))
        let exported = SVGFontFallback.namingFallbacks(in: pastel)
        #expect(exported.contains(#"font-family:-apple-system, system-ui, "SF Pro Text", "Helvetica Neue", Helvetica, Arial, sans-serif"#))
        #expect(!exported.contains(#"font-family:-apple-system,system-ui,"#))
        // Mermaid's own default stays in its custom property.
        #expect(exported.contains(#"--mermaid-font-family:"trebuchet ms",verdana,arial,sans-serif"#))
        let codeExported = SVGFontFallback.namingFallbacks(in: code)
        #expect(codeExported.contains("font-family:\(Self.mono)"))
        #expect(!codeExported.contains("font-family:ui-monospace,Menlo"))
        #expect(named.contains("Avenir Next"))
        let namedExported = SVGFontFallback.namingFallbacks(in: named)
        #expect(namedExported.contains("Avenir Next") && !namedExported.contains("SF Pro Text"))
        #expect(SVGFontFallback.namingFallbacks(in: classic) == classic)
    }

    // MARK: Export paths

    @Test func exportPathsNameFonts() async throws {
        let renderer = FontStubRenderer()
        #expect(try await renderer.exportSVG("A", folder: nil).contains("SF Pro Text"))
        let preview = try await renderer.render("A", appearance: .light, folder: nil)
        #expect(!preview.contains("SF Pro Text"))
        let item = try await DiagramClipboard.item(for: try #require(DiagramSource("A", renderer: "plantuml")), as: .svg, renderer: renderer)
        #expect(item.string(forType: .string)?.contains("SF Pro Text") == true)
        let classic = FontStubRenderer(svg: #"<svg xmlns="http://www.w3.org/2000/svg"><text font-family="sans-serif">A</text></svg>"#)
        #expect(try await classic.exportSVG("A", folder: nil) == classic.svg)
    }
}
