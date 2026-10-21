import Foundation

/// What VoiceOver says about a rendered diagram. The image itself has no
/// text that VoiceOver can read, so the app describes it from its source:
/// the kind of diagram, its title and the names in it, such as
/// "Checkout, PlantUML sequence diagram with Customer, Shop and Bank". The
/// names come from the same reading as Spotlight's; see `SpotlightMetadata`.
package struct DiagramDescription: Equatable {
    /// The kind, such as "PlantUML sequence diagram" or "Mermaid flowchart".
    package var kind: String
    package var title: String?
    /// The declared and connected names, without repeats.
    package var names: [String]

    /// A description names only the first few names, so it stays short.
    package static let maximumNames = 6

    /// A description reads only the start of a long source, so it stays fast.
    package static let maximumLines = 2_000
    package static let maximumBytes = 256 * 1024
    /// Lines of more bytes do not decide the kind.
    package static let maximumLineLength = 500

    package init(source: String, renderer: String) {
        let mermaid = renderer == "mermaid"
        let start = Self.start(of: source)
        let diagram = DiagramText(source: start, mermaid: mermaid)
        title = diagram.title.flatMap { $0.isEmpty ? nil : $0 }
        var seen = Set<String>()
        names = diagram.names.filter { $0 != diagram.title && seen.insert($0.lowercased()).inserted }
        kind = mermaid ? Self.mermaidKind(start) : Self.plantUMLKind(start)
    }

    /// The kind alone, which is much faster to find than the names.
    package static func kind(source: String, renderer: String) -> String {
        renderer == "mermaid" ? mermaidKind(start(of: source)) : plantUMLKind(start(of: source))
    }

    /// The first lines of the source, up to the maximum number of bytes. It
    /// reads the bytes in memory, which is much faster than reading characters.
    private static func start(of source: String) -> String {
        var source = source
        source.makeContiguousUTF8()
        let length = source.utf8.withContiguousStorageIfAvailable { bytes -> Int in
            guard let base = bytes.baseAddress else { return 0 }
            let limit = min(bytes.count, maximumBytes)
            var length = 0
            for _ in 0..<maximumLines {
                guard length < limit, let newline = memchr(base + length, 0x0A, limit - length) else { return limit }
                length = UnsafeRawPointer(base).distance(to: newline) + 1
            }
            return length
        } ?? maximumBytes
        let end = source.utf8.index(source.utf8.startIndex, offsetBy: length, limitedBy: source.utf8.endIndex) ?? source.utf8.endIndex
        // The end may cut a character. Then the cut character becomes U+FFFD.
        return String(source.utf8[..<end]) ?? String(decoding: source.utf8[..<end], as: UTF8.self)
    }

    /// The short name of the diagram: its title, or else its kind.
    package var label: String { title ?? kind }

    /// The title, the kind and the first names, as one sentence.
    package var text: String {
        var text = title.map { "\($0), \(kind)" } ?? kind
        if !names.isEmpty {
            let shown = Array(names.prefix(Self.maximumNames))
            let more = names.count - shown.count
            text += " with " + Self.list(more > 0 ? shown + ["\(more) more"] : shown)
        }
        return text
    }

    /// "A", "A and B" or "A, B and C".
    private static func list(_ items: [String]) -> String {
        guard items.count > 1 else { return items.first ?? "" }
        return items.dropLast().joined(separator: ", ") + " and " + items[items.count - 1]
    }

    // MARK: Kinds

    /// The kinds of PlantUML's `@start` blocks other than `@startuml`.
    private static let plantUMLStarts: [String: String] = [
        "mindmap": "mind map", "gantt": "Gantt chart", "wbs": "work breakdown structure", "json": "JSON diagram",
        "yaml": "YAML diagram", "salt": "wireframe", "dot": "Graphviz diagram", "ditaa": "ditaa diagram",
        "math": "formula", "latex": "formula", "ebnf": "EBNF diagram", "regex": "regular expression diagram",
        "nwdiag": "network diagram", "chen": "entity relationship diagram", "chronology": "timeline",
        "board": "board", "files": "file tree", "creole": "text",
    ]

    /// The kind of a PlantUML diagram. `@startuml` holds several kinds, so
    /// the words of its lines decide, in this order. Each rule reads one line
    /// without its indent. The patterns cannot cross lines and take linear
    /// time, so crafted text cannot make them slow.
    private static let plantUMLRules: [(kind: String, matches: (String) -> Bool)] = [
        ("C4 diagram", Pattern(#"(?i)^(?:!include[ \t]+<C4/|(?:Person|System|Container|Component)(?:_Ext|Db|Queue)*[ \t]*\()"#).occurs),
        ("class diagram", Pattern(#"(?i)^(?:abstract[ \t]+class|abstract|class|interface|enum|annotation|struct|protocol)[ \t]+\S"#).occurs),
        ("state diagram", Pattern(#"(?i)^(?:state[ \t]+\S|\[\*\])"#).occurs),
        ("activity diagram", Pattern(#"(?i)^(?:(?:start|stop|detach|kill)[ \t]*$|fork\b|repeat\b|while[ \t]*\(|if[ \t]*\(.*\)[ \t]*then|:[^;]*;[ \t]*$)"#).occurs),
        ("use case diagram", { useCase.occurs(in: $0) || pointsToUseCase($0) }),
        // The possessive `++` and `*+` keep what they match. Without them, a
        // long line of words and spaces takes cubic time to fail.
        ("sequence diagram", Pattern(#"(?i)^(?:(?:participant|actor|boundary|control|entity|collections|queue|autonumber|activate|deactivate|alt|loop|opt|par|ref[ \t]+over)\b|"?[\w ]++"?[ \t]*+<?-++>{1,2}[x+-]?[ \t]*+"?[\w ]++"?[ \t]*+(?:\+\+|--)?[ \t]*+:)"#).occurs),
        ("component diagram", Pattern(#"(?i)^(?:component[ \t]+\S|\[[^\]]+\])"#).occurs),
        ("deployment diagram", Pattern(#"(?i)^(?:node|cloud|artifact|database|storage|frame)[ \t]+\S"#).occurs),
        ("object diagram", Pattern(#"(?i)^(?:object|map)[ \t]+\S"#).occurs),
    ]

    private static let useCase = Pattern(#"(?i)^(?:usecase[ \t]+\S|\(.+\)[ \t]*(?:as[ \t]+\w+[ \t]*)?$)"#)

    /// Whether an arrow points to a use case, as in `User --> (Pay)`: a `-`
    /// or `.`, an optional `>`, spaces, then `(`, some text and `)`.
    private static func pointsToUseCase(_ line: String) -> Bool {
        guard let close = line.lastIndex(of: ")") else { return false }
        var start = line.startIndex
        while let open = line[start..<close].firstIndex(of: "(") {
            start = line.index(after: open)
            var before = line[..<open].reversed().drop { $0 == " " || $0 == "\t" }
            if before.first == ">" { before = before.dropFirst() }
            if before.first == "-" || before.first == ".", line[start] != ")" { return true }
        }
        return false
    }

    /// The lines that decide the kind, without their indent. Long lines are left out.
    private static func kindLines(_ source: String) -> [String] {
        source.components(separatedBy: .newlines)
            .filter { $0.utf8.count <= maximumLineLength }
            .map { String($0.drop { $0 == " " || $0 == "\t" }) }
    }

    private static func plantUMLKind(_ source: String) -> String {
        let lines = kindLines(source)
        if let line = lines.first(where: { $0.hasPrefix("@start") }),
           let kind = plantUMLStarts[line.dropFirst("@start".count).prefix { $0.isLetter || $0.isNumber || $0 == "_" }.lowercased()] {
            return "PlantUML \(kind)"
        }
        let kind = plantUMLRules.first { rule in lines.contains(where: rule.matches) }?.kind ?? "diagram"
        return "PlantUML \(kind)"
    }

    /// The kinds of Mermaid's first words; see `DetectedDocument.mermaidKeywords`.
    private static let mermaidKinds: [String: String] = [
        "architecture": "architecture diagram", "block": "block diagram", "c4component": "C4 diagram",
        "c4container": "C4 diagram", "c4context": "C4 diagram", "c4deployment": "C4 diagram", "c4dynamic": "C4 diagram",
        "classdiagram": "class diagram", "erdiagram": "entity relationship diagram", "flowchart": "flowchart",
        "gantt": "Gantt chart", "gitgraph": "Git graph", "graph": "flowchart", "info": "info diagram",
        "journey": "user journey", "kanban": "Kanban board", "mindmap": "mind map", "packet": "packet diagram",
        "pie": "pie chart", "quadrantchart": "quadrant chart", "radar": "radar chart",
        "requirementdiagram": "requirement diagram", "sankey": "Sankey diagram", "sequencediagram": "sequence diagram",
        "statediagram": "state diagram", "timeline": "timeline", "treemap": "treemap", "xychart": "XY chart",
        "zenuml": "sequence diagram",
    ]

    /// The kind from the first word that is not front matter, a comment or a directive.
    private static func mermaidKind(_ source: String) -> String {
        // Only the start of a line matters, so long lines are cut first.
        var lines = source.components(separatedBy: .newlines)
            .map { String(decoding: $0.utf8.prefix(maximumLineLength), as: UTF8.self).trimmingCharacters(in: .whitespaces) }[...]
        if lines.first == "---", let end = lines.dropFirst().firstIndex(of: "---") { lines = lines[(end + 1)...] }
        let line = lines.first { !$0.isEmpty && !$0.hasPrefix("%%") } ?? ""
        var word = line.prefix { !$0.isWhitespace && $0 != ";" && $0 != ":" }.lowercased()
        // `stateDiagram-v2`, `flowchart-elk` and `xychart-beta` are the same kinds.
        if let dash = word.firstIndex(of: "-") { word = String(word[..<dash]) }
        return "Mermaid " + (mermaidKinds[word] ?? "diagram")
    }
}
