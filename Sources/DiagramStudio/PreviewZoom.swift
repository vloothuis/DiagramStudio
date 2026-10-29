import AppKit
import SwiftUI
import WebKit

/// The zoom of a diagram file's preview and of an expanded diagram. Zero fits
/// the diagram to the pane; other values scale it, and 1 is actual size.
/// The preview page (`Preview/preview.js`) draws the SVG at the scale and
/// keeps the point under the pointer, or the centre, in place.
enum PreviewZoom {
    static let fit: CGFloat = 0
    static let actualSize: CGFloat = 1
    /// The scales that Zoom In and Zoom Out go to, as in Preview and other
    /// Mac drawing apps. A pinch can stop between them.
    static let steps: [CGFloat] = [0.05, 0.1, 0.25, 0.33, 0.5, 0.67, 0.75, 1, 1.25, 1.5, 2, 3, 4, 6, 8]
    /// The smallest and the largest zoom. Fit can show a very large diagram
    /// smaller than the smallest step; see `minimum(fitScale:)`.
    static let range: ClosedRange<CGFloat> = 0.05...8
    /// Scales closer than this count as the same, so a scale on a step,
    /// such as 0.33 after rounding, does not count as below or above it.
    private static let tolerance: CGFloat = 0.005

    /// The scale that the preview shows. For Fit it is `fitScale`, the scale
    /// that the preview page fitted the diagram to.
    static func shownScale(_ zoom: CGFloat, fitScale: CGFloat) -> CGFloat {
        zoom <= fit ? fitScale : zoom
    }

    /// The smallest zoom. It is lower than the range when Fit shows the
    /// diagram smaller, so a pinch can go back to Fit.
    static func minimum(fitScale: CGFloat) -> CGFloat {
        min(range.lowerBound, fitScale)
    }

    /// Keeps a zoom from a pinch or ⌘-scroll within the limits. Fit stays Fit.
    static func clamped(_ zoom: CGFloat, fitScale: CGFloat) -> CGFloat {
        guard zoom > fit else { return fit }
        return min(range.upperBound, max(minimum(fitScale: fitScale), zoom))
    }

    /// The zoom `count` steps in (positive) or out (negative) from the scale
    /// that the preview shows, on the scales of `steps`. From Fit at 37%
    /// Zoom In goes to 50% and Zoom Out to 33%; from 100% they go to 125%
    /// and 75%. At either end the zoom stays at the end.
    static func zoomed(_ zoom: CGFloat, by count: Int, fitScale: CGFloat = actualSize) -> CGFloat {
        var scale = shownScale(zoom, fitScale: fitScale)
        for _ in 0..<abs(count) {
            let next = count > 0 ? steps.first { $0 > scale + tolerance } : steps.last { $0 < scale - tolerance }
            guard let next else { break }
            scale = next
        }
        return scale
    }

    static func canZoomIn(_ zoom: CGFloat, fitScale: CGFloat = actualSize) -> Bool {
        shownScale(zoom, fitScale: fitScale) < range.upperBound - tolerance
    }

    static func canZoomOut(_ zoom: CGFloat, fitScale: CGFloat = actualSize) -> Bool {
        shownScale(zoom, fitScale: fitScale) > range.lowerBound + tolerance
    }

    /// The scale shown as a whole percentage, such as 150 for 1.5.
    static func percent(_ zoom: CGFloat, fitScale: CGFloat) -> Int {
        Int((shownScale(zoom, fitScale: fitScale) * 100).rounded())
    }

    /// What the zoom label shows, such as "150%".
    static func label(_ zoom: CGFloat, fitScale: CGFloat) -> String {
        "\(percent(zoom, fitScale: fitScale))%"
    }

    /// What VoiceOver announces after the zoom changes, such as "Zoom 150%"
    /// or "Zoom to Fit, 37%".
    static func announcement(_ zoom: CGFloat, fitScale: CGFloat) -> String {
        let percent = percent(zoom, fitScale: fitScale)
        return zoom <= fit ? String(localized: "Zoom to Fit, \(percent)%") : String(localized: "Zoom \(percent)%")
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

/// The web view of the preview. A trackpad pinch zooms around the pointer,
/// and a two-finger double tap (smart zoom) switches between Fit and actual
/// size at the pointer. The page does the zooming; see `Preview/preview.js`.
/// WebKit's own magnification stays off, because it would scale the page as
/// a bitmap instead of drawing the SVG at the new scale.
final class PreviewWebView: DiagramMenuWebView {
    override func magnify(with event: NSEvent) {
        evaluateJavaScript(Self.pinchScript(magnification: event.magnification, at: pagePoint(event)))
    }

    override func smartMagnify(with event: NSEvent) {
        evaluateJavaScript(Self.smartZoomScript(at: pagePoint(event)))
    }

    /// The script for a pinch that adds `magnification` to the scale, as
    /// `NSEvent.magnification` does, around a point of the page.
    static func pinchScript(magnification: CGFloat, at point: CGPoint) -> String {
        "window.zoomAt(\(Double(1 + magnification)), \(Double(point.x)), \(Double(point.y)))"
    }

    static func smartZoomScript(at point: CGPoint) -> String {
        "window.smartZoom(\(Double(point.x)), \(Double(point.y)))"
    }

    /// The event's place in the page's coordinates, which start at the top
    /// left. The preview page is not zoomed, so a point is a CSS pixel.
    private func pagePoint(_ event: NSEvent) -> CGPoint {
        let point = convert(event.locationInWindow, from: nil)
        return CGPoint(x: point.x, y: isFlipped ? point.y : bounds.height - point.y)
    }
}

/// Zoom Out, the zoom as a percentage, and Zoom In: in the preview header
/// of a diagram file and over an expanded diagram.
struct PreviewZoomControls: View {
    @Binding var zoom: CGFloat
    let fitScale: CGFloat
    var isEnabled = true

    var body: some View {
        let percent = PreviewZoom.percent(zoom, fitScale: fitScale)
        Button { zoom = PreviewZoom.zoomed(zoom, by: -1, fitScale: fitScale) } label: { Image(systemName: "minus.magnifyingglass") }
            .help("Zoom out").accessibilityLabel("Zoom Out")
            .disabled(!isEnabled || !PreviewZoom.canZoomOut(zoom, fitScale: fitScale))
        Text(verbatim: isEnabled ? PreviewZoom.label(zoom, fitScale: fitScale) : "")
            .font(.system(size: 10, design: .monospaced)).frame(minWidth: 38)
            .help(zoom <= PreviewZoom.fit ? Text("Zoom to Fit") : Text(verbatim: ""))
            .accessibilityLabel("Zoom")
            .accessibilityValue(zoom <= PreviewZoom.fit ? Text("Fit, \(percent) percent") : Text("\(percent) percent"))
        Button { zoom = PreviewZoom.zoomed(zoom, by: 1, fitScale: fitScale) } label: { Image(systemName: "plus.magnifyingglass") }
            .help("Zoom in").accessibilityLabel("Zoom In")
            .disabled(!isEnabled || !PreviewZoom.canZoomIn(zoom, fitScale: fitScale))
    }
}
