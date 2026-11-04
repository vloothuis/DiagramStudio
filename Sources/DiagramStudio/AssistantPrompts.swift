import DiagramStudioCore
import Foundation
import NaturalLanguage

/// Builds the assistant's requests from the prompt files in
/// `Resources/Assistant`; see `AssistantPromptFiles`. Prompts are text for
/// the model, so none of this is localised.
enum AssistantPrompts {
    /// The language of a text, for the prompts of prose features.
    struct Language: Equatable {
        /// A code such as `en` or `nl`, or `und` when it is not known.
        var code: String

        /// The language's name in English, which the prompts use.
        var name: String {
            guard code != "und" else { return "the language of the text" } // Not localised: prompt text
            return Locale(identifier: "en").localizedString(forLanguageCode: code) ?? code
        }

        static func of(_ text: String, kind: DocumentKind = .markdown) -> Language {
            Language(code: DocumentLanguage.detect(text, kind: kind))
        }
    }

    enum Failure: LocalizedError {
        case missingPrompt(String)

        var errorDescription: String? {
            switch self {
            case .missingPrompt(let name): String(localized: "The assistant’s prompt “\(name)” is missing from the app.")
            }
        }
    }

    /// The sections of a prompt file, filled in.
    static func sections(_ name: String, _ values: [String: String]) throws -> [String: String] {
        guard let sections = AssistantPromptFiles.sections(name) else { throw Failure.missingPrompt(name) }
        return sections.mapValues { AssistantPromptFiles.fill($0, values) }
    }

    /// The system prompt of a file with the language rules for `language`,
    /// and its user message.
    static func request(_ name: String, _ values: [String: String], language: Language?, maxTokens: Int = 2_000) throws -> AssistantRequest {
        let parts = try sections(name, values)
        guard let system = parts["system"], let user = parts["user"] else { throw Failure.missingPrompt(name) }
        return AssistantRequest(instructions: system + languageRules(language), prompt: user, maxTokens: maxTokens)
    }

    /// The rules for answering in the text's language: Dutch asks for plain
    /// language at level B1, as the built-in Dutch rules do.
    static func languageRules(_ language: Language?) -> String {
        guard let language, language.code != "und", let rules = AssistantPromptFiles.sections("language") else { return "" }
        var text = "\n\n" + AssistantPromptFiles.fill(rules["any"] ?? "", ["languageName": language.name])
        if language.code == "nl", let dutch = rules["nl"] { text += "\n" + dutch }
        return text
    }

    /// The name of an engine and the language name of its fences.
    static func engine(_ renderer: String) -> (name: String, fence: String) {
        renderer == "mermaid" ? ("Mermaid", "mermaid") : ("PlantUML", "plantuml") // Not localised: names of languages
    }

    /// The sentence of `paragraph` that holds the characters from `from` to
    /// `to`, counted in UTF-16 units as the editor counts them. A range over
    /// more sentences gives all of them.
    static func sentence(in paragraph: String, from: Int, to: Int) -> String {
        let text = paragraph as NSString
        guard text.length > 0 else { return "" }
        let start = min(max(0, from), text.length), end = min(max(start, to), text.length)
        let tokenizer = NLTokenizer(unit: .sentence)
        tokenizer.string = paragraph
        let sentences = tokenizer.tokens(for: paragraph.startIndex..<paragraph.endIndex).map { NSRange($0, in: paragraph) }
        // A cursor belongs to the sentence it is in, or at the end of the
        // text to the last one. A selection takes each sentence it touches.
        let chosen = sentences.filter { range in
            start == end ? (range.location <= start && start < NSMaxRange(range)) : (range.location < end && start < NSMaxRange(range))
        }
        guard let first = chosen.first ?? (start >= text.length ? sentences.last : nil), let last = chosen.last ?? sentences.last else {
            return paragraph.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return text.substring(with: NSRange(location: first.location, length: NSMaxRange(last) - first.location)).trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

/// Reads the answers of the model, which may wrap them in code fences or
/// add text around them.
enum AssistantReplies {
    /// The code of the first fenced code block, or the whole answer when it
    /// has no fence.
    static func code(in text: String) -> String {
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
        guard let open = lines.firstIndex(where: { $0.trimmingCharacters(in: .whitespaces).hasPrefix("```") }) else {
            return text.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let rest = lines[(open + 1)...]
        let close = rest.firstIndex { $0.trimmingCharacters(in: .whitespaces).hasPrefix("```") } ?? rest.endIndex
        return rest[..<close].joined(separator: "\n").trimmingCharacters(in: .newlines)
    }

    /// The JSON value in an answer: the answer itself, or the code of its
    /// fence, or the text from the first `[` or `{` to the last `]` or `}`.
    static func json(in text: String) -> Any? {
        for candidate in [text, code(in: text)] {
            let trimmed = candidate.trimmingCharacters(in: .whitespacesAndNewlines)
            if let value = decode(trimmed) { return value }
            guard let start = trimmed.firstIndex(where: { $0 == "[" || $0 == "{" }),
                  let end = trimmed.lastIndex(where: { $0 == "]" || $0 == "}" }), start < end else { continue }
            if let value = decode(String(trimmed[start...end])) { return value }
        }
        return nil
    }

    /// The objects of a JSON array in an answer. An object with a list
    /// under its only key, as some models answer, gives that list.
    static func objects(in text: String) -> [[String: Any]] {
        switch json(in: text) {
        case let list as [[String: Any]]: list
        case let object as [String: Any]:
            object.values.compactMap { $0 as? [[String: Any]] }.first ?? [object]
        default: []
        }
    }

    /// Texts with a note, such as words with how they differ.
    struct Option: Identifiable, Equatable {
        let id = UUID()
        var text: String
        var note: String

        static func == (a: Option, b: Option) -> Bool { a.text == b.text && a.note == b.note }
    }

    /// The options of an answer: objects with `text` and a note under
    /// `noteKey`. Duplicates and empty texts are left out.
    static func options(in text: String, noteKey: String) -> [Option] {
        var seen = Set<String>()
        return objects(in: text).compactMap { object in
            guard let value = (object["text"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty,
                  seen.insert(value).inserted else { return nil }
            return Option(text: value, note: (object[noteKey] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines))
        }
    }

    /// A short plain answer: without quotes around it and without a fence.
    static func plain(_ text: String) -> String {
        var value = code(in: text).trimmingCharacters(in: .whitespacesAndNewlines)
        for (open, close) in [("\"", "\""), ("“", "”"), ("'", "'")] where value.count > 1 && value.hasPrefix(open) && value.hasSuffix(close) {
            value = String(value.dropFirst().dropLast())
        }
        return value
    }

    private static func decode(_ text: String) -> Any? {
        guard let data = text.data(using: .utf8) else { return nil }
        return try? JSONSerialization.jsonObject(with: data)
    }
}

/// The lines that a change removes, adds and keeps, for the diff of a fix.
enum LineDiff {
    enum Kind: Equatable { case kept, removed, added }

    struct Line: Equatable, Identifiable {
        var id: Int
        var kind: Kind
        var text: String
    }

    /// A diff of the longest common lines. Long texts compare line by line
    /// from both ends first, so the table stays small.
    static func lines(from old: String, to new: String) -> [Line] {
        let a = old.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        let b = new.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        var prefix = 0
        while prefix < a.count, prefix < b.count, a[prefix] == b[prefix] { prefix += 1 }
        var suffix = 0
        while suffix < a.count - prefix, suffix < b.count - prefix, a[a.count - 1 - suffix] == b[b.count - 1 - suffix] { suffix += 1 }
        let x = Array(a[prefix..<(a.count - suffix)]), y = Array(b[prefix..<(b.count - suffix)])
        var result: [(Kind, String)] = a[..<prefix].map { (.kept, $0) }
        if x.count * y.count > 1_000_000 {
            result += x.map { (.removed, $0) } + y.map { (.added, $0) }
        } else {
            var table = Array(repeating: Array(repeating: 0, count: y.count + 1), count: x.count + 1)
            for i in stride(from: x.count - 1, through: 0, by: -1) {
                for j in stride(from: y.count - 1, through: 0, by: -1) {
                    table[i][j] = x[i] == y[j] ? table[i + 1][j + 1] + 1 : max(table[i + 1][j], table[i][j + 1])
                }
            }
            var i = 0, j = 0
            while i < x.count || j < y.count {
                if i < x.count, j < y.count, x[i] == y[j] {
                    result.append((.kept, x[i])); i += 1; j += 1
                } else if i < x.count, j == y.count || table[i + 1][j] >= table[i][j + 1] {
                    // Removed lines come before the lines that replace them.
                    result.append((.removed, x[i])); i += 1
                } else {
                    result.append((.added, y[j])); j += 1
                }
            }
        }
        result += a[(a.count - suffix)...].map { (.kept, $0) }
        return result.enumerated().map { Line(id: $0.offset, kind: $0.element.0, text: $0.element.1) }
    }

    /// The new text with the line breaks that ended the old text, because
    /// a model answer loses them.
    static func keepingEnding(of old: String, _ new: String) -> String {
        let ending = old.reversed().prefix { $0 == "\n" || $0 == "\r" }
        return new.trimmingCharacters(in: .newlines) + String(ending.reversed())
    }
}
