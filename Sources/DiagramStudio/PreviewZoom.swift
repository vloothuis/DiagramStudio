import AppKit

/// The zoom of a diagram file's preview. Zero fits the diagram to the pane;
/// other values scale it, and 1 is actual size.
enum PreviewZoom {
    static let fit: CGFloat = 0
    static let actualSize: CGFloat = 1
    static let range: ClosedRange<CGFloat> = 0.1...4
    static let step: CGFloat = 0.1

    /// The scale that the preview shows. For Fit it is `fitScale`, the scale
    /// that the preview page fitted the diagram to.
    static func shownScale(_ zoom: CGFloat, fitScale: CGFloat) -> CGFloat {
        zoom <= fit ? fitScale : zoom
    }

    /// The zoom `steps` steps in (positive) or out (negative) from the scale
    /// that the preview shows. The steps are whole tens of percent, so from
    /// Fit at 300% Zoom In goes to 310% and Zoom Out to 290%, and from 237%
    /// they go to 240% and 230%.
    static func zoomed(_ zoom: CGFloat, by steps: Int, fitScale: CGFloat = actualSize) -> CGFloat {
        let units = shownScale(zoom, fitScale: fitScale) / step
        // The margin keeps a scale that is on a step, such as 1.1, from
        // counting as just below or above it.
        let start = steps > 0 ? (units + 0.001).rounded(.down) : (units - 0.001).rounded(.up)
        // Rounding keeps repeated steps on whole percentages.
        let next = ((start + CGFloat(steps)) * step * 100).rounded() / 100
        return min(range.upperBound, max(range.lowerBound, next))
    }

    static func canZoomIn(_ zoom: CGFloat, fitScale: CGFloat = actualSize) -> Bool {
        shownScale(zoom, fitScale: fitScale) < range.upperBound - 0.001
    }

    static func canZoomOut(_ zoom: CGFloat, fitScale: CGFloat = actualSize) -> Bool {
        shownScale(zoom, fitScale: fitScale) > range.lowerBound + 0.001
    }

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
