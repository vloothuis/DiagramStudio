import Foundation

// New Rule and Edit Rule in the Checks window: a form for six of Vale's rule
// types, which writes the rule's YAML file. The form can read back the
// files that it writes, and other files of these types when they use only
// the keys that the form knows. Other rules open in a text editor.
// See RuleEditor.swift for the window and ChecksLibrary for the files.

/// A rule that the form edits.
struct ValeRuleDraft: Equatable {
    /// The rule types that the form offers, with the user's words for them.
    enum Kind: String, CaseIterable, Identifiable {
        case existence, substitution, occurrence, consistency, capitalization, metric

        var id: String { rawValue }

        var title: String {
            switch self {
            case .existence: String(localized: "Words to Flag")
            case .substitution: String(localized: "Words to Replace")
            case .occurrence: String(localized: "Phrase Used Too Often")
            case .consistency: String(localized: "Consistent Spelling")
            case .capitalization: String(localized: "Capitalisation")
            case .metric: String(localized: "Readability Limit")
            }
        }

        var defaultMessage: String {
            switch self {
            case .existence: String(localized: "Avoid “%s”.")
            // Vale puts the replacements of a rule with a replace action
            // in single quotes, joined with "or", so the first %s has none.
            case .substitution: String(localized: "Use %s instead of '%s'.")
            case .occurrence: String(localized: "This phrase occurs too often.")
            case .consistency: String(localized: "Use one spelling: “%s” or “%s”.")
            case .capitalization: String(localized: "Use the right capitals in “%s”.")
            case .metric: String(localized: "The reading score is %s. Try shorter sentences and words.")
            }
        }
    }

    /// A pair of words, such as a difficult word and its plain form.
    struct Pair: Equatable {
        var from: String
        var to: String
    }

    /// Where an occurrence rule counts.
    enum Scope: String, CaseIterable, Identifiable {
        case sentence, paragraph, text
        var id: String { rawValue }
        var title: String {
            switch self {
            case .sentence: String(localized: "In a Sentence")
            case .paragraph: String(localized: "In a Paragraph")
            case .text: String(localized: "In the Document")
            }
        }
    }

    /// The capitals of a capitalisation rule: Vale's `match`.
    enum Capitals: String, CaseIterable, Identifiable {
        case title = "$title", sentence = "$sentence", lower = "$lower", upper = "$upper"
        var id: String { rawValue }
        var title: String {
            switch self {
            case .title: String(localized: "Title Case")
            case .sentence: String(localized: "Sentence case")
            case .lower: String(localized: "lower case")
            case .upper: String(localized: "UPPER CASE")
            }
        }
    }

    /// The headings that a capitalisation rule checks: Vale's `scope`.
    enum Headings: String, CaseIterable, Identifiable {
        case all = "heading", h1 = "heading.h1", h2 = "heading.h2", h3 = "heading.h3"
        var id: String { rawValue }
        var title: String {
            switch self {
            case .all: String(localized: "All Headings")
            case .h1: String(localized: "Level 1 Headings")
            case .h2: String(localized: "Level 2 Headings")
            case .h3: String(localized: "Level 3 Headings")
            }
        }
    }

    /// The readability formulas of a metric rule, with Vale's variables.
    /// Vale counts syllables with English rules, so the Dutch formula gives
    /// an estimate.
    enum Formula: String, CaseIterable, Identifiable {
        case fleschKincaid, fleschReadingEase, gunningFog, fleschDouma, sentenceLength

        var id: String { rawValue }

        var title: String {
            switch self {
            case .fleschKincaid: String(localized: "Flesch-Kincaid Grade Level")
            case .fleschReadingEase: String(localized: "Flesch Reading Ease")
            case .gunningFog: String(localized: "Gunning Fog Index")
            case .fleschDouma: String(localized: "Flesch-Douma (Dutch, estimate)")
            case .sentenceLength: String(localized: "Average Sentence Length")
            }
        }

        var expression: String {
            switch self {
            case .fleschKincaid: "(0.39 * (words / sentences)) + (11.8 * (syllables / words)) - 15.59"
            case .fleschReadingEase: "206.835 - (1.015 * (words / sentences)) - (84.6 * (syllables / words))"
            case .gunningFog: "0.4 * ((words / sentences) + 100 * (complex_words / words))"
            case .fleschDouma: "206.835 - (0.93 * (words / sentences)) - (77 * (syllables / words))"
            case .sentenceLength: "words / sentences"
            }
        }

        /// Whether a higher score means easier text, so the limit is a minimum.
        var higherIsEasier: Bool { self == .fleschReadingEase || self == .fleschDouma }

        var defaultLimit: Double {
            switch self {
            case .fleschKincaid: 8
            case .fleschReadingEase, .fleschDouma: 60
            case .gunningFog: 10
            case .sentenceLength: 20
            }
        }
    }

    var kind: Kind = .existence
    var name = ""
    /// The comment at the top of the file, which the Checks window shows.
    var summary = ""
    var message = Kind.existence.defaultMessage
    var level: ValeLevel = .warning
    /// `en`, `nl`, or empty for all languages.
    var language = ""
    var link = ""
    var ignoreCase = true
    /// Whether the words are regular expressions. Otherwise the form
    /// escapes them, so "e.g." matches only "e.g.".
    var usesPatterns = false
    /// existence: the words to flag; capitalization: the exceptions.
    var words: [String] = []
    /// substitution: word and replacement; consistency: two spellings.
    var pairs: [Pair] = []
    /// occurrence
    var phrase = ""
    var maximum = 3
    var scope: Scope = .paragraph
    /// capitalization
    var capitals: Capitals = .sentence
    var headings: Headings = .all
    /// metric
    var formula: Formula = .fleschKincaid
    var limit: Double = Formula.fleschKincaid.defaultLimit
    /// Whether accepted words hide the rule's findings, as Vale does by
    /// default for every rule: a finding whose text contains an accepted
    /// word is dropped. New rules write `vocab: false`, so Add to Accepted
    /// Words does not turn them off. A rule file without the key keeps
    /// Vale's default when the form saves it again. Only for the types in
    /// `vocabularyKinds`.
    var usesVocabulary = false

    // MARK: Checking

    enum Problem: Equatable {
        case name, message, words, pairs, phrase, link, maximum

        var text: String {
            switch self {
            case .name: String(localized: "A rule name has only letters, digits, “-” and “_”, and starts with a letter or digit.")
            case .message: String(localized: "Write a message.")
            case .words: String(localized: "Add at least one word.")
            case .pairs: String(localized: "Add at least one pair, one per line, as “word: other word”.")
            case .phrase: String(localized: "Write the phrase to count.")
            case .link: String(localized: "A link starts with https:// or http://.")
            case .maximum: String(localized: "The number of times must be 1 or more.")
            }
        }
    }

    /// What keeps the rule from being saved, or nothing.
    var problems: [Problem] {
        var problems: [Problem] = []
        if !ValeStyle.isValidName(name) { problems.append(.name) }
        if message.trimmingCharacters(in: .whitespaces).isEmpty { problems.append(.message) }
        if !link.isEmpty, !(link.hasPrefix("https://") || link.hasPrefix("http://")) || link.contains(where: \.isWhitespace) { problems.append(.link) }
        switch kind {
        case .existence: if cleanWords.isEmpty { problems.append(.words) }
        case .substitution, .consistency: if cleanPairs.isEmpty { problems.append(.pairs) }
        case .occurrence:
            if phrase.trimmingCharacters(in: .whitespaces).isEmpty { problems.append(.phrase) }
            if maximum < 1 { problems.append(.maximum) }
        case .capitalization, .metric: break
        }
        return problems
    }

    private var cleanWords: [String] { words.map { Self.oneLine($0) }.filter { !$0.isEmpty } }
    private var cleanPairs: [Pair] {
        pairs.map { Pair(from: Self.oneLine($0.from), to: Self.oneLine($0.to)) }.filter { !$0.from.isEmpty && !$0.to.isEmpty }
    }

    // MARK: Writing

    /// The rule's YAML file. Every text is a double-quoted YAML string, so
    /// nothing that the user types can add keys to the file.
    var yaml: String {
        var lines: [String] = []
        for line in summary.split(whereSeparator: \.isNewline) where !line.trimmingCharacters(in: .whitespaces).isEmpty {
            lines.append("# " + Self.oneLine(String(line)))
        }
        if !lines.isEmpty { lines.append("#") }
        lines.append("# " + "Made with the rule form of Diagram Studio.") // Not localised: comment in a file
        if ["en", "nl"].contains(language) { lines.append("# Language: \(language)") }
        lines.append("extends: \(kind.rawValue)")
        lines.append("message: \(Self.quote(message))")
        lines.append("level: \(level.rawValue)")
        if !link.isEmpty { lines.append("link: \(Self.quote(link))") }
        // Vale puts word boundaries around the words of these types, so a
        // word that ends in a full stop, such as "e.g.", never matches. The
        // form writes the boundaries itself, only next to letters and digits.
        if !usesPatterns, Self.boundedKinds.contains(kind) { lines.append("nonword: true") }
        if !usesVocabulary, Self.vocabularyKinds.contains(kind) { lines.append("vocab: false") }
        switch kind {
        case .existence:
            lines.append("ignorecase: \(ignoreCase)")
            lines.append("tokens:")
            lines += cleanWords.map { "  - " + Self.quote(pattern($0)) }
        case .substitution:
            lines.append("ignorecase: \(ignoreCase)")
            // Vale gives the replacement as a suggestion, which Fix uses.
            lines += ["action:", "  name: replace", "swap:"]
            lines += cleanPairs.map { "  \(Self.quote(pattern($0.from))): \(Self.quote($0.to))" }
        case .occurrence:
            lines.append("ignorecase: \(ignoreCase)")
            lines.append("scope: \(scope.rawValue)")
            lines.append("max: \(maximum)")
            lines.append("token: \(Self.quote(pattern(Self.oneLine(phrase))))")
        case .consistency:
            lines.append("ignorecase: \(ignoreCase)")
            lines.append("either:")
            lines += cleanPairs.map { "  \(Self.quote(pattern($0.from))): \(Self.quote(pattern($0.to)))" }
        case .capitalization:
            lines.append("match: \(capitals.rawValue)")
            if capitals == .title { lines.append("style: AP") }
            lines.append("scope: \(headings.rawValue)")
            if !cleanWords.isEmpty {
                lines.append("exceptions:")
                lines += cleanWords.map { "  - " + Self.quote($0) }
            }
        case .metric:
            lines.append("formula: \(Self.quote(formula.expression))")
            lines.append("condition: \(Self.quote((formula.higherIsEasier ? "< " : "> ") + Self.number(limit)))")
        }
        return lines.joined(separator: "\n") + "\n"
    }

    /// The types whose words Vale matches as whole words.
    static let boundedKinds: Set<Kind> = [.existence, .substitution, .consistency]

    /// The types that get `vocab: false`. Vale refuses the key for
    /// occurrence and metric rules. A capitalisation rule keeps the
    /// vocabulary, because Vale uses accepted words as its exceptions.
    static let vocabularyKinds: Set<Kind> = [.existence, .substitution, .consistency]

    private func pattern(_ word: String) -> String {
        if usesPatterns { return word }
        guard Self.boundedKinds.contains(kind) else { return Self.escapePattern(word) }
        return Self.boundedPattern(word)
    }

    static func isWordCharacter(_ character: Character?) -> Bool {
        guard let character else { return false }
        return character == "_" || character.isLetter || character.isNumber
    }

    /// The word, escaped, with `\b` next to a letter or digit at either end.
    static func boundedPattern(_ word: String) -> String {
        (isWordCharacter(word.first) ? "\\b" : "") + escapePattern(word) + (isWordCharacter(word.last) ? "\\b" : "")
    }

    /// The word of a pattern that `boundedPattern` wrote, or nil.
    static func unboundedPattern(_ pattern: String) -> String? {
        var inner = Substring(pattern)
        let starts = inner.hasPrefix("\\b")
        if starts { inner = inner.dropFirst(2) }
        let ends = inner.hasSuffix("\\b") && !inner.hasSuffix("\\\\b")
        if ends { inner = inner.dropLast(2) }
        guard let word = unescapePattern(String(inner)), !word.isEmpty,
              starts == isWordCharacter(word.first), ends == isWordCharacter(word.last) else { return nil }
        return word
    }

    static func oneLine(_ text: String) -> String {
        text.components(separatedBy: .newlines).joined(separator: " ").trimmingCharacters(in: .whitespaces)
    }

    static func number(_ value: Double) -> String {
        value == value.rounded() && abs(value) < 1e9 ? String(Int(value)) : String(value)
    }

    /// A YAML double-quoted string, on one line.
    static func quote(_ text: String) -> String {
        var result = "\""
        for scalar in oneLine(text).unicodeScalars {
            switch scalar {
            case "\\": result += "\\\\"
            case "\"": result += "\\\""
            default:
                if scalar.value < 0x20 || scalar.value == 0x7F || (0x80...0x9F).contains(scalar.value) || scalar.value == 0x2028 || scalar.value == 0x2029 {
                    result += String(format: "\\u%04X", scalar.value)
                } else {
                    result.unicodeScalars.append(scalar)
                }
            }
        }
        return result + "\""
    }

    /// The characters that have a meaning in Vale's regular expressions.
    static let patternCharacters = Set("\\.^$*+?()[]{}|")

    static func escapePattern(_ word: String) -> String {
        var result = ""
        for character in word {
            if patternCharacters.contains(character) { result.append("\\") }
            result.append(character)
        }
        return result
    }

    /// The word of a pattern that `escapePattern` wrote, or nil when the
    /// pattern uses regular expressions.
    static func unescapePattern(_ pattern: String) -> String? {
        var result = ""
        var escaped = false
        for character in pattern {
            if escaped {
                guard patternCharacters.contains(character) else { return nil }
                result.append(character)
                escaped = false
            } else if character == "\\" {
                escaped = true
            } else if patternCharacters.contains(character) {
                return nil
            } else {
                result.append(character)
            }
        }
        return escaped ? nil : result
    }

    // MARK: Reading

    /// The keys that the form keeps, per type. A file with other keys opens
    /// in a text editor instead, so editing it in the form loses nothing.
    private static let commonKeys: Set<String> = ["extends", "message", "level", "link", "ignorecase"]
    private static let kindKeys: [Kind: Set<String>] = [
        .existence: ["tokens", "nonword", "vocab"], .substitution: ["swap", "action", "nonword", "vocab"], .occurrence: ["token", "max", "scope"],
        .consistency: ["either", "nonword", "vocab"], .capitalization: ["match", "style", "scope", "exceptions"], .metric: ["formula", "condition"],
    ]

    /// The draft of a rule file, or nil when the form cannot show it.
    static func read(_ text: String, name: String) -> ValeRuleDraft? {
        guard let document = SimpleYAML.parse(text) else { return nil }
        guard let kindName = document.scalars["extends"], let kind = Kind(rawValue: kindName) else { return nil }
        let keys = Set(document.scalars.keys).union(document.lists.keys).union(document.maps.keys)
        guard keys.isSubset(of: commonKeys.union(kindKeys[kind] ?? [])) else { return nil }
        var draft = ValeRuleDraft()
        draft.kind = kind
        draft.name = name
        draft.message = document.scalars["message"] ?? ""
        draft.level = document.scalars["level"].flatMap(ValeLevel.init(rawValue:)) ?? .warning
        draft.link = document.scalars["link"] ?? ""
        // Vale's default is false; the form does not write it for types that have no words.
        draft.ignoreCase = document.scalars["ignorecase"].map { $0 == "true" } ?? [.capitalization, .metric].contains(kind)
        // Rules that the form wrote before 2026-10-29 have no `vocab` key.
        switch document.scalars["vocab"] {
        case nil, "true": draft.usesVocabulary = vocabularyKinds.contains(kind)
        case "false": draft.usesVocabulary = false
        default: return nil
        }
        var summary: [String] = []
        for line in document.header {
            let lower = line.lowercased()
            if lower.hasPrefix("language:") {
                let code = line.dropFirst("language:".count).trimmingCharacters(in: .whitespaces).lowercased()
                guard ["en", "nl"].contains(code) else { return nil }
                draft.language = code
            } else if line.hasPrefix("Made with the rule form") || line.isEmpty { // Not localised: a comment in the rule file
                continue
            } else {
                summary.append(line)
            }
        }
        draft.summary = summary.joined(separator: "\n")
        // With `nonword: true`, the form wrote the words with their own
        // boundaries; a file with other patterns opens in a text editor.
        let nonword = document.scalars["nonword"]
        if let nonword, nonword != "true" { return nil }
        var unreadable = false
        // Patterns that the form escaped show as words; others as patterns.
        func words(_ patterns: [String]) -> [String] {
            if nonword != nil {
                let plain = patterns.map(unboundedPattern)
                if plain.contains(where: { $0 == nil }) { unreadable = true }
                return plain.compactMap { $0 }
            }
            let plain = patterns.map(unescapePattern)
            if plain.allSatisfy({ $0 != nil }) { return plain.map { $0! } }
            draft.usesPatterns = true
            return patterns
        }
        switch kind {
        case .existence:
            guard let tokens = document.lists["tokens"] else { return nil }
            draft.words = words(tokens)
        case .substitution:
            guard let swap = document.maps["swap"] else { return nil }
            if let action = document.maps["action"], action != [Pair(from: "name", to: "replace")] { return nil }
            if document.scalars["action"] != nil { return nil }
            let froms = words(swap.map(\.from))
            draft.pairs = zip(froms, swap).map { Pair(from: $0, to: $1.to) }
        case .occurrence:
            guard let token = document.scalars["token"], let maximum = document.scalars["max"].flatMap(Int.init) else { return nil }
            draft.phrase = words([token])[0]
            draft.maximum = maximum
            guard let scope = Scope(rawValue: document.scalars["scope"] ?? "sentence") else { return nil }
            draft.scope = scope
        case .consistency:
            guard let either = document.maps["either"] else { return nil }
            let all = words(either.flatMap { [$0.from, $0.to] })
            draft.pairs = stride(from: 0, to: all.count - 1, by: 2).map { Pair(from: all[$0], to: all[$0 + 1]) }
        case .capitalization:
            guard let capitals = document.scalars["match"].flatMap(Capitals.init(rawValue:)),
                  let headings = Headings(rawValue: document.scalars["scope"] ?? "heading") else { return nil }
            if let style = document.scalars["style"], style != "AP" { return nil }
            draft.capitals = capitals
            draft.headings = headings
            draft.words = document.lists["exceptions"] ?? []
        case .metric:
            guard let expression = document.scalars["formula"], let formula = Formula.allCases.first(where: { $0.expression == expression }),
                  let condition = document.scalars["condition"] else { return nil }
            let parts = condition.split(separator: " ", maxSplits: 1)
            guard parts.count == 2, parts[0] == (formula.higherIsEasier ? "<" : ">"), let limit = Double(parts[1]) else { return nil }
            draft.formula = formula
            draft.limit = limit
        }
        return unreadable ? nil : draft
    }
}

/// The part of YAML that rule files use at the top level: `key: value`,
/// a list of `- value` lines, or a map of `key: value` lines under a key,
/// and the comment lines before the first key. Nil for anything else, such
/// as block scalars, nested maps or flow lists.
struct SimpleYAML: Equatable {
    var header: [String] = []
    var scalars: [String: String] = [:]
    var lists: [String: [String]] = [:]
    var maps: [String: [ValeRuleDraft.Pair]] = [:]

    static func parse(_ text: String) -> SimpleYAML? {
        var document = SimpleYAML()
        var inHeader = true
        var key: String?
        for raw in text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline) {
            let line = String(raw)
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("#") {
                if inHeader, line.hasPrefix("#") { document.header.append(String(trimmed.dropFirst()).trimmingCharacters(in: .whitespaces)) }
                continue
            }
            if trimmed.isEmpty || trimmed == "---" { continue }
            inHeader = false
            if line.first?.isWhitespace == false {
                guard let colon = keyColon(in: line) else { return nil }
                let name = String(line[..<colon]).trimmingCharacters(in: .whitespaces)
                let rest = String(line[line.index(after: colon)...]).trimmingCharacters(in: .whitespaces)
                guard !name.isEmpty, document.scalars[name] == nil, document.lists[name] == nil, document.maps[name] == nil else { return nil }
                if rest.isEmpty || rest.hasPrefix("#") {
                    key = name
                } else {
                    guard let value = scalar(rest) else { return nil }
                    document.scalars[name] = value
                    key = nil
                }
            } else {
                guard let key else { return nil }
                if trimmed.hasPrefix("- ") {
                    guard document.maps[key] == nil, let value = scalar(String(trimmed.dropFirst(2))) else { return nil }
                    document.lists[key, default: []].append(value)
                } else if let colon = keyColon(in: trimmed) {
                    guard document.lists[key] == nil, let from = scalar(String(trimmed[..<colon])),
                          let to = scalar(String(trimmed[trimmed.index(after: colon)...])) else { return nil }
                    document.maps[key, default: []].append(ValeRuleDraft.Pair(from: from, to: to))
                } else {
                    return nil
                }
            }
        }
        return document
    }

    /// The colon that ends a key: the first one after the key's quotes,
    /// followed by a space or the end of the line.
    private static func keyColon(in line: String) -> String.Index? {
        var quote: Character?
        var escaped = false
        var index = line.startIndex
        while index < line.endIndex {
            let character = line[index]
            if let open = quote {
                if escaped { escaped = false } else if character == "\\", open == "\"" { escaped = true } else if character == open { quote = nil }
            } else if character == "\"" || character == "'" {
                quote = character
            } else if character == ":" {
                let next = line.index(after: index)
                if next == line.endIndex || line[next] == " " { return index }
            }
            index = line.index(after: index)
        }
        return nil
    }

    /// A scalar value, or nil for block scalars and flow collections.
    private static func scalar(_ text: String) -> String? {
        let value = text.trimmingCharacters(in: .whitespaces)
        if value.hasPrefix("|") || value.hasPrefix(">") || value.hasPrefix("[") || value.hasPrefix("{") || value.hasPrefix("&") || value.hasPrefix("*") { return nil }
        return ValeRuleFile.scalar(value)
    }
}
