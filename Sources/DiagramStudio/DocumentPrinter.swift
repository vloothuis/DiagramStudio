import AppKit
import DiagramStudioCore

/// File > Page Setup and Print for one document window. A Markdown document
/// prints the page that HTML and PDF export make, so the editor's toolbars,
/// cards and selection never print. A diagram file prints its light diagram
/// on one page.
@MainActor
final class DocumentPrinter {
    enum Content: Equatable {
        case markdown(String, baseDirectory: URL?)
        case diagram(DiagramSource)
    }

    /// The window's page setup: paper size, orientation and scale.
    let printInfo = DocumentPrinter.defaultPrintInfo()
    private var isBusy = false

    /// The app's page setup with the margins of PDF export.
    static func defaultPrintInfo(from shared: NSPrintInfo = .shared) -> NSPrintInfo {
        let info = shared.copy() as! NSPrintInfo
        info.topMargin = HTMLPrinter.margin; info.bottomMargin = HTMLPrinter.margin
        info.leftMargin = HTMLPrinter.margin; info.rightMargin = HTMLPrinter.margin
        return info
    }

    /// Shows Page Setup as a sheet on the window.
    func runPageLayout(on window: NSWindow) {
        guard !isBusy, window.attachedSheet == nil else { return }
        isBusy = true
        NSPageLayout().beginSheet(using: printInfo, on: window) { [weak self] _ in self?.isBusy = false }
    }

    /// Renders the content, then shows the print panel with a preview as a
    /// sheet on the window. Cancelling the panel is not an error.
    func print(_ content: Content, title: String, on window: NSWindow, registry: RendererRegistry) async throws {
        guard !isBusy, window.attachedSheet == nil else { return }
        isBusy = true
        defer { isBusy = false }
        let info = printInfo.copy() as! NSPrintInfo
        _ = try await Self.print(content, title: title, info: info, registry: registry, window: window)
    }

    /// Prints the content with `info`. With a window, the print panel and the
    /// progress show as sheets on it; without one, the job runs without panels,
    /// which tests use to print to a PDF file. `fitsToPage` is the first choice
    /// for a diagram. Returns false when the user cancels.
    static func print(_ content: Content, title: String, info: NSPrintInfo, registry: RendererRegistry, window: NSWindow?, fitsToPage: Bool = true) async throws -> Bool {
        let configure: (NSPrintOperation) -> Void = { operation in
            operation.jobTitle = title
            operation.showsPrintPanel = window != nil
            operation.showsProgressPanel = window != nil
            operation.printPanel.options.formUnion([.showsPreview, .showsCopies, .showsPageRange, .showsPaperSize, .showsOrientation, .showsScaling])
        }
        switch content {
        case .markdown(let markdown, let baseDirectory):
            let html = try await HTMLDocumentExporter(registry: registry).html(markdown: markdown, baseDirectory: baseDirectory, title: title)
            return try await HTMLPrinter().print(html, info: info, window: window, configure: configure)
        case .diagram(let diagram):
            guard let renderer = registry.renderer(for: diagram.renderer) else { throw RendererError.renderFailed(String(localized: "The \(diagram.renderer) renderer is not available.")) }
            let view = try DiagramPrintView(pdf: try await renderer.renderPDF(diagram.source, folder: diagram.folder), info: info)
            let operation = NSPrintOperation(view: view, printInfo: info)
            configure(operation)
            let options = DiagramPrintOptions()
            options.fitsToPage = fitsToPage
            view.fitsToPage = fitsToPage
            options.onChange = { [weak view] in view?.fitsToPage = $0 }
            operation.printPanel.addAccessoryController(options)
            if let window { return await PrintOperationRunner.run(operation, for: window) }
            return operation.run()
        }
    }
}

/// Runs a print operation for a window and waits until it has finished.
@MainActor
final class PrintOperationRunner: NSObject {
    private var finished: CheckedContinuation<Bool, Never>?

    static func run(_ operation: NSPrintOperation, for window: NSWindow) async -> Bool {
        let runner = PrintOperationRunner()
        return await withCheckedContinuation { continuation in
            runner.finished = continuation
            operation.runModal(for: window, delegate: runner, didRun: #selector(printOperationDidRun(_:success:contextInfo:)), contextInfo: nil)
        }
    }

    @objc private func printOperationDidRun(_ operation: NSPrintOperation, success: Bool, contextInfo: UnsafeMutableRawPointer?) {
        finished?.resume(returning: success)
        finished = nil
    }
}

/// One page with a diagram, centred in the area within the margins. It fits
/// the diagram to that area, keeping its aspect ratio, or prints it at its
/// own size and clips what does not fit.
final class DiagramPrintView: NSView {
    private let page: CGPDFPage
    var fitsToPage = true { didSet { needsDisplay = true } }

    init(pdf: Data, info: NSPrintInfo) throws {
        guard let provider = CGDataProvider(data: pdf as CFData), let page = CGPDFDocument(provider)?.page(at: 1) else {
            throw RendererError.renderFailed(String(localized: "The diagram could not be prepared for printing."))
        }
        self.page = page
        super.init(frame: NSRect(origin: .zero, size: Self.printableSize(info)))
    }

    required init?(coder: NSCoder) { nil }

    /// The area within the margins, in the view's points. The print system
    /// scales the view by the scale in Page Setup, so the area grows as the
    /// scale shrinks.
    static func printableSize(_ info: NSPrintInfo) -> NSSize {
        let scale = max(info.scalingFactor, 0.01)
        return NSSize(width: max(info.paperSize.width - info.leftMargin - info.rightMargin, 1) / scale,
                      height: max(info.paperSize.height - info.topMargin - info.bottomMargin, 1) / scale)
    }

    /// Where a diagram of `size` goes in `area`: centred, and scaled to fit
    /// when `fitsToPage` is set.
    static func diagramRect(size: CGSize, in area: CGRect, fitsToPage: Bool) -> CGRect {
        guard size.width > 0, size.height > 0 else { return .zero }
        let scale = fitsToPage ? min(area.width / size.width, area.height / size.height) : 1
        let width = size.width * scale, height = size.height * scale
        return CGRect(x: area.midX - width / 2, y: area.midY - height / 2, width: width, height: height)
    }

    /// The paper, margins or scale can change in the print panel.
    override func knowsPageRange(_ range: NSRangePointer) -> Bool {
        if let info = NSPrintOperation.current?.printInfo { setFrameSize(Self.printableSize(info)) }
        range.pointee = NSRange(location: 1, length: 1)
        return true
    }

    override func rectForPage(_ page: Int) -> NSRect { bounds }

    override func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        let box = page.getBoxRect(.cropBox)
        let target = Self.diagramRect(size: box.size, in: bounds, fitsToPage: fitsToPage)
        guard !target.isEmpty else { return }
        context.saveGState()
        context.clip(to: bounds)
        context.translateBy(x: target.minX, y: target.minY)
        context.scaleBy(x: target.width / box.width, y: target.height / box.height)
        context.translateBy(x: -box.minX, y: -box.minY)
        context.drawPDFPage(page)
        context.restoreGState()
    }
}

/// The print panel's choice between Fit to Page and Actual Size.
final class DiagramPrintOptions: NSViewController, NSPrintPanelAccessorizing {
    @objc dynamic var fitsToPage = true { didSet { onChange(fitsToPage) } }
    var onChange: (Bool) -> Void = { _ in }
    private static let titles = [String(localized: "Fit to Page"), String(localized: "Actual Size")]

    override func loadView() {
        title = String(localized: "Diagram")
        let popUp = NSPopUpButton(frame: .zero, pullsDown: false)
        popUp.addItems(withTitles: Self.titles)
        popUp.selectItem(at: fitsToPage ? 0 : 1)
        popUp.target = self
        popUp.action = #selector(sizeChanged(_:))
        let row = NSStackView(views: [NSTextField(labelWithString: String(localized: "Diagram size:")), popUp])
        row.edgeInsets = NSEdgeInsets(top: 12, left: 20, bottom: 12, right: 20)
        view = row
    }

    @objc private func sizeChanged(_ sender: NSPopUpButton) {
        fitsToPage = sender.indexOfSelectedItem == 0
    }

    func localizedSummaryItems() -> [[NSPrintPanel.AccessorySummaryKey: String]] {
        [[.itemName: String(localized: "Diagram Size"), .itemDescription: Self.titles[fitsToPage ? 0 : 1]]]
    }

    func keyPathsForValuesAffectingPreview() -> Set<String> { ["fitsToPage"] }
}
