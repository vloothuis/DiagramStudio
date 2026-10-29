import AppKit
import SwiftUI
import Testing
@testable import DiagramStudio
import DiagramStudioCore

/// Lays out the Acknowledgements window off screen, without showing it.
@MainActor
struct AcknowledgementsViewTests {
    /// The window's views of a class, in the order of the view tree.
    static func views<T: NSView>(_ type: T.Type, in view: NSView) -> [T] {
        (view as? T).map { [$0] } ?? [] + view.subviews.flatMap { views(type, in: $0) }
    }

    static func window(selection: AcknowledgementsView.Item? = nil) async throws -> NSWindow {
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 820, height: 560), styleMask: [.titled, .resizable, .closable, .fullSizeContentView], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentViewController = NSHostingController(rootView: AcknowledgementsView(initialSelection: selection))
        window.setContentSize(CGSize(width: 820, height: 560))
        // The view loads the notices in a task.
        for _ in 0..<100 {
            window.contentView?.layoutSubtreeIfNeeded()
            if views(NSTextView.self, in: window.contentView!).contains(where: { ($0.textStorage?.length ?? 0) > 0 }) { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        window.contentView?.layoutSubtreeIfNeeded()
        return window
    }

    /// The licence text and the sidebar stay inside the window, also for
    /// the longest texts, so the header above the text stays visible.
    @Test(arguments: [AcknowledgementsView.Item.group("Mermaid"), .group("PlantUML"), .component("elkjs"), .component("pandoc"), .component("d3")])
    func keepsTheContentInTheWindow(selection: AcknowledgementsView.Item) async throws {
        let window = try await Self.window(selection: selection)
        defer { window.close() }
        let content = try #require(window.contentView)
        let text = try #require(Self.views(NSTextView.self, in: content).first { ($0.textStorage?.length ?? 0) > 0 })
        let scrollView = try #require(text.enclosingScrollView)
        let frame = scrollView.convert(scrollView.bounds, to: content)
        #expect(frame.minY >= -1 && frame.maxY <= content.bounds.height + 1, "\(frame) in \(content.bounds)")
        #expect(frame.height > 100 && frame.height < content.bounds.height - 100, "\(frame): the header has no room")
        let outline = try #require(Self.views(NSOutlineView.self, in: content).first?.enclosingScrollView)
        let sidebar = outline.convert(outline.bounds, to: content)
        #expect(sidebar.minY >= -1 && sidebar.maxY <= content.bounds.height + 1, "\(sidebar) in \(content.bounds)")
    }

    /// Selecting a row builds its text and lays out the visible part only,
    /// quickly, also for the longest texts. Building them took 300 ms before.
    /// The first text that a text view shows also loads fonts and sets up
    /// TextKit, which took 200 ms on its own, so one text is shown before
    /// the timing starts. A moment of load on a busy test machine can slow
    /// one run, so a text that is too slow is timed again, up to three
    /// times, and its best time counts. A real slowdown is slow each time.
    @Test func showsTextsQuickly() throws {
        let catalog = try ThirdPartyNotices.catalog()
        let scrollView = NSTextView.scrollableTextView()
        scrollView.frame = CGRect(x: 0, y: 0, width: 560, height: 420)
        let textView = try #require(scrollView.documentView as? NSTextView)
        let texts = catalog.groups.map { group in { LicenseDocument.group(group, catalog: catalog) } }
            + catalog.notices.map { notice in { LicenseDocument.component(notice) } }
        let limit = Duration.milliseconds(150)
        func show(_ text: () -> NSAttributedString) -> Duration {
            ContinuousClock().measure {
                textView.textStorage?.setAttributedString(text())
                scrollView.layoutSubtreeIfNeeded()
                textView.displayIfNeeded()
            }
        }
        // TextKit 2 lays out only what is visible.
        #expect(textView.textLayoutManager != nil)
        if let first = texts.first { _ = show(first) }
        var slowest: (Duration, Int) = (.zero, 0)
        for text in texts {
            var time = show(text)
            for _ in 0..<2 where time >= limit { time = min(time, show(text)) }
            if time > slowest.0 { slowest = (time, textView.textStorage?.length ?? 0) }
        }
        #expect(slowest.0 < limit, "\(slowest)")
    }

    /// A group's text shows each licence text once, with the copyright
    /// lines of its components.
    @Test func showsAGroupWithItsLicences() async throws {
        let catalog = try ThirdPartyNotices.catalog()
        let mermaid = try #require(catalog.groups.first { $0.name == "Mermaid" })
        let flat = { (text: String) in text.split(whereSeparator: \.isWhitespace).joined(separator: " ") }
        let text = flat(LicenseDocument.group(mermaid, catalog: catalog).string)
        let mit = "Permission is hereby granted, free of charge"
        let count = { (text: String) in text.components(separatedBy: mit).count - 1 }
        #expect(count(text) == mermaid.licenses.reduce(0) { $0 + count(flat($1.text)) })
        #expect(text.contains("ISC, used by 29 components") || !text.contains("ISC"))
        #expect(text.contains("Copyright 2010-2023 Mike Bostock"))
        // A component shows its copyright line once, in its licence text.
        let dayjs = try #require(catalog.notice(named: "dayjs"))
        #expect(LicenseDocument.component(dayjs).string.components(separatedBy: "Copyright (c) 2018-present, iamkun").count == 2)
    }
}
