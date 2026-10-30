import Foundation

/// An element of a rendered diagram's SVG, as the click's hit test reports
/// it: its tag, id, classes and the attributes that name a source element,
/// which are `name` and the `data-` attributes. The hit test adds
/// `data-entity-1-name` and `data-entity-2-name` with the names of the
/// elements that a PlantUML link or message joins, and `text` with the text
/// of the element that was clicked.
package struct DiagramHitElement: Equatable, Sendable {
    package var tag: String
    package var id: String
    package var classes: [String]
    package var attributes: [String: String]

    package init(tag: String, id: String = "", classes: [String] = [], attributes: [String: String] = [:]) {
        self.tag = tag
        self.id = id
        self.classes = classes
        self.attributes = attributes
    }
}

/// Finds the line of a diagram's source that defines a clicked element.
///
/// `hits` are the elements under the click, topmost first, each as a chain
/// from the element up to the root `svg`. The engines name elements in
/// different ways:
///
/// - PlantUML marks entities, participants, packages, links and messages
///   with `data-qualified-name`, the ends of a link with `data-entity-1` and
///   `data-entity-2`, and most of them with `data-source-line`: the line,
///   from 0, of the text that PlantUML read, which has the diagram theme
///   after `@startuml`. The native engine leaves the line out on links. A
///   line in an included file, as for C4's `Person(...)`, does not name
///   the element, so each line is checked for the name first.
/// - Mermaid gives nodes ids such as `<svg id>-flowchart-A-0`,
///   `classId-Animal-0`, `state-Idle-2` and `entity-CUSTOMER-0`, edges
///   `data-id` values such as `L_A_B_0`, and sequence participants and
///   messages `data-et` and `data-id`.
///
/// Without a line, the first definition of the name is used. When no
/// element maps, the clicked text is looked up, which finds notes, labels
/// and the actions of an activity diagram.
package enum DiagramSourceMap {
    /// The line of `source`, counted from 1, or nil.
    package static func line(for hits: [[DiagramHitElement]], source: String, renderer: String, theme: DiagramTheme = .classic) -> Int? {
        let lines = source.components(separatedBy: "\n").map { $0.hasSuffix("\r") ? String($0.dropLast()) : $0 }
        let body = renderer == "mermaid" ? mermaidBody(lines) : plantUMLBody(lines)
        for chain in hits {
            for element in chain {
                let found = renderer == "mermaid"
                    ? mermaidLine(element, chain: chain, lines: lines, body: body)
                    : plantUMLLine(element, lines: lines, body: body, source: source, theme: theme)
                if let found { return found + 1 }
            }
        }
        // The text that was clicked, as a note, a label or an action.
        for chain in hits {
            guard let text = chain.first?.attributes["text"]?.trimmingCharacters(in: .whitespacesAndNewlines), text.count >= 2 else { continue }
            if let found = body.first(where: { mentions(lines[$0], any: [text]) }) ?? body.first(where: { lines[$0].contains(text) }) { return found + 1 }
        }
        return nil
    }

    // MARK: PlantUML

    /// The indexes of the lines inside the first `@start` block, without
    /// comments.
    static func plantUMLBody(_ lines: [String]) -> [Int] {
        var result: [Int] = []
        var started = !lines.contains { DiagramTheme.startKind(of: $0) != nil }
        var inComment = false
        for (index, line) in lines.enumerated() {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if !started {
                started = DiagramTheme.startKind(of: line) != nil
                continue
            }
            if trimmed.lowercased().hasPrefix("@end") { break }
            if inComment {
                if trimmed.hasSuffix("'/") { inComment = false }
                continue
            }
            if trimmed.hasPrefix("/'") {
                inComment = !trimmed.dropFirst(2).hasSuffix("'/")
                continue
            }
            if trimmed.isEmpty || trimmed.hasPrefix("'") { continue }
            result.append(index)
        }
        return result
    }

    private static func plantUMLLine(_ element: DiagramHitElement, lines: [String], body: [Int], source: String, theme: DiagramTheme) -> Int? {
        let attributes = element.attributes
        let candidates = plantUMLCandidates(attributes["data-source-line"], lines: lines, source: source, theme: theme)
        if let first = attributes["data-entity-1-name"], let second = attributes["data-entity-2-name"] {
            let names = [plantUMLNames(first), plantUMLNames(second)]
            if let line = candidates.first(where: { candidate in names.allSatisfy { mentions(lines[candidate], any: $0) } }) { return line }
            return linkLine(names, lines: lines, body: body)
        }
        guard let name = attributes["data-qualified-name"], !name.isEmpty else { return nil }
        // Start and end points, as `[*]` in a state diagram.
        if name == ".start." || name == ".end." {
            return candidates.first { lines[$0].contains("[*]") } ?? body.first { lines[$0].contains("[*]") }
        }
        let names = plantUMLNames(name)
        if let line = candidates.first(where: { mentions(lines[$0], any: names) }) { return line }
        return definition(of: names, lines: lines, body: body)
    }

    /// A qualified name such as `shop.Order` is written as `Order` inside
    /// its package.
    private static func plantUMLNames(_ name: String) -> [String] {
        var names = [name]
        if let last = name.split(separator: ".").last.map(String.init), last != name, !last.isEmpty { names.append(last) }
        return names
    }

    /// The lines of `source` that a `data-source-line` value may stand for:
    /// one for the browser engine, which reads the themed text, and one for
    /// the native engine, which reads it from the `@start` line on.
    private static func plantUMLCandidates(_ value: String?, lines: [String], source: String, theme: DiagramTheme) -> [Int] {
        guard let value, let number = Int(value), number >= 0 else { return [] }
        let themed = theme.applied(toPlantUML: source)
        let start = themed.text.components(separatedBy: "\n").firstIndex { DiagramTheme.startKind(of: $0) != nil }.map { $0 + 1 } ?? 1
        var result: [Int] = []
        for line in [number + 1, number + start] {
            let index = themed.sourceLine(line) - 1
            if index >= 0, index < lines.count, !result.contains(index) { result.append(index) }
        }
        return result
    }

    /// Words that start a line that defines no element.
    private static let plantUMLNonDefinitions: Set<String> = ["note", "title", "skinparam", "hide", "show", "legend", "caption", "header", "footer", "left", "right", "top", "bottom", "end", "remove", "restore"]

    /// The first line that declares the name, as `class Animal` or
    /// `Person(customer, ...)` do, or else the first that mentions it.
    private static func definition(of names: [String], lines: [String], body: [Int]) -> Int? {
        let mentioning = body.filter { mentions(lines[$0], any: names) }
        let declaration = mentioning.first { index in
            let line = lines[index].trimmingCharacters(in: .whitespaces)
            guard !hasArrow(line), !line.hasPrefix("!") else { return false }
            let word = line.prefix { $0.isLetter || $0 == "_" }.lowercased()
            return !word.isEmpty && !plantUMLNonDefinitions.contains(word)
        }
        return declaration ?? mentioning.first
    }

    /// The first line with an arrow between both names, or else the first
    /// that names both, as C4's `Rel(a, b, ...)` does.
    private static func linkLine(_ names: [[String]], lines: [String], body: [Int]) -> Int? {
        let both = body.filter { index in names.allSatisfy { mentions(lines[index], any: $0) } }
        return both.first { hasArrow(lines[$0]) } ?? both.first
    }

    private static func hasArrow(_ line: String) -> Bool {
        line.contains("->") || line.contains("<-") || line.contains("--") || line.contains("..") || line.contains("-x") || line.contains("-)")
    }

    // MARK: Mermaid

    /// The indexes of the lines after the diagram's first line, without
    /// front matter, directives and comments.
    static func mermaidBody(_ lines: [String]) -> [Int] {
        var result: [Int] = []
        var index = 0
        if lines.first?.trimmingCharacters(in: .whitespaces) == "---" {
            index = 1
            while index < lines.count, lines[index].trimmingCharacters(in: .whitespaces) != "---" { index += 1 }
            index += 1
        }
        var sawHeader = false
        while index < lines.count {
            let trimmed = lines[index].trimmingCharacters(in: .whitespaces)
            if !trimmed.isEmpty, !trimmed.hasPrefix("%%") {
                if sawHeader { result.append(index) } else { sawHeader = true }
            }
            index += 1
        }
        return result
    }

    private static let nodeID = #/^(flowchart|classId|state|entity)-(.+)-\d+$/#

    private static func mermaidLine(_ element: DiagramHitElement, chain: [DiagramHitElement], lines: [String], body: [Int]) -> Int? {
        let attributes = element.attributes
        // Nodes of flowcharts, class, state and ER diagrams.
        if element.classes.contains("node"), !element.id.isEmpty {
            let rootID = chain.last { $0.tag == "svg" }?.id ?? ""
            let local = !rootID.isEmpty && element.id.hasPrefix(rootID + "-") ? String(element.id.dropFirst(rootID.count + 1)) : element.id
            guard let match = local.wholeMatch(of: nodeID) else { return nil }
            let kind = String(match.output.1), name = String(match.output.2)
            switch (kind, name) {
            case ("state", "root_start"): return body.first { lines[$0].trimmingCharacters(in: .whitespaces).hasPrefix("[*]") }
            case ("state", "root_end"): return body.first { lines[$0].contains("--> [*]") || lines[$0].contains("-->[*]") }
            default: break
            }
            let keyword: String? = switch kind {
            case "classId": "class"
            case "state": "state"
            default: nil
            }
            return mermaidDefinition(of: name, keyword: keyword, lines: lines, body: body, entity: kind == "entity")
        }
        let et = attributes["data-et"]
        // Sequence participants, their lifelines and the boxes at the bottom.
        if et == "participant" || et == "life-line" || ((element.classes.contains("actor") || element.classes.contains("actor-man")) && attributes["name"] != nil) {
            guard let name = attributes["data-id"] ?? attributes["name"], !name.isEmpty else { return nil }
            return mermaidDefinition(of: name, keyword: "participant|actor", lines: lines, body: body, entity: false)
        }
        if et == "message", let from = attributes["data-from"], let to = attributes["data-to"] {
            let candidates = body.filter { mentions(lines[$0], any: [from]) && mentions(lines[$0], any: [to]) && hasArrow(lines[$0]) }
            if let statement = sequenceStatement(attributes["data-id"], lines: lines, body: body), candidates.contains(statement) { return statement }
            return candidates.first
        }
        if et == "note" {
            if let statement = sequenceStatement(attributes["data-id"], lines: lines, body: body), isNote(lines[statement]) { return statement }
            return body.first { isNote(lines[$0]) }
        }
        // Edges and their labels.
        if let id = attributes["data-id"], attributes["data-edge"] == "true" || element.classes.contains("label") || element.classes.contains("edgeLabel") {
            return mermaidEdge(id, lines: lines, body: body)
        }
        return nil
    }

    /// `edgeN` in a state diagram is its Nth transition. `L_A_B_0` in a
    /// flowchart and `id_A_B_1` in a class diagram join A and B; names can
    /// hold `_`, so each split is tried. `id_entity-A-0_entity-B-1_0` in an
    /// ER diagram joins A and B.
    private static func mermaidEdge(_ id: String, lines: [String], body: [Int]) -> Int? {
        if let match = id.wholeMatch(of: #/edge(\d+)/#), let number = Int(match.output.1) {
            let transitions = body.filter { lines[$0].contains("-->") }
            return number < transitions.count ? transitions[number] : nil
        }
        if let match = id.wholeMatch(of: #/id_entity-(.+?)-\d+_entity-(.+)-\d+_\d+/#) {
            return linkLine([[String(match.output.1)], [String(match.output.2)]], lines: lines, body: body)
        }
        guard let match = id.wholeMatch(of: #/(?:L|id)_(.+)_\d+/#) else { return nil }
        let joined = String(match.output.1)
        var index = joined.startIndex
        while let split = joined[index...].firstIndex(of: "_") {
            let first = String(joined[..<split]), second = String(joined[joined.index(after: split)...])
            if !first.isEmpty, !second.isEmpty, let line = linkLine([[first], [second]], lines: lines, body: body) { return line }
            index = joined.index(after: split)
        }
        return nil
    }

    /// A message or note `iN` is the Nth message or note of a sequence
    /// diagram, as far as the lines tell.
    private static func sequenceStatement(_ id: String?, lines: [String], body: [Int]) -> Int? {
        guard let id, let match = id.wholeMatch(of: #/i(\d+)/#), let number = Int(match.output.1) else { return nil }
        let statements = body.filter { isNote(lines[$0]) || (lines[$0].contains(":") && hasArrow(lines[$0])) }
        return number < statements.count ? statements[number] : nil
    }

    private static func isNote(_ line: String) -> Bool {
        line.trimmingCharacters(in: .whitespaces).lowercased().hasPrefix("note")
    }

    /// The line that declares the name with one of the keywords, such as
    /// `class Animal`, or an ER entity's `CUSTOMER {`; or else the first
    /// line that mentions it.
    private static func mermaidDefinition(of name: String, keyword: String?, lines: [String], body: [Int], entity: Bool) -> Int? {
        let escaped = NSRegularExpression.escapedPattern(for: name)
        var patterns: [String] = []
        if let keyword { patterns.append(#"^\s*(?:"# + keyword + #")\s+"?"# + escaped + #"(?![A-Za-z0-9_])"#) }
        if entity { patterns.append(#"^\s*"# + escaped + #"\s*(?:\[[^\]]*\]\s*)?\{"#) }
        for pattern in patterns {
            if let line = body.first(where: { lines[$0].range(of: pattern, options: .regularExpression) != nil }) { return line }
        }
        return body.first { mentions(lines[$0], any: [name]) }
    }

    // MARK: Text

    /// Whether the line has one of the names as a whole word.
    static func mentions(_ line: String, any names: [String]) -> Bool {
        names.contains { name in
            guard !name.isEmpty else { return false }
            var searchRange = line.startIndex..<line.endIndex
            while let found = line.range(of: name, range: searchRange) {
                let before = found.lowerBound == line.startIndex ? nil : line[line.index(before: found.lowerBound)]
                let after = found.upperBound == line.endIndex ? nil : line[found.upperBound]
                if !isWordCharacter(before), !isWordCharacter(after) { return true }
                searchRange = line.index(after: found.lowerBound)..<line.endIndex
            }
            return false
        }
    }

    private static func isWordCharacter(_ character: Character?) -> Bool {
        guard let character else { return false }
        return character.isLetter || character.isNumber || character == "_"
    }
}
