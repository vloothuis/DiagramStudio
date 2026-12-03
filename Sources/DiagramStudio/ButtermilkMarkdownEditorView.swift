#if canImport(ButtermilkView)
import AppKit
import ButtermilkCore
import ButtermilkMarkdown
import ButtermilkView
import DiagramStudioCore
import SwiftUI

/// Whether Markdown documents open in the native Buttermilk editor instead of
/// Milkdown. Off by default; set the `UseButtermilkEditor` default to try it.
/// Diagram blocks show rendered previews and open their source on a click.
enum ButtermilkEditorSetting {
    static let key = "UseButtermilkEditor"

    static func applies(to markdown: String) -> Bool {
        UserDefaults.standard.bool(forKey: key)
    }
}

/// Renders diagram previews for Buttermilk through the document model, and
/// turns the PDF into an image.
@MainActor final class ButtermilkDiagramRenderer: DiagramImageRenderer {
    /// The largest side, in points, that a preview image is drawn at.
    static let maxSide: CGFloat = 4096
    var render: @MainActor (_ source: String, _ renderer: String) async throws -> Data

    init(render: @escaping @MainActor (String, String) async throws -> Data) { self.render = render }

    func image(for source: String, language: String) async throws -> NSImage {
        let pdf = try await render(source, language == "puml" ? "plantuml" : language)
        guard let image = NSImage(data: pdf), image.size.width > 0, image.size.height > 0 else {
            throw RendererError.renderFailed(String(localized: "The diagram image could not be read."))
        }
        let scale = min(1, Self.maxSide / max(image.size.width, image.size.height))
        image.size = NSSize(width: image.size.width * scale, height: image.size.height * scale)
        return image
    }
}

struct ButtermilkMarkdownEditorView: NSViewRepresentable {
    let markdown: String
    var historyID = 0
    let command: String
    let commandPayload: String
    let commandSequence: Int
    var textScale = 1.0
    let onFormattingState: (MarkdownFormattingState) -> Void
    let onChange: (_ text: String, _ isUndoOrRedo: Bool) -> Void
    let onError: (String) -> Void
    let onReady: () -> Void
    let renderDiagram: @MainActor (_ source: String, _ renderer: String) async throws -> Data

    static let converter = MarkdownConverter()

    func makeCoordinator() -> Coordinator { Coordinator(parent: self) }

    func makeNSView(context: Context) -> NSScrollView {
        let coordinator = context.coordinator
        let textView = ButtermilkTextView(state: coordinator.makeState(markdown), theme: Self.theme(textScale))
        textView.drawsBackground = false
        textView.minSize = .zero
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude)
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = .width
        textView.textContainerInset = NSSize(width: 24, height: 20)
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        scroll.hasHorizontalScroller = false
        scroll.documentView = textView
        // The text view starts at the scroll view's width, so autoresizing
        // keeps it that wide and it never scrolls sideways.
        textView.frame = NSRect(origin: .zero, size: scroll.contentSize)
        coordinator.connect(textView)
        DispatchQueue.main.async { onReady() }
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        let coordinator = context.coordinator
        coordinator.parent = self
        guard let textView = coordinator.textView else { return }
        if coordinator.historyID != historyID {
            coordinator.historyID = historyID
            coordinator.load(markdown)
        } else if markdown != coordinator.lastMarkdown {
            coordinator.load(markdown)
        }
        if coordinator.textScale != textScale {
            coordinator.textScale = textScale
            textView.core.renderer.theme = Self.theme(textScale)
            textView.core.update(textView.core.state)
        }
        if coordinator.commandSequence != commandSequence {
            coordinator.commandSequence = commandSequence
            coordinator.run(command, payload: commandPayload)
        }
    }

    static func theme(_ scale: Double) -> Theme {
        var theme = Theme.standard
        let size = NSFont.systemFontSize * 1.15 * scale
        theme.font = NSFont.systemFont(ofSize: size)
        theme.codeFont = NSFont.monospacedSystemFont(ofSize: size * 0.92, weight: .regular)
        return theme
    }

    @MainActor
    final class Coordinator {
        var parent: ButtermilkMarkdownEditorView
        weak var textView: ButtermilkTextView?
        var historyID: Int
        var commandSequence: Int
        var textScale: Double
        /// The text last loaded or reported, so updates with the same text do nothing.
        var lastMarkdown = ""
        private var isLoading = false

        init(parent: ButtermilkMarkdownEditorView) {
            self.parent = parent
            historyID = parent.historyID
            commandSequence = parent.commandSequence
            textScale = parent.textScale
        }

        var schema: Schema { ButtermilkMarkdownEditorView.converter.schema }

        func makeState(_ markdown: String) -> EditorState {
            lastMarkdown = markdown
            do {
                let doc = try ButtermilkMarkdownEditorView.converter.parse(markdown)
                return try EditorState.create(.init(doc: doc, plugins: Self.plugins(schema)))
            } catch {
                parent.onError(String(localized: "Buttermilk could not read this document: \(error.localizedDescription)"))
                return try! EditorState.create(.init(schema: schema, plugins: Self.plugins(schema)))
            }
        }

        func connect(_ textView: ButtermilkTextView) {
            self.textView = textView
            textView.core.onChangeObservers.append { [weak self] new, old in
                MainActor.assumeIsolated { self?.changed(from: old, to: new) }
            }
            installDiagramBlocks()
            reportFormatting(textView.core.state)
        }

        lazy var diagramRenderer = ButtermilkDiagramRenderer(render: parent.renderDiagram)

        /// Shows diagram blocks as rendered previews that open their source on a click.
        func installDiagramBlocks() {
            guard let textView else { return }
            var blocks = DiagramBlocks(languages: ["plantuml", "puml", "mermaid", "d2"])
            blocks.renderer = diagramRenderer
            blocks.install(on: textView.core)
        }

        /// Replaces the document, as after Revert. This starts a new undo history.
        func load(_ markdown: String) {
            guard let textView else { return }
            isLoading = true
            textView.core.update(makeState(markdown))
            installDiagramBlocks()
            isLoading = false
            reportFormatting(textView.core.state)
        }

        private func changed(from old: EditorState, to new: EditorState) {
            reportFormatting(new)
            guard !isLoading, old.doc !== new.doc else { return }
            let text = ButtermilkMarkdownEditorView.converter.serialize(new.doc)
            guard text != lastMarkdown else { return }
            lastMarkdown = text
            let isUndoOrRedo = History.undoDepth(new) < History.undoDepth(old) || History.redoDepth(new) < History.redoDepth(old)
            parent.onChange(text, isUndoOrRedo)
        }

        func run(_ name: String, payload: String) {
            guard let core = textView?.core, let command = command(name, payload: payload) else { return }
            _ = core.run(command)
            textView?.window?.makeFirstResponder(textView)
        }

        private func command(_ name: String, payload: String) -> Command? {
            let n = schema.nodes, m = schema.marks
            if let table = MarkdownTableCommand(rawValue: name) { return Self.tableCommand(table) }
            switch name {
            case "bold": return Commands.toggleMark(m["strong"]!)
            case "italic": return Commands.toggleMark(m["em"]!)
            case "strikethrough": return Commands.toggleMark(m["strike_through"]!)
            case "inlineCode": return Commands.toggleMark(m["code"]!)
            case "link":
                return payload.isEmpty ? nil : Commands.toggleMark(m["link"]!, attrs: ["href": .string(payload)])
            case "heading":
                return Commands.setBlockType(n["heading"]!, attrs: ["level": .number(Double(payload) ?? 1)])
            case "paragraph": return Commands.setBlockType(n["paragraph"]!)
            case "codeBlock": return Commands.setBlockType(n["code_block"]!)
            case "bulletList": return ListCommands.wrapInList(n["bullet_list"]!)
            case "orderedList": return ListCommands.wrapInList(n["ordered_list"]!)
            case "taskList":
                return ListCommands.wrapInList(n["bullet_list"]!)
            case "quote": return Commands.wrapIn(n["blockquote"]!)
            case "horizontalRule":
                return { state, dispatch, _ in
                    guard let rule = try? n["horizontal_rule"]!.create(), let tr = try? state.tr.replaceSelectionWith(rule) else { return false }
                    dispatch?(tr.scrollIntoView())
                    return true
                }
            case "insertTable": return GFMTableCommands.insertTable(payload)
            case "undo": return History.undo
            case "redo": return History.redo
            default: return nil
            }
        }

        static func tableCommand(_ command: MarkdownTableCommand) -> Command {
            switch command {
            case .insertRowAbove: GFMTableCommands.insertRowAbove
            case .insertRowBelow: GFMTableCommands.insertRowBelow
            case .insertColumnLeft: GFMTableCommands.insertColumnLeft
            case .insertColumnRight: GFMTableCommands.insertColumnRight
            case .deleteRow: GFMTableCommands.deleteRow
            case .deleteColumn: GFMTableCommands.deleteColumn
            case .deleteTable: GFMTableCommands.deleteTable
            case .moveRowUp: GFMTableCommands.moveRowUp
            case .moveRowDown: GFMTableCommands.moveRowDown
            case .moveColumnLeft: GFMTableCommands.moveColumnLeft
            case .moveColumnRight: GFMTableCommands.moveColumnRight
            case .alignLeft: GFMTableCommands.alignLeft
            case .alignCenter: GFMTableCommands.alignCenter
            case .alignRight: GFMTableCommands.alignRight
            }
        }

        private func reportFormatting(_ state: EditorState) {
            parent.onFormattingState(Self.formatting(state))
        }

        static func formatting(_ state: EditorState) -> MarkdownFormattingState {
            var result = MarkdownFormattingState()
            let selection = state.selection, from = selection.resolvedFrom
            let marks = state.schema.marks
            func active(_ name: String) -> Bool {
                guard let type = marks[name] else { return false }
                if selection.isEmpty { return type.isInSet(state.storedMarks ?? from.marks()) != nil }
                return state.doc.rangeHasMark(selection.from, selection.to, type)
            }
            result.bold = active("strong")
            result.italic = active("em")
            result.strikethrough = active("strike_through")
            result.inlineCode = active("code")
            result.link = active("link")
            let parent = from.parent
            switch parent.type.name {
            case "heading":
                if case .number(let level) = parent.attrs["level"] { result.blockStyle = "heading\(Int(level))" }
            case "code_block": result.blockStyle = "codeBlock"
            default: result.blockStyle = "paragraph"
            }
            for depth in stride(from: from.depth, through: 0, by: -1) {
                switch from.node(depth).type.name {
                case "bullet_list": result.bulletList = true
                case "ordered_list": result.orderedList = true
                case "blockquote": result.blockquote = true
                case "list_item":
                    if case .bool = from.node(depth).attrs["checked"] { result.taskList = true }
                default: break
                }
            }
            if let table = GFMTableCommands.tableState(state) {
                result.inTable = true
                result.table = MarkdownTableState(canInsertRowAbove: table.canInsertRowAbove, canDeleteRow: table.canDeleteRow, canDeleteColumn: table.canDeleteColumn,
                                                  canMoveRowUp: table.canMoveRowUp, canMoveRowDown: table.canMoveRowDown,
                                                  canMoveColumnLeft: table.canMoveColumnLeft, canMoveColumnRight: table.canMoveColumnRight,
                                                  alignment: table.alignment)
            }
            return result
        }

        static func plugins(_ s: Schema) -> [Plugin] {
            let n = s.nodes, m = s.marks
            let rules: [InputRule] = [
                InputRules.textblockTypeRule("^(#{1,6})\\s$", n["heading"]!, attrs: { ["level": .number(Double($0[1]!.count))] }),
                InputRules.wrappingRule("^\\s*>\\s$", n["blockquote"]!),
                InputRules.wrappingRule("^\\s*([-+*])\\s$", n["bullet_list"]!),
                InputRules.wrappingRule("^(\\d+)\\.\\s$", n["ordered_list"]!, attrs: { ["order": .number(Double($0[1]!) ?? 1)] }),
                InputRules.textblockTypeRule("^```$", n["code_block"]!),
            ]
            let item = n["list_item"]!
            let keys: [String: Command] = [
                "Mod-z": History.undo, "Shift-Mod-z": History.redo,
                "Backspace": InputRules.undoInputRule, // Not localised: a key name
                "Mod-b": Commands.toggleMark(m["strong"]!),
                "Mod-i": Commands.toggleMark(m["em"]!),
                "Mod-e": Commands.toggleMark(m["code"]!),
                "Enter": ListCommands.splitListItem(item), // Not localised: a key name
                "Tab": Commands.chain(GFMTableCommands.nextCell, ListCommands.sinkListItem(item)), // Not localised: a key name
                "Shift-Tab": Commands.chain(GFMTableCommands.previousCell, ListCommands.liftListItem(item)),
            ]
            return [InputRules.plugin(rules), SmartQuotes.plugin(), TypingStyle.plugin(), History.plugin(),
                    Keymap.plugin(keys), KillRing.plugin(), Keymap.plugin(KillRing.keymap),
                    Tables.editing(), GapCursor.plugin()]
        }
    }
}
#endif
