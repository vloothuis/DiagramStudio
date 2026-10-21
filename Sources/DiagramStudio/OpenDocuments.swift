import AppKit

/// Keeps one window per file. At launch the system can restore a document's
/// window and open the same file again, for example when the file opened the
/// app. Each then gets a document and a window of its own.
enum OpenDocuments {
    /// Closes `document` when an earlier document shows the same file and
    /// `document` has no changes. The earlier window comes forward without
    /// activating the app. Returns whether it closed the document.
    @MainActor @discardableResult
    static func closeIfOpenTwice(_ document: NSDocument?, in controller: NSDocumentController = .shared) -> Bool {
        guard let document, !document.isDocumentEdited, let url = document.fileURL,
              let original = earlierDocument(showing: url, before: document, in: controller.documents) else { return false }
        document.close()
        original.windowControllers.first?.window?.orderFront(nil)
        return true
    }

    /// The first document in `documents`, before `document`, that shows the
    /// file at `url`.
    static func earlierDocument(showing url: URL, before document: NSDocument, in documents: [NSDocument]) -> NSDocument? {
        for other in documents {
            if other === document { return nil }
            if let otherURL = other.fileURL, isSameFile(otherURL, url) { return other }
        }
        return nil
    }

    /// Whether two URLs name the same file, also through a symbolic link or
    /// another path to it.
    static func isSameFile(_ first: URL, _ second: URL) -> Bool {
        let urls = [first, second].map { $0.standardizedFileURL.resolvingSymlinksInPath() }
        let identifiers = urls.map { try? $0.resourceValues(forKeys: [.fileResourceIdentifierKey]).fileResourceIdentifier }
        if let a = identifiers[0], let b = identifiers[1] { return a.isEqual(b) }
        return urls[0] == urls[1]
    }
}
