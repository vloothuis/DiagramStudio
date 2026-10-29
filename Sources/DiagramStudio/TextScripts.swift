import DiagramStudioCore
import Foundation

// Scripts are text filters, as in BBEdit: executable files that read text on
// standard input and write the new text to standard output. The Scripts
// menu lists the user's scripts from the app's folder in
// ~/Library/Application Scripts and the built-in scripts in the app. A
// script reads the selection, or the whole document when nothing is
// selected, and its output replaces what it read, as one undo step with the
// script's name. docs/mac-app-quality.md has the design; README.md and the
// Help book describe it for users.
//
// This file has the parts without a window: the menu names, the folder
// scan, the environment and what an exit status and output mean.
// ScriptProcess runs the file, ScriptSession runs a script on a window's
// editor, and ScriptsMenu has the menu and the folder.

/// A script of the Scripts menu.
struct TextScript: Hashable, Identifiable {
    /// The file.
    let url: URL
    /// The titles of the submenus that hold it, then its own title.
    let path: [String]
    /// Whether it ships with the app. Built-in scripts run with zsh.
    let isBuiltIn: Bool

    var id: URL { url }
    /// The menu title, which also names the undo step: "Undo Number Headings".
    var title: String { path.last ?? "" }
    /// The name that the Shortcuts action and the debug server take, with
    /// the submenus: "Markdown/Sort Lines".
    var name: String { path.joined(separator: "/") }
}

/// An item of the Scripts menu: a script, or a folder that is a submenu.
enum ScriptMenuEntry: Hashable, Identifiable {
    case script(TextScript)
    case folder(title: String, url: URL, entries: [ScriptMenuEntry])

    var id: URL {
        switch self {
        case .script(let script): script.url
        case .folder(_, let url, _): url
        }
    }

    var title: String {
        switch self {
        case .script(let script): script.title
        case .folder(let title, _, _): title
        }
    }

    /// The scripts of this entry and its submenus, in menu order.
    var scripts: [TextScript] {
        switch self {
        case .script(let script): [script]
        case .folder(_, _, let entries): entries.flatMap(\.scripts)
        }
    }
}

/// How a file name becomes a menu title. A number and a space at the start
/// set the order and are not shown: "10 Number Headings.zsh" is "Number
/// Headings", before "20 Remove Heading Numbers.zsh". Files lose their
/// extension; folders keep their whole name.
enum ScriptMenuName {
    struct Parsed: Equatable {
        /// The number at the start, or nil.
        var order: Int?
        var title: String
    }

    static func parse(_ fileName: String, isFolder: Bool = false) -> Parsed {
        var name = fileName
        if !isFolder, let dot = name.lastIndex(of: "."), dot != name.startIndex {
            name = String(name[..<dot])
        }
        let digits = name.prefix { $0.isASCII && $0.isNumber }
        let rest = name.dropFirst(digits.count)
        if !digits.isEmpty, rest.first == " ", let order = Int(digits) {
            let title = rest.trimmingCharacters(in: .whitespaces)
            if !title.isEmpty { return Parsed(order: order, title: title) }
        }
        return Parsed(order: nil, title: name)
    }

    /// Whether `a` comes before `b` in the menu: numbered entries first, by
    /// number, then the others; equal numbers and the others by title, as
    /// Finder sorts names.
    static func precedes(_ a: Parsed, _ b: Parsed) -> Bool {
        switch (a.order, b.order) {
        case let (x?, y?) where x != y: return x < y
        case (.some, nil): return true
        case (nil, .some): return false
        default: return a.title.localizedStandardCompare(b.title) == .orderedAscending
        }
    }
}

/// Reads a scripts folder into menu entries.
enum ScriptFolder {
    /// Submenus deeper than this are left out, which also stops a folder
    /// that links to itself.
    static let maximumDepth = 4

    /// The folder of checkers in a scripts folder, which is not a submenu
    /// of text filters. See CheckerScripts.swift.
    static let checkersFolderName = "Checkers" // Not localised: folder name
    /// The folder of example checkers in the built-in Checkers folder. The
    /// examples are not built-in checkers; Copy Built-in Scripts to Folder
    /// copies them.
    static let examplesFolderName = "Examples" // Not localised: folder name

    /// The menu entries for the files and folders in `folder`, in menu
    /// order. Hidden files, empty folders and the folders named in
    /// `excluding` are left out. Packages, such as apps, count as files.
    static func entries(in folder: URL, isBuiltIn: Bool = false, excluding: Set<String> = [], parents: [String] = []) -> [ScriptMenuEntry] {
        let keys: [URLResourceKey] = [.isDirectoryKey, .isPackageKey, .isRegularFileKey]
        guard let urls = try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles]) else { return [] }
        var items: [(parsed: ScriptMenuName.Parsed, entry: ScriptMenuEntry)] = []
        for url in urls {
            // Symbolic links count as what they point to.
            let values = try? url.resolvingSymlinksInPath().resourceValues(forKeys: Set(keys))
            let isFolder = values?.isDirectory == true && values?.isPackage != true
            if isFolder && excluding.contains(url.lastPathComponent) { continue }
            let parsed = ScriptMenuName.parse(url.lastPathComponent, isFolder: isFolder)
            guard !parsed.title.isEmpty else { continue }
            if isFolder {
                guard parents.count < maximumDepth else { continue }
                let entries = entries(in: url, isBuiltIn: isBuiltIn, parents: parents + [parsed.title])
                if !entries.isEmpty { items.append((parsed, .folder(title: parsed.title, url: url, entries: entries))) }
            } else if values?.isRegularFile == true || values?.isPackage == true {
                let title = isBuiltIn ? BuiltInScriptTitle.localized(parsed.title) : parsed.title
                items.append((parsed, .script(TextScript(url: url, path: parents + [title], isBuiltIn: isBuiltIn))))
            }
        }
        return items.sorted { ScriptMenuName.precedes($0.parsed, $1.parsed) }.map(\.entry)
    }

    /// The script with a name such as "Sort Lines" or "Markdown/Sort Lines".
    /// The user's scripts come before the built-in ones of the same name.
    /// A name without submenus also finds a script in a submenu.
    static func script(named name: String, in entries: [ScriptMenuEntry]) -> TextScript? {
        let scripts = entries.flatMap(\.scripts)
        let wanted = name.trimmingCharacters(in: .whitespaces)
        return scripts.first { $0.name == wanted } ?? scripts.first { $0.title == wanted }
            ?? scripts.first { $0.name.compare(wanted, options: [.caseInsensitive]) == .orderedSame }
            ?? scripts.first { $0.title.compare(wanted, options: [.caseInsensitive]) == .orderedSame }
    }
}

/// The titles of the built-in scripts and checkers in the user's language.
/// Their files have the English titles, which a copy in the scripts folder
/// keeps.
enum BuiltInScriptTitle {
    static func localized(_ title: String) -> String {
        switch title {
        case "Number Headings": String(localized: "Number Headings") // Not localised: the case is the file name
        case "Remove Heading Numbers": String(localized: "Remove Heading Numbers") // Not localised: the case is the file name
        case "Table of Contents": String(localized: "Table of Contents") // Not localised: the case is the file name
        case "Long Sentences": String(localized: "Long Sentences") // Not localised: the case is the file name
        case "Passive Voice": String(localized: "Passive Voice") // Not localised: the case is the file name
        case "Em Dashes": String(localized: "Em Dashes") // Not localised: the case is the file name
        case "Abbreviations": String(localized: "Abbreviations") // Not localised: the case is the file name
        case "Difficult Words": String(localized: "Difficult Words") // Not localised: the case is the file name
        default: title
        }
    }
}

/// What a script learns about its input, as environment variables. README.md
/// and the Help book list them.
struct ScriptContext: Equatable {
    /// The document's file, or nil while it is untitled.
    var fileURL: URL?
    var kind: DocumentKind
    /// Whether the input is the selection rather than the whole document.
    var isSelection: Bool
    /// The lines of the input in the document, counted from 1.
    var firstLine: Int
    var lastLine: Int

    static let fileVariable = "DIAGRAM_STUDIO_FILE"
    static let kindVariable = "DIAGRAM_STUDIO_KIND"
    static let inputVariable = "DIAGRAM_STUDIO_INPUT"
    static let firstLineVariable = "DIAGRAM_STUDIO_FIRST_LINE"
    static let lastLineVariable = "DIAGRAM_STUDIO_LAST_LINE"

    /// `markdown`, `plantuml` or `mermaid`.
    var kindName: String {
        switch kind {
        case .markdown: "markdown"
        case .plantUML: "plantuml"
        case .mermaid: "mermaid"
        }
    }

    /// The app's own environment with the script's variables.
    func environment(base: [String: String] = ProcessInfo.processInfo.environment) -> [String: String] {
        var environment = base
        environment[Self.fileVariable] = fileURL?.path ?? ""
        environment[Self.kindVariable] = kindName
        environment[Self.inputVariable] = isSelection ? "selection" : "document"
        environment[Self.firstLineVariable] = String(firstLine)
        environment[Self.lastLineVariable] = String(max(firstLine, lastLine))
        return environment
    }

    /// The folder that the script runs in: the document's folder, or the
    /// home folder for an untitled document.
    var workingDirectory: URL {
        fileURL?.deletingLastPathComponent() ?? FileManager.default.homeDirectoryForCurrentUser
    }
}

/// How a script's process ended.
enum ScriptExit: Equatable {
    case exited(Int32)
    /// A signal ended it, such as the one that Stop sends.
    case signaled(Int32)
}

/// What a script's result does to the document.
enum ScriptOutcome: Equatable {
    /// The output replaces the input.
    case replace(String)
    /// The output is the same as the input: no change and no undo step.
    case unchanged
    /// The script failed; nothing changes, and the message says why.
    case failed(String)

    /// The lines of standard error that the alert shows.
    static let messageLines = 10
    static let messageCharacters = 1000

    /// Exit status 0: the output replaces the input. Any other status: no
    /// change, and the first lines of standard error say why. When the
    /// input does not end with a line break, a line break at the end of the
    /// output is dropped, because most tools end their output with one.
    static func evaluate(_ exit: ScriptExit, output: Data, error: Data, input: String) -> ScriptOutcome {
        guard exit == .exited(0) else { return .failed(message(exit, error: error)) }
        guard var text = String(data: output, encoding: .utf8) else {
            return .failed(String(localized: "The script’s output is not UTF-8 text."))
        }
        // Swift counts "\r\n" as one character.
        if input.last?.isNewline != true, text.last?.isNewline == true { text.removeLast() }
        return text == input ? .unchanged : .replace(text)
    }

    /// The first lines of standard error, or the exit status when the
    /// script wrote no message.
    static func message(_ exit: ScriptExit, error: Data) -> String {
        let text = String(decoding: error, as: UTF8.self)
        let lines = text.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        if !lines.isEmpty {
            var message = lines.prefix(messageLines).joined(separator: "\n")
            if message.count > messageCharacters { message = String(message.prefix(messageCharacters)) + "…" }
            else if lines.count > messageLines { message += "\n…" }
            return message
        }
        switch exit {
        case .exited(let status): return String(localized: "The script ended with exit status \(Int(status)) and gave no message.")
        case .signaled(let signal): return String(localized: "The script was ended by signal \(Int(signal)).")
        }
    }
}
