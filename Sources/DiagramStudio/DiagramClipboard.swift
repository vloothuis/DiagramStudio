import AppKit
import DiagramStudioCore
import UniformTypeIdentifiers
import WebKit

/// A diagram to copy: its source and the renderer that draws it.
struct DiagramSource: Equatable {
    let source: String
    let renderer: String

    /// Nil when the source is blank, so there is nothing to copy.
    init?(_ source: String, renderer: String) {
        guard !source.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        self.source = source
        self.renderer = renderer
    }
}

/// Copies a diagram to a pasteboard. Copies are light, like exports, and use
/// the renderer's cached export renders.
///
/// Apps read the type they prefer from the types on an item, and some take
/// the first type they can read. Copy Image therefore writes, in this order:
/// a PNG at two pixels per point for chat apps, browsers and other apps that
/// read only PNG; the PDF, which keeps the diagram as vectors for Keynote,
/// Pages and other apps that prefer PDF; and a TIFF of the PNG for older apps
/// that read only TIFF. It adds no SVG, because many apps draw Mermaid's HTML
/// labels in SVG without their text, and no plain text, because a text field
/// would then paste text instead of the image. Copy as SVG and Copy Source
/// write text for apps that read SVG markup or source.
struct DiagramClipboard {
    enum Format: CaseIterable {
        case image, svg, png, source

        var menuTitle: String {
            switch self {
            case .image: return "Copy Image"
            case .svg: return "Copy as SVG"
            case .png: return "Copy as PNG"
            case .source: return "Copy Source"
            }
        }

        /// Describes the copy in a confirmation.
        var copiedMessage: String {
            switch self {
            case .image: return "Copied diagram as image"
            case .svg: return "Copied diagram as SVG"
            case .png: return "Copied diagram as PNG"
            case .source: return "Copied diagram source"
            }
        }
    }

    static let svgType = NSPasteboard.PasteboardType(UTType.svg.identifier)
    /// Pixels per point of the copied PNG and TIFF.
    static let imageScale: CGFloat = 2

    var pasteboard: NSPasteboard = .general

    /// Renders the diagram and writes it to the pasteboard. A failed render
    /// leaves the pasteboard unchanged. Returns false without writing when the
    /// pasteboard changed during the render, so a later copy is kept.
    @discardableResult
    func copy(_ diagram: DiagramSource, as format: Format, renderer: any DiagramRenderer) async throws -> Bool {
        let changeCount = pasteboard.changeCount
        let item = try await Self.item(for: diagram, as: format, renderer: renderer)
        guard !Task.isCancelled, pasteboard.changeCount == changeCount else { return false }
        pasteboard.clearContents()
        return pasteboard.writeObjects([item])
    }

    /// The pasteboard item for a copy, with its types in the order apps should prefer them.
    static func item(for diagram: DiagramSource, as format: Format, renderer: any DiagramRenderer) async throws -> NSPasteboardItem {
        let item = NSPasteboardItem()
        switch format {
        case .image:
            let pdf = try await renderer.renderPDF(diagram.source)
            let bitmap = try PDFRasterizer.bitmap(fromPDF: pdf, scale: imageScale, keepsPointSize: true)
            guard let png = bitmap.representation(using: .png, properties: [:]),
                  let tiff = bitmap.tiffRepresentation(using: .lzw, factor: 0) else { throw PDFRasterizer.conversionFailed }
            item.setData(png, forType: .png)
            item.setData(pdf, forType: .pdf)
            item.setData(tiff, forType: .tiff)
        case .png:
            let pdf = try await renderer.renderPDF(diagram.source)
            let bitmap = try PDFRasterizer.bitmap(fromPDF: pdf, scale: imageScale, keepsPointSize: true)
            guard let png = bitmap.representation(using: .png, properties: [:]) else { throw PDFRasterizer.conversionFailed }
            item.setData(png, forType: .png)
        case .svg:
            let svg = try await renderer.render(diagram.source, appearance: .light)
            item.setData(Data(svg.utf8), forType: svgType)
            item.setString(svg, forType: .string)
        case .source:
            item.setString(diagram.source, forType: .string)
        }
        return item
    }
}

/// Copies diagrams for a window and shows the result briefly in its status bar.
@MainActor
final class DiagramCopier: ObservableObject {
    enum Status: Equatable {
        case copying
        case copied(String)
        case failed(String)
    }

    @Published private(set) var status: Status?
    var clipboard = DiagramClipboard()
    /// How long a confirmation and an error stay.
    var confirmationDuration: Duration = .seconds(2.5)
    var errorDuration: Duration = .seconds(8)
    private var copyTask: Task<Void, Never>?
    private var hideTask: Task<Void, Never>?

    /// Copies a diagram. A new copy replaces one that is still rendering.
    func copy(_ diagram: DiagramSource?, as format: DiagramClipboard.Format, registry: RendererRegistry) {
        guard let diagram else { return }
        guard let renderer = registry.renderer(for: diagram.renderer) else {
            return show(.failed("Could not copy the diagram: the \(diagram.renderer) renderer is not available."))
        }
        copyTask?.cancel()
        hideTask?.cancel()
        status = .copying
        copyTask = Task { [clipboard] in
            do {
                guard try await clipboard.copy(diagram, as: format, renderer: renderer) else {
                    if !Task.isCancelled { status = nil }
                    return
                }
                show(.copied(format.copiedMessage))
            } catch {
                guard !Task.isCancelled else { return }
                show(.failed("Could not copy the diagram: \(error.localizedDescription)"))
            }
        }
    }

    /// Waits until the current copy has finished. Used by tests.
    func waitForCopy() async {
        await copyTask?.value
    }

    private func show(_ status: Status) {
        self.status = status
        let message: String, duration: Duration
        switch status {
        case .copying: return
        case .copied(let text): (message, duration) = (text, confirmationDuration)
        case .failed(let text): (message, duration) = (text, errorDuration)
        }
        Self.announce(message)
        hideTask?.cancel()
        hideTask = Task {
            try? await Task.sleep(for: duration)
            guard !Task.isCancelled else { return }
            self.status = nil
        }
    }

    /// VoiceOver reads the result, which only shows in the status bar.
    private static func announce(_ message: String) {
        guard let window = NSApp?.mainWindow else { return }
        NSAccessibility.post(element: window, notification: .announcementRequested, userInfo: [.announcement: message, .priority: NSAccessibilityPriorityLevel.high.rawValue])
    }
}

/// A web view that shows the copy commands instead of WebKit's menu when
/// `copyAction` returns an action for the diagram under the pointer.
final class DiagramMenuWebView: WKWebView {
    var copyAction: () -> ((DiagramClipboard.Format) -> Void)? = { nil }

    override func willOpenMenu(_ menu: NSMenu, with event: NSEvent) {
        super.willOpenMenu(menu, with: event)
        guard let action = copyAction() else { return }
        menu.removeAllItems()
        for format in DiagramClipboard.Format.allCases {
            if format == .source { menu.addItem(.separator()) }
            menu.addItem(ClosureMenuItem(title: format.menuTitle) { action(format) })
        }
    }
}

private final class ClosureMenuItem: NSMenuItem {
    private let handler: () -> Void

    init(title: String, handler: @escaping () -> Void) {
        self.handler = handler
        super.init(title: title, action: #selector(run), keyEquivalent: "")
        target = self
    }

    required init(coder: NSCoder) { fatalError("init(coder:) is not used") }

    @objc private func run() { handler() }
}

/// Draws PDF pages as bitmaps, for PNG export and copies.
enum PDFRasterizer {
    static let conversionFailed = RendererError.renderFailed("The diagram could not be converted to PNG.")

    /// Draws the first page of a PDF on white at a scale. With `keepsPointSize`,
    /// the bitmap keeps the page's size in points, so its PNG and TIFF record
    /// the higher resolution and apps place it at the size of the diagram.
    static func bitmap(fromPDF data: Data, scale: CGFloat, keepsPointSize: Bool = false) throws -> NSBitmapImageRep {
        guard let provider = CGDataProvider(data: data as CFData), let page = CGPDFDocument(provider)?.page(at: 1) else {
            throw conversionFailed
        }
        let box = page.getBoxRect(.mediaBox)
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: Int((box.width * scale).rounded(.up)), height: Int((box.height * scale).rounded(.up)), bitsPerComponent: 8, bytesPerRow: 0, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
            throw RendererError.renderFailed("The diagram is too large for a PNG image.")
        }
        context.setFillColor(.white)
        context.fill(CGRect(x: 0, y: 0, width: context.width, height: context.height))
        context.scaleBy(x: scale, y: scale)
        context.translateBy(x: -box.minX, y: -box.minY)
        context.drawPDFPage(page)
        guard let image = context.makeImage() else { throw conversionFailed }
        let bitmap = NSBitmapImageRep(cgImage: image)
        if keepsPointSize { bitmap.size = NSSize(width: CGFloat(image.width) / scale, height: CGFloat(image.height) / scale) }
        return bitmap
    }
}
