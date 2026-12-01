import AppKit
import DiagramStudioCore
import UniformTypeIdentifiers
import WebKit

/// A diagram to copy: its source and the renderer that draws it.
struct DiagramSource: Equatable {
    let source: String
    let renderer: String
    /// The folder of the diagram's document, which PlantUML reads included
    /// files from, or nil.
    var folder: URL?

    /// Nil when the source is blank, so there is nothing to copy.
    init?(_ source: String, renderer: String, folder: URL? = nil) {
        guard !source.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        self.source = source
        self.renderer = renderer
        self.folder = folder
    }

    /// The same diagram, in the document with that folder.
    func `in`(_ folder: URL?) -> DiagramSource {
        var diagram = self
        diagram.folder = folder
        return diagram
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
            case .image: return String(localized: "Copy Image")
            case .svg: return String(localized: "Copy as SVG")
            case .png: return String(localized: "Copy as PNG")
            case .source: return String(localized: "Copy Source")
            }
        }

        /// Describes the copy in a confirmation.
        var copiedMessage: String {
            switch self {
            case .image: return String(localized: "Copied diagram as image")
            case .svg: return String(localized: "Copied diagram as SVG")
            case .png: return String(localized: "Copied diagram as PNG")
            case .source: return String(localized: "Copied diagram source")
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
            let image = try await imageData(for: diagram, renderer: renderer)
            item.setData(image.png, forType: .png)
            item.setData(image.pdf, forType: .pdf)
            item.setData(image.tiff, forType: .tiff)
        case .png:
            let pdf = try await renderer.renderPDF(diagram.source, folder: diagram.folder)
            let bitmap = try PDFRasterizer.bitmap(fromPDF: pdf, scale: imageScale, keepsPointSize: true)
            guard let png = bitmap.representation(using: .png, properties: [:]) else { throw PDFRasterizer.conversionFailed }
            item.setData(png, forType: .png)
        case .svg:
            let svg = try await renderer.exportSVG(diagram.source, folder: diagram.folder)
            item.setData(Data(svg.utf8), forType: svgType)
            item.setString(svg, forType: .string)
        case .source:
            item.setString(diagram.source, forType: .string)
        }
        return item
    }

    /// The light PNG at two pixels per point, the PDF and a TIFF of the PNG,
    /// for Copy Image and drags.
    static func imageData(for diagram: DiagramSource, renderer: any DiagramRenderer) async throws -> (png: Data, pdf: Data, tiff: Data) {
        let pdf = try await renderer.renderPDF(diagram.source, folder: diagram.folder)
        let bitmap = try PDFRasterizer.bitmap(fromPDF: pdf, scale: imageScale, keepsPointSize: true)
        guard let png = bitmap.representation(using: .png, properties: [:]),
              let tiff = bitmap.tiffRepresentation(using: .lzw, factor: 0) else { throw PDFRasterizer.conversionFailed }
        return (png, pdf, tiff)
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
            return show(.failed(String(localized: "Could not copy the diagram: the \(diagram.renderer) renderer is not available.")))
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
                show(.failed(String(localized: "Could not copy the diagram: \(error.localizedDescription)")))
            }
        }
    }

    /// Copies for a destination, as Edit > Copy for <destination> does.
    /// The content is read when the copy starts; nil means nothing to copy.
    func copy(for destination: CopyDestination, content: @escaping @MainActor () async -> CopyForDestinationContent?, registry: RendererRegistry) {
        copyTask?.cancel()
        hideTask?.cancel()
        status = .copying
        let pasteboard = clipboard.pasteboard
        copyTask = Task {
            let changeCount = pasteboard.changeCount
            do {
                guard let content = await content() else { throw CopyForDestinationError.nothingToCopy }
                let item = try await CopyForDestination.item(for: content, destination: destination, registry: registry)
                guard !Task.isCancelled, pasteboard.changeCount == changeCount else {
                    if !Task.isCancelled { status = nil }
                    return
                }
                pasteboard.clearContents()
                pasteboard.writeObjects([item])
                show(.copied(String(localized: "Copied for \(destination.title)")))
            } catch {
                guard !Task.isCancelled else { return }
                show(.failed(String(localized: "Could not copy for \(destination.title): \(error.localizedDescription)")))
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
///
/// It also drags diagrams out of the app. The page reports a press on a
/// diagram, which sets `pendingDrag` and starts the render. When WebKit then
/// starts its drag of the diagram's image, the view drags the diagram's PNG,
/// PDF, SVG and file instead, with WebKit's drag image.
///
/// Dropped PlantUML, Mermaid and Markdown files open as documents. The page
/// handles other drops, such as text and images, as before, but not the
/// app's own diagram drags.
class DiagramMenuWebView: WKWebView {
    var copyAction: () -> ((DiagramClipboard.Format) -> Void)? = { nil }
    /// The diagram that a drag starting now carries, or nil to leave the drag to WebKit.
    var pendingDrag: DiagramDrag?

    /// Items to add to WebKit's menu, such as the table commands in a table
    /// cell. Not used for the diagram's menu.
    var extraMenuItems: () -> [NSMenuItem] = { [] }

    override func willOpenMenu(_ menu: NSMenu, with event: NSEvent) {
        super.willOpenMenu(menu, with: event)
        guard let action = copyAction() else {
            for item in extraMenuItems() { menu.addItem(item) }
            return
        }
        menu.removeAllItems()
        for format in DiagramClipboard.Format.allCases {
            if format == .source { menu.addItem(.separator()) }
            menu.addItem(ClosureMenuItem(title: format.menuTitle) { action(format) })
        }
    }

    // MARK: Dragging out

    override init(frame: CGRect, configuration: WKWebViewConfiguration) {
        Self.overridesDragImage
        super.init(frame: frame, configuration: configuration)
        observeSystemColors()
    }

    // MARK: System colours

    /// The colour properties that the page has; see `SystemColors`.
    private var appliedColors: [String: String]?
    private var loadingObservation: NSKeyValueObservation?
    private var colorObserver: NSObjectProtocol?
    private var windowObservers: [NSObjectProtocol] = []

    private func observeSystemColors() {
        // A new page has none of the properties yet.
        loadingObservation = observe(\.isLoading) { view, _ in
            MainActor.assumeIsolated {
                guard !view.isLoading else { return }
                view.appliedColors = nil
                view.applySystemColors()
            }
        }
        // Posted when the accent or highlight colour changes.
        colorObserver = NotificationCenter.default.addObserver(forName: NSColor.systemColorsDidChangeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.applySystemColors() }
        }
    }

    deinit {
        colorObserver.map(NotificationCenter.default.removeObserver)
        windowObservers.forEach(NotificationCenter.default.removeObserver)
    }

    /// Gives the page the current system colours, if they changed.
    func applySystemColors() {
        guard !isLoading, url != nil else { return }
        let responder = window?.firstResponder as? NSView
        let isActive = window?.isKeyWindow == true && responder.map { $0 === self || $0.isDescendant(of: self) } == true
        let colors = SystemColors.properties(appearance: effectiveAppearance, isActive: isActive)
        guard colors != appliedColors else { return }
        appliedColors = colors
        evaluateJavaScript(SystemColors.script(colors))
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        windowObservers.forEach(NotificationCenter.default.removeObserver)
        windowObservers = []
        if let window {
            windowObservers = [NSWindow.didBecomeKeyNotification, NSWindow.didResignKeyNotification].map { name in
                NotificationCenter.default.addObserver(forName: name, object: window, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.applySystemColors() }
                }
            }
        }
        applySystemColors()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applySystemColors()
    }

    override func becomeFirstResponder() -> Bool {
        let became = super.becomeFirstResponder()
        DispatchQueue.main.async { [weak self] in self?.applySystemColors() }
        return became
    }

    override func resignFirstResponder() -> Bool {
        let resigned = super.resignFirstResponder()
        DispatchQueue.main.async { [weak self] in self?.applySystemColors() }
        return resigned
    }

    required init?(coder: NSCoder) { nil }

    private static let dragImageSelector = NSSelectorFromString("dragImage:at:offset:event:pasteboard:source:slideBack:")
    private typealias DragImage = @convention(c) (AnyObject, Selector, NSImage, NSPoint, NSSize, NSEvent, NSPasteboard, AnyObject, ObjCBool) -> Void

    /// WebKit starts the drag of an image with NSView's old `dragImage`
    /// method. Swift marks it unavailable and cannot override it, so the
    /// override is added to the class at run time, once.
    private static let overridesDragImage: Void = {
        guard let inherited = class_getInstanceMethod(WKWebView.self, dragImageSelector) else { return }
        let block: @convention(block) (DiagramMenuWebView, NSImage, NSPoint, NSSize, NSEvent, NSPasteboard, AnyObject, ObjCBool) -> Void = { view, image, point, offset, event, pasteboard, source, slideBack in
            view.dragImage(image, at: point, offset: offset, event: event, pasteboard: pasteboard, source: source, slideBack: slideBack)
        }
        class_addMethod(DiagramMenuWebView.self, dragImageSelector, imp_implementationWithBlock(block), method_getTypeEncoding(inherited))
    }()

    /// Whether WebKit's image drags reach `dragImage` below, and the view
    /// can be their source. The debug server reports it.
    var startsDiagramDrags: Bool {
        let own = class_getInstanceMethod(DiagramMenuWebView.self, Self.dragImageSelector)
        return own != nil && own != class_getInstanceMethod(WKWebView.self, Self.dragImageSelector) && (self as AnyObject) is NSDraggingSource
    }

    /// Drags the pending diagram, or else lets WebKit drag what it dragged.
    private func dragImage(_ image: NSImage, at point: NSPoint, offset: NSSize, event: NSEvent, pasteboard: NSPasteboard, source: AnyObject, slideBack: ObjCBool) {
        guard let drag = pendingDrag, let source = source as? NSDraggingSource else {
            guard let inherited = class_getMethodImplementation(WKWebView.self, Self.dragImageSelector) else { return }
            return unsafeBitCast(inherited, to: DragImage.self)(self, Self.dragImageSelector, image, point, offset, event, pasteboard, source, slideBack)
        }
        // The point is the image's lower left corner.
        let origin = isFlipped ? NSPoint(x: point.x, y: point.y - image.size.height) : point
        let item = NSDraggingItem(pasteboardWriter: drag.writer())
        item.setDraggingFrame(NSRect(origin: origin, size: image.size), contents: image)
        // WebKit stays the source, so the page learns when the drag ends.
        beginDraggingSession(with: [item], event: event, source: source)
    }

    // MARK: Dropping in

    /// What the view does with the current drop. It is decided when the drag
    /// enters, because the dragged items do not change.
    private enum DropHandling { case page, documents([URL]), refused }
    private var dropHandling = DropHandling.page

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        let pasteboard = sender.draggingPasteboard
        if pasteboard.types?.contains(DiagramDragWriter.markerType) == true { dropHandling = .refused }
        else if let urls = DocumentDrop.documentURLs(on: pasteboard) { dropHandling = .documents(urls) }
        else { dropHandling = .page }
        return dropOperation ?? super.draggingEntered(sender)
    }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        dropOperation ?? super.draggingUpdated(sender)
    }

    override func draggingExited(_ sender: NSDraggingInfo?) {
        guard case .page = dropHandling else { return }
        super.draggingExited(sender)
    }

    override func prepareForDragOperation(_ sender: NSDraggingInfo) -> Bool {
        switch dropHandling {
        case .page: return super.prepareForDragOperation(sender)
        case .documents: return true
        case .refused: return false
        }
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        switch dropHandling {
        case .page: return super.performDragOperation(sender)
        case .documents(let urls):
            DocumentDrop.open(urls)
            return true
        case .refused: return false
        }
    }

    override func concludeDragOperation(_ sender: NSDraggingInfo?) {
        guard case .page = dropHandling else { return }
        super.concludeDragOperation(sender)
    }

    /// The operation for a drop the page does not handle.
    private var dropOperation: NSDragOperation? {
        switch dropHandling {
        case .page: return nil
        case .documents: return .copy
        case .refused: return []
        }
    }
}

final class ClosureMenuItem: NSMenuItem, NSMenuItemValidation {
    private let handler: () -> Void
    /// Whether the item is enabled. A menu that enables its items itself
    /// asks the item, its own target.
    var canRun = true

    init(title: String, handler: @escaping () -> Void) {
        self.handler = handler
        super.init(title: title, action: #selector(run), keyEquivalent: "")
        target = self
    }

    required init(coder: NSCoder) { fatalError("init(coder:) is not used") }

    @objc private func run() { handler() }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool { canRun }
}

/// Draws PDF pages as bitmaps, for PNG export and copies.
enum PDFRasterizer {
    static let conversionFailed = RendererError.renderFailed(String(localized: "The diagram could not be converted to PNG."))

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
            throw RendererError.renderFailed(String(localized: "The diagram is too large for a PNG image."))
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

    /// Draws the first page of a PDF on white at a scale, as a PNG.
    static func png(fromPDF data: Data, scale: CGFloat) throws -> Data {
        guard let png = try bitmap(fromPDF: data, scale: scale).representation(using: .png, properties: [:]) else { throw conversionFailed }
        return png
    }
}
