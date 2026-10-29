import AppKit
import Testing
@testable import DiagramStudio

/// Zooming from Fit starts at the scale that Fit shows.
@Test func zoomFromFitStartsAtTheFittedScale() {
    #expect(PreviewZoom.zoomed(PreviewZoom.fit, by: 1, fitScale: 3) == 4)
    #expect(PreviewZoom.zoomed(PreviewZoom.fit, by: -1, fitScale: 3) == 2)
    #expect(PreviewZoom.zoomed(PreviewZoom.fit, by: 1, fitScale: 0.437) == 0.5)
    #expect(PreviewZoom.zoomed(PreviewZoom.fit, by: -1, fitScale: 0.437) == 0.33)
    #expect(PreviewZoom.zoomed(PreviewZoom.fit, by: 1) == 1.25)
    #expect(!PreviewZoom.canZoomIn(PreviewZoom.fit, fitScale: 8))
    #expect(PreviewZoom.canZoomOut(PreviewZoom.fit, fitScale: 8))
}

/// A scale between steps, as after a pinch, goes to the next step; a scale
/// on a step goes to the step after it.
@Test func zoomFromBetweenStepsGoesToTheNextStep() {
    #expect(PreviewZoom.zoomed(2.37, by: 1) == 3)
    #expect(PreviewZoom.zoomed(2.37, by: -1) == 2)
    #expect(PreviewZoom.zoomed(1, by: 1) == 1.25)
    #expect(PreviewZoom.zoomed(1, by: -1) == 0.75)
    // A scale just off a step, as from a pinch, counts as on it.
    #expect(PreviewZoom.zoomed(1.002, by: 1) == 1.25)
    #expect(PreviewZoom.zoomed(0.998, by: -1) == 0.75)
    #expect(PreviewZoom.zoomed(1, by: 3) == 2)
    #expect(PreviewZoom.zoomed(1, by: -3) == 0.5)
}

/// The steps run from 5% to 800%, and the zoom stays at either end.
@Test func zoomStepsStayInRange() {
    #expect(PreviewZoom.steps.first == PreviewZoom.range.lowerBound && PreviewZoom.steps.last == PreviewZoom.range.upperBound)
    #expect(PreviewZoom.steps == PreviewZoom.steps.sorted())
    var zoom: CGFloat = 1
    for _ in 0..<20 { zoom = PreviewZoom.zoomed(zoom, by: 1) }
    #expect(zoom == 8)
    for _ in 0..<20 { zoom = PreviewZoom.zoomed(zoom, by: -1) }
    #expect(zoom == 0.05)
    #expect(PreviewZoom.zoomed(7, by: 5) == 8)
    #expect(!PreviewZoom.canZoomIn(8))
    #expect(!PreviewZoom.canZoomOut(0.05))
    #expect(PreviewZoom.canZoomIn(PreviewZoom.fit) && PreviewZoom.canZoomOut(PreviewZoom.fit))
    // Fit below the smallest step: Zoom Out cannot go lower, Zoom In goes to 5%.
    #expect(!PreviewZoom.canZoomOut(PreviewZoom.fit, fitScale: 0.03))
    #expect(PreviewZoom.zoomed(PreviewZoom.fit, by: 1, fitScale: 0.03) == 0.05)
}

/// A pinch stays between the smallest zoom and 800%. The smallest zoom is
/// Fit's scale when Fit shows a large diagram below 5%.
@Test func pinchZoomIsClamped() {
    #expect(PreviewZoom.clamped(20, fitScale: 1) == 8)
    #expect(PreviewZoom.clamped(0.01, fitScale: 1) == 0.05)
    #expect(PreviewZoom.clamped(0.01, fitScale: 0.02) == 0.02)
    #expect(PreviewZoom.clamped(1.37, fitScale: 1) == 1.37)
    #expect(PreviewZoom.clamped(PreviewZoom.fit, fitScale: 0.5) == PreviewZoom.fit)
    #expect(PreviewZoom.minimum(fitScale: 0.02) == 0.02 && PreviewZoom.minimum(fitScale: 2) == 0.05)
}

/// The zoom shows as a whole percentage, also at Fit, and VoiceOver hears
/// whether it is Fit.
@Test func zoomShowsAsAPercentage() {
    #expect(PreviewZoom.label(1.5, fitScale: 0.3) == "150%")
    #expect(PreviewZoom.label(PreviewZoom.fit, fitScale: 0.3746) == "37%")
    #expect(PreviewZoom.label(0.33, fitScale: 1) == "33%")
    #expect(PreviewZoom.announcement(1.5, fitScale: 0.3) == "Zoom 150%")
    #expect(PreviewZoom.announcement(PreviewZoom.fit, fitScale: 0.3746) == "Zoom to Fit, 37%")
}

/// A pinch and smart zoom reach the page with the pointer's place.
@Test func pinchScriptsCarryThePoint() {
    #expect(PreviewWebView.pinchScript(magnification: 0.25, at: CGPoint(x: 10, y: 20)) == "window.zoomAt(1.25, 10.0, 20.0)")
    #expect(PreviewWebView.smartZoomScript(at: CGPoint(x: 3, y: 4)) == "window.smartZoom(3.0, 4.0)")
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
