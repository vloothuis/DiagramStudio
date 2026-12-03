import AppKit
import DiagramStudioCore

/// The items that Diagram Studio adds to the Services menu of other apps.
/// Info.plist lists them under NSServices, and each item's NSMessage names a
/// method here. Each takes the selected text, and finds out whether it is
/// PlantUML, Mermaid or Markdown with `DetectedDocument`.
///
/// - Render Diagram as Image replaces the selection with the image. It shows
///   only where the app can take an image, such as a rich text document.
/// - Copy Diagram as Image puts the image on the clipboard. It also works
///   where the app takes only text.
/// - New Diagram from Selection opens a new document with the text.
///
/// The images are those of Copy Image: light, sanitised and from the render
/// cache when it has them.
@MainActor
final class DiagramServices: NSObject {
    var actions = ShortcutActions()
    /// Where Copy Diagram as Image writes. Tests use a pasteboard of their own.
    var clipboard = NSPasteboard.general
    /// New Diagram from Selection brings the app to the front, so the new
    /// window shows. The debug server turns it off.
    var activatesApp = true
    /// How long a render may take. NSTimeout in Info.plist gives the other
    /// app a few seconds more, so it gets the error instead of a timeout.
    var timeout: TimeInterval = 55

    @objc func renderDiagramAsImage(_ pasteboard: NSPasteboard, userData: String?, error: AutoreleasingUnsafeMutablePointer<NSString?>) {
        report(to: error) {
            let item = try waitFor { try await self.imageItem(for: try Self.text(on: pasteboard)) }
            pasteboard.clearContents()
            pasteboard.writeObjects([item])
        }
    }

    @objc func copyDiagramAsImage(_ pasteboard: NSPasteboard, userData: String?, error: AutoreleasingUnsafeMutablePointer<NSString?>) {
        report(to: error) {
            let item = try waitFor { try await self.imageItem(for: try Self.text(on: pasteboard)) }
            clipboard.clearContents()
            clipboard.writeObjects([item])
        }
    }

    @objc func newDiagramFromSelection(_ pasteboard: NSPasteboard, userData: String?, error: AutoreleasingUnsafeMutablePointer<NSString?>) {
        report(to: error) {
            NewDocumentRequest.open(try Self.document(for: try Self.text(on: pasteboard)))
            if activatesApp { NSApp.activate() }
        }
    }

    /// The image of the diagram in the text, or of the first diagram in Markdown.
    func imageItem(for text: String) async throws -> NSPasteboardItem {
        guard let diagram = DetectedDocument(text: text).diagram else {
            throw ShortcutError(String(localized: "The selection has no PlantUML or Mermaid diagram."))
        }
        return try await actions.imageItem(source: diagram.source, renderer: diagram.renderer)
    }

    /// The document that New Diagram from Selection opens.
    static func document(for text: String) throws -> DiagramDocument {
        let detected = DetectedDocument(text: text)
        return DiagramDocument(text: detected.text, kind: detected.kind)
    }

    /// The text on the pasteboard that the other app sends. It is never blank.
    static func text(on pasteboard: NSPasteboard) throws -> String {
        guard let text = pasteboard.string(forType: .string), !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw ShortcutError(String(localized: "No text is selected."))
        }
        return text
    }

    /// Gives an error's message to the other app, which may show or log it.
    private func report(to error: AutoreleasingUnsafeMutablePointer<NSString?>, _ body: () throws -> Void) {
        do { try body() } catch let failure {
            error.pointee = failure.localizedDescription as NSString
        }
    }

    /// Waits for async work in a service method, which must return its result.
    /// The renderers need the main run loop, so it keeps running meanwhile.
    /// AppKit calls service methods from the run loop, so the nested run loop
    /// also runs the main actor's tasks. Called from a block on the main
    /// queue it cannot, so it then gives up after 20 turns of the run loop,
    /// about a second. It counts turns, not time: a run loop that can run the
    /// main queue runs it on each turn, also on a busy machine where a
    /// second of time may not be enough for one turn.
    private func waitFor<T>(_ operation: @escaping @MainActor () async throws -> T) throws -> T {
        let box = ResultBox<T>()
        DispatchQueue.main.async { box.mainQueueRuns = true }
        let task = Task { @MainActor in
            do { box.result = .success(try await operation()) } catch { box.result = .failure(error) }
        }
        let deadline = Date().addingTimeInterval(timeout)
        var turns = 0
        while box.result == nil, Date() < deadline, box.mainQueueRuns || turns < 20 {
            RunLoop.current.run(mode: .default, before: min(deadline, Date(timeIntervalSinceNow: 0.05)))
            turns += 1
        }
        guard let result = box.result else {
            task.cancel()
            throw ShortcutError(box.mainQueueRuns ? String(localized: "The diagram took too long to render.") : String(localized: "Diagram Studio could not render the diagram now."))
        }
        return try result.get()
    }
}

private final class ResultBox<T> {
    var result: Result<T, Error>?
    var mainQueueRuns = false
}
