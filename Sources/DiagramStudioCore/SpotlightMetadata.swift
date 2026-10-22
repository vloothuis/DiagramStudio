import Foundation

/// What Spotlight indexes for a PlantUML, Mermaid or Markdown file. The
/// Spotlight extension sets these attributes. The text is read line by line,
/// without rendering, so it is fast and needs no diagram engine.
///
/// - The title of a diagram is its PlantUML `title` line or its Mermaid
///   title. The title of a Markdown document is the `title` of its front
///   matter, its first level 1 heading, its first heading, or the title of
///   its first diagram, in that order.
/// - The text content of a diagram is its text without the syntax: titles,
///   names, labels, messages and notes, without arrows, brackets, colours,
///   styles, directives and comments. Markdown keeps its text, and each
///   diagram fence becomes the text of its diagram.
/// - The keywords are the titles, the names that a diagram declares or
///   connects, such as participants, actors, classes and nodes, and the
///   headings of Markdown.
package struct SpotlightMetadata: Equatable {
    package var title: String?
    package var textContent: String
    package var keywords: [String]

    /// Keywords are for the important words, so the list stays short.
    package static let maximumKeywords = 200

    package init(text: String, kind: DocumentKind) {
        switch kind {
        case .plantUML, .mermaid:
            let diagram = DiagramText(source: text, mermaid: kind == .mermaid)
            title = diagram.title
            textContent = diagram.text
            keywords = Self.unique([diagram.title].compactMap { $0 } + diagram.names)
        case .markdown:
            let blocks = MarkdownDiagramParser().parse(text)
            let diagrams = blocks.map { DiagramText(source: $0.code, mermaid: $0.renderer == "mermaid") }
            // Without diagrams, the outline has only the headings.
            let headings = MarkdownOutlineParser().parse(text, diagrams: []).filter { !$0.title.isEmpty }
            title = Self.frontMatterTitle(in: text) ?? headings.first { $0.level == 1 }?.title ?? headings.first?.title
                ?? diagrams.lazy.compactMap(\.title).first
            var document = text as NSString
            // Replace from the end so the ranges of earlier blocks stay valid.
            for (block, diagram) in zip(blocks, diagrams).reversed() {
                document = document.replacingCharacters(in: block.blockRange, with: diagram.text) as NSString
            }
            textContent = document as String
            keywords = Self.unique(headings.map(\.title) + diagrams.flatMap { [$0.title].compactMap { $0 } + $0.names })
        }
    }

    /// The `title` in front matter between `---` lines at the start.
    private static func frontMatterTitle(in markdown: String) -> String? {
        let lines = markdown.prefix(4096).components(separatedBy: .newlines)
        guard lines.first?.trimmingCharacters(in: .whitespaces) == "---" else { return nil }
        for line in lines.dropFirst() {
            if line.trimmingCharacters(in: .whitespaces) == "---" { break }
            if let title = MarkdownOutlineParser.frontMatterTitle(line) { return title }
        }
        return nil
    }

    /// The words without repeats, ignoring case, in their first order.
    private static func unique(_ words: [String]) -> [String] {
        var seen = Set<String>()
        return Array(words.filter { seen.insert($0.lowercased()).inserted }.prefix(maximumKeywords))
    }
}

/// The title, text and names of one diagram.
struct DiagramText {
    var title: String?
    var text = ""
    var names: [String] = []

    init(source: String, mermaid: Bool) {
        var lines: [String] = []
        var names: [String] = []
        if mermaid {
            title = MarkdownOutlineParser.mermaidTitle(in: source)
            Self.readMermaid(source, lines: &lines, names: &names)
            // A title in front matter is not in the lines.
            if let title, !lines.contains(where: { $0.contains(title) }) { lines.insert(title, at: 0) }
        } else {
            title = MarkdownOutlineParser.diagramTitle(in: source)
            Self.readPlantUML(source, lines: &lines, names: &names)
        }
        text = lines.joined(separator: "\n")
        self.names = names.compactMap(Self.name)
    }

    // MARK: PlantUML

    /// The first words of lines that only set how a diagram looks.
    private static let plantUMLSettings: Set<String> = [
        "allowmixing", "autonumber", "hide", "remove", "restore", "scale", "set", "show", "skin", "skinparam", "sprite",
    ]
    /// The words that start a declaration, such as `participant Alice`.
    private static let plantUMLDeclarations: Set<String> = [
        "abstract", "action", "actor", "agent", "annotation", "archimate", "artifact", "boundary", "card", "circle",
        "class", "cloud", "collections", "component", "control", "database", "diamond", "entity", "enum", "exception",
        "file", "folder", "frame", "hexagon", "interface", "json", "label", "map", "metaclass", "namespace", "node",
        "object", "package", "participant", "person", "process", "protocol", "queue", "rectangle", "stack", "state",
        "storage", "struct", "usecase",
    ]
    /// Notes and legends span several lines up to an `end` line, unless
    /// their text follows a colon, as in `note left: Text`.
    private static let plantUMLNotes: Set<String> = ["hnote", "legend", "note", "rnote"]
    /// Titles, headers, footers and captions on a line of their own also start a block.
    private static let plantUMLTitles: Set<String> = ["caption", "footer", "header", "title"]

    private static func readPlantUML(_ source: String, lines: inout [String], names: inout [String]) {
        var inComment = false
        // The end of a style or a block of settings, whose lines are skipped.
        var skipUntil: String?
        var inTextBlock = false
        for rawLine in source.components(separatedBy: .newlines) {
            let line = removingComments(rawLine, inComment: &inComment).trimmingCharacters(in: .whitespaces)
            let lowered = line.lowercased()
            if let end = skipUntil {
                if lowered.hasPrefix(end) { skipUntil = nil }
                continue
            }
            if line.isEmpty || line.hasPrefix("'") || line.hasPrefix("@") || line.hasPrefix("!") { continue }
            if lowered.hasPrefix("<style>") {
                if !lowered.contains("</style>") { skipUntil = "</style>" }
                continue
            }
            let firstWord = String(lowered.prefix { $0.isLetter || $0 == "_" })
            if plantUMLSettings.contains(firstWord) || lowered.hasSuffix(" direction") {
                if line.hasSuffix("{") { skipUntil = "}" }
                continue
            }
            if inTextBlock {
                if lowered.replacingOccurrences(of: " ", with: "").hasPrefix("end") { inTextBlock = false; continue }
            } else if plantUMLNotes.contains(firstWord) {
                inTextBlock = !line.contains(":") && !line.contains("\"")
            } else if plantUMLTitles.contains(firstWord) {
                inTextBlock = line.count == firstWord.count
            } else if let name = macroName(line) {
                names.append(name)
            } else if plantUMLDeclarations.contains(firstWord) {
                names += declaredNames(line.dropFirst(firstWord.count))
            } else if !line.hasPrefix(":") {
                names += connectedNames(line)
            }
            let text = cleaned(line)
            if !text.isEmpty && !structuralLines.contains(text.lowercased()) { lines.append(text) }
        }
    }

    /// The line without its `/' … '/` comments, in one pass. `inComment`
    /// tells whether a comment is open before and after the line.
    private static func removingComments(_ line: String, inComment: inout Bool) -> String {
        var kept = ""
        var previous: Character?
        for character in line {
            if inComment {
                if previous == "'" && character == "/" { inComment = false; previous = nil; continue }
            } else if previous == "/" && character == "'" {
                kept.removeLast()
                inComment = true
                previous = nil
                continue
            } else {
                kept.append(character)
            }
            previous = character
        }
        return kept
    }

    /// The name and the alias after a declaration keyword, as in
    /// `"Payment Gateway" as PG`, `[API] as api` or `:User:`.
    private static func declaredNames(_ declaration: Substring) -> [String] {
        var rest = declaration
        // `abstract class` and `abstract` are both declarations.
        if rest.lowercased().hasPrefix(" class ") { rest = rest.dropFirst(" class".count) }
        guard let name = takeName(&rest) else { return [] }
        rest = rest.drop { $0.isWhitespace }
        guard rest.lowercased().hasPrefix("as ") else { return [name] }
        rest = rest.dropFirst(3)
        return [name] + [takeName(&rest)].compactMap { $0 }
    }

    private static let macro = Pattern(#"^([A-Z]\w*)\s*\([^"]*"([^"]*)""#)

    /// The label of a macro such as the C4 library's
    /// `Person(customer, "Customer", "A customer")`: its first quoted
    /// argument. Relations and layout macros name no element.
    private static func macroName(_ line: String) -> String? {
        guard let groups = macro.groups(in: line), let name = groups[0], let label = groups[1] else { return nil }
        if ["Rel", "BiRel", "Lay", "Update", "Add", "Set", "Show", "Hide", "Increment"].contains(where: name.hasPrefix) { return nil } // Not localised
        return label
    }

    /// An arrow: an optional head, a body of `-`, `.`, `=` or `~` with an
    /// optional `[#red]` or direction, and an optional head. The colour has
    /// no `[`, so a line of `-[` does not take quadratic time.
    private static let arrow = Pattern(#"(<<|<\||<|\*|\+|\^|\})?(?:-+|\.+|=+|~+)(?:\[[^\[\]]*\])?(?:(?:up|down|left|right)(?=[-.]))?(?:-+|\.+|=+|~+)?(>>|\|>|>|\*|\+|\^|\{)?"#)

    /// The elements that an arrow connects, as in `Alice -> Bob : Hello`,
    /// `[API] --> [Database]` or `Order "1" *-- "many" Item`.
    private static func connectedNames(_ line: String) -> [String] {
        // A single `-` or `.` without a head is part of a word.
        guard let match = arrow.matches(in: line).first(where: { $0.range(at: 1).location != NSNotFound || $0.range(at: 2).location != NSNotFound || $0.range.length >= 2 }),
              let range = Range(match.range, in: line) else { return [] }
        var left = line[..<range.lowerBound].trimmingCharacters(in: .whitespaces)[...]
        var right = line[range.upperBound...].drop { $0.isWhitespace }
        guard !left.isEmpty else { return [] }
        // The multiplicities of a class diagram are quoted next to the arrow.
        if left.hasSuffix("\""), let start = left.dropLast().lastIndex(of: "\""), start != left.startIndex {
            left = left[..<start].trimmingCharacters(in: .whitespaces)[...]
        }
        if right.first == "\"", let end = right.dropFirst().firstIndex(of: "\"") {
            let after = right[right.index(after: end)...].drop { $0.isWhitespace }
            if let next = after.first, next != ":" { right = after }
        }
        // `o` and `x` heads, as in `Car o-- Wheel`, stand apart from the names.
        for head in [" o", " x"] where left.hasSuffix(head) { left = left.dropLast(2) }
        for head in ["o ", "x "] where right.hasPrefix(head) { right = right.dropFirst(2) }
        var names: [String] = []
        if let name = lastName(left) { names.append(name) }
        if let name = takeName(&right) { names.append(name) }
        return names
    }

    /// The name at the end of the text before an arrow.
    private static func lastName(_ text: Substring) -> String? {
        let pairs: [Character: Character] = ["\"": "\"", "]": "[", ")": "(", ":": ":"]
        guard let last = text.last else { return nil }
        if let opening = pairs[last], let start = text.dropLast().lastIndex(of: opening) {
            return String(text[text.index(after: start)..<text.index(before: text.endIndex)])
        }
        return text.split(whereSeparator: \.isWhitespace).last.map(String.init)
    }

    /// Takes a name from the start of the text: a quoted name, a `[component]`,
    /// a `(use case)`, an `:actor:` or a word.
    private static func takeName(_ text: inout Substring) -> String? {
        text = text.drop { $0.isWhitespace }
        guard let first = text.first else { return nil }
        let closing: [Character: Character] = ["\"": "\"", "[": "]", "(": ")", ":": ":"]
        if let close = closing[first] {
            let body = text.dropFirst()
            guard let end = body.firstIndex(of: close) else { return nil }
            text = body[body.index(after: end)...]
            return String(body[..<end])
        }
        let word = text.prefix { !$0.isWhitespace && !"{<#\"[(:;,".contains($0) }
        text = text.dropFirst(word.count)
        return String(word)
    }

    // MARK: Mermaid

    /// The first words of lines that only set how a diagram looks or behaves.
    private static let mermaidSettings: Set<String> = [
        "activate", "autonumber", "axisformat", "classdef", "click", "deactivate", "dateformat", "direction",
        "excludes", "includes", "linkstyle", "style", "tickinterval", "todaymarker", "weekday",
    ]

    private static func readMermaid(_ source: String, lines: inout [String], names: inout [String]) {
        var sourceLines = source.components(separatedBy: .newlines)[...]
        if sourceLines.first?.trimmingCharacters(in: .whitespaces) == "---",
           let end = sourceLines.dropFirst().firstIndex(where: { $0.trimmingCharacters(in: .whitespaces) == "---" }) {
            sourceLines = sourceLines[(end + 1)...]
        }
        var type: String?
        // Flowchart nodes without a label show their ID.
        var labelled = Set<String>(), identifiers: [String] = []
        var hidden = Set<String>()
        for rawLine in sourceLines {
            // Statements may also end with a semicolon.
            for statement in rawLine.split(separator: ";", omittingEmptySubsequences: true) {
                let line = statement.trimmingCharacters(in: .whitespaces)
                if line.isEmpty || line.hasPrefix("%%") { continue }
                let firstWord = String(line.prefix { !$0.isWhitespace && $0 != ":" && $0 != "{" }).lowercased()
                guard let diagram = type else {
                    // The first line names the type. The title of a pie chart there is in `title`.
                    type = firstWord
                    continue
                }
                if mermaidSettings.contains(firstWord) || (firstWord == "class" && !diagram.hasPrefix("classdiagram")) || line.hasPrefix("::") { continue }
                switch diagram {
                // A declaration may give an ID a name to show. The diagram
                // shows the name, so the ID is not a keyword.
                case "sequencediagram", "zenuml":
                    if let groups = participant.groups(in: line), let identifier = groups[0] {
                        names.append(groups[1] ?? identifier)
                        if groups[1] != nil { hidden.insert(identifier) }
                    } else {
                        names += message.strings(in: line) ?? []
                    }
                case "classdiagram", "classdiagram-v2":
                    if let groups = classDeclaration.groups(in: line), let identifier = groups[0] {
                        names.append(groups[1] ?? identifier)
                        if groups[1] != nil { hidden.insert(identifier) }
                    } else {
                        names += classRelation.strings(in: line) ?? []
                    }
                case "statediagram", "statediagram-v2":
                    if let groups = stateDeclaration.groups(in: line) {
                        names += [groups[0] ?? groups[2]].compactMap { $0 }
                        if let identifier = groups[1] { hidden.insert(identifier) }
                    } else {
                        names += transition.strings(in: line) ?? []
                    }
                case "erdiagram":
                    names += relationship.strings(in: line) ?? entity.strings(in: line) ?? []
                case "flowchart", "flowchart-elk", "graph":
                    let nodes = flowchartNodes(line)
                    for (identifier, label) in nodes.labels {
                        labelled.insert(identifier)
                        names.append(label)
                    }
                    identifiers += nodes.identifiers
                case "mindmap":
                    names.append(flowchartNodes(line).labels.first?.label ?? line)
                case "pie":
                    names += quoted.matches(in: line).compactMap { Range($0.range(at: 1), in: line).map { String(line[$0]) } }
                case let other where other.hasPrefix("c4"):
                    if let name = macroName(line) { names.append(name) }
                default:
                    if let label = flowchartNodes(line).labels.first?.label { names.append(label) }
                }
                let text = cleaned(line)
                if !text.isEmpty && !structuralLines.contains(text.lowercased()) { lines.append(text) }
            }
        }
        names += identifiers.filter { !labelled.contains($0) && $0.count > 1 }
        names.removeAll { hidden.contains($0) }
    }

    private static let quoted = Pattern(#""([^"]*)""#)
    /// `participant A as Alice`, and the two ends of a message such as `A->>+B: Hello`.
    private static let participant = Pattern(#"^(?:create\s+)?(?:participant|actor)\s+(\S+)(?:\s+as\s+(.+))?$"#)
    /// Each name ends with a character that is not a space, so the name and
    /// the spaces after it cannot share spaces. The possessive `*+` keeps
    /// the spaces it matches. Both keep the time linear.
    private static let message = Pattern(#"^([^:]*?[^\s:])\s*+(?:<<)?--?(?:>>|>|x|\))\s*+[+-]?\s*+([^:]*?[^\s:])\s*+(?::|$)"#)
    /// `class Duck["Rubber Duck"]`, and the two ends of a relation such as `Zoo "1" *-- "many" Animal`.
    private static let classDeclaration = Pattern(#"^class\s+([\w`~-]+)(?:\["([^"]*)"\])?"#)
    private static let classRelation = Pattern(#"^([\w`~-]+)\s*(?:"[^"]*"\s*)?(?:<\||\*|o|<)?(?:--|\.\.)(?:\|>|>|\*|o)?\s*(?:"[^"]*"\s*)?([\w`~-]+)"#)
    /// `state "Waiting for payment" as Waiting` or `state Paid`, and transitions such as `A --> B`.
    private static let stateDeclaration = Pattern(#"^state\s+(?:"([^"]*)"(?:\s+as\s+([\w-]+))?|([\w-]+))"#)
    private static let transition = Pattern(#"^([^\s:]+)\s*-->\s*([^\s:]+)"#)
    /// `CUSTOMER ||--o{ ORDER`, and an entity's attribute block `ORDER {`.
    private static let relationship = Pattern(#"^("[^"]+"|[\w-]+)\s*[|}o][|o](?:--|\.\.)[o|][|{o]\s*("[^"]+"|[\w-]+)"#)
    private static let entity = Pattern(#"^("[^"]+"|[\w-]+)\s*+(?:\["[^"]*"\]\s*+)?\{"#)
    /// A node with its label, such as `A[Start]`, `B{Is it?}`, `C(("Round"))` or `D>Flag]`.
    /// A match starts only where a run of word characters and `-` starts,
    /// so a long word is read once, not once from each of its characters.
    private static let node = Pattern(#"(?<![\w-])-*+(\w[\w-]*+)\s*(?:\(\(\(|\(\(|\(\[|\[\[|\[\(|\[/|\[\\|\{\{|\[|\(|\{|>)\s*("[^"]*"|[^\])}"|]*)"#)
    /// What is left between the IDs: closing brackets, link texts such as
    /// `|Yes|` and `-- Yes -->`, classes and node data. A link text has no
    /// `--`, `-.` or `==`, so it cannot hold the start of another one, and
    /// a line of `-- ` does not take quadratic time.
    private static let linkText = Pattern(#"\|[^|]*\||(?:--|==|-\.)\s(?:[^>\-=]|-(?![-.>])|=(?!=))*?\s(?:-->|==>|\.->|---|===)|[\])}>\\/]+|:::\S+|@\{[^{}]*\}"#)
    private static let link = Pattern(#"\s*(?:[<ox]?(?:-{2,}|={2,}|-\.+-?|~{3,})[>ox]?|&)\s*|\s+"#)
    private static let identifier = Pattern(#"^\w[\w-]*$"#)

    /// The labels of the nodes in a flowchart line, and the IDs that it connects.
    private static func flowchartNodes(_ line: String) -> (labels: [(identifier: String, label: String)], identifiers: [String]) {
        let text = line as NSString
        let shapes = node.matches(in: line)
        let labels = shapes.map { (text.substring(with: $0.range(at: 1)), text.substring(with: $0.range(at: 2))) }
        // Without the labels and the link texts, the rest is IDs and links.
        // It is built in one pass, so many nodes on a line stay fast.
        var rest = ""
        var location = 0
        for shape in shapes {
            rest += text.substring(with: NSRange(location: location, length: shape.range.location - location))
            rest += " \(text.substring(with: shape.range(at: 1))) "
            location = NSMaxRange(shape.range)
        }
        rest += text.substring(from: location)
        let identifiers = link.replacing(in: linkText.replacing(in: rest, with: " -- "), with: "\n")
            .split(separator: "\n").map(String.init)
            .filter { identifier.groups(in: $0) != nil && !["subgraph", "end", "direction"].contains($0.lowercased()) }
        return (labels, identifiers)
    }

    // MARK: Text

    /// Lines that only structure a diagram and hold no text.
    private static let structuralLines: Set<String> = [
        "else", "end", "end box", "end fork", "end group", "end legend", "end merge", "end note", "end split", // Not localised
        "end title", "endfooter", "endheader", "endif", "endlegend", "endnote", "endrnote", "endhnote", "endtitle", // Not localised
        "endwhile", "fork", "fork again", "repeat", "split", "split again", "start", "stop", "detach", "kill", // Not localised
    ]

    /// What `cleaned` removes, in order: `\n` breaks, colours such as `#red`
    /// or `#white/blue`, tags such as `<b>` or `<color:red>`, then runs of
    /// symbols, single brackets, quotes and separators, and a lone `&`.
    /// Question and exclamation marks stay, as in `{In stock?}`.
    private static let syntax = [
        #"\\n"#,
        #"(?<![\w&])#\w+(?:[/\\-]\w+)?"#,
        #"</?[A-Za-z]+(?::[^<>]*)?/?>"#,
        #"[<>\-=.~|*+^{}\[\]()"';:,/\\&@$%`#]{2,}|[<>{}\[\]()"|;:`]|(?<=\s)&(?=\s)"#,
    ].map(Pattern.init)

    /// The text of a line without its syntax: `\n` breaks, colours, tags,
    /// arrows, brackets and quotes. Single hyphens, dots, commas and
    /// apostrophes stay.
    static func cleaned(_ line: String) -> String {
        syntax.reduce(line) { $1.replacing(in: $0, with: " ") }.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    /// A name without its quotes and breaks, or nil when it has no letters or digits.
    private static func name(_ text: String) -> String? {
        let name = cleaned(text.trimmingCharacters(in: CharacterSet(charactersIn: "\"`")))
        guard name.contains(where: { $0.isLetter || $0.isNumber }), name.count <= 200 else { return nil }
        return name
    }
}

/// A regular expression that is compiled once. `NSRegularExpression` is
/// much faster than Swift's `Regex` on many short lines.
struct Pattern {
    let expression: NSRegularExpression

    init(_ pattern: String) {
        // The patterns are constants, so a failure is a programming error.
        expression = try! NSRegularExpression(pattern: pattern)
    }

    func matches(in text: String) -> [NSTextCheckingResult] {
        expression.matches(in: text, range: NSRange(location: 0, length: (text as NSString).length))
    }

    /// The text with each match replaced. It builds a new string, which takes
    /// linear time, unlike replacing in a mutable string one match at a time.
    func replacing(in text: String, with template: String) -> String {
        expression.stringByReplacingMatches(in: text, range: NSRange(location: 0, length: (text as NSString).length), withTemplate: template)
    }

    /// Whether the text has a match.
    func occurs(in text: String) -> Bool {
        expression.firstMatch(in: text, range: NSRange(location: 0, length: (text as NSString).length)) != nil
    }

    /// The groups of the first match, with nil for a group that did not
    /// take part, or nil when nothing matches.
    func groups(in text: String) -> [String?]? {
        guard let match = expression.firstMatch(in: text, range: NSRange(location: 0, length: (text as NSString).length)) else { return nil }
        return (1..<match.numberOfRanges).map { index in Range(match.range(at: index), in: text).map { String(text[$0]) } }
    }

    /// The groups of the first match that took part, or nil when nothing matches.
    func strings(in text: String) -> [String]? {
        groups(in: text)?.compactMap { $0 }
    }
}
