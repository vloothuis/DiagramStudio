import AppKit
import Testing
@testable import DiagramStudio

/// Each toolbar lists its items once, and its defaults come from that list.
@Test func toolbarDefaultsAreAvailableItems() {
    for toolbar in DocumentToolbarItem.Toolbar.allCases {
        let items = DocumentToolbarItem.items(in: toolbar)
        #expect(Set(items).count == items.count)
        #expect(DocumentToolbarItem.defaultItems(in: toolbar).allSatisfy(items.contains))
        // The defaults keep the order of the full list.
        #expect(items.filter { $0.isShownByDefault(in: toolbar) } == DocumentToolbarItem.defaultItems(in: toolbar))
        #expect(DocumentToolbarItem.defaultItems(in: toolbar).last == .share)
    }
    // Every item is in at least one toolbar.
    let used = Set(DocumentToolbarItem.Toolbar.allCases.flatMap(DocumentToolbarItem.items))
    #expect(used == Set(DocumentToolbarItem.allCases))
}

/// Diagram files have the renderer and zoom; Markdown documents have the
/// formatting. Both have Copy Diagram, Export, Print and Share.
@Test func toolbarItemsFollowTheDocumentKind() {
    let diagram = DocumentToolbarItem.items(in: .diagram), markdown = DocumentToolbarItem.items(in: .markdown)
    #expect(diagram.contains(.renderer) && diagram.contains(.zoom) && !diagram.contains(.bold))
    #expect(markdown.contains(.bold) && markdown.contains(.inspector) && !markdown.contains(.renderer))
    for item in [DocumentToolbarItem.copyDiagram, .export, .print, .share] {
        #expect(diagram.contains(item) && markdown.contains(item))
    }
    #expect(DocumentToolbarItem.Toolbar(isMarkdownDocument: true) == .markdown)
    #expect(DocumentToolbarItem.Toolbar(isMarkdownDocument: false).id == "DiagramStudio.diagram")
}

/// The Markdown window starts calm: the rarer formats wait in the palette.
@Test func markdownDefaultsAreCalm() {
    let defaults = DocumentToolbarItem.defaultItems(in: .markdown)
    #expect(defaults.count <= 10)
    for item in [DocumentToolbarItem.strikethrough, .inlineCode, .numberedList, .taskList, .quote, .horizontalRule, .insertPlantUML, .insertMermaid] {
        #expect(!defaults.contains(item))
    }
}

/// Every item has a title for Icon and Text mode and VoiceOver, a symbol
/// that exists, and a tooltip. Titles are unique within a toolbar.
@Test func toolbarItemsHaveLabels() {
    for item in DocumentToolbarItem.allCases {
        #expect(!item.title.isEmpty)
        #expect(!item.help.isEmpty)
        #expect(NSImage(systemSymbolName: item.symbol, accessibilityDescription: nil) != nil, "\(item.symbol)")
    }
    for toolbar in DocumentToolbarItem.Toolbar.allCases {
        let titles = DocumentToolbarItem.items(in: toolbar).map(\.title)
        #expect(Set(titles).count == titles.count)
    }
}
