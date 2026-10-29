import DiagramStudioCore
import Foundation
import os

// The app bundles Vale (https://vale.sh), a prose linter, and runs it as a
// checker: the document on standard input, findings on standard output, in
// the form that CheckerOutput reads. The built-in style DiagramStudio has
// the plain language rules in English and Dutch. Users add their own Vale
// styles in the Checks window. A .vale.ini in the document's folder or a
// folder above it wins over the app's own configuration.
// docs/mac-app-quality.md has the design; README.md and the Help book
// describe it for users.
//
// This file has the parts without a window: the rules and styles read from
// their files, the configuration that the app writes, and the command that
// runs Vale. ChecksLibrary keeps the settings, and ChecksWindow shows them.

/// The level of a Vale rule. The editor shows a suggestion as a note.
enum ValeLevel: String, CaseIterable, Codable, Identifiable {
    case suggestion, warning, error

    var id: String { rawValue }

    var title: String {
        switch self {
        case .suggestion: String(localized: "Suggestion")
        case .warning: String(localized: "Warning")
        case .error: String(localized: "Error")
        }
    }
}

/// The languages that the Checks window knows by name. A document in
/// another language gets the rules for `other`.
enum ValeLanguage: String, CaseIterable {
    case english = "en"
    case dutch = "nl"
    case other

    /// The language of a document, from DocumentLanguage.detect.
    init(code: String) {
        self = ValeLanguage(rawValue: code) ?? .other
    }

    var title: String {
        switch self {
        case .english: String(localized: "English")
        case .dutch: String(localized: "Dutch")
        case .other: String(localized: "Other languages")
        }
    }
}

/// A rule of a Vale style: a YAML file in the style's folder.
struct ValeRule: Identifiable, Equatable {
    var style: String
    /// The file's name without its extension.
    var name: String
    /// The rule type, such as `existence` or `substitution`.
    var kind: String
    var message: String
    /// The level that the file sets.
    var level: ValeLevel
    /// Vale's `link`: a page that explains the rule.
    var link: URL?
    /// The first paragraph of the comment at the top of the file.
    var summary: String
    /// The languages of a `# Language:` comment, such as `en` or `nl`, and
    /// `other` for languages that the style has no rules for. Empty: any.
    var languages: [String]
    /// A `# Example:` comment, or else the first word of the rule's list.
    var example: String
    var file: URL

    /// The name that Vale and its configuration use: `Style.Rule`.
    var id: String { "\(style).\(name)" }

    func applies(to language: ValeLanguage) -> Bool {
        languages.isEmpty || languages.contains(language.rawValue)
    }
}

/// A Vale style: a folder of rules, built into the app or in the user's
/// styles folder.
struct ValeStyle: Identifiable, Equatable {
    var name: String
    var folder: URL
    var isBuiltIn: Bool
    var rules: [ValeRule]
    /// The languages of the style, from meta.json or its rules. Empty: any.
    var languages: [String]
    var version: String?
    var summary: String?
    /// A page about the style, from meta.json.
    var homepage: URL?
    /// Rule files that the app leaves out, because their names are not
    /// valid names (see isValidName).
    var skippedFiles: [String] = []

    var id: String { name }

    private static let log = Logger(subsystem: "com.adaptiveconstant.diagramstudio", category: "Checkers") // Not localised: log

    /// Vale's own rules, which a style must not shadow, the folder of Vale's
    /// vocabularies, and the built-in style.
    static let reservedNames: Set<String> = ["vale", "config", BuiltInVale.styleName.lowercased()]

    /// Whether `name` can name a style folder or a rule file: ASCII letters,
    /// digits, `-` and `_`. The app writes these names into Vale's
    /// configuration, so they must not hold `=`, brackets or line breaks.
    static func isValidName(_ name: String) -> Bool {
        guard let first = name.unicodeScalars.first, CharacterSet.alphanumerics.contains(first), name.count <= 64 else { return false }
        return name.unicodeScalars.allSatisfy { $0.isASCII && (CharacterSet.alphanumerics.contains($0) || $0 == "-" || $0 == "_") }
    }

    /// The style in `folder`, or nil when it has no rules.
    static func read(_ folder: URL, isBuiltIn: Bool = false) -> ValeStyle? {
        let name = folder.lastPathComponent
        guard let files = try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.isRegularFileKey], options: [.skipsHiddenFiles]) else { return nil }
        let ruleFiles = files.filter { ["yml", "yaml"].contains($0.pathExtension.lowercased()) }
            .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
        let skipped = ruleFiles.filter { !isValidName($0.deletingPathExtension().lastPathComponent) }.map(\.lastPathComponent)
        for file in skipped {
            log.error("The rule file \(file, privacy: .public) of the style \(name, privacy: .public) is left out: a rule name has only letters, digits, - and _.") // Not localised: log
        }
        let rules = ruleFiles.filter { isValidName($0.deletingPathExtension().lastPathComponent) }
            .compactMap { ValeRuleFile.rule(at: $0, style: name) }
        let meta = ValeStyleMeta.read(folder.appendingPathComponent("meta.json"))
        // A style that New Style made has a meta.json and no rules yet.
        guard !rules.isEmpty || (!isBuiltIn && meta != nil) else { return nil }
        var languages = meta?.languages ?? []
        if isBuiltIn {
            // The built-in style lists the languages of its rules.
            languages = ValeLanguage.allCases.map(\.rawValue).filter { code in code != ValeLanguage.other.rawValue && rules.contains { $0.languages.contains(code) } }
        }
        return ValeStyle(name: name, folder: folder, isBuiltIn: isBuiltIn, rules: rules, languages: languages,
                         version: meta?.version, summary: meta?.description, homepage: meta?.homepage.flatMap(URL.init(string:)),
                         skippedFiles: skipped)
    }

    /// The styles in a styles folder, by name. Folders that are no style
    /// and those with reserved names are left out.
    static func styles(in folder: URL) -> [ValeStyle] {
        let keys: [URLResourceKey] = [.isDirectoryKey, .isSymbolicLinkKey]
        guard let urls = try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles]) else { return [] }
        return urls.filter { url in
            let values = try? url.resourceValues(forKeys: Set(keys))
            return values?.isDirectory == true && !reservedNames.contains(url.lastPathComponent.lowercased()) && isValidName(url.lastPathComponent)
        }
        .compactMap { read($0) }
        .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }
}

/// The optional meta.json of a style. Vale's packages have one with a few
/// of these keys; the others are for the Checks window.
struct ValeStyleMeta: Decodable, Equatable {
    var languages: [String]?
    var version: String?
    var description: String?
    var homepage: String?

    private enum CodingKeys: String, CodingKey { case languages, version, description, homepage, url, source }

    init(languages: [String]? = nil, version: String? = nil, description: String? = nil, homepage: String? = nil) {
        self.languages = languages
        self.version = version
        self.description = description
        self.homepage = homepage
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        languages = try? container.decodeIfPresent([String].self, forKey: .languages)
        version = try? container.decodeIfPresent(String.self, forKey: .version)
        description = try? container.decodeIfPresent(String.self, forKey: .description)
        homepage = (try? container.decodeIfPresent(String.self, forKey: .homepage))
            ?? (try? container.decodeIfPresent(String.self, forKey: .url))
            ?? (try? container.decodeIfPresent(String.self, forKey: .source))
        if let page = homepage, !(page.hasPrefix("https://") || page.hasPrefix("http://")) { homepage = nil }
    }

    static func read(_ url: URL) -> ValeStyleMeta? {
        guard let data = try? Data(contentsOf: url), data.count < 100_000 else { return nil }
        return try? JSONDecoder().decode(ValeStyleMeta.self, from: data)
    }
}

/// Reads the parts of a rule's YAML file that the Checks window shows. It
/// reads top-level `key: value` lines and the first entry of a list or
/// map, not all of YAML; Vale reads the whole file when it runs.
enum ValeRuleFile {
    /// The rule types of Vale.
    static let kinds: Set<String> = ["existence", "substitution", "occurrence", "repetition", "consistency", "conditional",
                                     "capitalization", "readability", "spelling", "sequence", "metric", "script"]

    static func rule(at url: URL, style: String) -> ValeRule? {
        guard let data = try? Data(contentsOf: url), data.count < 2_000_000, let text = String(data: data, encoding: .utf8) else { return nil }
        return parse(text, name: url.deletingPathExtension().lastPathComponent, style: style, file: url)
    }

    static func parse(_ text: String, name: String, style: String, file: URL) -> ValeRule? {
        var fields: [String: String] = [:]
        var firstEntries: [String: String] = [:]
        var header: [String] = []
        var inHeader = true
        var key: String?
        for raw in text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline) {
            let line = String(raw)
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("#") {
                if inHeader, line.hasPrefix("#") { header.append(String(trimmed.dropFirst()).trimmingCharacters(in: .whitespaces)) }
                continue
            }
            if trimmed.isEmpty || trimmed == "---" { continue }
            inHeader = false
            if line.first?.isWhitespace == false, line.first != "-" {
                guard let colon = line.firstIndex(of: ":") else { key = nil; continue }
                let name = String(line[..<colon]).trimmingCharacters(in: .whitespaces)
                fields[name] = scalar(String(line[line.index(after: colon)...]))
                key = name
            } else if let key, firstEntries[key] == nil {
                if trimmed.hasPrefix("- ") {
                    firstEntries[key] = scalar(String(trimmed.dropFirst(2)))
                } else if let colon = trimmed.firstIndex(of: ":") {
                    let from = scalar(String(trimmed[..<colon]))
                    let to = scalar(String(trimmed[trimmed.index(after: colon)...]))
                    firstEntries[key] = to.isEmpty ? from : "\(from) \u{2192} \(to)"
                }
            }
        }
        guard let kind = fields["extends"], !kind.isEmpty else { return nil }
        var summary: [String] = []
        var languages: [String] = []
        var example = ""
        var paragraph = true
        for line in header {
            if line.lowercased().hasPrefix("language:") {
                languages = line.dropFirst("language:".count).split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces).lowercased() }.filter { !$0.isEmpty }
            } else if line.lowercased().hasPrefix("example:") {
                example = unescape(String(line.dropFirst("example:".count)).trimmingCharacters(in: .whitespaces))
            } else if line.isEmpty {
                if !summary.isEmpty { paragraph = false }
            } else if paragraph {
                summary.append(line)
            }
        }
        if example.isEmpty {
            example = firstEntries["swap"] ?? firstEntries["tokens"] ?? ""
        }
        return ValeRule(style: style, name: name, kind: kind, message: fields["message"] ?? "", level: fields["level"].flatMap(ValeLevel.init(rawValue:)) ?? .warning,
                        link: fields["link"].flatMap { $0.hasPrefix("https://") || $0.hasPrefix("http://") ? URL(string: $0) : nil },
                        summary: summary.joined(separator: " "), languages: languages, example: example, file: file)
    }

    /// The value of a YAML scalar: without quotes and with its escapes, or
    /// without a comment at the end. A block scalar (`|` or `>`) is empty.
    static func scalar(_ value: String) -> String {
        let text = value.trimmingCharacters(in: .whitespaces)
        if text.hasPrefix("\""), text.count >= 2, let end = text.dropFirst().firstIndex(where: { $0 == "\"" }) ?? nil, end > text.startIndex {
            // The closing quote is the first one that no backslash escapes.
            var result = ""
            var escaped = false
            for character in text.dropFirst() {
                if escaped { result.append("\\"); result.append(character); escaped = false; continue }
                if character == "\\" { escaped = true; continue }
                if character == "\"" { break }
                result.append(character)
            }
            return unescape(result)
        }
        if text.hasPrefix("'"), text.count >= 2 {
            var result = ""
            var characters = Array(text.dropFirst())
            while !characters.isEmpty {
                let character = characters.removeFirst()
                if character == "'" {
                    if characters.first == "'" { characters.removeFirst(); result.append("'"); continue }
                    break
                }
                result.append(character)
            }
            return result
        }
        if text == "|" || text == ">" || text.hasPrefix("|-") || text.hasPrefix(">-") || text.hasPrefix("|+") || text.hasPrefix(">+") { return "" }
        if let comment = text.range(of: " #") { return String(text[..<comment.lowerBound]).trimmingCharacters(in: .whitespaces) }
        return text
    }

    /// Replaces the escapes `\uXXXX`, `\n`, `\t`, `\"` and `\\`.
    static func unescape(_ text: String) -> String {
        guard text.contains("\\") else { return text }
        var result = ""
        var characters = Substring(text)
        while let character = characters.popFirst() {
            guard character == "\\", let next = characters.first else { result.append(character); continue }
            switch next {
            case "u":
                let digits = characters.dropFirst().prefix(4)
                if digits.count == 4, let value = UInt32(digits, radix: 16), let scalar = Unicode.Scalar(value) {
                    result.unicodeScalars.append(scalar)
                    characters = characters.dropFirst(5)
                } else {
                    result.append(character)
                }
            case "n": result.append("\n"); characters = characters.dropFirst()
            case "t": result.append("\t"); characters = characters.dropFirst()
            case "\"", "\\", "'": result.append(next); characters = characters.dropFirst()
            default: result.append(character)
            }
        }
        return result
    }
}

/// The settings of the Checks window for Vale: which styles and rules are
/// on, and the levels and languages that the user chose. The app keeps
/// them in Checks.json next to the user's styles, so Export can take them.
struct ChecksSettings: Codable, Equatable {
    struct RuleSetting: Codable, Equatable {
        /// Off when false; nil keeps the rule on.
        var enabled: Bool?
        /// The level instead of the rule's own, or nil.
        var level: ValeLevel?

        var isDefault: Bool { enabled != false && level == nil }
    }

    var builtInStyleEnabled = true
    /// Whether the user's styles are on unless `disabledStyles` names them.
    /// When false, only the styles in `enabledStyles` are on, as in the
    /// profiles that come with the app.
    var newStylesEnabled = true
    /// The user's styles that are off. A style that is added is on.
    var disabledStyles: [String] = []
    /// The user's styles that are on when `newStylesEnabled` is false.
    var enabledStyles: [String] = []
    /// The rules that differ from their file, by `Style.Rule`.
    var rules: [String: RuleSetting] = [:]
    /// The languages of the user's styles, by name, instead of those of
    /// their meta.json. An empty list means all languages.
    var styleLanguages: [String: [String]] = [:]

    init() {}

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        builtInStyleEnabled = try container.decodeIfPresent(Bool.self, forKey: .builtInStyleEnabled) ?? true
        newStylesEnabled = try container.decodeIfPresent(Bool.self, forKey: .newStylesEnabled) ?? true
        disabledStyles = try container.decodeIfPresent([String].self, forKey: .disabledStyles) ?? []
        enabledStyles = try container.decodeIfPresent([String].self, forKey: .enabledStyles) ?? []
        rules = try container.decodeIfPresent([String: RuleSetting].self, forKey: .rules) ?? [:]
        styleLanguages = try container.decodeIfPresent([String: [String]].self, forKey: .styleLanguages) ?? [:]
    }

    func isEnabled(_ style: ValeStyle) -> Bool {
        if style.isBuiltIn { return builtInStyleEnabled }
        return newStylesEnabled ? !disabledStyles.contains(style.name) : enabledStyles.contains(style.name)
    }

    /// Turns a user's style on or off.
    mutating func setStyle(_ name: String, enabled on: Bool) {
        if newStylesEnabled {
            disabledStyles.removeAll { $0 == name }
            if !on { disabledStyles = (disabledStyles + [name]).sorted() }
        } else {
            enabledStyles.removeAll { $0 == name }
            if on { enabledStyles = (enabledStyles + [name]).sorted() }
        }
    }

    /// Forgets a user's style that is gone.
    mutating func forgetStyle(_ name: String) {
        disabledStyles.removeAll { $0 == name }
        enabledStyles.removeAll { $0 == name }
        styleLanguages[name] = nil
        rules = rules.filter { !$0.key.hasPrefix(name + ".") }
    }

    func isEnabled(_ rule: ValeRule) -> Bool { rules[rule.id]?.enabled != false }

    func level(of rule: ValeRule) -> ValeLevel { rules[rule.id]?.level ?? rule.level }

    /// The languages of a style: the built-in style's own, or the user's
    /// choice, or those of its meta.json. Empty: all languages.
    func languages(of style: ValeStyle) -> [String] {
        style.isBuiltIn ? style.languages : styleLanguages[style.name] ?? style.languages
    }

    mutating func setRule(_ rule: ValeRule, enabled: Bool? = nil, level: ValeLevel?? = nil) {
        var setting = rules[rule.id] ?? RuleSetting()
        if let enabled { setting.enabled = enabled ? nil : false }
        if let level { setting.level = level == rule.level ? nil : level }
        rules[rule.id] = setting.isDefault ? nil : setting
    }

    func encoded() -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return (try? encoder.encode(self)) ?? Data("{}".utf8)
    }
}

/// The configuration files that the app writes for Vale.
enum ValeConfiguration {
    /// The settings that every configuration of the app has. Vale leaves out
    /// code and code blocks by itself; `frontmatter` leaves out the values of
    /// YAML front matter, which Vale checks otherwise.
    static let ignoredScopes = "code, tt, frontmatter"

    /// The configuration for documents in `language`, or nil when no style
    /// applies. `stylesPaths` are the folders that hold the styles: the
    /// app's folder with the built-in style first, then the user's.
    /// A Vale vocabulary in the styles folder: `config/vocabularies/<name>`
    /// with `accept.txt` and `reject.txt`. See ValeVocabulary.
    struct Vocabulary: Equatable {
        var name: String
        /// Whether it rejects words, which Vale's own rule `Vale.Avoid` flags.
        var rejects: Bool
    }

    static func text(for language: ValeLanguage, styles: [ValeStyle], settings: ChecksSettings, stylesPaths: [String],
                     vocabulary: Vocabulary? = nil) -> String? {
        // A value with a line break, `=` or a bracket could add lines or
        // sections to the file. ValeStyle leaves such names out already;
        // this keeps them out of the file in any case.
        guard stylesPaths.allSatisfy(isSafe) else { return nil }
        let included = styles.filter { style in
            guard isSafe(style.name), settings.isEnabled(style) else { return false }
            let languages = settings.languages(of: style)
            if style.isBuiltIn { return style.rules.contains { $0.applies(to: language) && settings.isEnabled($0) } }
            return languages.isEmpty || languages.contains(language.rawValue)
        }
        guard !included.isEmpty else { return nil }
        let vocabulary = vocabulary.flatMap { ValeStyle.isValidName($0.name) ? $0 : nil }
        var lines = [
            "# Written by Diagram Studio from its Checks window, for text in \(language.rawValue).", // Not localised: file for Vale
            "# The app writes it again when the settings change.", // Not localised: file for Vale
        ]
        lines += stylesPaths.map { "StylesPath = \($0)" }
        lines += ["MinAlertLevel = suggestion"]
        // Accepted words become exceptions of the rules; rejected words are
        // flagged by Vale.Avoid. Vale's other rules stay off: its spelling
        // check knows English only.
        if let vocabulary { lines.append("Vocab = \(vocabulary.name)") }
        lines += ["IgnoredScopes = \(ignoredScopes)", "", "[*]",
                  "BasedOnStyles = " + ((vocabulary?.rejects == true ? ["Vale"] : []) + included.map(\.name)).joined(separator: ", ")] // Not localised: Vale configuration
        if vocabulary?.rejects == true {
            lines += ["Vale.Spelling = NO", "Vale.Terms = NO", "Vale.Repetition = NO"]
        }
        for style in included {
            for rule in style.rules where isSafe(rule.id) {
                // A rule with a `# Language:` comment runs on text in its languages only.
                if !rule.applies(to: language) || !settings.isEnabled(rule) {
                    lines.append("\(rule.id) = NO")
                } else if !settings.isEnabled(rule) {
                    lines.append("\(rule.id) = NO")
                } else if settings.level(of: rule) != rule.level {
                    lines.append("\(rule.id) = \(settings.level(of: rule).rawValue)")
                }
            }
        }
        return lines.joined(separator: "\n") + "\n"
    }

    /// Whether a value can go into the configuration as it is.
    static func isSafe(_ value: String) -> Bool {
        !value.isEmpty && !value.unicodeScalars.contains { "\n\r=[]".unicodeScalars.contains($0) || CharacterSet.newlines.contains($0) }
    }

    /// The name of the file for `language` in the app's Vale folder.
    static func fileName(for language: ValeLanguage) -> String {
        "vale-\(language.rawValue).ini" // Not localised: file name
    }

    /// Writes the text to `url` when it differs, so a run does not write.
    static func write(_ text: String, to url: URL) throws {
        if let current = try? String(contentsOf: url, encoding: .utf8), current == text { return }
        try text.write(to: url, atomically: true, encoding: .utf8)
    }
}

/// Finds the .vale.ini of a project, as Vale does: in the folder and each
/// folder above it, the files `.vale`, `_vale`, `vale.ini` and `.vale.ini`,
/// then `.config/vale.ini`.
enum ValeProjectConfiguration {
    static let names = [".vale", "_vale", "vale.ini", ".vale.ini", ".config/vale.ini"] // Not localised: file names

    static func find(from folder: URL) -> URL? {
        var folder = folder.standardizedFileURL
        while true {
            for name in names {
                let candidate = folder.appendingPathComponent(name)
                var isFolder: ObjCBool = false
                if FileManager.default.fileExists(atPath: candidate.path, isDirectory: &isFolder), !isFolder.boolValue { return candidate }
            }
            let parent = folder.deletingLastPathComponent()
            if parent.path == folder.path || folder.path == "/" { return nil }
            folder = parent
        }
    }
}

/// The command that runs Vale on a document: `sandbox-exec` with the
/// profile, then Vale with a configuration and JSON output (see
/// ValeOutput), the text on standard input as Markdown.
struct ValeInvocation: Equatable {
    static let sandbox = URL(fileURLWithPath: "/usr/bin/sandbox-exec")

    var executable: URL
    var arguments: [String]
    var environment: [String: String]
    var directory: URL
    var configuration: URL
    /// Whether the configuration is a project's .vale.ini rather than the app's.
    var isProject: Bool

    /// A project's configuration is read as Vale reads it on the command
    /// line, with the user's global configuration. The app's own leaves the
    /// global configuration and Vale's variables out, so the Checks window
    /// decides.
    init(program: URL, profile: URL, configuration: URL, isProject: Bool, directory: URL, environment: [String: String]) {
        let program = program.resolvingSymlinksInPath()
        executable = Self.sandbox
        arguments = ["-f", profile.path, "-D", "BINARY=\(program.path)", program.path,
                     "--config=\(configuration.path)", "--output=JSON", "--ext=.md", "--no-exit"]
        if !isProject { arguments.append("--no-global") }
        self.environment = isProject ? environment : environment.filter { !$0.key.hasPrefix("VALE_") }
        self.directory = directory
        self.configuration = configuration
        self.isProject = isProject
    }
}
