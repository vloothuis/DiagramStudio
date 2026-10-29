import DiagramStudioCore
import Foundation

/// Reads Vale styles to import from a folder or a zip archive, and writes
/// them to the user's styles folder. Import reads files and never runs
/// anything: it copies only rules (YAML), meta.json and text files such as
/// a README or LICENSE, and the copies are not executable. It refuses
/// symbolic links and paths that leave the folder.
///
/// It finds the styles in the usual layouts:
/// - a style folder, or a zip with one, such as Vale's package zips
/// - a folder or zip with rules at the top, named after the folder or zip
/// - a Vale package with a `styles` folder, or a project with a .vale.ini
/// - the zip of Export in the Checks window, with Checks.json
enum ValeStyleImport {
    /// A style that Import found.
    struct Style: Equatable {
        var name: String
        /// The files of the style by name, without folders.
        var files: [String: Data]
        var ruleCount: Int
        /// Rule files that are not copied, because their names are not valid
        /// names (see ValeStyle.isValidName).
        var skippedFiles: [String] = []
    }

    struct Result: Equatable {
        var styles: [Style]
        /// The settings of an Export from before profiles, or nil.
        var settings: ChecksSettings?
        /// The profiles of an Export, or nil.
        var profiles: [ChecksProfile]? = nil
    }

    enum Failure: LocalizedError, Equatable {
        case noStyle
        case link(String)
        case invalidName(String)
        case invalidRuleName(String)
        case tooLarge

        var errorDescription: String? {
            switch self {
            case .noStyle:
                String(localized: "No Vale style was found. A style is a folder of rules: YAML files with a line such as “extends: existence”.")
            case .link(let path):
                String(localized: "The folder has a symbolic link: \(path). Styles cannot have links.")
            case .invalidName(let name):
                String(localized: "“\(name)” cannot be the name of a style. Use letters, digits, “-” and “_”, and not the names DiagramStudio, Vale or config.")
            case .invalidRuleName(let name):
                String(localized: "“\(name)” cannot be the name of a rule. Use letters, digits, “-” and “_”.")
            case .tooLarge:
                String(localized: "The folder is too large. A style can be at most 10 MB per file and 50 MB in all.")
            }
        }
    }

    /// The files that a style may have, besides its rules.
    static let otherFiles: Set<String> = ["json", "txt", "md"]

    /// Reads a folder or a zip file.
    static func read(_ url: URL, limits: ZipArchive.Limits = ZipArchive.Limits()) throws -> Result {
        let values = try url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        if values.isSymbolicLink == true { throw Failure.link(url.lastPathComponent) }
        let name = url.deletingPathExtension().lastPathComponent
        if values.isDirectory == true {
            return try styles(in: readFolder(url, limits: limits), name: name)
        }
        let data = try Data(contentsOf: url)
        return try styles(in: ZipArchive.read(data, limits: limits), name: name)
    }

    /// The files of a folder by relative path, without hidden files.
    static func readFolder(_ folder: URL, limits: ZipArchive.Limits = ZipArchive.Limits()) throws -> [String: Data] {
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .isSymbolicLinkKey, .isRegularFileKey, .fileSizeKey]
        guard let enumerator = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: Array(keys), options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { return [:] }
        let base = folder.standardizedFileURL.path
        var files: [String: Data] = [:]
        var total = 0
        for case let url as URL in enumerator {
            let values = try url.resourceValues(forKeys: keys)
            let path = String(url.standardizedFileURL.path.dropFirst(base.count + 1))
            if values.isSymbolicLink == true { throw Failure.link(path) }
            guard values.isRegularFile == true else { continue }
            let size = values.fileSize ?? 0
            total += size
            guard files.count < limits.entries, size <= limits.fileSize, total <= limits.totalSize else { throw Failure.tooLarge }
            files[path] = try Data(contentsOf: url)
        }
        return files
    }

    /// The styles in the files of a folder or zip archive named `name`.
    static func styles(in files: [String: Data], name: String) throws -> Result {
        let checks = files["Checks.json"] // Not localised: file name
        let settings = checks.flatMap(ChecksFile.legacySettings)
        // Profile names are checked; their settings only name styles and rules.
        let profiles = settings == nil ? checks.flatMap { try? JSONDecoder().decode(ChecksFile.self, from: $0) }?.profiles : nil
        // The folders with rules, by their path.
        var folders: [String: [String: Data]] = [:]
        for (path, data) in files {
            let parts = path.split(separator: "/").map(String.init)
            let folder = parts.dropLast().joined(separator: "/")
            folders[folder, default: [:]][parts.last!] = data
        }
        var styles: [Style] = []
        for (folder, contents) in folders.sorted(by: { $0.key < $1.key }) {
            let allRules = contents.filter { isRule($0.key, $0.value) }
            // The app writes rule names into Vale's configuration, so a rule
            // with another name is left out.
            let rules = allRules.filter { ValeStyle.isValidName(($0.key as NSString).deletingPathExtension) }
            let skipped = allRules.keys.filter { rules[$0] == nil }.sorted()
            guard !rules.isEmpty else {
                if let first = skipped.first { throw Failure.invalidRuleName(first) }
                continue
            }
            // The folder's name, or the archive's for rules at the top.
            let styleName = folder.isEmpty ? name : String(folder.split(separator: "/").last!)
            // Vale's own vocabularies and the built-in style are not styles to import.
            if folder.split(separator: "/").contains("config") || styleName == BuiltInVale.styleName { continue }
            guard ValeStyle.isValidName(styleName), !ValeStyle.reservedNames.contains(styleName.lowercased()) else {
                throw Failure.invalidName(styleName)
            }
            var kept: [String: Data] = [:]
            for (file, data) in contents where file.first != "." && !skipped.contains(file) {
                let pathExtension = (file as NSString).pathExtension.lowercased()
                let base = (file as NSString).deletingPathExtension.uppercased()
                if rules[file] != nil || otherFiles.contains(pathExtension) || ["LICENSE", "LICENCE", "COPYING", "NOTICE", "README"].contains(base) {
                    kept[file] = data
                }
            }
            if let index = styles.firstIndex(where: { $0.name == styleName }) {
                // Two folders of the same name: the one with more rules wins.
                if styles[index].ruleCount < rules.count { styles[index] = Style(name: styleName, files: kept, ruleCount: rules.count, skippedFiles: skipped) }
            } else {
                styles.append(Style(name: styleName, files: kept, ruleCount: rules.count, skippedFiles: skipped))
            }
        }
        // An Export with profiles and no styles of the user imports its profiles.
        guard !styles.isEmpty || profiles?.isEmpty == false else { throw Failure.noStyle }
        return Result(styles: styles, settings: settings, profiles: profiles)
    }

    /// Whether a file is a Vale rule: YAML with an `extends` of a rule type.
    static func isRule(_ name: String, _ data: Data) -> Bool {
        let pathExtension = (name as NSString).pathExtension.lowercased()
        guard pathExtension == "yml" || pathExtension == "yaml", let text = String(data: data, encoding: .utf8) else { return false }
        return text.split(whereSeparator: \.isNewline).contains { line in
            guard line.hasPrefix("extends:") else { return false }
            return ValeRuleFile.kinds.contains(ValeRuleFile.scalar(String(line.dropFirst("extends:".count))))
        }
    }

    /// Writes a style to the styles folder, in place of a style of the same
    /// name. The files are written to a new folder first, so a failure
    /// leaves the old style as it was.
    static func install(_ style: Style, in stylesFolder: URL) throws {
        let manager = FileManager.default
        try manager.createDirectory(at: stylesFolder, withIntermediateDirectories: true)
        let staging = stylesFolder.appendingPathComponent(".import-\(UUID().uuidString)", isDirectory: true)
        try manager.createDirectory(at: staging, withIntermediateDirectories: false)
        defer { try? manager.removeItem(at: staging) }
        for (file, data) in style.files {
            let target = staging.appendingPathComponent(file)
            guard target.deletingLastPathComponent().standardizedFileURL == staging.standardizedFileURL else { continue }
            guard manager.createFile(atPath: target.path, contents: data, attributes: [.posixPermissions: 0o644]) else {
                throw CocoaError(.fileWriteUnknown)
            }
        }
        let destination = stylesFolder.appendingPathComponent(style.name, isDirectory: true)
        if manager.fileExists(atPath: destination.path) {
            _ = try manager.replaceItemAt(destination, withItemAt: staging)
        } else {
            try manager.moveItem(at: staging, to: destination)
        }
    }
}

/// Export in the Checks window: a zip with the user's styles, the built-in
/// style, the settings and a .vale.ini, so the same checks can run with
/// Vale on the command line and Import can take the zip back.
enum ChecksExport {
    /// The .vale.ini has the default profile, for English text, and the
    /// app's vocabulary when it has words.
    static func archive(styles: [ValeStyle], file: ChecksFile, vocabulary: ValeVocabulary? = nil, date: Date = Date()) throws -> Data {
        var files: [(path: String, data: Data)] = []
        for style in styles {
            for file in try FileManager.default.contentsOfDirectory(at: style.folder, includingPropertiesForKeys: [.isRegularFileKey], options: [.skipsHiddenFiles])
                .sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
                guard (try? file.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true else { continue }
                files.append(("Styles/\(style.name)/\(file.lastPathComponent)", try Data(contentsOf: file))) // Not localised: path
            }
        }
        var vocabularyUse: ValeConfiguration.Vocabulary?
        if let vocabulary {
            let accept = vocabulary.entries(.accept), reject = vocabulary.entries(.reject)
            for (list, entries) in [(ValeVocabulary.List.accept, accept), (.reject, reject)] where !entries.isEmpty {
                files.append(("Styles/config/vocabularies/\(ValeVocabulary.appName)/\(list.fileName)", Data((entries.joined(separator: "\n") + "\n").utf8))) // Not localised: path
            }
            if !accept.isEmpty || !reject.isEmpty { vocabularyUse = ValeConfiguration.Vocabulary(name: ValeVocabulary.appName, rejects: !reject.isEmpty) }
        }
        files.append(("Checks.json", file.encoded())) // Not localised: file name
        let settings = (ChecksProfile.builtIn + file.profiles).first { $0.id == file.defaultProfile }?.settings ?? ChecksSettings()
        let configuration = ValeConfiguration.text(for: .english, styles: styles, settings: settings, stylesPaths: ["Styles"], vocabulary: vocabularyUse) // Not localised: path
            ?? "StylesPath = Styles\nMinAlertLevel = suggestion\n" // Not localised: configuration
        files.append((".vale.ini", Data(configuration.utf8)))
        return ZipArchive.write(files, date: date)
    }
}
