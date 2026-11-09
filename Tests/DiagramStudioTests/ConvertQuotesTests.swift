import Foundation
import Testing
@testable import DiagramStudio

private let repository = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

/// Each quote style is a command of the page with an undo name.
@Test func quoteStylesMatchThePage() throws {
    let page = try String(contentsOf: repository.appendingPathComponent("WebEditor/src/main.js"), encoding: .utf8)
    let undoNames = try String(contentsOf: repository.appendingPathComponent("WebEditor/src/undo-history.js"), encoding: .utf8)
    for style in QuoteStyle.allCases {
        #expect(page.contains("name === '\(style.rawValue)'"), "\(style.rawValue) is not a command of the page")
        #expect(undoNames.contains("\(style.rawValue): '"), "\(style.rawValue) has no undo name")
    }
}

