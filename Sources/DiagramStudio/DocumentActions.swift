import SwiftUI

/// The commands of one document window and the state they depend on. Each
/// window publishes its actions as a focused scene value, so a menu command
/// acts on the key window only and is disabled when no document window is
/// key. Other entry points, such as App Intents, can call the same actions.
struct DocumentActions {
    var isMarkdownDocument: Bool
    /// The renderer of a diagram file's preview.
    var selectedRenderer: String
    var canCopyDiagram: Bool
    var canPrint: Bool
    /// Whether the document has a file to share. Untitled documents have none.
    var canShareDocument: Bool
    /// Whether the document is Markdown, which can be shared as a PDF or
    /// Word file. An empty document reports that it has nothing to share.
    var canShareMarkdown: Bool
    /// Whether the inspector is open, for example with a selected diagram.
    var canReturnToDocument: Bool
    /// Whether View > Expand Diagram has a diagram to expand: a diagram
    /// file, or the selected or hovered diagram of a Markdown document.
    var canExpandDiagram: Bool
    /// Whether a diagram fills the editor area, so the command collapses it.
    var isDiagramExpanded: Bool
    /// The zoom of a diagram file's preview, or nil when no diagram shows.
    /// See `PreviewZoom`.
    var previewZoom: CGFloat?
    /// The scale that Fit shows in the preview. Zoom In and Zoom Out start
    /// from it.
    var previewFitScale: CGFloat = PreviewZoom.actualSize
    /// What the table commands can do at the Markdown editor's cursor, or
    /// nil when the cursor is not in a table or the editor cannot format.
    var markdownTable: MarkdownTableState?
    /// Whether Insert Table can add a table: in a Markdown document that
    /// can be formatted, outside a table.
    var canInsertTable = false
    /// Whether a script from the Scripts menu can run: the editor is ready
    /// and no other script runs in the window.
    var canRunScripts = false
    /// Whether Edit > Convert to Smart Quotes and Convert to Straight Quotes
    /// can run: in a Markdown document whose editor can be formatted.
    var canConvertQuotes = false

    var export: @MainActor (DiagramExporter.Kind) -> Void
    /// Copies the diagram file, or the selected diagram, as an image.
    var copyDiagram: @MainActor () -> Void
    /// The window's copy destination, and Edit > Copy for <destination>.
    var copyDestination: CopyDestination = .github
    var setCopyDestination: @MainActor (CopyDestination) -> Void = { _ in }
    var copyForDestination: @MainActor () -> Void = {}
    var pageSetup: @MainActor () -> Void
    var print: @MainActor () -> Void
    var selectRenderer: @MainActor (String) -> Void
    /// Closes the inspector, which ends the diagram selection.
    var returnToDocument: @MainActor () -> Void
    var setPreviewZoom: @MainActor (CGFloat) -> Void
    /// Expands the diagram that `canExpandDiagram` names, or collapses the
    /// expanded diagram.
    var toggleDiagramExpansion: @MainActor () -> Void
    /// Shows the share picker for the document or the diagram that Copy
    /// Diagram copies.
    var share: @MainActor (DiagramShare.Item) -> Void
    /// Runs a command on the table with the Markdown editor's cursor.
    var runTableCommand: @MainActor (MarkdownTableCommand) -> Void = { _ in }
    /// Inserts an empty table at the Markdown editor's cursor.
    var insertTable: @MainActor (MarkdownTableSize) -> Void = { _ in }
    /// Runs a script on the selection, or on the whole document.
    var runScript: @MainActor (TextScript) -> Void = { _ in }
    /// Converts the quotes of the selection, or of the whole document.
    var convertQuotes: @MainActor (QuoteStyle) -> Void = { _ in }
    /// Selects the next (1) or previous (-1) finding of the checkers.
    var revealFinding: @MainActor (Int) -> Void = { _ in }
    /// Whether the inspector shows the findings panel.
    var showsFindings = false
    /// Shows the inspector with the findings panel, or hides it.
    var toggleFindings: @MainActor () -> Void = {}
    /// File > Export > Findings Report: saves the findings and the
    /// readability summary as Markdown or CSV.
    var exportFindingsReport: @MainActor () -> Void = {}
    /// The Assistant menu's commands.
    var assistant = AssistantActions()
    /// Whether File > Share Live View can show the sheet: a diagram file, in a
    /// build with the Tin Can SDK. See `LiveView`.
    var canShareLiveView = false
    /// Whether this window's diagram is shared as a live view.
    var isSharingLiveView = false
    /// Shows the Share Live View sheet.
    var showLiveView: @MainActor () -> Void = {}
    /// Whether `diagramstudio wait` waits for this document.
    var isAgentWaiting = false
    /// File > Done, Hand Back to Agent.
    var handBack: @MainActor () -> Void = {}

    func canShare(_ item: DiagramShare.Item) -> Bool {
        switch item {
        case .document: return canShareDocument
        case .documentPDF, .documentWord: return canShareMarkdown && DiagramShare.Item.available.contains(item)
        case .diagramPNG, .diagramPDF: return canCopyDiagram
        }
    }
}

/// The commands of the Assistant menu for the key window.
struct AssistantActions {
    var isConfigured = false
    var canSuggestFix = false
    var canDescribe = false
    /// Whether the Markdown editor can take words and sentences.
    var canWrite = false
    var canCheck = false
    var canSuggestNextWords = false
    var suggestFix: @MainActor () -> Void = {}
    /// Diagram from Description, or from the selection when true.
    var describeDiagram: @MainActor (Bool) -> Void = { _ in }
    var suggestWords: @MainActor () -> Void = {}
    var helpWithSentence: @MainActor () -> Void = {}
    var suggestNextWords: @MainActor () -> Void = {}
    var runChecker: @MainActor () -> Void = {}
    var showPlan: @MainActor () -> Void = {}
    /// Edit > Add Comment, which needs the Markdown editor; see CommentSession.
    var canAddComment = false
    var addComment: @MainActor () -> Void = {}
    /// Whether Review Document can open its sheet.
    var canReview = false
    var review: @MainActor () -> Void = {}
    /// Whether Diagram Actions has a diagram to work on.
    var canRunDiagramAction = false
    /// The actions that the user wrote in Settings.
    var customDiagramActions: [DiagramAction] = []
    var runDiagramAction: @MainActor (DiagramAction) -> Void = { _ in }
}

private struct DocumentActionsKey: FocusedValueKey {
    typealias Value = DocumentActions
}

extension FocusedValues {
    /// The actions of the key document window, or nil when none is key.
    var documentActions: DocumentActions? {
        get { self[DocumentActionsKey.self] }
        set { self[DocumentActionsKey.self] = newValue }
    }
}
