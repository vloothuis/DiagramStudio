import Foundation

/// An action of Assistant > Diagram Actions: Simplify, Change Layout,
/// Alternatives, or one that the user wrote in Settings. See
/// docs/diagram-actions-design.md.
struct DiagramAction: Identifiable, Equatable {
    enum Kind: String { case simplify, layout, alternatives, custom }

    var kind: Kind
    /// The name of a custom action.
    var name = ""
    /// The task for the model; prompt text, so not localised.
    var instruction: String
    /// The id of a custom action.
    var customID: UUID?

    var id: String { customID.map { "custom-\($0.uuidString)" } ?? kind.rawValue }

    var title: String {
        switch kind {
        case .simplify: String(localized: "Simplify Diagram")
        case .layout: String(localized: "Change Diagram Layout")
        case .alternatives: String(localized: "Diagram Alternatives")
        case .custom: name
        }
    }

    /// Whether the action takes the whole diagram, also with a selection.
    var wholeDiagram: Bool { kind == .alternatives }

    static let simplify = DiagramAction(kind: .simplify, instruction: "Simplify the diagram: fewer nodes and less detail, merged where parts belong together, with the same meaning.") // Not localised: prompt text
    static let layout = DiagramAction(kind: .layout, instruction: "Change the layout, not the content: for example another direction (left to right or top to bottom), another grouping or another order of the parts. Make each candidate a different layout.") // Not localised: prompt text
    static let alternatives = DiagramAction(kind: .alternatives, instruction: "Show the same idea as another kind of diagram in the same language, one kind per candidate and none the same kind as now, such as a sequence, component, state, activity, class, flowchart or mindmap diagram. Pick the kinds that suit the content.") // Not localised: prompt text
    static let builtIn = [simplify, layout, alternatives]

    init(kind: Kind, name: String = "", instruction: String, customID: UUID? = nil) {
        self.kind = kind
        self.name = name
        self.instruction = instruction
        self.customID = customID
    }

    init(_ custom: CustomDiagramAction) {
        self.init(kind: .custom, name: custom.name, instruction: custom.instruction, customID: custom.id)
    }
}

/// A diagram action that the user wrote in Settings > Assistant.
struct CustomDiagramAction: Identifiable, Codable, Equatable {
    var id = UUID()
    var name: String
    var instruction: String

    static let maxCount = 20
    static let maxName = 60
    static let maxInstruction = 2_000
    /// The preference that holds them, as JSON.
    static let key = "assistantDiagramActions"

    /// The actions with a name and an instruction, within the limits.
    static func valid(_ actions: [CustomDiagramAction]) -> [CustomDiagramAction] {
        actions.compactMap { action in
            let name = String(action.name.trimmingCharacters(in: .whitespacesAndNewlines).prefix(maxName))
            let instruction = String(action.instruction.trimmingCharacters(in: .whitespacesAndNewlines).prefix(maxInstruction))
            guard !name.isEmpty, !instruction.isEmpty else { return nil }
            return CustomDiagramAction(id: action.id, name: name, instruction: instruction)
        }.prefix(maxCount).map { $0 }
    }

    static func load(_ defaults: UserDefaults) -> [CustomDiagramAction] {
        guard let data = defaults.data(forKey: key), let actions = try? JSONDecoder().decode([CustomDiagramAction].self, from: data) else { return [] }
        return actions.prefix(maxCount).map { $0 }
    }

    static func save(_ actions: [CustomDiagramAction], to defaults: UserDefaults) {
        defaults.set(try? JSONEncoder().encode(Array(actions.prefix(maxCount))), forKey: key)
    }
}

/// Reads the candidates of a diagram action and puts them in place.
enum DiagramCandidates {
    /// The most candidates the app renders.
    static let limit = 3
    /// The longest candidate the app renders, in characters.
    static let maxLength = 20_000

    struct Parsed: Equatable {
        var title: String
        var code: String
    }

    /// The fenced code blocks of an answer, each with the title of the last
    /// heading before it. Empty, too long and repeated blocks are left out.
    static func parse(_ text: String) -> [Parsed] {
        var result: [Parsed] = []
        var title = ""
        var code: [Substring]?
        for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if var lines = code {
                if trimmed.hasPrefix("```") {
                    let value = lines.joined(separator: "\n").trimmingCharacters(in: .newlines)
                    if !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, value.count <= maxLength, !result.contains(where: { $0.code == value }) {
                        result.append(Parsed(title: title, code: value))
                    }
                    title = ""
                    code = nil
                } else {
                    lines.append(line)
                    code = lines
                }
            } else if trimmed.hasPrefix("```") {
                code = []
            } else if trimmed.hasPrefix("#") {
                title = String(trimmed.drop { $0 == "#" }.trimmingCharacters(in: .whitespaces).prefix(80))
            } else if !trimmed.isEmpty, title.isEmpty {
                title = String(trimmed.trimmingCharacters(in: CharacterSet(charactersIn: "*_:")).prefix(80))
            }
        }
        return Array(result.prefix(limit))
    }

    /// The whole lines that a selection from `anchor` to `head` touches, in
    /// UTF-16 units as the editor counts them, without the last line break.
    /// Nil for an empty selection or one that holds the whole text.
    static func lineRange(in text: String, anchor: Int, head: Int) -> NSRange? {
        let string = text as NSString
        let from = min(max(0, min(anchor, head)), string.length), to = min(max(0, max(anchor, head)), string.length)
        guard from < to else { return nil }
        // A selection that ends at the start of a line does not take that line.
        let end = to > from && string.character(at: to - 1) == 10 ? to - 1 : to
        var range = string.lineRange(for: NSRange(location: from, length: max(0, end - from)))
        while range.length > 0, [10, 13].contains(string.character(at: NSMaxRange(range) - 1)) { range.length -= 1 }
        var contentEnd = string.length
        while contentEnd > 0, [10, 13].contains(string.character(at: contentEnd - 1)) { contentEnd -= 1 }
        guard range.length > 0, !(range.location == 0 && NSMaxRange(range) >= contentEnd) else { return nil }
        return range
    }

    /// The text with `range` replaced by `replacement`, or the whole text
    /// replaced when `range` is nil, keeping its last line breaks.
    static func splice(_ text: String, range: NSRange?, with replacement: String) -> String {
        guard let range else { return LineDiff.keepingEnding(of: text, replacement) }
        return (text as NSString).replacingCharacters(in: range, with: replacement.trimmingCharacters(in: .newlines))
    }

    static func sameCode(_ a: String, _ b: String) -> Bool {
        func normalized(_ code: String) -> String {
            code.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }.joined(separator: "\n")
        }
        return normalized(a) == normalized(b)
    }
}
