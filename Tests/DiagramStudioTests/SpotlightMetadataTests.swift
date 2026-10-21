import Foundation
import Testing
@testable import DiagramStudioCore

struct SpotlightMetadataTests {
    private static let packageDirectory = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

    @Test func readsAPlantUMLSequenceDiagram() {
        let source = """
        @startuml
        !theme plain
        skinparam monochrome true
        title Checkout Flow
        actor Customer
        participant "Payment Gateway" as PG #lightblue
        ' A comment that the diagram does not show
        Customer -> PG ++ : authorise card
        PG --> Customer: <b>approved</b>
        note right of PG: retries\\nthree times
        @enduml
        """
        let metadata = SpotlightMetadata(text: source, kind: .plantUML)
        #expect(metadata.title == "Checkout Flow")
        #expect(metadata.keywords == ["Checkout Flow", "Customer", "Payment Gateway", "PG"])
        #expect(metadata.textContent == """
        title Checkout Flow
        actor Customer
        participant Payment Gateway as PG
        Customer PG authorise card
        PG Customer approved
        note right of PG retries three times
        """)
        for noise in ["@startuml", "skinparam", "theme", "comment", "lightblue", "->", "<b>", "\\n"] {
            #expect(!metadata.textContent.contains(noise), "\(noise)")
        }
    }

    @Test func readsPlantUMLDeclarationsAndConnections() {
        let source = """
        @startuml
        class Order <<entity>> {
          +total: Money
        }
        abstract class Shape
        interface Repository
        enum Status { OPEN }
        component [Web API] as api
        usecase (Place order) as UC1
        actor :Shop Owner: as owner
        Order "1" *-- "many" LineItem : contains
        Car o-- Wheel
        [Billing] ..> [Ledger] : posts
        owner --> (Place order)
        Shape <|-- Circle
        @enduml
        """
        let keywords = SpotlightMetadata(text: source, kind: .plantUML).keywords
        #expect(keywords == ["Order", "Shape", "Repository", "Status", "Web API", "api", "Place order", "UC1", "Shop Owner",
                             "owner", "LineItem", "Car", "Wheel", "Billing", "Ledger", "Circle"])
    }

    @Test func readsPlantUMLNotesLegendsAndBlocks() {
        let source = """
        @startuml
        <style>
        participant { BackgroundColor red }
        </style>
        skinparam sequence {
          ArrowColor DeepSkyBlue
        }
        /' A block comment
        over two lines '/
        title
          Order handling
        end title
        Alice -> Bob /' inline '/ : Hello
        note over Alice
          Remember the receipt
        end note
        legend right
          Blue arrows are async
        endlegend
        @enduml
        """
        let metadata = SpotlightMetadata(text: source, kind: .plantUML)
        #expect(metadata.title == "Order handling")
        #expect(metadata.keywords == ["Order handling", "Alice", "Bob"])
        #expect(metadata.textContent == """
        title
        Order handling
        Alice Bob Hello
        note over Alice
        Remember the receipt
        legend right
        Blue arrows are async
        """)
    }

    @Test func readsC4Macros() {
        let source = """
        @startuml
        !include <C4/C4_Container>
        Person(customer, "Online Shopper", "Buys things")
        System_Boundary(shop, "Web Shop") {
          Container(web, "Storefront", "Swift")
        }
        Rel(customer, web, "Browses")
        @enduml
        """
        let metadata = SpotlightMetadata(text: source, kind: .plantUML)
        #expect(metadata.keywords == ["Online Shopper", "Web Shop", "Storefront"])
        #expect(metadata.textContent.contains("Browses"))
        #expect(!metadata.textContent.contains("include"))
    }

    @Test func readsAPlantUMLActivityDiagram() {
        let source = "@startuml\nstart\n:Receive order;\nif (In stock?) then (yes)\n  :Ship it;\nelse (no)\n  :Back-order;\nendif\nstop\n@enduml"
        let metadata = SpotlightMetadata(text: source, kind: .plantUML)
        #expect(metadata.textContent == "Receive order\nif In stock? then yes\nShip it\nelse no\nBack-order")
        #expect(metadata.keywords.isEmpty)
        #expect(metadata.title == nil)
    }

    @Test func readsAMermaidFlowchart() {
        let source = """
        ---
        title: Order Pipeline
        config:
          theme: dark
        ---
        flowchart LR
          %% A comment
          start([Order placed]) --> check{In stock?}
          check -->|Yes| ship[Ship parcel]
          check -- No --> Backorder
          Backorder & ship --> done((Done))
          classDef warn fill:#f96
          class Backorder warn
          style ship fill:#9f6
          click ship "https://example.com"
        """
        let metadata = SpotlightMetadata(text: source, kind: .mermaid)
        #expect(metadata.title == "Order Pipeline")
        #expect(metadata.keywords == ["Order Pipeline", "Order placed", "In stock?", "Ship parcel", "Done", "Backorder"])
        #expect(metadata.textContent == """
        Order Pipeline
        start Order placed check In stock?
        check Yes ship Ship parcel
        check No Backorder
        Backorder ship done Done
        """)
    }

    @Test func readsAMermaidSequenceDiagram() {
        let source = """
        sequenceDiagram
            autonumber
            participant A as Alice Smith
            actor Bob
            A->>+Bob: Hello Bob
            Bob-->>-A: Hi Alice
            Note over A,Bob: A typical greeting
            loop Every minute
                A-)Bob: Ping
            end
        """
        let metadata = SpotlightMetadata(text: source, kind: .mermaid)
        #expect(metadata.title == nil)
        #expect(metadata.keywords == ["Alice Smith", "Bob"])
        #expect(metadata.textContent.contains("Hello Bob"))
        #expect(metadata.textContent.contains("A typical greeting"))
        #expect(metadata.textContent.contains("Every minute"))
        #expect(!metadata.textContent.contains("autonumber"))
    }

    @Test func readsMermaidClassStateAndEntityDiagrams() {
        #expect(SpotlightMetadata(text: "classDiagram\n  class Animal\n  class Duck[\"Rubber Duck\"]\n  Animal <|-- Zebra\n  Zoo \"1\" *-- \"many\" Animal : holds",
                                  kind: .mermaid).keywords == ["Animal", "Rubber Duck", "Zebra", "Zoo"])
        #expect(SpotlightMetadata(text: "stateDiagram-v2\n  state \"Waiting for payment\" as Waiting\n  [*] --> Waiting\n  Waiting --> Paid : pays",
                                  kind: .mermaid).keywords == ["Waiting for payment", "Paid"])
        #expect(SpotlightMetadata(text: "erDiagram\n  CUSTOMER ||--o{ ORDER : places\n  ORDER {\n    string id\n  }",
                                  kind: .mermaid).keywords == ["CUSTOMER", "ORDER"])
    }

    @Test func readsOtherMermaidDiagrams() {
        let pie = SpotlightMetadata(text: "pie title Pets adopted\n  \"Dogs\" : 386\n  \"Cats\" : 85", kind: .mermaid)
        #expect(pie.title == "Pets adopted")
        #expect(pie.keywords == ["Pets adopted", "Dogs", "Cats"])
        let mindmap = SpotlightMetadata(text: "mindmap\n  root((Big idea))\n    Research\n      ::icon(fa fa-book)\n    Prototype", kind: .mermaid)
        #expect(mindmap.keywords == ["Big idea", "Research", "Prototype"])
        let gantt = SpotlightMetadata(text: "gantt\n  title Release plan\n  dateFormat YYYY-MM-DD\n  section Build\n  Write code :a1, 2026-01-01, 30d", kind: .mermaid)
        #expect(gantt.title == "Release plan")
        #expect(gantt.textContent == "title Release plan\nsection Build\nWrite code a1, 2026-01-01, 30d")
    }

    @Test func readsMarkdownHeadingsAndDiagrams() {
        let markdown = """
        Intro text before the heading.

        # Architecture Notes

        Some **bold** prose.

        ## Payments

        ```plantuml
        @startuml
        title Card flow
        Shopper -> Bank : pay
        @enduml
        ```

        ```mermaid
        graph TD
          A[Warehouse] --> B[Courier]
        ```
        """
        let metadata = SpotlightMetadata(text: markdown, kind: .markdown)
        #expect(metadata.title == "Architecture Notes")
        #expect(metadata.keywords == ["Architecture Notes", "Payments", "Card flow", "Shopper", "Bank", "Warehouse", "Courier"])
        #expect(metadata.textContent.contains("Some **bold** prose."))
        #expect(metadata.textContent.contains("title Card flow\nShopper Bank pay"))
        #expect(metadata.textContent.contains("A Warehouse B Courier"))
        #expect(!metadata.textContent.contains("```"))
        #expect(!metadata.textContent.contains("@startuml"))
    }

    @Test func choosesTheMarkdownTitle() {
        #expect(SpotlightMetadata(text: "---\ntitle: \"Front Matter\"\n---\n# Heading", kind: .markdown).title == "Front Matter")
        #expect(SpotlightMetadata(text: "## Second level\n\n# First level", kind: .markdown).title == "First level")
        #expect(SpotlightMetadata(text: "### Only heading", kind: .markdown).title == "Only heading")
        #expect(SpotlightMetadata(text: "Text\n\n```mermaid\npie title Share\n\"A\" : 1\n```", kind: .markdown).title == "Share")
        #expect(SpotlightMetadata(text: "Just text", kind: .markdown).title == nil)
    }

    @Test func handlesEmptyAndOddInput() {
        for kind in [DocumentKind.plantUML, .mermaid, .markdown] {
            let empty = SpotlightMetadata(text: "", kind: kind)
            #expect(empty.title == nil && empty.textContent.isEmpty && empty.keywords.isEmpty)
            _ = SpotlightMetadata(text: "\"\"\"[[[(((-->:::<<", kind: kind)
            _ = SpotlightMetadata(text: String(repeating: "/'", count: 50), kind: kind)
        }
        let unfinished = SpotlightMetadata(text: "@startuml\nnote left\nNever ends\n/' open comment", kind: .plantUML)
        #expect(unfinished.textContent == "note left\nNever ends")
    }

    @Test func limitsTheKeywords() {
        let source = (0..<500).map { "participant P\($0)" }.joined(separator: "\n")
        #expect(SpotlightMetadata(text: source, kind: .plantUML).keywords.count == SpotlightMetadata.maximumKeywords)
    }

    /// A large file must import well within the time Spotlight allows.
    @Test func readsALargeFileQuickly() {
        let lines = (0..<20_000).map { "Service\($0 % 300) -> Store\($0 % 70) : request number \($0)" }
        let start = Date()
        let metadata = SpotlightMetadata(text: "@startuml\n" + lines.joined(separator: "\n") + "\n@enduml", kind: .plantUML)
        #expect(Date().timeIntervalSince(start) < 5)
        #expect(metadata.textContent.contains("request number 19999"))
    }

    @Test func extensionSupportsTheAppsDocumentTypes() throws {
        let url = Self.packageDirectory.appendingPathComponent("Resources/Spotlight/Info.plist")
        let plist = try #require(try PropertyListSerialization.propertyList(from: Data(contentsOf: url), format: nil) as? [String: Any])
        let attributes = try #require(plist["NSExtension"] as? [String: Any])
        #expect(attributes["NSExtensionPointIdentifier"] as? String == "com.apple.spotlight.import")
        #expect((attributes["NSExtensionAttributes"] as? [String: Any])?["CSSupportedContentTypes"] as? [String]
            == [DocumentKind.plantUML, .mermaid, .markdown].map(\.contentType.identifier))
    }

    /// Checks the extension in the app that build-app.sh built, when there is one.
    @Test(.enabled(if: FileManager.default.fileExists(atPath: packageDirectory.appendingPathComponent("Diagram Studio.app").path)))
    func builtExtensionHasItsKeysAndEntitlements() throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/bash")
        process.arguments = ["Scripts/check-spotlight-extension.sh", "Diagram Studio.app"]
        process.currentDirectoryURL = Self.packageDirectory
        let errors = Pipe()
        process.standardError = errors
        try process.run()
        process.waitUntilExit()
        let message = String(decoding: errors.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        #expect(process.terminationStatus == 0, "\(message)")
    }
}
