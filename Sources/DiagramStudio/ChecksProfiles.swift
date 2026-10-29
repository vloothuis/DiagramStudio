import DiagramStudioCore
import Foundation

/// A named set of styles and rule settings. The app comes with profiles
/// that use only what it bundles; these cannot change, but can be
/// duplicated. Users make their own. One profile is the app's default; a
/// document can pick another with `checks: <profile>` in its front matter.
/// A project's .vale.ini wins over both. See ChecksProfiles.resolve.
struct ChecksProfile: Codable, Equatable, Identifiable {
    /// ASCII letters, digits, `-` and `_`, so it can name a file.
    var id: String
    var name: String
    var settings: ChecksSettings

    var isBuiltIn: Bool { ChecksProfile.builtIn.contains { $0.id == id } }

    static let plainLanguageID = "plain-language"
    static let everythingOffID = "everything-off"
    /// The profile that holds the settings from before profiles, and that
    /// a new user starts with.
    static let myChecksID = "my-checks"

    /// The profiles that come with the app. They use the built-in style
    /// only; user styles are off in them.
    static var builtIn: [ChecksProfile] {
        var plain = ChecksSettings()
        plain.newStylesEnabled = false
        var off = plain
        off.builtInStyleEnabled = false
        return [ChecksProfile(id: plainLanguageID, name: String(localized: "Plain Language"), settings: plain),
                ChecksProfile(id: everythingOffID, name: String(localized: "Everything Off"), settings: off)]
    }

    static func myChecks(_ settings: ChecksSettings = ChecksSettings()) -> ChecksProfile {
        ChecksProfile(id: myChecksID, name: String(localized: "My Checks"), settings: settings)
    }

    /// Whether a name can name a profile: one line of 1 to 64 characters
    /// without control characters.
    static func isValidName(_ name: String) -> Bool {
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        return !trimmed.isEmpty && trimmed == name && name.count <= 64
            && !name.unicodeScalars.contains { CharacterSet.controlCharacters.contains($0) || CharacterSet.newlines.contains($0) }
    }

    /// Whether `text`, as in front matter, names this profile: its name in
    /// any case, or its id.
    func isNamed(_ text: String) -> Bool {
        let text = text.trimmingCharacters(in: .whitespaces)
        return text.caseInsensitiveCompare(name) == .orderedSame || text.caseInsensitiveCompare(id) == .orderedSame
    }
}

/// The contents of Checks.json: the user's profiles and the default. A file
/// from before profiles has the settings at the top level; they become the
/// profile My Checks.
struct ChecksFile: Codable, Equatable {
    var profiles: [ChecksProfile] = [ChecksProfile.myChecks()]
    var defaultProfile: String = ChecksProfile.myChecksID

    init() {}

    init(profiles: [ChecksProfile], defaultProfile: String) {
        self.profiles = profiles
        self.defaultProfile = defaultProfile
    }

    private enum CodingKeys: String, CodingKey { case profiles, defaultProfile }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        if let profiles = try container.decodeIfPresent([ChecksProfile].self, forKey: .profiles) {
            // Profiles with an id that is not safe, or that repeats one, are left out.
            var seen = Set(ChecksProfile.builtIn.map(\.id))
            self.profiles = profiles.filter { ValeStyle.isValidName($0.id) && ChecksProfile.isValidName($0.name) && seen.insert($0.id).inserted }
            defaultProfile = try container.decodeIfPresent(String.self, forKey: .defaultProfile) ?? ChecksProfile.myChecksID
        } else {
            // The settings from before profiles.
            profiles = [ChecksProfile.myChecks(try ChecksSettings(from: decoder))]
            defaultProfile = ChecksProfile.myChecksID
        }
    }

    /// The settings of an older Checks.json, or of an Export from before
    /// profiles, when the file has no profiles.
    static func legacySettings(_ data: Data) -> ChecksSettings? {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any], object["profiles"] == nil else { return nil }
        return try? JSONDecoder().decode(ChecksSettings.self, from: data)
    }

    func encoded() -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return (try? encoder.encode(self)) ?? Data("{}".utf8)
    }
}

/// Which configuration checks a document.
enum ChecksResolution: Equatable {
    /// A project's .vale.ini in the document's folder or above it.
    case project(URL)
    /// A profile, picked by the front matter or the app's default.
    case profile(ChecksProfile, fromFrontMatter: Bool)

    var profile: ChecksProfile? {
        if case .profile(let profile, _) = self { return profile }
        return nil
    }
}

enum ChecksProfiles {
    /// The front matter key that picks a profile.
    static let frontMatterKey = "checks"

    /// The value of `checks:` in a document's YAML front matter, or of
    /// `checks = "…"` in TOML front matter, without quotes.
    static func frontMatterProfile(in markdown: String) -> String? {
        guard let frontMatter = MarkdownFrontMatter(markdown) else { return nil }
        for line in frontMatter.content.components(separatedBy: .newlines) where line.hasPrefix(frontMatterKey) {
            var rest = line.dropFirst(frontMatterKey.count).drop { $0 == " " || $0 == "\t" }
            guard let separator = rest.first, separator == (frontMatter.kind == .yaml ? ":" : "=") else { continue }
            rest = rest.dropFirst()
            var value = ValeRuleFile.scalar(String(rest))
            if frontMatter.kind == .toml, let comment = value.range(of: " #") { value = String(value[..<comment.lowerBound]) }
            value = value.trimmingCharacters(in: .whitespaces)
            return value.isEmpty ? nil : value
        }
        return nil
    }

    /// The configuration of a document: a project's .vale.ini wins, then
    /// the profile that the front matter names, then the app's default.
    /// `unknown` is the front matter's name when no profile has it.
    static func resolve(folder: URL?, markdown: String, profiles: [ChecksProfile], defaultProfile: String,
                        findProject: (URL) -> URL? = ValeProjectConfiguration.find) -> (resolution: ChecksResolution, unknown: String?) {
        if let folder, let project = findProject(folder) { return (.project(project), nil) }
        let fallback = profiles.first { $0.id == defaultProfile } ?? profiles.first ?? ChecksProfile.builtIn[0]
        guard let name = frontMatterProfile(in: markdown) else { return (.profile(fallback, fromFrontMatter: false), nil) }
        if let named = profiles.first(where: { $0.isNamed(name) }) { return (.profile(named, fromFrontMatter: true), nil) }
        return (.profile(fallback, fromFrontMatter: false), name)
    }
}

// MARK: Vocabulary

/// A Vale vocabulary: `accept.txt` and `reject.txt` in
/// `<StylesPath>/config/vocabularies/<name>`. Each line is a regular
/// expression; the app writes words with their special characters escaped.
/// Accepted words become exceptions of the rules, and rejected words are
/// flagged. The app has its own vocabulary in the user's styles folder, and
/// writes into a project's vocabulary only after asking.
struct ValeVocabulary: Equatable {
    enum List: String {
        case accept, reject

        var fileName: String { rawValue + ".txt" } // Not localised: file name
    }

    enum Failure: LocalizedError, Equatable {
        case invalidWord
        case notWritable(String)

        var errorDescription: String? {
            switch self {
            case .invalidWord: String(localized: "Only a word or a short phrase on one line can be added.")
            case .notWritable(let path): String(localized: "The vocabulary at \(path) cannot be written.")
            }
        }
    }

    /// The name of the app's own vocabulary.
    static let appName = "DiagramStudio"

    var folder: URL

    /// The vocabulary folder for `name` in a styles folder.
    static func folder(stylesFolder: URL, name: String) -> URL {
        stylesFolder.appendingPathComponent("config/vocabularies", isDirectory: true).appendingPathComponent(name, isDirectory: true) // Not localised: path
    }

    static func isValidWord(_ word: String) -> Bool {
        !word.isEmpty && word.count <= 100 && word.trimmingCharacters(in: .whitespaces) == word
            && !word.unicodeScalars.contains { CharacterSet.controlCharacters.contains($0) || CharacterSet.newlines.contains($0) }
    }

    /// The entries of a list.
    func entries(_ list: List) -> [String] {
        guard let text = try? String(contentsOf: folder.appendingPathComponent(list.fileName), encoding: .utf8) else { return [] }
        return text.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty && !$0.hasPrefix("#") }
    }

    /// Adds a word to a list and takes it out of the other one.
    func add(_ word: String, to list: List) throws {
        guard Self.isValidWord(word) else { throw Failure.invalidWord }
        let entry = ValeRuleDraft.escapePattern(word)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let other: List = list == .accept ? .reject : .accept
        let others = entries(other)
        if others.contains(entry) { try write(others.filter { $0 != entry }, to: other) }
        let current = entries(list)
        if !current.contains(entry) { try write(current + [entry], to: list) }
    }

    private func write(_ entries: [String], to list: List) throws {
        let url = folder.appendingPathComponent(list.fileName)
        // Keep comment lines and the order of the file.
        var lines = ((try? String(contentsOf: url, encoding: .utf8)) ?? "").split(whereSeparator: \.isNewline).map(String.init)
        lines = lines.filter { $0.trimmingCharacters(in: .whitespaces).hasPrefix("#") }
        do {
            try ((lines + entries).joined(separator: "\n") + "\n").write(to: url, atomically: true, encoding: .utf8)
        } catch {
            throw Failure.notWritable(url.path)
        }
    }

    /// The vocabulary of a project's configuration: the first name of its
    /// `Vocab`, under its first `StylesPath`, relative to the file. Nil when
    /// the configuration has none, or names one outside its styles folder.
    static func project(configuration: URL) -> ValeVocabulary? {
        guard let text = try? String(contentsOf: configuration, encoding: .utf8) else { return nil }
        var stylesPath: String?
        var vocab: String?
        for raw in text.split(whereSeparator: \.isNewline) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("[") { break }
            guard let equals = line.firstIndex(of: "=") else { continue }
            let key = line[..<equals].trimmingCharacters(in: .whitespaces)
            let value = line[line.index(after: equals)...].trimmingCharacters(in: .whitespaces)
            if key == "StylesPath", stylesPath == nil { stylesPath = value }
            if key == "Vocab", vocab == nil { vocab = value.split(separator: ",").first.map { $0.trimmingCharacters(in: .whitespaces) } }
        }
        guard let stylesPath, !stylesPath.isEmpty, let vocab, ValeStyle.isValidName(vocab) else { return nil }
        let base = configuration.deletingLastPathComponent()
        let styles = stylesPath.hasPrefix("/") ? URL(fileURLWithPath: stylesPath) : base.appendingPathComponent(stylesPath)
        return ValeVocabulary(folder: folder(stylesFolder: styles.standardizedFileURL, name: vocab))
    }

    /// Whether the app can write the lists: the folder, or the nearest
    /// folder above it that exists, is writable.
    var isWritable: Bool {
        var url = folder
        let manager = FileManager.default
        while !manager.fileExists(atPath: url.path) {
            let parent = url.deletingLastPathComponent()
            if parent.path == url.path { return false }
            url = parent
        }
        return manager.isWritableFile(atPath: url.path)
    }
}

// MARK: Ignored findings

/// A finding that the user ignored: its rule, the text it matched and the
/// line it is on. A change to the line brings the finding back, because
/// the text it was about has changed.
struct IgnoredFinding: Codable, Hashable {
    var rule: String
    var match: String
    var context: String

    /// The key of a finding in the text that the checker read.
    init(rule: String, finding: CheckerFinding, text: String) {
        self.rule = rule
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
        let line = finding.line - 1 < lines.count ? String(lines[finding.line - 1]) : ""
        let characters = Array(line)
        if let match = finding.match {
            self.match = match
        } else {
            let start = min(characters.count, max(0, finding.column - 1))
            let end = finding.endLine == nil || finding.endLine == finding.line ? min(characters.count, max(start, finding.endColumn ?? finding.column)) : characters.count
            self.match = String(characters[start..<end])
        }
        context = String(line.trimmingCharacters(in: .whitespaces).prefix(300))
    }

    init(rule: String, match: String, context: String) {
        self.rule = rule
        self.match = match
        self.context = context
    }
}

/// Ignore in This Document: the ignored findings of a file, kept in an
/// extended attribute of the file. The Markdown does not change, and the
/// list goes with the file when Finder copies or moves it; git and most
/// cloud services leave extended attributes out. The app writes it again
/// after each save, because some ways of saving drop it.
enum FindingIgnoreStore {
    static let attribute = "com.adaptiveconstant.diagramstudio.ignored-findings" // Not localised: attribute name
    /// At most this many findings are kept, so the attribute stays small. The
    /// list is sorted by rule, so past the limit the first ones in that order go.
    static let limit = 500

    static func read(_ url: URL) -> Set<IgnoredFinding> {
        let size = getxattr(url.path, attribute, nil, 0, 0, 0)
        guard size > 0, size < 1_000_000 else { return [] }
        var data = Data(count: size)
        let read = data.withUnsafeMutableBytes { getxattr(url.path, attribute, $0.baseAddress, size, 0, 0) }
        guard read == size, let list = try? JSONDecoder().decode([IgnoredFinding].self, from: data) else { return [] }
        return Set(list)
    }

    static func write(_ findings: Set<IgnoredFinding>, to url: URL) throws {
        if findings.isEmpty {
            if removexattr(url.path, attribute, 0) != 0, errno != ENOATTR { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
            return
        }
        let list = findings.sorted { ($0.rule, $0.match, $0.context) < ($1.rule, $1.match, $1.context) }.suffix(limit)
        let data = try JSONEncoder().encode(Array(list))
        let result = data.withUnsafeBytes { setxattr(url.path, attribute, $0.baseAddress, data.count, 0, 0) }
        if result != 0 { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
    }
}
