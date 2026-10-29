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
/// documents are checked, the built-in style and the user's Vale styles,
/// and the configuration files that the app writes for Vale. The scripts
/// stay in ScriptLibrary. The folder is Application Support/<bundle
/// identifier>/Vale, so the debug build has its own:
///
/// - `Styles/` has the user's styles, one folder each
/// - `Checks.json` has the settings of the styles and rules
/// - `vale-en.ini`, `vale-nl.ini` and `vale-other.ini` are the configurations
///   for each language, which the app writes again when the settings change
@MainActor
final class ChecksLibrary: ObservableObject {
    static let shared = ChecksLibrary(root: ChecksLibrary.defaultRoot, defaults: .standard, isShared: true)

    /// Scripts > Check Document: whether checkers run at all.
    static let checkDocumentKey = "checkDocument"
    private static let log = Logger(subsystem: "com.adaptiveconstant.diagramstudio", category: "Checkers") // Not localised: log
    /// Set once the old settings of Scripts > Checkers have been moved over.
    static let migratedKey = "checksMigrated"

    let root: URL?
    private let defaults: UserDefaults
    private let isShared: Bool

    @Published private(set) var settings = ChecksSettings()
    @Published private(set) var builtInStyle: ValeStyle?
    @Published private(set) var userStyles: [ValeStyle] = []
    @Published private(set) var checkDocument: Bool

    /// Only the shared library tells the open documents about changes;
    /// tests make their own, with a folder and defaults of their own.
    init(root: URL?, defaults: UserDefaults, isShared: Bool = false) {
        self.root = root
        self.isShared = isShared
        self.defaults = defaults
        checkDocument = defaults.bool(forKey: Self.checkDocumentKey)
        builtInStyle = BuiltInVale.styleFolder.flatMap { ValeStyle.read($0, isBuiltIn: true) }
        settings = Self.readSettings(root.map { $0.appendingPathComponent("Checks.json") })
        if !defaults.bool(forKey: Self.migratedKey) {
            settings = Self.migrate(settings, defaults: defaults)
            checkDocument = defaults.bool(forKey: Self.checkDocumentKey)
            saveSettings()
        }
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

    /// The built-in style, then the user's.
    var allStyles: [ValeStyle] { (builtInStyle.map { [$0] } ?? []) + userStyles }

    /// The checkers that run on documents, Vale first, or none when Check
    /// Document is off. Vale runs when the app has it.
    var enabledCheckers: [Checker] {
        guard checkDocument else { return [] }
        let vale: [Checker] = BuiltInVale.bundledProgram != nil ? [.vale] : []
        return vale + ScriptLibrary.shared.enabledCheckers.map(Checker.script)
    }

    /// Reads the user's styles again.
    func reload() {
        let styles = stylesFolder.map(ValeStyle.styles(in:)) ?? []
        if styles != userStyles { userStyles = styles }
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
            if style.isBuiltIn {
                settings.builtInStyleEnabled = on
            } else if on {
                settings.disabledStyles.removeAll { $0 == style.name }
            } else if !settings.disabledStyles.contains(style.name) {
                settings.disabledStyles.append(style.name)
                settings.disabledStyles.sort()
            }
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

    private func change(_ update: (inout ChecksSettings) -> Void) {
        var copy = settings
        update(&copy)
        guard copy != settings else { return }
        settings = copy
        saveSettings()
        notify()
    }

    private func notify() {
        if isShared { CheckerSession.checkersChanged() }
    }

    private func saveSettings() {
        guard let root, let settingsFile else { return }
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try? settings.encoded().write(to: settingsFile, options: .atomic)
    }

    private static func readSettings(_ file: URL?) -> ChecksSettings {
        guard let file, let data = try? Data(contentsOf: file), let settings = try? JSONDecoder().decode(ChecksSettings.self, from: data) else { return ChecksSettings() }
        return settings
    }

    // MARK: Configuration

    /// The app's Vale configuration for a language, written when it changed,
    /// or nil when no style applies.
    func configuration(for language: ValeLanguage) -> URL? {
        guard let root else { return nil }
        reload()
        let paths = [BuiltInVale.stylesFolder, stylesFolder].compactMap { $0?.path }
        guard let text = ValeConfiguration.text(for: language, styles: allStyles, settings: settings, stylesPaths: paths) else { return nil }
        let url = root.appendingPathComponent(ValeConfiguration.fileName(for: language))
        do {
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            if let stylesFolder { try FileManager.default.createDirectory(at: stylesFolder, withIntermediateDirectories: true) }
            try ValeConfiguration.write(text, to: url)
        } catch {
            return nil
        }
        return url
    }

    // MARK: Import, Export, New Script

    /// Imports the styles in a folder or zip, after `confirm` agreed to
    /// replace styles of the same name. Imported settings from an Export
    /// replace those of the same styles and rules. Returns the names.
    @discardableResult
    func importStyles(from url: URL, confirm: ([String]) -> Bool = { _ in true }) throws -> [String] {
        guard let stylesFolder else { throw CocoaError(.fileNoSuchFile) }
        let result = try ValeStyleImport.read(url)
        let existing = result.styles.map(\.name).filter { name in userStyles.contains { $0.name == name } }
        guard existing.isEmpty || confirm(existing) else { return [] }
        for style in result.styles {
            try ValeStyleImport.install(style, in: stylesFolder)
            for file in style.skippedFiles {
                Self.log.error("Import left out the rule file \(file, privacy: .public) of the style \(style.name, privacy: .public): a rule name has only letters, digits, - and _.") // Not localised: log
            }
        }
        reload()
        change { settings in
            let names = Set(result.styles.map(\.name))
            settings.disabledStyles.removeAll { names.contains($0) }
            guard let imported = result.settings else { return }
            settings.builtInStyleEnabled = imported.builtInStyleEnabled
            settings.disabledStyles = (settings.disabledStyles + imported.disabledStyles.filter { names.contains($0) }).sorted()
            for (id, rule) in imported.rules where names.contains(String(id.split(separator: ".").first ?? "")) || id.hasPrefix(BuiltInVale.styleName + ".") {
                settings.rules[id] = rule
            }
            for (name, languages) in imported.styleLanguages where names.contains(name) { settings.styleLanguages[name] = languages }
        }
        notify()
        return result.styles.map(\.name)
    }

    /// The zip of Export.
    func exportArchive() throws -> Data {
        reload()
        return try ChecksExport.archive(styles: allStyles, settings: settings)
    }

    /// Moves a user's style to the Trash.
    func remove(_ style: ValeStyle) throws {
        guard !style.isBuiltIn else { return }
        try FileManager.default.trashItem(at: style.folder, resultingItemURL: nil)
        reload()
        change { settings in
            settings.disabledStyles.removeAll { $0 == style.name }
            settings.styleLanguages[style.name] = nil
            settings.rules = settings.rules.filter { !$0.key.hasPrefix(style.name + ".") }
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
