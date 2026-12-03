import AppKit
import Foundation
import Testing
@testable import DiagramStudio
@testable import DiagramStudioCore

/// Returns a 120 × 60 point PDF that is named after the renderer, and fails
/// for a source that contains "fail".
private struct ServiceStubRenderer: DiagramRenderer {
    let id: String
    let displayName = "Stub"

    func render(_ source: String, appearance: DiagramAppearance, folder: URL?) async throws -> String {
        "<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"120\" height=\"60\"/>"
    }

    func renderPDF(_ source: String, folder: URL?) async throws -> Data {
        if source.contains("fail") { throw RendererError.renderFailed("Line 2: Syntax error.") }
        let data = NSMutableData()
        var box = CGRect(x: 0, y: 0, width: 120, height: 60)
        guard let consumer = CGDataConsumer(data: data), let context = CGContext(consumer: consumer, mediaBox: &box, nil) else { return Data() }
        context.beginPDFPage(nil)
        context.endPDFPage()
        context.closePDF()
        // The renderer's name follows the end of the PDF, so tests can tell
        // which renderer drew it.
        return data as Data + Data("%\(id)".utf8)
    }
}

struct DetectedDocumentTests {
    @Test func findsPlantUMLByItsStartLine() {
        for text in ["@startuml\nA -> B\n@enduml", "  @startmindmap\n* Root\n@endmindmap", "' note\n@startgantt\n@endgantt"] {
            #expect(DetectedDocument(text: text) == DetectedDocument(kind: .plantUML, text: text))
        }
    }

    @Test func findsMermaidByItsFirstWord() {
        for text in ["graph TD\nA --> B", "flowchart LR; A --> B", "sequenceDiagram\nA->>B: Hi", "stateDiagram-v2\n[*] --> A",
                     "%% A comment\n%%{init: {'theme': 'dark'}}%%\n\npie title Pets\n\"Dogs\": 3",
                     "---\ntitle: Example\n---\nclassDiagram\nA <|-- B", "  gitGraph\n  commit"] {
            #expect(DetectedDocument(text: text).kind == .mermaid, "\(text)")
        }
    }

    @Test func treatsOtherTextAsPlantUML() {
        for text in ["A -> B", "Alice -> Bob: graph", "class Graph", "Graph TD"] {
            #expect(DetectedDocument(text: text).kind == .plantUML, "\(text)")
        }
    }

    @Test func unwrapsASingleFence() {
        #expect(DetectedDocument(text: "\n```mermaid\ngraph TD\nA --> B\n```\n") == DetectedDocument(kind: .mermaid, text: "graph TD\nA --> B"))
        #expect(DetectedDocument(text: "~~~plantuml\nA -> B\n~~~") == DetectedDocument(kind: .plantUML, text: "A -> B"))
    }

    @Test func findsMarkdown() {
        let fences = "Some text.\n\n```mermaid\ngraph TD\nA --> B\n```\n"
        #expect(DetectedDocument(text: fences) == DetectedDocument(kind: .markdown, text: fences))
        #expect(DetectedDocument(text: "# Notes\n\nText.").kind == .markdown)
    }

    @Test func picksTheDiagramToRender() {
        #expect(DetectedDocument(text: "graph TD\nA --> B").diagram! == ("mermaid", "graph TD\nA --> B"))
        #expect(DetectedDocument(text: "A -> B").diagram! == ("plantuml", "A -> B"))
        let markdown = "Intro\n\n```plantuml\nA -> B\n```\n\n```mermaid\ngraph TD\n```\n"
        #expect(DetectedDocument(text: markdown).diagram! == ("plantuml", "A -> B"))
        #expect(DetectedDocument(text: "# Notes\n\nNo diagrams.").diagram == nil)
    }
}

/// Uses pasteboards of its own, never the general one.
/// The tests run one at a time. givesUpWhenTheMainQueueCannotRun runs the
/// main run loop from a block on the main queue for a second. A service call
/// of another test that starts in that second also runs inside that block,
/// so its render cannot run and it gives up too.
@MainActor
@Suite(.serialized)
struct DiagramServicesTests {
    private let pasteboard = NSPasteboard(name: NSPasteboard.Name("DiagramStudioTests.\(UUID().uuidString)"))
    private let services: DiagramServices = {
        let services = DiagramServices()
        services.actions = ShortcutActions(registry: RendererRegistry(renderers: [ServiceStubRenderer(id: "plantuml"), ServiceStubRenderer(id: "mermaid")]))
        services.clipboard = NSPasteboard(name: NSPasteboard.Name("DiagramStudioTests.\(UUID().uuidString)"))
        services.timeout = 10
        return services
    }()

    @Test func rendersTheImageOfCopyImage() async throws {
        let item = try await services.imageItem(for: "graph TD\nA --> B")
        #expect(item.types == [.png, .pdf, .tiff])
        #expect(String(decoding: item.data(forType: .pdf) ?? Data(), as: UTF8.self).hasSuffix("%mermaid"))
        let png = try #require(item.data(forType: .png).flatMap(NSBitmapImageRep.init(data:)))
        #expect(png.pixelsWide == 240)
        #expect(png.size == NSSize(width: 120, height: 60))
    }

    @Test func rendersTheFirstDiagramOfMarkdown() async throws {
        let item = try await services.imageItem(for: "Intro\n\n```plantuml\nA -> B\n```\n")
        #expect(String(decoding: item.data(forType: .pdf) ?? Data(), as: UTF8.self).hasSuffix("%plantuml"))
    }

    @Test func explainsWhatCannotBeRendered() async {
        await #expect(throws: ShortcutError.self) { try await services.imageItem(for: "# Notes\n\nNo diagrams.") }
        do {
            _ = try await services.imageItem(for: "A -> fail")
            Issue.record("The render should fail.")
        } catch {
            #expect(error.localizedDescription == ShortcutActions.renderFailed.localizedDescription)
        }
    }

    @Test func readsTheSelectedText() throws {
        pasteboard.clearContents()
        #expect(throws: ShortcutError.self) { try DiagramServices.text(on: pasteboard) }
        pasteboard.setString(" \n", forType: .string)
        #expect(throws: ShortcutError.self) { try DiagramServices.text(on: pasteboard) }
        pasteboard.clearContents()
        pasteboard.setString("A -> B", forType: .string)
        #expect(try DiagramServices.text(on: pasteboard) == "A -> B")
    }

    @Test func opensTheDetectedKind() throws {
        #expect(try DiagramServices.document(for: "graph TD\nA --> B") == DiagramDocument(text: "graph TD\nA --> B", kind: .mermaid))
        #expect(try DiagramServices.document(for: "```plantuml\nA -> B\n```") == DiagramDocument(text: "A -> B", kind: .plantUML))
        #expect(try DiagramServices.document(for: "# Notes").kind == .markdown)
    }

    @Test func replacesTheSelectionWithTheImage() async {
        pasteboard.clearContents()
        pasteboard.setString("graph TD\nA --> B", forType: .string)
        let error = await callFromRunLoop { services.renderDiagramAsImage($0, userData: nil, error: $1) }
        #expect(error == nil)
        #expect(pasteboard.pasteboardItems?.first?.types == [.png, .pdf, .tiff])
        #expect(pasteboard.string(forType: .string) == nil)
    }

    @Test func copiesTheImageAndKeepsTheSelection() async {
        pasteboard.clearContents()
        pasteboard.setString("A -> B", forType: .string)
        let error = await callFromRunLoop { services.copyDiagramAsImage($0, userData: nil, error: $1) }
        #expect(error == nil)
        #expect(services.clipboard.pasteboardItems?.first?.types == [.png, .pdf, .tiff])
        #expect(pasteboard.string(forType: .string) == "A -> B")
    }

    @Test func reportsAFailedRender() async {
        pasteboard.clearContents()
        pasteboard.setString("A -> fail", forType: .string)
        let error = await callFromRunLoop { services.renderDiagramAsImage($0, userData: nil, error: $1) }
        #expect(error == ShortcutActions.renderFailed.localizedDescription)
        #expect(pasteboard.string(forType: .string) == "A -> fail")
    }

    /// Each item in Info.plist names a method of the provider, takes text,
    /// and shows by default. Only Render Diagram as Image returns images.
    @Test func registersEachItemInInfoPlist() throws {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Resources/Info.plist")
        let plist = try #require(try PropertyListSerialization.propertyList(from: Data(contentsOf: url), format: nil) as? [String: Any])
        let items = try #require(plist["NSServices"] as? [[String: Any]])
        let titles = items.compactMap { ($0["NSMenuItem"] as? [String: String])?["default"] }
        #expect(titles == ["Render Diagram as Image", "Copy Diagram as Image", "New Diagram from Selection"])
        for item in items {
            let message = try #require(item["NSMessage"] as? String)
            #expect(services.responds(to: NSSelectorFromString("\(message):userData:error:")), "\(message)")
            #expect((item["NSSendTypes"] as? [String])?.contains("public.utf8-plain-text") == true)
            #expect(item["NSRequiredContext"] is [String: Any])
            #expect(item["NSPortName"] as? String == plist["CFBundleExecutable"] as? String)
        }
        #expect(items.map { $0["NSReturnTypes"] as? [String] } == [["public.png", "com.adobe.pdf", "public.tiff"], nil, nil])
    }

    /// A test runs on the main queue, where the render cannot run while the
    /// service method waits. The method gives up soon instead of at the timeout.
    @Test func givesUpWhenTheMainQueueCannotRun() {
        pasteboard.clearContents()
        pasteboard.setString("A -> B", forType: .string)
        var error: NSString?
        let start = Date()
        services.renderDiagramAsImage(pasteboard, userData: nil, error: &error)
        #expect(error == "Diagram Studio could not render the diagram now.")
        #expect(Date().timeIntervalSince(start) < 5)
    }

    /// Calls a service method as AppKit does: from the run loop, not from a
    /// block on the main queue, which would keep the render from running.
    private func callFromRunLoop(_ method: @escaping @MainActor (NSPasteboard, AutoreleasingUnsafeMutablePointer<NSString?>) -> Void) async -> String? {
        let name = pasteboard.name
        return await withCheckedContinuation { continuation in
            RunLoop.main.perform(inModes: [.default]) {
                MainActor.assumeIsolated {
                    var error: NSString?
                    method(NSPasteboard(name: name), &error)
                    continuation.resume(returning: error as String?)
                }
            }
        }
    }
}
