import AppKit

/// The zoom of a diagram file's preview. Zero fits the diagram to the pane;
/// other values scale it, and 1 is actual size.
enum PreviewZoom {
    static let fit: CGFloat = 0
    static let actualSize: CGFloat = 1
    static let range: ClosedRange<CGFloat> = 0.1...4
    static let step: CGFloat = 0.1

    /// The zoom one step in (positive) or out (negative). Zooming from Fit
    /// starts at actual size, because only the page knows the fitted scale.
    static func zoomed(_ zoom: CGFloat, by steps: Int) -> CGFloat {
        let current = zoom <= fit ? actualSize : zoom
        // Rounding keeps repeated steps on whole percentages.
        let next = ((current + CGFloat(steps) * step) * 100).rounded() / 100
        return min(range.upperBound, max(range.lowerBound, next))
    }

    static func canZoomIn(_ zoom: CGFloat) -> Bool { zoom <= fit || zoom < range.upperBound }
    static func canZoomOut(_ zoom: CGFloat) -> Bool { zoom <= fit || zoom > range.lowerBound }

    /// View > Zoom In shows ⌘+, which on many layouts, US English among them,
    /// needs Shift. Like other Mac apps, ⌘= also zooms in: this returns the
    /// ⌘+ event for a ⌘= event, and nil for any other event.
    static func zoomInEvent(for event: NSEvent) -> NSEvent? {
        guard event.type == .keyDown,
              event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command,
              event.charactersIgnoringModifiers == "=" else { return nil }
        return NSEvent.keyEvent(with: .keyDown, location: event.locationInWindow, modifierFlags: [.command, .shift],
                                timestamp: event.timestamp, windowNumber: event.windowNumber, context: nil,
                                characters: "+", charactersIgnoringModifiers: "+", isARepeat: event.isARepeat, keyCode: event.keyCode)
    }
}
