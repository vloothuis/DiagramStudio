import Foundation
import Testing
@testable import DiagramStudio
@testable import DiagramStudioCore

struct SVGSanitizerTests {
    static func fixture(_ name: String) throws -> String {
        let url = try #require(Bundle.module.url(forResource: name, withExtension: "svg", subdirectory: "Fixtures"))
        return try String(contentsOf: url, encoding: .utf8)
    }

    /// The elements in document order, each with its attributes and text.
    static func outline(_ svg: String) throws -> [String] {
        let document = try XMLDocument(xmlString: svg, options: [.nodePreserveAll, .nodeLoadExternalEntitiesNever])
        var lines: [String] = []
        func visit(_ node: XMLNode) {
            if let element = node as? XMLElement {
                let attributes = (element.attributes ?? []).map { "\($0.name ?? "")=\($0.stringValue ?? "")" }.sorted()
                lines.append("<\(element.name ?? "")> \(attributes.joined(separator: " "))")
            } else if node.kind == .text {
                lines.append("text: \(node.stringValue ?? "")")
            }
            node.children?.forEach(visit)
        }
        visit(try #require(document.rootElement()))
        return lines
    }

    @Test(arguments: ["plantuml-sequence", "mermaid-flowchart"])
    func keepsRealDiagrams(name: String) throws {
        let svg = try Self.fixture(name)
        let sanitized = try SVGSanitizer.sanitize(svg)
        #expect(try Self.outline(sanitized) == Self.outline(svg))
        // Sanitizing again changes nothing.
        #expect(try SVGSanitizer.sanitize(sanitized) == sanitized)
    }

    @Test func keepsMermaidLabelsAndLinks() throws {
        let sanitized = try SVGSanitizer.sanitize(try Self.fixture("mermaid-flowchart"))
        #expect(sanitized.components(separatedBy: "<foreignObject").count == 7)
        #expect(sanitized.contains("<br/>") && !sanitized.contains("</br>"))
        #expect(sanitized.contains(#"xlink:href="https://example.com/c""#))
        #expect(sanitized.contains("url(#mermaid-"))
    }

    @Test func keepsPlantUMLLinksAndSourceInstruction() throws {
        let sanitized = try SVGSanitizer.sanitize(try Self.fixture("plantuml-sequence"))
        #expect(sanitized.contains(#"href="https://example.com/shop""#))
        #expect(sanitized.contains("<?plantuml 1.2026.8?>"))
    }

    @Test func removesScriptsHandlersAndExternalReferences() throws {
        let svg = """
        <?xml version="1.0"?>
        <?xml-stylesheet href="https://evil.example/s.css"?>
        <!DOCTYPE svg [<!ENTITY ext SYSTEM "file:///etc/hosts">]>
        <svg xmlns="http://www.w3.org/2000/svg" xmlns:xlink="http://www.w3.org/1999/xlink" onload="alert(1)" width="10" height="10">
        <script>alert(2)</script>
        <style>@import url(https://evil.example/a.css); .a { fill: url(#grad); background: url( 'https://evil.example/b.png' ); } .b { background: -webkit-image-set("https://evil.example/c.png" 1x) }</style>
        <style>.c { background: \\75rl(https://evil.example/d.png) }</style>
        <defs><linearGradient id="grad"/></defs>
        <rect class="a" fill="url(#grad)" style="fill: url(https://evil.example/e.png)" onclick="alert(3)" ONMOUSEOVER="alert(4)"/>
        <a href="javascript:alert(5)"><text>one</text></a>
        <a xlink:href=" java\tscript:alert(6)"><text>two</text></a>
        <a href="https://example.com/ok"><text>three</text></a>
        <a href="file:///etc/passwd"><text>four</text></a>
        <image href="https://evil.example/f.png" width="1" height="1"/>
        <image xlink:href="/etc/hosts" width="1" height="1"/>
        <image href="data:image/png;base64,iVBORw0KGgo=" width="1" height="1"/>
        <image href="data:text/html,&lt;script&gt;alert(7)&lt;/script&gt;" width="1" height="1"/>
        <use href="https://evil.example/sprite.svg#x"/>
        <use href="#grad"/>
        <a href="#x"><set attributeName="href" to="javascript:alert(8)"/><animate attributeName="xlink:href" values="javascript:alert(9)"/></a>
        <iframe src="https://evil.example"/><object data="x.swf"/><embed src="x"/>
        <foreignObject width="10" height="10"><div xmlns="http://www.w3.org/1999/xhtml" onmouseover="alert(10)"><span class="nodeLabel">Label<br/>two</span><img src="https://evil.example/g.png"/><iframe src="https://evil.example"></iframe><script>alert(11)</script><a href="javascript:alert(12)">x</a><form action="https://evil.example"><input formaction="https://evil.example"/></form><span></span></div></foreignObject>
        <feImage xlink:href="https://evil.example/h.png"/>
        <g xml:base="https://evil.example/"><text>five</text></g>
        <foreignObject><div xmlns="http://www.w3.org/1999/xhtml"><style><![CDATA[</style><img src=x onerror=alert(13)>]]></style><!--><img src=x onerror=alert(14)>--><?x a><img src=x onerror=alert(15)>?></div></foreignObject>
        </svg>
        """
        let sanitized = try SVGSanitizer.sanitize(svg)
        for number in [1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 14, 15] { #expect(!sanitized.contains("alert(\(number))"), "alert(\(number)) in \(sanitized)") }
        // The CDATA section is now text that an HTML parser cannot read as markup.
        #expect(sanitized.contains("<style>&lt;/style>&lt;img src=x onerror=alert(13)></style>"),"\(sanitized)")
        for forbidden in ["evil.example", "<script", "<iframe", "<object", "<embed", "<form", "<input", "<set", "<animate", "/etc/", "xml-stylesheet", "ENTITY", "file:", "javascript", "data:text", "<img src", "<!--", "<?x", "CDATA"] {
            #expect(!sanitized.lowercased().contains(forbidden.lowercased()), "\(forbidden) in \(sanitized)")
        }
        for kept in ["url(#grad)", #"href="https://example.com/ok""#, "data:image/png;base64,iVBORw0KGgo=", ##"<use href="#grad"/>"##, "<foreignObject", "Label<br/>two", #"<span class="nodeLabel">"#, "<span></span>", "<text>five</text>", ##"<a href="#x"></a>"##, "<rect"] {
            #expect(sanitized.contains(kept), "\(kept) missing from \(sanitized)")
        }
    }

    @Test func rejectsOtherDocuments() {
        #expect(throws: RendererError.self) { try SVGSanitizer.sanitize("<html><script>alert(1)</script></html>") }
        #expect(throws: RendererError.self) { try SVGSanitizer.sanitize("not xml <svg") }
    }

    @Test func cleansCSS() {
        #expect(SVGSanitizer.cleanCSS("fill:url(#a);stroke:url( \"#b\" )") == "fill:url(#a);stroke:url( \"#b\" )")
        #expect(SVGSanitizer.cleanCSS("background:url( \"https://x\" )") == "background:none")
        #expect(SVGSanitizer.cleanCSS("@import 'x.css'; a{}") == " a{}")
        #expect(SVGSanitizer.cleanCSS("@im@import x;port 'https://x/a.css'; a{}") == "")
        #expect(SVGSanitizer.cleanCSS("a{background:\\75rl(x)}") == "")
        #expect(SVGSanitizer.cleanCSS("a{background:u\\rl(https://x)}") == "")
        #expect(SVGSanitizer.cleanAttribute("style", value: "fill:u\\rl(https://x)", element: "rect") == "")
    }
}
