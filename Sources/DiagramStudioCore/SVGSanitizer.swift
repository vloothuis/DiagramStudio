import Foundation

/// Removes the parts of a diagram's SVG that could run scripts, load files
/// or web resources, or open other pages, before the SVG reaches a web view
/// or a file. Diagrams come from documents that other people send, and
/// PlantUML and Mermaid pass some of their text through to the SVG.
///
/// Kept are shapes, text, styles, references inside the SVG such as
/// `url(#id)`, embedded raster and SVG images, and links to web pages and
/// mail addresses. Mermaid writes HTML labels in `<foreignObject>`; they are
/// kept and follow the same rules. The SVG is parsed and written as XML, and
/// no entity or file outside it is loaded.
package enum SVGSanitizer {
    /// Elements that are removed with their content: scripts, frames,
    /// plug-ins, forms, media, document metadata and SVG animation, which can
    /// change a link's target.
    static let removedElements: Set<String> = [
        "script", "iframe", "frame", "frameset", "object", "embed", "applet", "portal",
        "link", "meta", "base", "form", "input", "button", "textarea", "select", "option",
        "audio", "video", "source", "track", "noscript", "template", "handler", "listener",
        "set", "animate", "animatemotion", "animatetransform", "animatecolor",
    ]
    /// Attributes that hold URLs other than `href` and `src`, which have their own rules.
    static let removedAttributes: Set<String> = [
        "action", "formaction", "background", "poster", "lowsrc", "dynsrc", "srcset",
        "data", "codebase", "cite", "longdesc", "ping", "base", "attributename",
    ]
    static let imageElements: Set<String> = ["image", "img", "feimage"]
    /// Elements that HTML writes without an end tag.
    private static let voidElements = ["area", "br", "col", "hr", "img", "wbr"]

    package static func sanitize(_ svg: String) throws -> String {
        let document: XMLDocument
        do {
            document = try XMLDocument(xmlString: svg, options: readOptions)
        } catch {
            throw RendererError.renderFailed(String(localized: "The diagram's SVG could not be read."))
        }
        guard let root = document.rootElement(), root.localName?.lowercased() == "svg" else {
            throw RendererError.renderFailed(String(localized: "The diagram's output is not an SVG image."))
        }
        clean(root)
        return written(root)
    }

    /// How an SVG is read: CDATA sections become text, because an HTML
    /// parser reads them differently, and no external entity is loaded.
    static let readOptions = XMLNode.Options.nodePreserveAll.subtracting(.nodePreserveCDATA).union(.nodeLoadExternalEntitiesNever)

    /// The SVG as text. It is also placed in HTML pages, so it is written
    /// without the XML declaration, and each empty element gets an end tag
    /// except the void elements of HTML. An HTML parser would read an HTML
    /// label's `<span/>` as an open tag.
    static func written(_ root: XMLElement) -> String {
        let options = XMLNode.Options.nodePreserveAll.subtracting(.nodePreserveEmptyElements).union(.nodeExpandEmptyElement)
        let voids = voidElements.joined(separator: "|")
        return root.xmlString(options: options)
            .replacingOccurrences(of: "<(\(voids))((?:\\s[^<>]*)?)></\\1>", with: "<$1$2/>", options: [.regularExpression, .caseInsensitive])
    }

    private static func clean(_ element: XMLElement) {
        let name = element.localName?.lowercased() ?? ""
        if let attributes = element.attributes {
            let kept = attributes.compactMap { attribute -> XMLNode? in
                guard let value = cleanAttribute(attribute.name ?? "", value: attribute.stringValue ?? "", element: name) else { return nil }
                if value != attribute.stringValue { attribute.stringValue = value }
                return attribute
            }
            if kept.count != attributes.count { element.attributes = kept }
        }
        if name == "style", let css = element.stringValue {
            let cleaned = cleanCSS(css)
            if cleaned != css { element.stringValue = cleaned }
        }
        for child in element.children ?? [] {
            switch child.kind {
            case .element:
                guard let child = child as? XMLElement else { continue }
                if removedElements.contains(child.localName?.lowercased() ?? "") { child.detach() } else { clean(child) }
            case .comment:
                // An HTML parser ends a comment such as `<!-->` early.
                child.detach()
            case .processingInstruction:
                // PlantUML notes its version and source this way. An HTML parser
                // ends an instruction at its first `>`, so others are removed.
                if child.name?.hasPrefix("plantuml") != true || child.stringValue?.range(of: #"^[A-Za-z0-9 ._~=+-]*$"#, options: .regularExpression) == nil { child.detach() }
            default:
                break
            }
        }
    }

    /// The attribute's value to keep, or nil to remove it.
    static func cleanAttribute(_ name: String, value: String, element: String) -> String? {
        let qualified = name.lowercased()
        let local = qualified.split(separator: ":").last.map(String.init) ?? qualified
        if local.hasPrefix("on") || removedAttributes.contains(local) || qualified == "xml:base" { return nil }
        if local == "href" || local == "src" { return isAllowedReference(value, element: element) ? value : nil }
        if value.range(of: #"(?i)url\(|image-set\(|@import|\\"#, options: .regularExpression) != nil { return cleanCSS(value) }
        return value
    }

    /// References inside the SVG are allowed everywhere. Images may also be
    /// data URLs of images, which cannot run scripts, and links may open web
    /// pages and mail addresses.
    static func isAllowedReference(_ value: String, element: String) -> Bool {
        // Browsers ignore whitespace and control characters in a URL's scheme.
        let compact = value.unicodeScalars.filter { !CharacterSet.whitespacesAndNewlines.union(.controlCharacters).contains($0) }
            .map(String.init).joined().lowercased()
        if compact.hasPrefix("#") { return true }
        if imageElements.contains(element) {
            return compact.range(of: #"^data:image/(png|jpeg|jpg|gif|webp|bmp|svg\+xml)[;,]"#, options: .regularExpression) != nil
        }
        if element == "a" { return ["http://", "https://", "mailto:"].contains { compact.hasPrefix($0) } }
        return false
    }

    /// Removes stylesheet imports and every `url()` that does not point
    /// inside the SVG. CSS with any escape, which could hide a URL as in
    /// `u\rl(`, is removed entirely; diagram engines do not write it. So is
    /// CSS that still has an import after removal, as in `@im@import;port`.
    static func cleanCSS(_ css: String) -> String {
        if css.utf8.contains(UInt8(ascii: "\\")) { return "" }
        let withoutImports = cssImport.replacing(in: css, with: "")
        if withoutImports.range(of: "@import", options: .caseInsensitive) != nil { return "" }
        return cssImageSet.replacing(in: cssURL.replacing(in: withoutImports, with: "none"), with: "none")
    }

    // A `url(` or `image-set(` without its `)` is removed up to the end, as
    // browsers read it. The possessive `*+` and the parts that cannot
    // overlap keep the time linear, also for many unclosed `url(`.
    private static let cssImport = Pattern(#"(?i)@import[^;]*;?"#)
    private static let cssURL = Pattern(#"(?i)url\(\s*+(?!['"]?\s*#)(?:"[^"]*+"?|'[^']*+'?|[^)]*+)\s*+\)?"#)
    private static let cssImageSet = Pattern(#"(?i)(?:-webkit-)?image-set\((?:"[^"]*+"|'[^']*+'|[^)"'])*+\)?"#)
}
