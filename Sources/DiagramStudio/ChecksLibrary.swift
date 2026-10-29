import AppKit
import DiagramStudioCore
import Foundation
import os

/// A checker that runs on documents: Vale with its styles, or a checker
/// script from the Checkers folder.
enum Checker: Hashable {
    case vale
    case script(TextScript)

    /// The name that the editor's findings and the settings use.
    var id: String {
        switch self {
        case .vale: "vale" // Not localised: identifier
        case .script(let script): script.checkerID
        }
    }

    var title: String {
        switch self {
        case .vale: "Vale" // Not localised: name of a program
        case .script(let script): script.title
        }
    }
}

/// The settings of the Checks window and the files behind them: whether
/// documents are checked, the profiles, the built-in style and the user's
/// Vale styles, the app's vocabulary, and the configuration files that the
/// app writes for Vale. The scripts stay in ScriptLibrary. The folder is
/// Application Support/<bundle identifier>/Vale, so the debug build has its
/// own:
///
/// - `Styles/` has the user's styles, one folder each, and the app's
///   vocabulary in `Styles/config/vocabularies/DiagramStudio`
/// - `Checks.json` has the user's profiles and the default profile
/// - `Configurations/vale-<profile>-<language>.ini` are the configurations,
///   which the app writes again when the settings change
/// - `Packages.json` has the styles that Get Styles installed, with their
///   source and version
@MainActor
final class ChecksLibrary: ObservableObject {
    static let shared = ChecksLibrary(root: ChecksLibrary.defaultRoot, defaults: .standard, isShared: true)

    /// Scripts > Check Document: whether checkers run at all.
    static let checkDocumentKey = "checkDocument"
    private static let log = Logger(subsystem: "com.adaptiveconstant.diagramstudio", category: "Checkers") // Not localised: log
    /// Set once the old settings of Scripts > Checkers have been moved over.
    static let migratedKey = "checksMigrated"

    let root: URL?
    /// Moves a file or folder to the Trash. Tests move it elsewhere.
    var trash: (URL) throws -> Void = { try FileManager.default.trashItem(at: $0, resultingItemURL: nil) }
    private let defaults: UserDefaults
    private let isShared: Bool

    /// The user's profiles and the default.
    @Published private(set) var file = ChecksFile()
    /// The profile that the Checks window shows and changes.
    @Published var editedProfileID: String
    @Published private(set) var builtInStyle: ValeStyle?
    @Published private(set) var userStyles: [ValeStyle] = []
    @Published private(set) var checkDocument: Bool
    /// The styles that Get Styles installed, with their source.
    @Published private(set) var packages: [InstalledPackage] = []

    /// Only the shared library tells the open documents about changes;
    /// tests make their own, with a folder and defaults of their own.
    init(root: URL?, defaults: UserDefaults, isShared: Bool = false) {
        self.root = root
        self.isShared = isShared
        self.defaults = defaults
        checkDocument = defaults.bool(forKey: Self.checkDocumentKey)
        builtInStyle = BuiltInVale.styleFolder.flatMap { ValeStyle.read($0, isBuiltIn: true) }
        file = Self.readFile(root.map { $0.appendingPathComponent("Checks.json") })
        editedProfileID = ChecksProfile.myChecksID
        if !defaults.bool(forKey: Self.migratedKey) {
            if let index = file.profiles.firstIndex(where: { $0.id == ChecksProfile.myChecksID }) {
                file.profiles[index].settings = Self.migrate(file.profiles[index].settings, defaults: defaults)
            } else {
                defaults.set(true, forKey: Self.migratedKey)
            }
            checkDocument = defaults.bool(forKey: Self.checkDocumentKey)
            saveFile()
        }
        editedProfileID = defaultProfile.id
        packages = Self.readPackages(root.map { $0.appendingPathComponent("Packages.json") }) // Not localised: file name
        reload()
    }

    nonisolated static var defaultRoot: URL? {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first.map {
            $0.appendingPathComponent(Bundle.main.bundleIdentifier ?? "DiagramStudio", isDirectory: true)
                .appendingPathComponent("Vale", isDirectory: true) // Not localised: folder name
        }
    }

    var stylesFolder: URL? { root?.appendingPathComponent("Styles", isDirectory: true) } // Not localised: folder name
    private var settingsFile: URL? { root?.appendingPathComponent("Checks.json") } // Not localised: file name
    private var packagesFile: URL? { root?.appendingPathComponent("Packages.json") } // Not localised: file name

    /// The built-in style, then the user's.
    var allStyles: [ValeStyle] { (builtInStyle.map { [$0] } ?? []) + userStyles }

    /// The profiles that come with the app, then the user's.
    var profiles: [ChecksProfile] { ChecksProfile.builtIn + file.profiles }

    func profile(_ id: String) -> ChecksProfile? { profiles.first { $0.id == id } }

    /// The profile that documents use unless their front matter names one.
    var defaultProfile: ChecksProfile { profile(file.defaultProfile) ?? file.profiles.first ?? ChecksProfile.builtIn[0] }

    var editedProfile: ChecksProfile { profile(editedProfileID) ?? defaultProfile }

    /// The settings of the profile that the Checks window shows.
    var settings: ChecksSettings { editedProfile.settings }

    /// Whether the Checks window can change the profile it shows.
    var canEdit: Bool { !editedProfile.isBuiltIn }

    /// The checkers that run on documents, Vale first, or none when Check
    /// Document is off. Vale runs when the app has it.
    var enabledCheckers: [Checker] {
        guard checkDocument else { return [] }
        let vale: [Checker] = BuiltInVale.bundledProgram != nil ? [.vale] : []
        return vale + ScriptLibrary.shared.enabledCheckers.map(Checker.script)
    }

    /// Reads the user's styles again. A package whose style is gone, such
    /// as after the user moved its folder to the Trash in Finder, is
    /// forgotten.
    func reload() {
        let styles = stylesFolder.map(ValeStyle.styles(in:)) ?? []
        if styles != userStyles { userStyles = styles }
        let kept = packages.filter { package in styles.contains { $0.name == package.style } }
        if kept != packages { setPackages(kept) }
    }

    // MARK: Changes

    func setCheckDocument(_ on: Bool) {
        guard on != checkDocument else { return }
        checkDocument = on
        defaults.set(on, forKey: Self.checkDocumentKey)
        notify()
    }

    func setEnabled(_ style: ValeStyle, _ on: Bool) {
        change { settings in
            if style.isBuiltIn { settings.builtInStyleEnabled = on } else { settings.setStyle(style.name, enabled: on) }
        }
    }

    func setEnabled(_ rule: ValeRule, _ on: Bool) {
        change { $0.setRule(rule, enabled: on) }
    }

    func setLevel(_ level: ValeLevel, of rule: ValeRule) {
        change { $0.setRule(rule, level: .some(level)) }
    }

    /// The languages of a user's style; empty for all languages.
    func setLanguages(_ languages: [String], of style: ValeStyle) {
        change { settings in
            settings.styleLanguages[style.name] = languages == style.languages ? nil : languages
        }
    }

    /// Turn Off Rule in the findings panel: turns a rule off in a profile
    /// that can change. Returns false for a profile that comes with the app.
    @discardableResult
    func turnOff(rule id: String, in profileID: String) -> Bool {
        guard let index = file.profiles.firstIndex(where: { $0.id == profileID }) else { return false }
        var setting = file.profiles[index].settings.rules[id] ?? ChecksSettings.RuleSetting()
        setting.enabled = false
        changeFile { $0.profiles[index].settings.rules[id] = setting }
        return true
    }

    /// Changes the settings of the profile that the Checks window shows,
    /// unless it comes with the app.
    private func change(_ update: (inout ChecksSettings) -> Void) {
        guard let index = file.profiles.firstIndex(where: { $0.id == editedProfileID }) else { return }
        var settings = file.profiles[index].settings
        update(&settings)
        guard settings != file.profiles[index].settings else { return }
        changeFile { $0.profiles[index].settings = settings }
    }

    private func changeFile(_ update: (inout ChecksFile) -> Void) {
        var copy = file
        update(&copy)
        guard copy != file else { return }
        file = copy
        saveFile()
        notify()
    }

    private func notify() {
        if isShared { CheckerSession.checkersChanged() }
    }

    private func saveFile() {
        guard let root, let settingsFile else { return }
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try? file.encoded().write(to: settingsFile, options: .atomic)
    }

    private static func readFile(_ url: URL?) -> ChecksFile {
        guard let url, let data = try? Data(contentsOf: url), var file = try? JSONDecoder().decode(ChecksFile.self, from: data) else { return ChecksFile() }
        if file.profiles.isEmpty, !ChecksProfile.builtIn.contains(where: { $0.id == file.defaultProfile }) { file = ChecksFile() }
        return file
    }

    // MARK: Profiles

    enum ProfileFailure: LocalizedError, Equatable {
        case invalidName
        case nameTaken(String)

        var errorDescription: String? {
            switch self {
            case .invalidName: String(localized: "A profile name is one line of at most 64 characters, without spaces at the start or end.")
            case .nameTaken(let name): String(localized: "A profile named “\(name)” already exists.")
            }
        }
    }

    /// A name for a new profile that no profile has, such as "Profile 2".
    func unusedProfileName(_ base: String) -> String {
        var name = base
        var number = 1
        while profiles.contains(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame }) {
            number += 1
            name = "\(base) \(number)"
        }
        return name
    }

    private func checkName(_ name: String, except id: String? = nil) throws {
        guard ChecksProfile.isValidName(name) else { throw ProfileFailure.invalidName }
        if profiles.contains(where: { $0.id != id && $0.name.caseInsensitiveCompare(name) == .orderedSame }) { throw ProfileFailure.nameTaken(name) }
    }

    /// A new profile with the settings of `source`, or with all styles on.
    @discardableResult
    func newProfile(named name: String, from source: ChecksProfile? = nil) throws -> ChecksProfile {
        try checkName(name)
        var settings = source?.settings ?? ChecksSettings()
        if source?.isBuiltIn == true {
            // A copy of a profile that comes with the app keeps the user's styles off, as named, so they can be turned on.
            settings.enabledStyles = []
        }
        let profile = ChecksProfile(id: "p-" + UUID().uuidString.prefix(8).lowercased(), name: name, settings: settings)
        changeFile { $0.profiles.append(profile) }
        editedProfileID = profile.id
        return profile
    }

    func duplicate(_ profile: ChecksProfile) throws -> ChecksProfile {
        try newProfile(named: unusedProfileName(String(localized: "\(profile.name) Copy")), from: profile)
    }

    func rename(_ profile: ChecksProfile, to name: String) throws {
        guard let index = file.profiles.firstIndex(where: { $0.id == profile.id }) else { return }
        try checkName(name, except: profile.id)
        changeFile { $0.profiles[index].name = name }
    }

    /// Deletes a user's profile. The default moves to the first other one.
    func delete(_ profile: ChecksProfile) {
        guard !profile.isBuiltIn else { return }
        changeFile { file in
            file.profiles.removeAll { $0.id == profile.id }
            if file.defaultProfile == profile.id { file.defaultProfile = file.profiles.first?.id ?? ChecksProfile.plainLanguageID }
        }
        if editedProfileID == profile.id { editedProfileID = defaultProfile.id }
    }

    func setDefault(_ profile: ChecksProfile) {
        changeFile { $0.defaultProfile = profile.id }
    }

    // MARK: Configuration

    /// The app's vocabulary.
    var vocabulary: ValeVocabulary? {
        stylesFolder.map { ValeVocabulary(folder: ValeVocabulary.folder(stylesFolder: $0, name: ValeVocabulary.appName)) }
    }

    /// The vocabulary for the configuration, when it has words.
    private var vocabularyUse: ValeConfiguration.Vocabulary? {
        guard let vocabulary else { return nil }
        let rejects = !vocabulary.entries(.reject).isEmpty
        guard rejects || !vocabulary.entries(.accept).isEmpty else { return nil }
        return ValeConfiguration.Vocabulary(name: ValeVocabulary.appName, rejects: rejects)
    }

    /// The app's Vale configuration for a profile and a language, written
    /// when it changed, or nil when no style applies. Without a profile:
    /// the default.
    func configuration(for language: ValeLanguage, profile: ChecksProfile? = nil) -> URL? {
        guard let root else { return nil }
        reload()
        let profile = profile ?? defaultProfile
        let paths = [BuiltInVale.stylesFolder, stylesFolder].compactMap { $0?.path }
        guard ValeStyle.isValidName(profile.id),
              let text = ValeConfiguration.text(for: language, styles: allStyles, settings: profile.settings, stylesPaths: paths, vocabulary: vocabularyUse) else { return nil }
        let folder = root.appendingPathComponent("Configurations", isDirectory: true) // Not localised: folder name
        let url = folder.appendingPathComponent("vale-\(profile.id)-\(language.rawValue).ini") // Not localised: file name
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            if let stylesFolder { try FileManager.default.createDirectory(at: stylesFolder, withIntermediateDirectories: true) }
            try ValeConfiguration.write(text, to: url)
        } catch {
            return nil
        }
        return url
    }

    /// Adds a word to the app's vocabulary, and checks the documents again.
    func addToVocabulary(_ word: String, list: ValeVocabulary.List) throws {
        guard let vocabulary else { throw CocoaError(.fileNoSuchFile) }
        try vocabulary.add(word, to: list)
        notify()
    }

    // MARK: Styles and rules

    enum RuleFailure: LocalizedError, Equatable {
        case invalidStyleName
        case styleExists(String)
        case ruleExists(String)
        case invalidRule

        var errorDescription: String? {
            switch self {
            case .invalidStyleName: String(localized: "A style name has only letters, digits, “-” and “_”, and cannot be DiagramStudio, Vale or config.")
            case .styleExists(let name): String(localized: "A style named “\(name)” already exists.")
            case .ruleExists(let name): String(localized: "The style already has a rule named “\(name)”.")
            case .invalidRule: String(localized: "The rule is not complete.")
            }
        }
    }

    /// New Style: an empty style folder with a meta.json, on in the
    /// profile that the Checks window shows.
    @discardableResult
    func newStyle(named name: String) throws -> URL {
        guard let stylesFolder else { throw CocoaError(.fileNoSuchFile) }
        guard ValeStyle.isValidName(name), !ValeStyle.reservedNames.contains(name.lowercased()) else { throw RuleFailure.invalidStyleName }
        let folder = stylesFolder.appendingPathComponent(name, isDirectory: true)
        let exists = (try? FileManager.default.contentsOfDirectory(atPath: stylesFolder.path))?.contains { $0.caseInsensitiveCompare(name) == .orderedSame } ?? false
        guard !exists else { throw RuleFailure.styleExists(name) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let meta = ["description": String(localized: "Rules made in the Checks window."), "version": "1.0"]
        try JSONSerialization.data(withJSONObject: meta, options: [.prettyPrinted, .sortedKeys]).write(to: folder.appendingPathComponent("meta.json"))
        reload()
        change { $0.setStyle(name, enabled: true) }
        return folder
    }

    /// Writes a rule from the form into a user's style. `replacing` is the
    /// name of the rule that is edited, which a new name renames.
    @discardableResult
    func saveRule(_ draft: ValeRuleDraft, in style: ValeStyle, replacing oldName: String? = nil) throws -> URL {
        guard !style.isBuiltIn else { throw CocoaError(.fileWriteNoPermission) }
        guard draft.problems.isEmpty else { throw RuleFailure.invalidRule }
        let url = style.folder.appendingPathComponent(draft.name + ".yml")
        let isSameRule = oldName.map { $0.caseInsensitiveCompare(draft.name) == .orderedSame } ?? false
        let taken = style.rules.contains { $0.name.caseInsensitiveCompare(draft.name) == .orderedSame } || FileManager.default.fileExists(atPath: url.path)
        guard isSameRule || !taken else { throw RuleFailure.ruleExists(draft.name) }
        try Data(draft.yaml.utf8).write(to: url, options: .atomic)
        if let oldName, oldName != draft.name, let old = style.rules.first(where: { $0.name == oldName }) {
            if old.file.standardizedFileURL != url.standardizedFileURL { try? FileManager.default.removeItem(at: old.file) }
            // The settings of the rule go with its new name.
            changeFile { file in
                for index in file.profiles.indices {
                    if let setting = file.profiles[index].settings.rules.removeValue(forKey: old.id) {
                        file.profiles[index].settings.rules["\(style.name).\(draft.name)"] = setting
                    }
                }
            }
        }
        reload()
        notify()
        return url
    }

    /// Moves a user's rule to the Trash.
    func deleteRule(_ rule: ValeRule) throws {
        guard userStyles.contains(where: { $0.name == rule.style }) else { return }
        try trash(rule.file)
        changeFile { file in
            for index in file.profiles.indices { file.profiles[index].settings.rules[rule.id] = nil }
        }
        reload()
        notify()
    }

    /// Copies a rule, such as a built-in one, into a user's style, with a
    /// name that the style does not have yet. Returns the copy's name.
    @discardableResult
    func duplicate(_ rule: ValeRule, into style: ValeStyle) throws -> String {
        guard !style.isBuiltIn else { throw CocoaError(.fileWriteNoPermission) }
        var name = rule.name
        var number = 1
        while FileManager.default.fileExists(atPath: style.folder.appendingPathComponent(name + ".yml").path) {
            number += 1
            name = "\(rule.name)\(number)"
        }
        try FileManager.default.copyItem(at: rule.file, to: style.folder.appendingPathComponent(name + ".yml"))
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: style.folder.appendingPathComponent(name + ".yml").path)
        reload()
        notify()
        return name
    }

    // MARK: Import, Export, New Script

    /// Imports the styles in a folder or zip, after `confirm` agreed to
    /// replace styles of the same name. The profiles of an Export replace
    /// the user's profiles of the same name, or are added; the default
    /// profile stays. The settings of an Export from before profiles go
    /// into the profile that the Checks window shows, for the imported
    /// styles and the built-in style. Returns the names of the styles.
    @discardableResult
    func importStyles(from url: URL, confirm: ([String]) -> Bool = { _ in true }) throws -> [String] {
        guard let stylesFolder else { throw CocoaError(.fileNoSuchFile) }
        let result = try ValeStyleImport.read(url)
        guard try writeStyles(result.styles, in: stylesFolder, confirm: confirm) else { return [] }
        // An imported style is no longer the package of the same name.
        let names = Set(result.styles.map(\.name))
        setPackages(packages.filter { !names.contains($0.style) })
        change { settings in
            for name in names { settings.setStyle(name, enabled: true) }
            guard let imported = result.settings else { return }
            settings.builtInStyleEnabled = imported.builtInStyleEnabled
            for name in imported.disabledStyles where names.contains(name) { settings.setStyle(name, enabled: false) }
            for (id, rule) in imported.rules where names.contains(String(id.split(separator: ".").first ?? "")) || id.hasPrefix(BuiltInVale.styleName + ".") {
                settings.rules[id] = rule
            }
            for (name, languages) in imported.styleLanguages where names.contains(name) { settings.styleLanguages[name] = languages }
        }
        if let profiles = result.profiles { importProfiles(profiles) }
        notify()
        return result.styles.map(\.name)
    }

    /// Writes styles to the styles folder after `confirm` agreed to replace
    /// styles of the same name. Returns false when it did not agree.
    private func writeStyles(_ styles: [ValeStyleImport.Style], in stylesFolder: URL, confirm: ([String]) -> Bool) throws -> Bool {
        let existing = styles.map(\.name).filter { name in userStyles.contains { $0.name == name } }
        guard existing.isEmpty || confirm(existing) else { return false }
        for style in styles {
            try ValeStyleImport.install(style, in: stylesFolder)
            for file in style.skippedFiles {
                Self.log.error("Import left out the rule file \(file, privacy: .public) of the style \(style.name, privacy: .public): a rule name has only letters, digits, - and _.") // Not localised: log
            }
        }
        reload()
        return true
    }

    /// Get Styles: installs the styles of a checked download as Import does,
    /// turns new ones on in the profile that the Checks window shows, and
    /// records the package of each. An update keeps the style's settings.
    @discardableResult
    func installStyles(_ styles: [ValeStyleImport.Style], confirm: ([String]) -> Bool = { _ in true },
                       record: (String) -> InstalledPackage) throws -> [String] {
        guard let stylesFolder else { throw CocoaError(.fileNoSuchFile) }
        let wasInstalled = Set(styles.map(\.name).filter { name in userStyles.contains { $0.name == name } })
        guard try writeStyles(styles, in: stylesFolder, confirm: confirm) else { return [] }
        let names = styles.map(\.name)
        setPackages(packages.filter { !names.contains($0.style) } + names.map(record))
        change { settings in
            for name in names where !wasInstalled.contains(name) { settings.setStyle(name, enabled: true) }
        }
        notify()
        return names
    }

    private func setPackages(_ list: [InstalledPackage]) {
        packages = list.sorted { $0.style.localizedStandardCompare($1.style) == .orderedAscending }
        guard let root, let packagesFile else { return }
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        try? encoder.encode(packages).write(to: packagesFile, options: .atomic)
    }

    private static func readPackages(_ url: URL?) -> [InstalledPackage] {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let url, let data = try? Data(contentsOf: url), let list = try? decoder.decode([InstalledPackage].self, from: data) else { return [] }
        return list.filter { ValeStyle.isValidName($0.style) }
    }

    /// Adds the profiles of an Export, by name.
    private func importProfiles(_ imported: [ChecksProfile]) {
        changeFile { file in
            for profile in imported where ChecksProfile.isValidName(profile.name) {
                if let index = file.profiles.firstIndex(where: { $0.name.caseInsensitiveCompare(profile.name) == .orderedSame }) {
                    file.profiles[index].settings = profile.settings
                } else if !ChecksProfile.builtIn.contains(where: { $0.name.caseInsensitiveCompare(profile.name) == .orderedSame }) {
                    let id = ValeStyle.isValidName(profile.id) && !file.profiles.contains(where: { $0.id == profile.id }) && profile.id != ChecksProfile.plainLanguageID
                        && profile.id != ChecksProfile.everythingOffID ? profile.id : "p-" + UUID().uuidString.prefix(8).lowercased()
                    file.profiles.append(ChecksProfile(id: id, name: profile.name, settings: profile.settings))
                }
            }
        }
    }

    /// The zip of Export.
    func exportArchive() throws -> Data {
        reload()
        return try ChecksExport.archive(styles: allStyles, file: file, vocabulary: vocabulary)
    }

    /// Moves a user's style to the Trash.
    func remove(_ style: ValeStyle) throws {
        guard !style.isBuiltIn else { return }
        try trash(style.folder)
        reload()
        setPackages(packages.filter { $0.style != style.name })
        changeFile { file in
            for index in file.profiles.indices { file.profiles[index].settings.forgetStyle(style.name) }
        }
    }

    /// New Script: copies the template to the Checkers folder as a new
    /// executable file, turns it on and returns it.
    func newScript() throws -> URL {
        guard let template = BuiltInScripts.checkerTemplate, let folder = ScriptLibrary.checkersFolder else { throw CocoaError(.fileNoSuchFile) }
        let target = try Self.copyTemplate(template, to: folder)
        ScriptLibrary.shared.reload()
        if let script = ScriptLibrary.shared.allCheckers.first(where: { $0.url.standardizedFileURL == target.standardizedFileURL }) {
            ScriptLibrary.shared.setEnabled(script, true)
        }
        return target
    }

    /// Copies the template as "New Checker.zsh", or "New Checker 2.zsh" and
    /// so on when the name is taken.
    nonisolated static func copyTemplate(_ template: URL, to folder: URL) throws -> URL {
        let manager = FileManager.default
        try manager.createDirectory(at: folder, withIntermediateDirectories: true)
        let base = String(localized: "New Checker")
        var number = 1
        var target = folder.appendingPathComponent("\(base).zsh")
        while manager.fileExists(atPath: target.path) {
            number += 1
            target = folder.appendingPathComponent("\(base) \(number).zsh")
        }
        try manager.copyItem(at: template, to: target)
        try manager.setAttributes([.posixPermissions: 0o755], ofItemAtPath: target.path)
        return target
    }

    // MARK: Migration

    /// The rules of the built-in style for each of the old built-in checkers.
    static let ruleFamilies: [String: [String]] = [
        "Long Sentences": ["LongSentences", "LangeZinnen"], // Not localised: old setting ids
        "Passive Voice": ["PassiveVoice", "LijdendeVorm"], // Not localised: old setting ids
        "Em Dashes": ["EmDashes", "LangStreepje"], // Not localised: old setting ids
        "Abbreviations": ["Abbreviations", "Afkortingen"], // Not localised: old setting ids
        "Difficult Words": ["DifficultWords", "MoeilijkeWoorden"], // Not localised: old setting ids
    ]

    /// Moves the settings of Scripts > Checkers, before the Checks window,
    /// to the new settings. Check Document is on when any checker was on.
    /// The built-in style is on when any of the old built-in checkers was
    /// on, without the rules of those that were off; with only scripts on,
    /// it is off, so no new findings appear. Scripts keep their setting.
    static func migrate(_ settings: ChecksSettings, defaults: UserDefaults) -> ChecksSettings {
        var settings = settings
        defer { defaults.set(true, forKey: migratedKey) }
        let old = CheckerSettings.enabled(in: defaults)
        guard !old.isEmpty else { return settings }
        let builtIn = Set(old.filter { $0.hasPrefix("built-in:") }.map { String($0.dropFirst("built-in:".count)) })
        let scripts = old.filter { !$0.hasPrefix("built-in:") }
        defaults.set(true, forKey: checkDocumentKey)
        settings.builtInStyleEnabled = !builtIn.isEmpty
        if !builtIn.isEmpty {
            for (title, rules) in ruleFamilies where !builtIn.contains(title) {
                for rule in rules { settings.rules["\(BuiltInVale.styleName).\(rule)"] = ChecksSettings.RuleSetting(enabled: false) }
            }
        }
        CheckerSettings.setEnabled(scripts, in: defaults)
        return settings
    }
}
