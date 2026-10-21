import Testing
@testable import DiagramStudioCore

struct DiagramDescriptionTests {
    @Test func describesAPlantUMLSequenceDiagram() {
        let description = DiagramDescription(source: """
        @startuml
        title Checkout
        actor Customer
        participant Shop
        Customer -> Shop: order
        Shop -> Bank: charge
        @enduml
        """, renderer: "plantuml")
        #expect(description.kind == "PlantUML sequence diagram")
        #expect(description.label == "Checkout")
        #expect(description.text == "Checkout, PlantUML sequence diagram with Customer, Shop and Bank")
    }

    @Test func describesAMermaidFlowchartWithoutATitle() {
        let description = DiagramDescription(source: "flowchart LR\n  A[Start] --> B[End]\n", renderer: "mermaid")
        #expect(description.label == "Mermaid flowchart")
        #expect(description.text == "Mermaid flowchart with Start and End")
    }

    @Test func namesTheKindOfOtherDiagrams() {
        let kinds = [
            ("@startuml\nclass Order\nclass Line\nOrder *-- Line\n@enduml", "plantuml", "PlantUML class diagram"),
            ("@startuml\nstart\n:Pay;\nstop\n@enduml", "plantuml", "PlantUML activity diagram"),
            ("@startuml\n[*] --> Open\nstate Open\n@enduml", "plantuml", "PlantUML state diagram"),
            ("@startmindmap\n* Root\n** Leaf\n@endmindmap", "plantuml", "PlantUML mind map"),
            ("@startuml\nthis is not a diagram\n@enduml", "plantuml", "PlantUML diagram"),
            ("sequenceDiagram\n  Alice->>Bob: Hi", "mermaid", "Mermaid sequence diagram"),
            ("%% comment\nstateDiagram-v2\n  [*] --> Open", "mermaid", "Mermaid state diagram"),
            ("---\ntitle: Plan\n---\ngantt\n  title Plan", "mermaid", "Mermaid Gantt chart"),
        ]
        for (source, renderer, kind) in kinds {
            #expect(DiagramDescription(source: source, renderer: renderer).kind == kind, "\(source)")
        }
    }

    @Test func keepsTheTextShort() {
        let source = "@startuml\n" + (1...9).map { "participant P\($0)" }.joined(separator: "\n") + "\n@enduml"
        let description = DiagramDescription(source: source, renderer: "plantuml")
        #expect(description.names.count == 9)
        #expect(description.text == "PlantUML sequence diagram with P1, P2, P3, P4, P5, P6 and 3 more")
    }
}
