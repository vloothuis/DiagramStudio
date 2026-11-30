import AppKit
import DiagramStudioCore
import SwiftUI

/// View > Expand Diagram shows one diagram in the whole editor area of the
/// window. In a Markdown document it covers the document; in a diagram file
/// it hides the source editor. The preview zooms as usual, and Escape, the
/// button in the corner and the same command close it.
enum DiagramExpansion {
    static let expandSymbol = "arrow.up.left.and.arrow.down.right"
    static let collapseSymbol = "arrow.down.right.and.arrow.up.left"
    /// ⌥⌘E. ⌘E is Use Selection for Find and ⇧⌘E exports.
    static let shortcut = KeyboardShortcut("e", modifiers: [.command, .option])

    static var expandTitle: String { String(localized: "Expand Diagram") }
    static var collapseTitle: String { String(localized: "Collapse Diagram") }

    static func title(isExpanded: Bool) -> String { isExpanded ? collapseTitle : expandTitle }
    static func symbol(isExpanded: Bool) -> String { isExpanded ? collapseSymbol : expandSymbol }

    /// The Markdown diagram that the command expands: the diagram in the
    /// inspector, or else the one that the editor reports, which is the
    /// selected diagram or the one under the pointer. An empty diagram has
    /// nothing to show.
    static func target(inspected: Int?, reported: Int?, diagrams: [MarkdownDiagramBlock]) -> Int? {
        for candidate in [inspected, reported] {
            guard let candidate, let block = diagrams.first(where: { $0.id == candidate }) else { continue }
            return block.code.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : candidate
        }
        return nil
    }

    /// A script that gives the Markdown editor the localised text of the
    /// button and its SF Symbols as images, see `diagram-expand.js`, and the
    /// label of front matter, see `front-matter.js`.
    static func pageStringsScript() -> String? {
        var strings = ["expand": expandTitle, "collapse": collapseTitle, "frontMatter": String(localized: "Front Matter")]
        if let icon = symbolImageURL(expandSymbol) { strings["expandIcon"] = icon }
        if let icon = symbolImageURL(collapseSymbol) { strings["collapseIcon"] = icon }
        guard let data = try? JSONSerialization.data(withJSONObject: strings), let json = String(data: data, encoding: .utf8) else { return nil }
        return "window.diagramStudioStrings = \(json);"
    }

    /// An SF Symbol as a PNG data URL at three times its size. The page uses
    /// it as a mask, so it takes the button's text colour.
    static func symbolImageURL(_ name: String) -> String? {
        let configuration = NSImage.SymbolConfiguration(pointSize: 14, weight: .medium)
        guard let image = NSImage(systemSymbolName: name, accessibilityDescription: nil)?.withSymbolConfiguration(configuration) else { return nil }
        let scale: CGFloat = 3
        let size = image.size
        guard size.width > 0, size.height > 0,
              let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int((size.width * scale).rounded(.up)), pixelsHigh: Int((size.height * scale).rounded(.up)),
                                            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)
        else { return nil }
        bitmap.size = size
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
        image.draw(in: NSRect(origin: .zero, size: size))
        NSGraphicsContext.restoreGraphicsState()
        guard let png = bitmap.representation(using: .png, properties: [:]) else { return nil }
        return "data:image/png;base64,\(png.base64EncodedString())"
    }
}

/// One diagram of a Markdown document in the whole editor area. It renders
/// the diagram's current source, so it follows edits in the inspector and
/// changes of the diagram theme and appearance, and shows it in the same
/// preview as a diagram file, with the same zoom.
struct ExpandedDiagramView: View {
    @ObservedObject var model: DiagramDocumentModel
    let index: Int
    @Binding var zoom: CGFloat
    @Binding var fitScale: CGFloat
    let onCopy: (DiagramSource, DiagramClipboard.Format) -> Void
    let onCollapse: () -> Void
    /// Called with the diagram and the elements under a click on it.
    var onElementClick: (DiagramSource, [[DiagramHitElement]]) -> Void = { _, _ in }

    /// What a render depends on.
    private struct Request: Equatable {
        let source: String
        let renderer: String
        let revision: Int
    }

    @State private var svg = ""
    @State private var error: String?
    @State private var description = ""
    @State private var shown: Request?
    /// The scroll position, for a new pane after an error.
    @State private var scroll: CGPoint?

    var body: some View {
        let diagram = model.markdownDiagram(index)
        ZStack(alignment: .topTrailing) {
            Color(nsColor: .textBackgroundColor)
            Group {
                if let error {
                    ContentUnavailableView("Preview unavailable", systemImage: "exclamationmark.triangle", description: Text(error))
                } else if !svg.isEmpty {
                    SVGPreview(svg: svg, description: description.isEmpty ? String(localized: "Diagram") : description, zoom: $zoom, fitScale: $fitScale, scroll: $scroll, makeDrag: { [model] current in
                        guard let diagram = model.markdownDiagram(index) else { return nil }
                        let name = DiagramDragName.forMarkdownDiagram(diagram, index: index, fileURL: model.fileURL)
                        return DiagramDrag.make(diagram, fileName: name, registry: model.registry, reusing: current)
                    }, onCopy: { format in
                        if let diagram = model.markdownDiagram(index) { onCopy(diagram, format) }
                    }, focusRequest: 1, onEscape: onCollapse, onElementClick: { hits in
                        // The SVG shows the source of the last render.
                        if let shown, let diagram = model.markdownDiagram(index), diagram.source == shown.source { onElementClick(diagram, hits) }
                    })
                } else {
                    ProgressView().controlSize(.small)
                        .accessibilityLabel("Rendering…")
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            HStack(spacing: 8) {
                // The zoom, as the preview header of a diagram file shows it.
                HStack(spacing: 4) {
                    PreviewZoomControls(zoom: $zoom, fitScale: fitScale, isEnabled: error == nil && !svg.isEmpty)
                }
                .buttonStyle(.borderless)
                .padding(.horizontal, 6)
                .frame(height: 26)
                .modifier(FloatingControlBackground())
                DiagramExpansionButton(isExpanded: true, action: onCollapse)
            }
            .padding(10)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(String(localized: "Expanded Diagram"))
        .task(id: diagram.map { Request(source: $0.source, renderer: $0.renderer, revision: model.diagramRevision) }) {
            guard let diagram else { return }
            await render(Request(source: diagram.source, renderer: diagram.renderer, revision: model.diagramRevision))
        }
    }

    /// Renders the diagram a moment after the last edit, as the cards do.
    /// The first render, and one after a theme or appearance change, start
    /// at once.
    private func render(_ request: Request) async {
        if let shown, shown.revision == request.revision { try? await Task.sleep(for: .milliseconds(250)) }
        guard !Task.isCancelled else { return }
        let describing = Task.detached(priority: .utility) { DiagramDescription(source: request.source, renderer: request.renderer).text }
        do {
            let result = try await model.renderEmbeddedDiagram(request.source, renderer: request.renderer)
            guard !Task.isCancelled else { return }
            svg = result
            error = nil
        } catch {
            guard !Task.isCancelled else { return }
            self.error = error.localizedDescription
        }
        description = await describing.value
        shown = request
    }
}

/// The button in the top-right corner of an expanded diagram, and of the
/// preview of a diagram file. It looks like the button on the diagram cards.
struct DiagramExpansionButton: View {
    let isExpanded: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: DiagramExpansion.symbol(isExpanded: isExpanded))
                .font(.system(size: 12, weight: .medium))
                .frame(width: 26, height: 26)
                .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .foregroundStyle(.secondary)
        .modifier(FloatingControlBackground())
        .help(DiagramExpansion.title(isExpanded: isExpanded))
        .accessibilityLabel(DiagramExpansion.title(isExpanded: isExpanded))
    }
}

/// The background of a control that floats over a diagram: Liquid Glass on
/// macOS 26 and later, and a material with a hairline border before that.
struct FloatingControlBackground: ViewModifier {
    var cornerRadius: CGFloat = 7

    func body(content: Content) -> some View {
        if #available(macOS 26, *) {
            content.glassEffect(.regular.interactive(), in: RoundedRectangle(cornerRadius: cornerRadius))
        } else {
            content
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: cornerRadius))
                .overlay(RoundedRectangle(cornerRadius: cornerRadius).strokeBorder(.separator, lineWidth: 0.5))
        }
    }
}
