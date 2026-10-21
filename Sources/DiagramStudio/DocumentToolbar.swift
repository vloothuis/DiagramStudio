import Foundation

/// The items that a document window's toolbar can show. View > Customize
/// Toolbar and the toolbar's context menu let users rearrange them and add
/// or remove them. AppKit saves the choice for each toolbar. Diagram files
/// and Markdown documents have their own toolbar, each with a calm default
/// set; the other items wait in the customisation palette. A Markdown
/// window also has the split view's own button that shows and hides the
/// outline.
enum DocumentToolbarItem: String, CaseIterable {
    // Diagram files.
    case renderer, zoom
    // Markdown documents.
    case textStyle, bold, italic, strikethrough, inlineCode, link
    case bulletList, numberedList, taskList, quote, table, horizontalRule
    case insertDiagram, insertPlantUML, insertMermaid, inspector
    // Both kinds.
    case copyDiagram, export, print, share

    /// A toolbar, saved under its own name.
    enum Toolbar: String, CaseIterable {
        case diagram, markdown

        init(isMarkdownDocument: Bool) { self = isMarkdownDocument ? .markdown : .diagram }

        /// The identifier under which AppKit saves the toolbar's items.
        var id: String { "DiagramStudio.\(rawValue)" }
    }

    /// The toolbar's items in their default order, the shown and the hidden.
    static func items(in toolbar: Toolbar) -> [DocumentToolbarItem] {
        switch toolbar {
        case .diagram: [.renderer, .zoom, .copyDiagram, .export, .print, .share]
        case .markdown: [.textStyle, .bold, .italic, .strikethrough, .inlineCode, .link,
                         .bulletList, .numberedList, .taskList, .quote, .table, .horizontalRule,
                         .insertDiagram, .insertPlantUML, .insertMermaid, .copyDiagram, .export, .print, .inspector, .share]
        }
    }

    /// The items that a new toolbar shows. A Markdown window keeps the
    /// common formatting, so Share stays visible in a narrow window.
    static func defaultItems(in toolbar: Toolbar) -> [DocumentToolbarItem] {
        switch toolbar {
        case .diagram: [.renderer, .export, .share]
        case .markdown: [.textStyle, .bold, .italic, .link, .bulletList, .table, .insertDiagram, .inspector, .share]
        }
    }

    func isShownByDefault(in toolbar: Toolbar) -> Bool { Self.defaultItems(in: toolbar).contains(self) }

    /// The name in the toolbar's Icon and Text mode, in the palette and for
    /// VoiceOver.
    var title: String {
        switch self {
        case .renderer: "Renderer"
        case .zoom: "Zoom"
        case .textStyle: "Text Style"
        case .bold: "Bold"
        case .italic: "Italic"
        case .strikethrough: "Strikethrough"
        case .inlineCode: "Inline Code"
        case .link: "Link"
        case .bulletList: "Bulleted List"
        case .numberedList: "Numbered List"
        case .taskList: "Task List"
        case .quote: "Block Quote"
        case .table: "Table"
        case .horizontalRule: "Horizontal Rule"
        case .insertDiagram: "Insert Diagram"
        case .insertPlantUML: "PlantUML"
        case .insertMermaid: "Mermaid"
        case .inspector: "Inspector"
        case .copyDiagram: "Copy Diagram"
        case .export: "Export"
        case .print: "Print"
        case .share: "Share"
        }
    }

    /// The SF Symbol of the item.
    var symbol: String {
        switch self {
        case .renderer: "wand.and.stars"
        case .zoom: "plus.magnifyingglass"
        case .textStyle: "textformat"
        case .bold: "bold"
        case .italic: "italic"
        case .strikethrough: "strikethrough"
        case .inlineCode: "chevron.left.forwardslash.chevron.right"
        case .link: "link"
        case .bulletList: "list.bullet"
        case .numberedList: "list.number"
        case .taskList: "checklist"
        case .quote: "text.quote"
        case .table: "tablecells"
        case .horizontalRule: "minus"
        case .insertDiagram, .insertPlantUML: "point.3.connected.trianglepath.dotted"
        case .insertMermaid: "flowchart"
        case .inspector: "sidebar.right"
        case .copyDiagram: "doc.on.doc"
        case .export: "arrow.up.doc"
        case .print: "printer"
        case .share: "square.and.arrow.up"
        }
    }

    /// The tooltip.
    var help: String {
        switch self {
        case .renderer: "Choose the engine that renders the diagram"
        case .zoom: "Zoom the preview out or in"
        case .textStyle: "Text style"
        case .bold, .italic, .strikethrough, .link: title
        case .inlineCode: "Inline code"
        case .bulletList: "Bulleted list"
        case .numberedList: "Numbered list"
        case .taskList: "Task list"
        case .quote: "Block quote"
        case .table: "Insert or edit a GFM table"
        case .horizontalRule: "Horizontal rule"
        case .insertDiagram: "Insert a ready-to-render diagram"
        case .insertPlantUML: "Insert a ready-to-render PlantUML diagram"
        case .insertMermaid: "Insert a ready-to-render Mermaid diagram"
        case .inspector: "Show or hide the inspector"
        case .copyDiagram: "Copy the diagram as an image"
        case .export: "Export the diagram or the document"
        case .print: "Print the document"
        case .share: "Share the document or the diagram"
        }
    }
}
