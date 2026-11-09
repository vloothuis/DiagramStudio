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
    case findings, copyDiagram, export, print, share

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
        case .diagram: [.renderer, .zoom, .copyDiagram, .export, .print, .findings, .share]
        case .markdown: [.textStyle, .bold, .italic, .strikethrough, .inlineCode, .link,
                         .bulletList, .numberedList, .taskList, .quote, .table, .horizontalRule,
                         .insertDiagram, .insertPlantUML, .insertMermaid, .copyDiagram, .export, .print, .inspector, .findings, .share]
        }
    }

    /// The items that a new toolbar shows. A Markdown window keeps the
    /// common formatting, so Share stays visible in a narrow window.
    static func defaultItems(in toolbar: Toolbar) -> [DocumentToolbarItem] {
        switch toolbar {
        case .diagram: [.renderer, .export, .share]
        case .markdown: [.textStyle, .bold, .italic, .link, .bulletList, .numberedList, .table, .insertDiagram, .inspector, .share]
        }
    }

    func isShownByDefault(in toolbar: Toolbar) -> Bool { Self.defaultItems(in: toolbar).contains(self) }

    /// The name in the toolbar's Icon and Text mode, in the palette and for
    /// VoiceOver.
    var title: String {
        switch self {
        case .renderer: String(localized: "Renderer")
        case .zoom: String(localized: "Zoom")
        case .textStyle: String(localized: "Text Style")
        case .bold: String(localized: "Bold")
        case .italic: String(localized: "Italic")
        case .strikethrough: String(localized: "Strikethrough")
        case .inlineCode: String(localized: "Inline Code")
        case .link: String(localized: "Link")
        case .bulletList: String(localized: "Bulleted List")
        case .numberedList: String(localized: "Numbered List")
        case .taskList: String(localized: "Task List")
        case .quote: String(localized: "Block Quote")
        case .table: String(localized: "Table")
        case .horizontalRule: String(localized: "Horizontal Rule")
        case .insertDiagram: String(localized: "Insert Diagram")
        case .insertPlantUML: String(localized: "PlantUML")
        case .insertMermaid: String(localized: "Mermaid")
        case .inspector: String(localized: "Inspector")
        case .findings: String(localized: "Findings")
        case .copyDiagram: String(localized: "Copy Diagram")
        case .export: String(localized: "Export")
        case .print: String(localized: "Print")
        case .share: String(localized: "Share")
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
        case .findings: "text.badge.checkmark"
        case .copyDiagram: "doc.on.doc"
        case .export: "arrow.up.doc"
        case .print: "printer"
        case .share: "square.and.arrow.up"
        }
    }

    /// The tooltip.
    var help: String {
        switch self {
        case .renderer: String(localized: "Choose the engine that renders the diagram")
        case .zoom: String(localized: "Zoom the preview out or in")
        case .textStyle: String(localized: "Text style")
        case .bold, .italic, .strikethrough, .link: title
        case .inlineCode: String(localized: "Inline code")
        case .bulletList: String(localized: "Bulleted list")
        case .numberedList: String(localized: "Numbered list")
        case .taskList: String(localized: "Task list")
        case .quote: String(localized: "Block quote")
        case .table: String(localized: "Insert or edit a GFM table")
        case .horizontalRule: String(localized: "Horizontal rule")
        case .insertDiagram: String(localized: "Insert a ready-to-render diagram")
        case .insertPlantUML: String(localized: "Insert a ready-to-render PlantUML diagram")
        case .insertMermaid: String(localized: "Insert a ready-to-render Mermaid diagram")
        case .inspector: String(localized: "Show or hide the inspector")
        case .findings: String(localized: "Show or hide the findings of the checks")
        case .copyDiagram: String(localized: "Copy the diagram as an image")
        case .export: String(localized: "Export the diagram or the document")
        case .print: String(localized: "Print the document")
        case .share: String(localized: "Share the document or the diagram")
        }
    }
}
