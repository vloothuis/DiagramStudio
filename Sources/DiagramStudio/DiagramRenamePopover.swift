import AppKit
import DiagramStudioCore
import WebKit

/// The field that a double-click on a diagram element shows, to rename the
/// element in the source. See `DiagramRename`.
@MainActor
enum DiagramRenamePopover {
    private static var current: NSPopover?

    /// Shows the field at `point` in `view`. `commit` gets the new name and
    /// returns an error message, or nil when the rename is done.
    static func show(_ target: DiagramRename, at point: NSPoint, in view: NSView, commit: @escaping (String) async -> String?) {
        current?.close()
        let controller = FieldController(name: target.currentName, commit: commit)
        let popover = NSPopover()
        popover.behavior = .transient
        popover.contentViewController = controller
        controller.popover = popover
        current = popover
        popover.show(relativeTo: NSRect(x: point.x - 2, y: point.y - 2, width: 4, height: 4), of: view, preferredEdge: .maxY)
    }

    /// Renames the element in the source editor as one undo step, named
    /// Rename. Returns an error message, or nil when it is done.
    static func apply(_ target: DiagramRename, to name: String, source: String, renderer: String, editor: WKWebView?) async -> String? {
        switch target.renamed(in: source, to: name, renderer: renderer) {
        case .failure(.unchanged):
            return nil
        case .failure(.nameInUse):
            return String(localized: "Another element is already named \(name.trimmingCharacters(in: .whitespaces)).")
        case .failure(.invalidName):
            return target.label == nil
                ? String(localized: "Use letters, digits and underscores, starting with a letter.")
                : String(localized: "The name cannot have line breaks or characters that end the label.")
        case .success(let text):
            guard let editor else { return String(localized: "The diagram changed, so it was not renamed.") }
            // The name goes in as an argument, never as script text.
            let result = try? await editor.callAsyncJavaScript("return window.diagramStudio?.replaceText?.(expected, text, name) ?? 'documentChanged'",
                                                               arguments: ["expected": source, "text": text, "name": "Rename"], // Not localised: undo name
                                                               contentWorld: .page) as? String
            return result == "changed" ? nil : String(localized: "The diagram changed, so it was not renamed.")
        }
    }

    private final class FieldController: NSViewController, NSTextFieldDelegate {
        weak var popover: NSPopover?
        private let name: String
        private let commit: (String) async -> String?
        private let field = NSTextField()
        private let message = NSTextField(wrappingLabelWithString: "")

        init(name: String, commit: @escaping (String) async -> String?) {
            self.name = name
            self.commit = commit
            super.init(nibName: nil, bundle: nil)
        }

        required init?(coder: NSCoder) { nil }

        override func loadView() {
            field.stringValue = name
            field.placeholderString = name
            field.setAccessibilityLabel(String(localized: "New name"))
            field.target = self
            field.action = #selector(rename)
            message.textColor = .secondaryLabelColor
            message.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
            message.isHidden = true
            let title = NSTextField(labelWithString: String(localized: "Rename"))
            title.font = .boldSystemFont(ofSize: NSFont.systemFontSize)
            let stack = NSStackView(views: [title, field, message])
            stack.orientation = .vertical
            stack.alignment = .leading
            stack.edgeInsets = NSEdgeInsets(top: 10, left: 12, bottom: 10, right: 12)
            field.widthAnchor.constraint(equalToConstant: 220).isActive = true
            message.preferredMaxLayoutWidth = 220
            view = stack
        }

        override func viewDidAppear() {
            super.viewDidAppear()
            view.window?.makeFirstResponder(field)
            field.currentEditor()?.selectAll(nil)
        }

        @objc private func rename() {
            let value = field.stringValue
            Task { @MainActor in
                if let error = await commit(value) {
                    message.stringValue = error
                    message.isHidden = false
                    NSAccessibility.post(element: field, notification: .announcementRequested, userInfo: [.announcement: error])
                } else {
                    popover?.close()
                }
            }
        }
    }
}
