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

    package init(source: String, renderer: String) {
        let mermaid = renderer == "mermaid"
        let diagram = DiagramText(source: source, mermaid: mermaid)
        title = diagram.title.flatMap { $0.isEmpty ? nil : $0 }
        var seen = Set<String>()
        names = diagram.names.filter { $0 != diagram.title && seen.insert($0.lowercased()).inserted }
        kind = mermaid ? Self.mermaidKind(source) : Self.plantUMLKind(source)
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
    /// the words of its lines decide, in this order.
    private static let plantUMLRules: [(kind: String, pattern: Pattern)] = [
        ("C4 diagram", Pattern(#"(?im)^\s*(?:!include\s+<C4/|(?:Person|System|Container|Component)(?:_Ext|Db|Queue)*\s*\()"#)),
        ("class diagram", Pattern(#"(?im)^\s*(?:abstract\s+class|abstract|class|interface|enum|annotation|struct|protocol)\s+\S"#)),
        ("state diagram", Pattern(#"(?im)^\s*(?:state\s+\S|\[\*\])"#)),
        ("activity diagram", Pattern(#"(?im)^\s*(?:(?:start|stop|detach|kill)\s*$|fork\b|repeat\b|while\s*\(|if\s*\(.*\)\s*then|:[^;]*;\s*$)"#)),
        ("use case diagram", Pattern(#"(?im)^\s*(?:usecase\s+\S|\(.+\)\s*(?:as\s+\w+)?\s*$|.*(?:-+|\.+)>?\s*\([^)]+\))"#)),
        ("sequence diagram", Pattern(#"(?im)^\s*(?:participant|actor|boundary|control|entity|collections|queue|autonumber|activate|deactivate|alt|loop|opt|par|ref\s+over)\b|^\s*"?[\w ]+"?\s*<?-+>{1,2}[x+-]?\s*"?[\w ]+"?\s*(?:\+\+|--)?\s*:"#)),
        ("component diagram", Pattern(#"(?im)^\s*(?:component\s+\S|\[[^\]]+\])"#)),
        ("deployment diagram", Pattern(#"(?im)^\s*(?:node|cloud|artifact|database|storage|frame)\s+\S"#)),
        ("object diagram", Pattern(#"(?im)^\s*(?:object|map)\s+\S"#)),
    ]

    private static func plantUMLKind(_ source: String) -> String {
        if let start = source.firstMatch(of: #/(?m)^[ \t]*@start(\w+)/#)?.output.1.lowercased(), let kind = plantUMLStarts[start] {
            return "PlantUML \(kind)"
        }
        let kind = plantUMLRules.first { $0.pattern.occurs(in: source) }?.kind ?? "diagram"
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
        var lines = source.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }[...]
        if lines.first == "---", let end = lines.dropFirst().firstIndex(of: "---") { lines = lines[(end + 1)...] }
        let line = lines.first { !$0.isEmpty && !$0.hasPrefix("%%") } ?? ""
        var word = line.prefix { !$0.isWhitespace && $0 != ";" && $0 != ":" }.lowercased()
        // `stateDiagram-v2`, `flowchart-elk` and `xychart-beta` are the same kinds.
        if let dash = word.firstIndex(of: "-") { word = String(word[..<dash]) }
        return "Mermaid " + (mermaidKinds[word] ?? "diagram")
    }
}
