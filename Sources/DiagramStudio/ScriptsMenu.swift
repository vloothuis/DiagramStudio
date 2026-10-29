import AppKit
import CoreServices
import DiagramStudioCore
import SwiftUI

/// The scripts of the Scripts menu: the user's scripts from the scripts
/// folder and the built-in scripts of the app, and the checkers of Scripts >
/// Checkers from the folder's Checkers folder and the app. The lists follow
/// changes in the folder and its subfolders.
@MainActor
final class ScriptLibrary: ObservableObject {
    static let shared = ScriptLibrary()

    @Published private(set) var userEntries: [ScriptMenuEntry] = []
    let builtInEntries: [ScriptMenuEntry]
    @Published private(set) var userCheckerEntries: [ScriptMenuEntry] = []
    let builtInCheckerEntries: [ScriptMenuEntry]
    /// The checkers that are on, by `TextScript.checkerID`.
    @Published private(set) var enabledCheckerIDs = CheckerSettings.enabled()

    private var stream: FSEventStreamRef?
    private var watchedFolder: URL?

    private init() {
        builtInEntries = BuiltInScripts.folder.map { ScriptFolder.entries(in: $0, isBuiltIn: true, excluding: [ScriptFolder.checkersFolderName]) } ?? []
        builtInCheckerEntries = BuiltInScripts.checkersFolder.map { ScriptFolder.entries(in: $0, isBuiltIn: true, excluding: [ScriptFolder.examplesFolderName]) } ?? []
        reload()
        // A folder made in Finder after launch is found when the app is next in front.
        NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { ScriptLibrary.shared.reload() }
        }
    }

    /// The app's folder in ~/Library/Application Scripts, named after the
    /// running app's bundle identifier, so the debug build has its own.
    /// Nil without a bundle identifier, as in `swift run` and tests.
    static var folder: URL? {
        guard let identifier = Bundle.main.bundleIdentifier else { return nil }
        return FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Scripts", isDirectory: true) // Not localised
            .appendingPathComponent(identifier, isDirectory: true)
    }

    /// The folder of the user's checkers, in the scripts folder.
    static var checkersFolder: URL? {
        folder?.appendingPathComponent(ScriptFolder.checkersFolderName, isDirectory: true)
    }

    /// The user's scripts, then the built-in ones.
    var allEntries: [ScriptMenuEntry] { userEntries + builtInEntries }

    /// All checkers, the user's first, whether they are on or not.
    var allCheckers: [TextScript] { (userCheckerEntries + builtInCheckerEntries).flatMap(\.scripts) }

    /// The checkers that are on, in menu order.
    var enabledCheckers: [TextScript] { allCheckers.filter { enabledCheckerIDs.contains($0.checkerID) } }

    func isEnabled(_ checker: TextScript) -> Bool { enabledCheckerIDs.contains(checker.checkerID) }

    /// Turns a checker on or off for all windows, and keeps the setting.
    func setEnabled(_ checker: TextScript, _ enabled: Bool) {
        var ids = enabledCheckerIDs
        if enabled { ids.insert(checker.checkerID) } else { ids.remove(checker.checkerID) }
        guard ids != enabledCheckerIDs else { return }
        enabledCheckerIDs = ids
        CheckerSettings.setEnabled(ids)
        CheckerSession.checkersChanged()
    }

    /// The checker with a name such as "Long Sentences" or "Vale". The
    /// user's checkers come before the built-in ones of the same name.
    func checker(named name: String) -> TextScript? {
        reload()
        return ScriptFolder.script(named: name, in: userCheckerEntries + builtInCheckerEntries)
    }

    func script(named name: String) -> TextScript? {
        reload()
        return ScriptFolder.script(named: name, in: allEntries)
    }

    /// Reads the folder again and watches it.
    func reload() {
        guard let folder = Self.folder else { return }
        let entries = ScriptFolder.entries(in: folder, excluding: [ScriptFolder.checkersFolderName])
        if entries != userEntries { userEntries = entries }
        let checkers = Self.checkersFolder.map { ScriptFolder.entries(in: $0) } ?? []
        if checkers != userCheckerEntries { userCheckerEntries = checkers }
        watch(folder)
    }

    /// Scripts > Open Scripts Folder. Makes the folder when it is missing.
    func openFolder() {
        guard let folder = try? makeFolder() else { return }
        NSWorkspace.shared.open(folder)
    }

    /// Scripts > Checkers > Open Checkers Folder. Makes the folder when it is missing.
    func openCheckersFolder() {
        guard (try? makeFolder()) != nil, let folder = Self.checkersFolder,
              (try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)) != nil else { return }
        NSWorkspace.shared.open(folder)
    }

    /// Scripts > Copy Built-in Scripts to Folder. Copies the scripts and
    /// checkers that the folder does not have yet, with the example
    /// checkers, and shows them in Finder.
    func copyBuiltInScripts() {
        do {
            let folder = try makeFolder()
            guard let source = BuiltInScripts.folder else { return }
            let copied = try Self.copyBuiltInScripts(from: source, to: folder)
            reload()
            if copied.isEmpty {
                let alert = NSAlert()
                alert.messageText = String(localized: "The scripts folder already has the built-in scripts.")
                alert.informativeText = String(localized: "Remove or rename a script in the folder to copy it again.")
                alert.runModal()
                NSWorkspace.shared.open(folder)
            } else {
                NSWorkspace.shared.activateFileViewerSelecting(copied)
            }
        } catch {
            NSAlert(error: error).runModal()
        }
    }

    /// Copies the built-in scripts to a scripts folder, the built-in and
    /// example checkers to its Checkers folder, and returns the copies.
    nonisolated static func copyBuiltInScripts(from source: URL, to folder: URL) throws -> [URL] {
        let checkers = source.appendingPathComponent(ScriptFolder.checkersFolderName, isDirectory: true)
        let target = folder.appendingPathComponent(ScriptFolder.checkersFolderName, isDirectory: true)
        try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
        return try copyScripts(from: source, to: folder)
            + copyScripts(from: checkers, to: target)
            + copyScripts(from: checkers.appendingPathComponent(ScriptFolder.examplesFolderName, isDirectory: true), to: target)
    }

    /// Copies the files of `source` that `folder` does not have, as
    /// executable files, and returns the copies. Folders are not copied.
    nonisolated static func copyScripts(from source: URL, to folder: URL) throws -> [URL] {
        let manager = FileManager.default
        var copied: [URL] = []
        for file in try manager.contentsOfDirectory(at: source, includingPropertiesForKeys: [.isRegularFileKey], options: [.skipsHiddenFiles])
            .sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
            guard (try? file.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true else { continue }
            let target = folder.appendingPathComponent(file.lastPathComponent)
            guard !manager.fileExists(atPath: target.path) else { continue }
            try manager.copyItem(at: file, to: target)
            try manager.setAttributes([.posixPermissions: 0o755], ofItemAtPath: target.path)
            copied.append(target)
        }
        return copied
    }

    private func makeFolder() throws -> URL {
        guard let folder = Self.folder else { throw CocoaError(.fileNoSuchFile) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        reload()
        return folder
    }

    // MARK: Watching

    /// Watches the folder and its subfolders with FSEvents, once it exists.
    private func watch(_ folder: URL) {
        guard watchedFolder != folder, FileManager.default.fileExists(atPath: folder.path) else { return }
        if let stream {
            FSEventStreamStop(stream)
            FSEventStreamInvalidate(stream)
            FSEventStreamRelease(stream)
        }
        watchedFolder = folder
        var context = FSEventStreamContext()
        let callback: FSEventStreamCallback = { _, _, _, _, _, _ in
            DispatchQueue.main.async { MainActor.assumeIsolated { ScriptLibrary.shared.reload() } }
        }
        stream = FSEventStreamCreate(nil, callback, &context, [folder.path] as CFArray, FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 0.3,
                                     FSEventStreamCreateFlags(kFSEventStreamCreateFlagNoDefer | kFSEventStreamCreateFlagWatchRoot))
        guard let stream else { return }
        FSEventStreamSetDispatchQueue(stream, .main)
        FSEventStreamStart(stream)
    }
}

/// The Scripts menu, after the Table menu. It runs a script on the key
/// window's document; see `ScriptSession`. The Checkers submenu turns
/// checkers on and off for all documents, and Next Finding and Previous
/// Finding go through their findings; see `CheckerSession`.
struct ScriptsMenu: View {
    @FocusedValue(\.documentActions) private var actions
    @ObservedObject private var library = ScriptLibrary.shared

    var body: some View {
        let canRun = actions?.canRunScripts == true
        ScriptMenuItems(entries: library.userEntries, canRun: canRun, run: { actions?.runScript($0) })
        if !library.userEntries.isEmpty { Divider() }
        Section("Built-in Scripts") {
            ScriptMenuItems(entries: library.builtInEntries, canRun: canRun, run: { actions?.runScript($0) })
        }
        Divider()
        Menu("Checkers") {
            CheckerMenuItems(entries: library.userCheckerEntries, library: library)
            if !library.userCheckerEntries.isEmpty { Divider() }
            Section("Built-in Checkers") {
                CheckerMenuItems(entries: library.builtInCheckerEntries, library: library)
            }
            Divider()
            Button("Open Checkers Folder") { library.openCheckersFolder() }
        }
        Button("Next Finding") { actions?.revealFinding(1) }
            .keyboardShortcut("'", modifiers: .command)
            .disabled(actions == nil)
        Button("Previous Finding") { actions?.revealFinding(-1) }
            .keyboardShortcut("'", modifiers: [.command, .shift])
            .disabled(actions == nil)
        Divider()
        Button("Open Scripts Folder") { library.openFolder() }
        Button("Copy Built-in Scripts to Folder") { library.copyBuiltInScripts() }
    }
}

/// A checkmark item for each checker, and submenus for folders.
private struct CheckerMenuItems: View {
    let entries: [ScriptMenuEntry]
    @ObservedObject var library: ScriptLibrary

    var body: some View {
        ForEach(entries) { entry in
            switch entry {
            case .script(let checker):
                Toggle(checker.title, isOn: Binding(get: { library.isEnabled(checker) }, set: { library.setEnabled(checker, $0) }))
            case .folder(let title, _, let entries):
                Menu(title) { CheckerMenuItems(entries: entries, library: library) }
            }
        }
    }
}

/// The items for scripts and submenus for folders.
private struct ScriptMenuItems: View {
    let entries: [ScriptMenuEntry]
    let canRun: Bool
    let run: (TextScript) -> Void

    var body: some View {
        ForEach(entries) { entry in
            switch entry {
            case .script(let script):
                Button(script.title) { run(script) }
                    .disabled(!canRun)
            case .folder(let title, _, let entries):
                Menu(title) { ScriptMenuItems(entries: entries, canRun: canRun, run: run) }
            }
        }
    }
}
