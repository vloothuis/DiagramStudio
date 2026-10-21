import AppKit
import Testing
@testable import DiagramStudio

/// Zooming from Fit starts at the scale that Fit shows.
@Test func zoomFromFitStartsAtTheFittedScale() {
    #expect(PreviewZoom.zoomed(PreviewZoom.fit, by: 1, fitScale: 3) == 3.1)
    #expect(PreviewZoom.zoomed(PreviewZoom.fit, by: -1, fitScale: 3) == 2.9)
    #expect(PreviewZoom.zoomed(PreviewZoom.fit, by: 1, fitScale: 0.437) == 0.5)
    #expect(PreviewZoom.zoomed(PreviewZoom.fit, by: -1, fitScale: 0.437) == 0.4)
    #expect(PreviewZoom.zoomed(PreviewZoom.fit, by: 1) == 1.1)
    #expect(!PreviewZoom.canZoomIn(PreviewZoom.fit, fitScale: 4))
    #expect(PreviewZoom.canZoomOut(PreviewZoom.fit, fitScale: 4))
}

/// A scale between steps, as after ⌘-scroll, goes to the next step.
@Test func zoomFromBetweenStepsGoesToTheNextStep() {
    #expect(PreviewZoom.zoomed(2.37, by: 1) == 2.4)
    #expect(PreviewZoom.zoomed(2.37, by: -1) == 2.3)
    #expect(PreviewZoom.zoomed(1.1, by: 1) == 1.2)
    #expect(PreviewZoom.zoomed(1.1, by: -1) == 1)
}

/// Repeated steps stay on whole percentages and within the range.
@Test func zoomStepsStayInRange() {
    var zoom: CGFloat = 1
    for _ in 0..<3 { zoom = PreviewZoom.zoomed(zoom, by: 1) }
    #expect(zoom == 1.3)
    #expect(PreviewZoom.zoomed(3.95, by: 1) == 4)
    #expect(PreviewZoom.zoomed(0.15, by: -1) == 0.1)
    #expect(!PreviewZoom.canZoomIn(4))
    #expect(!PreviewZoom.canZoomOut(0.1))
    #expect(PreviewZoom.canZoomIn(PreviewZoom.fit) && PreviewZoom.canZoomOut(PreviewZoom.fit))
    #expect(PreviewZoom.zoomed(0.95, by: 1) == 1)
}

private func keyDown(_ characters: String, _ flags: NSEvent.ModifierFlags) -> NSEvent {
    NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: 0, context: nil,
                     characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: 24)!
}

/// ⌘= becomes ⌘+, the shortcut of View > Zoom In. Other keys pass unchanged.
@Test func commandEqualsZoomsIn() throws {
    let event = try #require(PreviewZoom.zoomInEvent(for: keyDown("=", .command)))
    #expect(event.charactersIgnoringModifiers == "+")
    #expect(event.modifierFlags.contains([.command, .shift]))
    #expect(PreviewZoom.zoomInEvent(for: keyDown("+", [.command, .shift])) == nil)
    #expect(PreviewZoom.zoomInEvent(for: keyDown("=", [])) == nil)
    #expect(PreviewZoom.zoomInEvent(for: keyDown("=", [.command, .option])) == nil)
}

private final class ZoomTarget: NSObject {
    var count = 0
    @objc func zoomIn(_ sender: Any?) { count += 1 }
}

/// A menu item with the ⌘+ shortcut ignores ⌘= but accepts the event that
/// ⌘= becomes.
@MainActor @Test func zoomInMenuItemAcceptsCommandEquals() throws {
    // The menu sends its action through the application object.
    _ = NSApplication.shared
    let target = ZoomTarget()
    let menu = NSMenu()
    let item = NSMenuItem(title: "Zoom In", action: #selector(ZoomTarget.zoomIn(_:)), keyEquivalent: "+")
    item.target = target
    menu.addItem(item)
    let commandEquals = keyDown("=", .command)
    #expect(!menu.performKeyEquivalent(with: commandEquals))
    #expect(menu.performKeyEquivalent(with: try #require(PreviewZoom.zoomInEvent(for: commandEquals))))
    #expect(target.count == 1)
}
