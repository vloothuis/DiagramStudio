import DiagramStudioCore
import Foundation

/// The readability summary of the findings panel: reading level, sentence
/// lengths, passive voice and the number of words.
///
/// It is computed in Swift from the Markdown that the checkers read, not
/// from Vale. Vale computes its readability figures only inside a `metric`
/// rule, as one number that passes or fails a limit; its output has no
/// sentence lengths, no longest sentence and no Dutch formula. The text is
/// the prose that Vale checks: front matter, code blocks, diagram fences,
/// inline code, HTML, link targets and URLs are left out. Headings are left
/// out too, because they are not sentences. Passive voice uses the patterns
/// of the built-in rules PassiveVoice and LijdendeVorm, read from their
/// YAML files, on each sentence.
struct ReadabilitySummary: Equatable {
    enum Level: Equatable {
        /// Flesch-Kincaid grade and Flesch reading ease, for English.
        case english(grade: Double, ease: Double)
        /// Flesch-Douma, for Dutch.
        case dutch(douma: Double)
        /// No formula for the language.
        case none
    }

    var words: Int
    var sentences: Int
    var syllables: Int
    var longestSentence: Int
    /// The number of sentences in each of `Readability.buckets`.
    var distribution: [Int]
    /// Sentences with passive voice, or nil for a language without a rule.
    var passiveSentences: Int?
    var level: Level

    var averageSentenceLength: Double { sentences == 0 ? 0 : Double(words) / Double(sentences) }
    var syllablesPerWord: Double { words == 0 ? 0 : Double(syllables) / Double(words) }
    var passiveShare: Double? { passiveSentences.map { sentences == 0 ? 0 : Double($0) / Double(sentences) } }

    /// The reading level in plain words: "Grade 9 (fairly difficult)" for
    /// English, "About B1" for Dutch, or nil.
    var levelText: String? {
        switch level {
        case .english(let grade, let ease):
            let number = max(1, Int(grade.rounded()))
            return String(localized: "Grade \(number) (\(Readability.easeLabel(ease)))")
        case .dutch(let douma):
            return String(localized: "About \(Readability.cefr(douma: douma))")
        case .none:
            return nil
        }
    }

    /// The formula's score, for the line under the level.
    var scoreText: String? {
        switch level {
        case .english(let grade, let ease):
            String(localized: "Flesch-Kincaid grade \(grade.formatted(.number.precision(.fractionLength(1)))), Flesch reading ease \(ease.formatted(.number.precision(.fractionLength(0))))")
        case .dutch(let douma):
            String(localized: "Flesch-Douma \(douma.formatted(.number.precision(.fractionLength(0)))). An estimate: the formula counts only the length of words and sentences, and the level also depends on which words readers know.")
        case .none:
            nil
        }
    }
}

enum Readability {
    /// The sentence lengths of the distribution, in words: 1 to 10, 11 to
    /// 15, 16 to 20, 21 to 25 and more than 25, where Long Sentences starts.
    static let buckets: [ClosedRange<Int>] = [1...10, 11...15, 16...20, 21...25, 26...Int.max]

    static func bucketTitle(_ index: Int) -> String {
        let range = buckets[index]
        return range.upperBound == Int.max ? String(localized: "More than \(range.lowerBound - 1) words") : String(localized: "\(range.lowerBound) to \(range.upperBound) words")
    }

    /// The summary of a Markdown document in a language (`en`, `nl` or
    /// another code), or nil when it has no sentences.
    static func summary(of markdown: String, language: String, passive: NSRegularExpression? = nil) -> ReadabilitySummary? {
        let language = ValeLanguage(code: language)
        let passive = passive ?? passivePattern(for: language)
        var words = 0, syllables = 0, longest = 0, passiveCount = 0
        var distribution = Array(repeating: 0, count: buckets.count)
        var count = 0
        for block in blocks(of: markdown) {
            for sentence in sentences(in: block) {
                let list = Self.words(in: sentence)
                guard !list.isEmpty else { continue }
                count += 1
                words += list.count
                syllables += list.reduce(0) { $0 + Self.syllables(in: $1, language: language) }
                longest = max(longest, list.count)
                if let index = buckets.firstIndex(where: { $0.contains(list.count) }) { distribution[index] += 1 }
                if let passive, passive.firstMatch(in: sentence, range: NSRange(sentence.startIndex..., in: sentence)) != nil { passiveCount += 1 }
            }
        }
        guard count > 0 else { return nil }
        let asl = Double(words) / Double(count), asw = Double(syllables) / Double(words)
        let level: ReadabilitySummary.Level
        switch language {
        case .english: level = .english(grade: fleschKincaidGrade(asl: asl, asw: asw), ease: fleschReadingEase(asl: asl, asw: asw))
        case .dutch: level = .dutch(douma: fleschDouma(asl: asl, asw: asw))
        case .other: level = .none
        }
        return ReadabilitySummary(words: words, sentences: count, syllables: syllables, longestSentence: longest, distribution: distribution,
                                  passiveSentences: passive == nil ? nil : passiveCount, level: level)
    }

    // MARK: Formulas

    static func fleschKincaidGrade(asl: Double, asw: Double) -> Double { 0.39 * asl + 11.8 * asw - 15.59 }
    static func fleschReadingEase(asl: Double, asw: Double) -> Double { 206.835 - 1.015 * asl - 84.6 * asw }
    /// Douma's version of Flesch reading ease for Dutch (1960).
    static func fleschDouma(asl: Double, asw: Double) -> Double { 206.835 - 0.93 * asl - 77 * asw }

    /// Flesch's own words for a reading ease score.
    static func easeLabel(_ ease: Double) -> String {
        switch ease {
        case 90...: String(localized: "very easy")
        case 80..<90: String(localized: "easy")
        case 70..<80: String(localized: "fairly easy")
        case 60..<70: String(localized: "plain")
        case 50..<60: String(localized: "fairly difficult")
        case 30..<50: String(localized: "difficult")
        default: String(localized: "very difficult")
        }
    }

    /// An estimate of the CEFR level for a Flesch-Douma score. The bands
    /// are a rule of thumb, not a measurement: 80 and up is about A2, 65 to
    /// 80 about B1, 50 to 65 about B2, 35 to 50 about C1, and lower C2.
    static func cefr(douma: Double) -> String {
        switch douma {
        case 80...: "A2" // Not localised: CEFR level
        case 65..<80: "B1" // Not localised: CEFR level
        case 50..<65: "B2" // Not localised: CEFR level
        case 35..<50: "C1" // Not localised: CEFR level
        default: "C2" // Not localised: CEFR level
        }
    }

    // MARK: Text

    /// The prose blocks of Markdown: paragraphs, list items, quotes and
    /// table cells, with inline Markdown taken out. Front matter, fenced
    /// code and diagrams, HTML blocks, reference definitions, rules and
    /// headings are left out.
    static func blocks(of markdown: String) -> [String] {
        var blocks: [String] = []
        var current: [Substring] = []
        var fence: String?
        var inHTML = false
        func finish() {
            if !current.isEmpty { blocks.append(clean(current.joined(separator: " "))) }
            current = []
        }
        for rawLine in MarkdownFrontMatter.body(of: markdown).split(separator: "\n", omittingEmptySubsequences: false) {
            let line = rawLine.hasSuffix("\r") ? rawLine.dropLast() : rawLine
            let trimmed = line.drop { $0 == " " || $0 == "\t" }
            let marker = trimmed.prefix { $0 == "`" || $0 == "~" }
            if let open = fence {
                if marker.count >= open.count, marker.first == open.first, trimmed.dropFirst(marker.count).allSatisfy(\.isWhitespace) { fence = nil }
                continue
            }
            if marker.count >= 3, Set(marker).count == 1 {
                finish()
                fence = String(marker)
                continue
            }
            if trimmed.isEmpty {
                finish()
                inHTML = false
                continue
            }
            if inHTML { continue }
            // Quotes: the text after the markers.
            var text = trimmed
            while text.first == ">" { text = text.dropFirst().drop { $0 == " " } }
            if text.isEmpty { finish(); continue }
            if text.first == "#", text.drop(while: { $0 == "#" }).first.map({ $0 == " " }) ?? true {
                finish()
                continue
            }
            if text.first == "<", let next = text.dropFirst().first, next.isLetter || next == "!" || next == "/" || next == "?" {
                finish()
                inHTML = true
                continue
            }
            if isRule(text) || text.range(of: #"^\[[^\]]+\]:\s"#, options: .regularExpression) != nil {
                finish()
                continue
            }
            if text.first == "|" {
                finish()
                if text.allSatisfy({ "|:- \t".contains($0) }) { continue }
                for cell in cells(of: String(text)) where !cell.isEmpty { blocks.append(clean(cell)) }
                continue
            }
            if let item = text.range(of: #"^(?:[-*+]|\d{1,9}[.)])\s+(?:\[[ xX]\]\s+)?"#, options: .regularExpression) {
                finish()
                text = text[item.upperBound...]
            }
            current.append(text)
        }
        finish()
        return blocks.filter { !$0.isEmpty }
    }

    private static func isRule(_ text: Substring) -> Bool {
        let marks = text.filter { !$0.isWhitespace }
        guard marks.count >= 3, let first = marks.first, "-*_".contains(first) else { return false }
        return marks.allSatisfy { $0 == first }
    }

    /// The cells of a table row, split at `|` that no backslash escapes.
    private static func cells(of row: String) -> [String] {
        var cells: [String] = []
        var cell = ""
        var escaped = false
        for character in row {
            if escaped { cell.append(character); escaped = false; continue }
            if character == "\\" { escaped = true; continue }
            if character == "|" { cells.append(cell.trimmingCharacters(in: .whitespaces)); cell = ""; continue }
            cell.append(character)
        }
        cells.append(cell.trimmingCharacters(in: .whitespaces))
        return cells
    }

    /// Inline Markdown out: code, images, link targets, URLs, HTML tags,
    /// emphasis and escapes.
    static func clean(_ text: String) -> String {
        var text = text
        let replacements: [(String, String)] = [
            (#"`+[^`]*`+"#, " "),
            (#"!\[[^\]]*\]\([^)]*\)"#, " "),
            (#"!\[[^\]]*\]\[[^\]]*\]"#, " "),
            (#"\[([^\]]*)\]\([^)]*\)"#, "$1"),
            (#"\[([^\]]*)\]\[[^\]]*\]"#, "$1"),
            (#"<(?:https?|mailto):[^>\s]+>"#, " "),
            (#"https?://\S+"#, " "),
            (#"</?[A-Za-z][^>]*>"#, " "),
            (#"\*+|~~"#, ""),
            (#"(?<![\p{L}\p{N}])_+|_+(?![\p{L}\p{N}])"#, ""),
            (#"\\([\\`*_{}\[\]()#+\-.!|>~])"#, "$1"),
        ]
        for (pattern, template) in replacements {
            text = text.replacingOccurrences(of: pattern, with: template, options: .regularExpression)
        }
        return text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    /// The sentences of a block. A sentence ends at `.`, `!`, `?` or `…`,
    /// with quotes or brackets after it, before a space and a word that
    /// does not start with a small letter, so "e.g. this" stays one sentence.
    static func sentences(in block: String) -> [String] {
        var sentences: [String] = []
        let characters = Array(block)
        var start = 0
        var index = 0
        while index < characters.count {
            if ".!?\u{2026}".contains(characters[index]) {
                var end = index + 1
                while end < characters.count, ".!?\u{2026}\"'\u{201D}\u{2019})]".contains(characters[end]) { end += 1 }
                var next = end
                while next < characters.count, characters[next].isWhitespace { next += 1 }
                if next == characters.count || (next > end && !(characters[next].isLowercase)) {
                    sentences.append(String(characters[start..<end]).trimmingCharacters(in: .whitespaces))
                    start = next
                    index = next
                    continue
                }
                index = end
                continue
            }
            index += 1
        }
        if start < characters.count {
            sentences.append(String(characters[start...]).trimmingCharacters(in: .whitespaces))
        }
        return sentences.filter { !$0.isEmpty }
    }

    /// The words of a sentence: what is between spaces, with punctuation
    /// around it taken off, when it has a letter or a digit.
    static func words(in sentence: String) -> [String] {
        sentence.split(whereSeparator: { $0.isWhitespace || $0 == "\u{2014}" || $0 == "\u{2013}" || $0 == "/" }).compactMap { token in
            let word = token.drop { !$0.isLetter && !$0.isNumber }.reversed().drop { !$0.isLetter && !$0.isNumber }.reversed()
            return word.isEmpty ? nil : String(word)
        }
    }

    // MARK: Syllables

    /// The syllables of a word, counted by rules: groups of vowels, with
    /// corrections for English endings. A word without letters, such as a
    /// number, counts as one.
    static func syllables(in word: String, language: ValeLanguage) -> Int {
        language == .dutch ? dutchSyllables(word) : englishSyllables(word)
    }

    private static let vowels: Set<Character> = ["a", "e", "i", "o", "u", "y"]

    static func englishSyllables(_ word: String) -> Int {
        let letters = Array(word.lowercased().folding(options: .diacriticInsensitive, locale: nil).filter { $0.isLetter && $0.isASCII })
        guard !letters.isEmpty else { return 1 }
        if letters.count <= 3 { return 1 }
        var groups = 0
        var previousVowel = false
        for (index, letter) in letters.enumerated() {
            // A "y" at the start of a word is a consonant.
            let vowel = vowels.contains(letter) && !(letter == "y" && index == 0)
            if vowel && !previousVowel { groups += 1 }
            previousVowel = vowel
        }
        let text = String(letters)
        func before(_ suffix: Int) -> Character? { letters.count > suffix ? letters[letters.count - suffix - 1] : nil }
        if groups > 1 {
            if text.hasSuffix("e"), !text.hasSuffix("ee"), !text.hasSuffix("ye"), !(text.hasSuffix("le") && before(2).map { !vowels.contains($0) } == true) {
                // A silent "e", as in "make", but not "table".
                groups -= 1
            } else if text.hasSuffix("ed"), let letter = before(2), letter != "t", letter != "d", !vowels.contains(letter) {
                // "walked" has one syllable, "wanted" two.
                groups -= 1
            } else if text.hasSuffix("es"), let letter = before(2), !"sxzcgi".contains(letter), !vowels.contains(letter), !text.hasSuffix("les") {
                // "makes" has one syllable, "boxes" two.
                groups -= 1
            }
        }
        return max(1, groups)
    }

    /// Groups of vowels. A vowel with a diaeresis, as in "ideeën", starts a
    /// new syllable; "ij" counts as one vowel.
    static func dutchSyllables(_ word: String) -> Int {
        var groups = 0
        var previousVowel = false
        for character in word.lowercased() {
            let base = String(character).folding(options: .diacriticInsensitive, locale: nil).first ?? character
            let vowel = vowels.contains(base)
            let diaeresis = "ëïöüä".contains(character)
            if vowel && (!previousVowel || diaeresis) { groups += 1 }
            previousVowel = vowel
        }
        return max(1, groups)
    }

    // MARK: Passive voice

    private static let english = loadPassivePattern("PassiveVoice") // Not localised: rule name
    private static let dutch = loadPassivePattern("LijdendeVorm") // Not localised: rule name

    /// The pattern of the built-in passive voice rule for a language.
    static func passivePattern(for language: ValeLanguage) -> NSRegularExpression? {
        switch language {
        case .english: english
        case .dutch: dutch
        case .other: nil
        }
    }

    private static func loadPassivePattern(_ rule: String) -> NSRegularExpression? {
        guard let folder = BuiltInVale.styleFolder,
              let text = try? String(contentsOf: folder.appendingPathComponent(rule + ".yml"), encoding: .utf8) else { return nil }
        return pattern(fromRule: text)
    }

    /// The regular expression of a Vale `existence` rule's `raw` list, with
    /// its `ignorecase`.
    static func pattern(fromRule yaml: String) -> NSRegularExpression? {
        var parts: [String] = []
        var inRaw = false
        var ignoreCase = false
        for line in yaml.split(separator: "\n", omittingEmptySubsequences: false) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("#") || trimmed.isEmpty { continue }
            if line.first?.isWhitespace == false {
                inRaw = line.hasPrefix("raw:")
                if line.hasPrefix("ignorecase:") { ignoreCase = ValeRuleFile.scalar(String(line.dropFirst("ignorecase:".count))) == "true" }
                continue
            }
            if inRaw, trimmed.hasPrefix("- ") { parts.append(ValeRuleFile.scalar(String(trimmed.dropFirst(2)))) }
        }
        guard !parts.isEmpty else { return nil }
        return try? NSRegularExpression(pattern: parts.joined(), options: ignoreCase ? [.caseInsensitive] : [])
    }
}
