import AppKit

/// What a document does after another app changed or deleted its file.
enum ExternalFileChange: Equatable {
    /// The file is as the document last read or saved it.
    case none
    /// The file has a new date but the same contents; only the date is updated.
    case touched
    /// The document has no unsaved changes, so it reloads the file.
    case reload
    /// Both the file and the document changed, so the user chooses a version.
    case conflict
    /// There is no file at the document's location, or it is in the Trash.
    case deleted

    /// Compares the file with what the document last knew about it. The
    /// contents are only read when the modification date differs.
    init(fileExists: Bool, modificationDate: Date?, knownModificationDate: Date?, hasUnsavedChanges: Bool, contentsMatch: () -> Bool) {
        if !fileExists { self = .deleted }
        else if modificationDate == knownModificationDate { self = .none }
        else if contentsMatch() { self = .touched }
        else { self = hasUnsavedChanges ? .conflict : .reload }
    }

    /// Finder deletes a file by moving it to a Trash folder.
    static func isInTrash(_ url: URL) -> Bool {
        url.pathComponents.contains { $0 == ".Trash" || $0 == ".Trashes" }
    }
}

/// Watches a window's file for changes made by other apps, such as another
/// editor, `git checkout` or a sync tool. NSDocument already follows moves and
/// renames, and refuses to autosave over a file that changed, offering Save
/// Anyway or Revert instead. It does not reload an unchanged document or notice
/// a deleted file. This monitor reloads, asks about deleted files, and starts
/// NSDocument's own conflict alert as soon as the file changes.
@MainActor
final class ExternalFileMonitor {
    private var hostWindow = WeakWindow()
    /// The contents the document would save now.
    private var documentData: () -> Data = { Data() }
    private var source: DispatchSourceFileSystemObject?
    private var watchedURL: URL?
    /// The last location outside the Trash; Save restores a deleted file there.
    private var originalURL: URL?
    private var pendingCheck: DispatchWorkItem?
    /// Set after the file was first found missing. Tools like `git checkout`
    /// delete a file and write it again, so a deletion is only reported when
    /// the file is still missing a moment later.
    private var suspectsDeletion = false
    /// Where the watched file went when it was last moved or renamed.
    private var movedURL: URL?
    private var isAskingAboutDeletion = false
    private var activationObserver: NSObjectProtocol?

    init() {
        // Events can be missed while the file is gone, so check again on return to the app.
        activationObserver = NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.scheduleCheck() }
        }
    }

    deinit {
        source?.cancel()
        if let activationObserver { NotificationCenter.default.removeObserver(activationObserver) }
    }

    /// Watches the window's current file. Call it again when the window, its
    /// file or its contents object changes.
    func watch(_ window: WeakWindow, documentData: @escaping () -> Data) {
        hostWindow = window
        self.documentData = documentData
        watch()
    }

    private func watch() {
        let url = hostWindow.document?.fileURL
        guard url != watchedURL || source == nil else { return }
        source?.cancel(); source = nil
        watchedURL = url
        guard let url else { return }
        if !ExternalFileChange.isInTrash(url) { originalURL = url }
        let descriptor = open(url.path, O_EVTONLY)
        // A file that cannot be watched is still checked when the app becomes active.
        guard descriptor >= 0 else { return }
        let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: descriptor, eventMask: [.write, .extend, .attrib, .delete, .rename], queue: .main)
        source.setEventHandler { [weak self, unowned source] in
            let event = source.data
            MainActor.assumeIsolated { self?.fileEvent(event) }
        }
        source.setCancelHandler { close(descriptor) }
        source.resume()
        self.source = source
    }

    private func fileEvent(_ event: DispatchSource.FileSystemEvent) {
        if event.contains(.rename), let source {
            movedURL = Self.path(of: source.handle).map { URL(fileURLWithPath: $0) }
        }
        // The watched file was replaced, moved or deleted; watch the document's file again after the check.
        if !event.isDisjoint(with: [.delete, .rename]) {
            source?.cancel(); source = nil
        }
        scheduleCheck()
    }

    /// The current path of an open file, which follows the file when it moves.
    private static func path(of descriptor: Int32) -> String? {
        var buffer = [CChar](repeating: 0, count: Int(MAXPATHLEN))
        guard fcntl(descriptor, F_GETPATH, &buffer) != -1 else { return nil }
        return String(cString: buffer)
    }

    /// Waits for related events to settle before checking the file.
    private func scheduleCheck(after delay: TimeInterval = 0.3) {
        pendingCheck?.cancel()
        let check = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { self?.check() } }
        pendingCheck = check
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: check)
    }

    private func check() {
        guard !isAskingAboutDeletion, let document = hostWindow.document, document.fileURL != nil else { return }
        // Activities wait for saves and for alerts that NSDocument shows, and
        // file access waits until NSDocument has recorded its own writes.
        document.performActivity(withSynchronousWaiting: false) { [weak self] activityCompletion in
            document.performAsynchronousFileAccess { fileAccessCompletion in
                MainActor.assumeIsolated {
                    let change = self?.change(of: document)
                    fileAccessCompletion()
                    guard let self, let change else { return activityCompletion() }
                    self.handle(change, of: document, activityCompletion: activityCompletion)
                }
            }
        }
    }

    private func change(of document: NSDocument) -> ExternalFileChange {
        guard let url = document.fileURL else { return .none }
        let values = try? url.resourceValues(forKeys: [.contentModificationDateKey])
        let exists = values != nil && !ExternalFileChange.isInTrash(url)
        return ExternalFileChange(fileExists: exists, modificationDate: values?.contentModificationDate, knownModificationDate: document.fileModificationDate, hasUnsavedChanges: document.isDocumentEdited) {
            // A file that cannot be read counts as changed, so the reload reports why.
            (try? Data(contentsOf: url)) == documentData()
        }
    }

    private func handle(_ change: ExternalFileChange, of document: NSDocument, activityCompletion: @escaping () -> Void) {
        if change != .deleted { suspectsDeletion = false }
        switch change {
        case .none:
            activityCompletion()
        case .touched:
            document.fileModificationDate = (try? document.fileURL?.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
            activityCompletion()
        case .reload:
            // NSDocument's Revert replaces the window's contents and clears its undo history.
            do {
                if let url = document.fileURL, let type = document.fileType {
                    try document.revert(toContentsOf: url, ofType: type)
                }
            } catch {
                presentError(error, for: document)
            }
            activityCompletion()
        case .conflict:
            // An autosave finds the changed file and shows NSDocument's alert,
            // which offers Save Anyway, Save As and Revert.
            activityCompletion()
            document.autosave(withDelegate: nil, didAutosave: nil, contextInfo: nil)
        case .deleted:
            let movedURL = movedURL
            self.movedURL = nil
            if let movedURL, movedURL != document.fileURL, !ExternalFileChange.isInTrash(movedURL),
               FileManager.default.fileExists(atPath: movedURL.path) {
                // The file moved; NSDocument follows it shortly.
                activityCompletion()
                scheduleCheck(after: 1)
            } else if suspectsDeletion {
                askAboutDeletion(of: document, activityCompletion: activityCompletion)
            } else {
                suspectsDeletion = true
                activityCompletion()
                scheduleCheck(after: 1.5)
            }
        }
        watch()
    }

    private func askAboutDeletion(of document: NSDocument, activityCompletion: @escaping () -> Void) {
        guard let window = hostWindow.window, let url = document.fileURL else { return activityCompletion() }
        suspectsDeletion = false
        isAskingAboutDeletion = true
        let restoreURL = originalURL ?? url
        let alert = NSAlert()
        alert.messageText = ExternalFileChange.isInTrash(url)
            ? String(localized: "“\(restoreURL.lastPathComponent)” was moved to the Trash.")
            : String(localized: "“\(restoreURL.lastPathComponent)” was deleted.")
        alert.informativeText = String(localized: "Click Save to save the document in its original location again, or Save As to choose a new location. Click Close to close the window without saving.")
        alert.addButton(withTitle: String(localized: "Save"))
        alert.addButton(withTitle: String(localized: "Save As…"))
        alert.addButton(withTitle: String(localized: "Close"))
        alert.beginSheetModal(for: window) { [weak self] response in
            MainActor.assumeIsolated {
                self?.isAskingAboutDeletion = false
                activityCompletion()
                switch response {
                case .alertFirstButtonReturn:
                    guard let type = document.fileType else { return }
                    document.save(to: restoreURL, ofType: type, for: .saveAsOperation) { error in
                        MainActor.assumeIsolated {
                            if let error { self?.presentError(error, for: document) }
                            self?.watch()
                        }
                    }
                case .alertSecondButtonReturn:
                    document.saveAs(nil)
                default:
                    document.close()
                }
            }
        }
    }

    private func presentError(_ error: Error, for document: NSDocument) {
        guard let window = hostWindow.window else { return }
        document.presentError(error, modalFor: window, delegate: nil, didPresent: nil, contextInfo: nil)
    }
}
