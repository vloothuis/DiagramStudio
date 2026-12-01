import Foundation

/// Renames a clicked diagram element in the diagram's source.
///
/// The element is found from the hit test's chains, as `DiagramSourceMap`
/// does. When the element has a label of its own, such as Mermaid's
/// `A[Start]` or PlantUML's `class "Long Duck" as Duck`, the rename changes
/// that label on its line. Otherwise the label is the identifier, and the
/// rename changes every whole-word occurrence of it in the diagram, except
/// in comments, quoted text and the text of messages after `:`.
///
/// Arrows, messages, notes and elements whose name the source does not
/// have give no target.
package struct DiagramRename: Equatable, Sendable {
    /// The element's identifier in the source.
    package var identifier: String
    /// The label that the rename changes, when the element has one apart
    /// from its identifier.
    package var label: String?
    /// The line, from 0, and the character range of the label in it.
    var labelLine = 0
    var labelRange = 0..<0

    /// The text that the rename field starts with.
    package var currentName: String { label ?? identifier }

    package enum Failure: Error, Equatable, Sendable {
        /// The name is empty or has characters that the syntax does not allow there.
        case invalidName
        /// Another element already has the name.
        case nameInUse
        /// The name is the current one.
        case unchanged
    }

    /// The element under a click that can be renamed, or nil.
    package static func target(for hits: [[DiagramHitElement]], source: String, renderer: String) -> DiagramRename? {
        let lines = splitLines(source)
        let mermaid = renderer == "mermaid"
        let body = mermaid ? DiagramSourceMap.mermaidBody(lines) : DiagramSourceMap.plantUMLBody(lines)
        for chain in hits {
            for element in chain {
                guard let (name, kind) = mermaid ? mermaidName(element, chain: chain) : plantUMLName(element) else { continue }
                guard isIdentifier(name), body.contains(where: { DiagramSourceMap.mentions(lines[$0], any: [name]) }) else { return nil }
                var target = DiagramRename(identifier: name)
                if let (line, range) = labelLocation(of: name, kind: kind, lines: lines, body: body) {
                    target.labelLine = line
                    target.labelRange = range
                    target.label = String(Array(lines[line])[range])
                }
                return target
            }
        }
        return nil
    }

    /// The source with the element renamed to `name`.
    package func renamed(in source: String, to name: String, renderer: String) -> Result<String, Failure> {
        let name = name.trimmingCharacters(in: .whitespaces)
        guard name != currentName else { return .failure(.unchanged) }
        var lines = Self.splitLines(source)
        let ending = source.contains("\r\n") ? "\r\n" : "\n"
        if let label {
            guard !name.isEmpty, !name.contains(where: { $0.isNewline || Self.labelStops(renderer).contains($0) }) else { return .failure(.invalidName) }
            guard labelLine < lines.count, String(Array(lines[labelLine])[labelRange]) == label else { return .failure(.invalidName) }
            var characters = Array(lines[labelLine])
            characters.replaceSubrange(labelRange, with: Array(name))
            lines[labelLine] = String(characters)
            return .success(lines.joined(separator: ending))
        }
        guard Self.isIdentifier(name) else { return .failure(.invalidName) }
        let body = renderer == "mermaid" ? DiagramSourceMap.mermaidBody(lines) : DiagramSourceMap.plantUMLBody(lines)
        guard !body.contains(where: { DiagramSourceMap.mentions(lines[$0], any: [name]) }) else { return .failure(.nameInUse) }
        for index in body {
            lines[index] = Self.replacingWord(identifier, with: name, in: lines[index])
        }
        return .success(lines.joined(separator: ending))
    }

    // MARK: Elements

    private static func plantUMLName(_ element: DiagramHitElement) -> (String, String)? {
        let attributes = element.attributes
        guard attributes["data-entity-1-name"] == nil, attributes["data-entity-1"] == nil,
              let name = attributes["data-qualified-name"], !name.isEmpty, name != ".start.", name != ".end." else { return nil }
        return (name.split(separator: ".").last.map(String.init) ?? name, "plantuml")
    }

    private static func mermaidName(_ element: DiagramHitElement, chain: [DiagramHitElement]) -> (String, String)? {
        if element.classes.contains("node"), !element.id.isEmpty {
            let rootID = chain.last { $0.tag == "svg" }?.id ?? ""
            let local = !rootID.isEmpty && element.id.hasPrefix(rootID + "-") ? String(element.id.dropFirst(rootID.count + 1)) : element.id
            guard let match = local.wholeMatch(of: DiagramSourceMap.nodeID) else { return nil }
            let name = String(match.output.2)
            guard name != "root_start", name != "root_end" else { return nil }
            return (name, String(match.output.1))
        }
        let et = element.attributes["data-et"]
        if et == "participant" || et == "life-line" || ((element.classes.contains("actor") || element.classes.contains("actor-man")) && element.attributes["name"] != nil) {
            guard let name = element.attributes["data-id"] ?? element.attributes["name"], !name.isEmpty else { return nil }
            return (name, "participant")
        }
        return nil
    }

    /// The line and character range of the element's own label, if any.
    private static func labelLocation(of name: String, kind: String, lines: [String], body: [Int]) -> (Int, Range<Int>)? {
        let escaped = NSRegularExpression.escapedPattern(for: name)
        let patterns: [String] = switch kind {
        // `A[Start]`, `A(Start)`, `A{Start}`, `A((Start))`, `A>Start]`, with or without quotes.
        case "flowchart": [#"(?<![\w])"# + escaped + #"\s*(?:\(\[|\[\[|\[\(|\(\(\(|\(\(|\{\{|\[/|\[\\|\[|\(|\{|>)"?([^\]\)\}"|\[\(\{]+)"#]
        // `participant A as Alice`
        case "participant": [#"^\s*(?:participant|actor)\s+"# + escaped + #"\s+as\s+(.+?)\s*$"#]
        // `class "Long Duck" as Duck`, `participant Bob as "Robert"`
        case "plantuml": [#""([^"\n]+)"\s+as\s+"# + escaped + #"(?![\w])"#, #"(?<![\w])"# + escaped + #"\s+as\s+"([^"\n]+)""#]
        default: []
        }
        for pattern in patterns {
            guard let expression = try? NSRegularExpression(pattern: pattern) else { continue }
            for index in body {
                let line = lines[index]
                let range = NSRange(line.startIndex..., in: line)
                guard let match = expression.firstMatch(in: line, range: range), let label = Range(match.range(at: 1), in: line) else { continue }
                let trimmed = line[label].trimmingCharacters(in: .whitespaces)
                guard !trimmed.isEmpty, let start = line[label].firstIndex(where: { !$0.isWhitespace }) else { continue }
                let lower = line.distance(from: line.startIndex, to: start)
                return (index, lower..<(lower + trimmed.count))
            }
        }
        return nil
    }

    /// Characters that would end a label in its syntax.
    private static func labelStops(_ renderer: String) -> Set<Character> {
        renderer == "mermaid" ? ["[", "]", "(", ")", "{", "}", "|", "\"", ";", "#", "%"] : ["\""]
    }

    // MARK: Text

    static func isIdentifier(_ name: String) -> Bool {
        name.wholeMatch(of: #/[A-Za-z_][A-Za-z0-9_]*/#) != nil
    }

    /// The line with each whole-word `word` replaced, outside quoted text
    /// and outside the text after `:` of a line with an arrow.
    static func replacingWord(_ word: String, with replacement: String, in line: String) -> String {
        let characters = Array(line)
        let target = Array(word)
        let colon = DiagramSourceMap.hasArrow(line) ? characters.firstIndex(of: ":") ?? characters.count : characters.count
        var result: [Character] = []
        var index = 0
        var quoted = false
        func isWord(_ at: Int) -> Bool {
            guard at >= 0, at < characters.count else { return false }
            return characters[at].isLetter || characters[at].isNumber || characters[at] == "_"
        }
        while index < characters.count {
            let character = characters[index]
            if character == "\"" { quoted.toggle() }
            if !quoted, index < colon, index + target.count <= colon, Array(characters[index..<(index + target.count)]) == target,
               !isWord(index - 1), !isWord(index + target.count) {
                result.append(contentsOf: replacement)
                index += target.count
                continue
            }
            result.append(character)
            index += 1
        }
        return String(result)
    }

    private static func splitLines(_ source: String) -> [String] {
        source.components(separatedBy: "\n").map { $0.hasSuffix("\r") ? String($0.dropLast()) : $0 }
    }
}
