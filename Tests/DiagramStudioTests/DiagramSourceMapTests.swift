import Testing
@testable import DiagramStudioCore

/// The chains are as the hit test reports them for SVG that PlantUML
/// 1.2026.9 and Mermaid 12 wrote: the clicked element first, the root last.
struct DiagramSourceMapTests {
    private typealias Element = DiagramHitElement
    private static let svg = Element(tag: "svg")

    private func line(_ chain: [Element], _ source: String, _ renderer: String, theme: DiagramTheme = .softPastel) -> Int? {
        DiagramSourceMap.line(for: [chain + [Self.svg]], source: source, renderer: renderer, theme: theme)
    }

    private func entity(_ name: String, line: Int?, classes: [String] = ["entity"]) -> Element {
        var attributes = ["data-qualified-name": name]
        if let line { attributes["data-source-line"] = String(line) }
        return Element(tag: "g", classes: classes, attributes: attributes)
    }

    private func link(_ first: String, _ second: String, line: Int?) -> Element {
        var attributes = ["data-entity-1": "ent1", "data-entity-2": "ent2", "data-entity-1-name": first, "data-entity-2-name": second]
        if let line { attributes["data-source-line"] = String(line) }
        return Element(tag: "g", classes: ["link"], attributes: attributes)
    }

    // MARK: PlantUML

    private let classSource = """
    @startuml
    class Animal {
      +age: int
    }
    class "Long Duck" as Duck
    Animal <|-- Duck
    package shop {
      class Order
    }
    Duck --> Order
    @enduml
    """

    @Test func plantUMLEntitiesMapToTheirSourceLineThroughTheTheme() {
        // The theme adds its lines after @startuml; PlantUML counts from 0.
        #expect(line([Element(tag: "text"), entity("Animal", line: 378)], classSource, "plantuml") == 2)
        #expect(line([entity("Duck", line: 381)], classSource, "plantuml") == 5)
        #expect(line([entity("shop", line: 383, classes: ["cluster"])], classSource, "plantuml") == 7)
        #expect(line([entity("shop.Order", line: 384)], classSource, "plantuml") == 8)
        #expect(line([entity("Animal", line: 1)], classSource, "plantuml", theme: .classic) == 2)
    }

    @Test func plantUMLLinksUseTheirLineOrElseTheLineWithBothEnds() {
        // The browser engine gives the line of a link; the native engine does not.
        #expect(line([Element(tag: "path"), link("Animal", "Duck", line: 382)], classSource, "plantuml") == 6)
        #expect(line([link("Duck", "shop.Order", line: nil)], classSource, "plantuml") == 10)
    }

    @Test func plantUMLWithoutAUsableLineFindsTheFirstDefinition() {
        // A line in an included file, as for C4's macros, names something else.
        let c4 = """
        @startuml
        !include <C4/C4_Container>
        Person(customer, "Customer", "A shopper")
        System(shop, "Shop", "Sells things")
        Rel(customer, shop, "Uses")
        @enduml
        """
        #expect(line([entity("customer", line: 181)], c4, "plantuml") == 3)
        #expect(line([entity("shop", line: 376)], c4, "plantuml") == 4)
        #expect(line([link("customer", "shop", line: 1629)], c4, "plantuml") == 5)
        // A cached render from before an edit: the name is checked, not trusted.
        #expect(line([entity("Order", line: 378)], classSource, "plantuml") == 8)
    }

    @Test func plantUMLSequenceParticipantsAndMessages() {
        let source = """
        @startuml
        participant Alice
        actor Bob
        Alice -> Bob: Hello
        Bob --> Alice: Hi
        note right of Bob: Thinks
        @enduml
        """
        let head = entity("Bob", line: 379, classes: ["participant", "participant-head"])
        #expect(line([Element(tag: "rect"), head], source, "plantuml") == 3)
        #expect(line([Element(tag: "line"), link("Bob", "Alice", line: 381)], source, "plantuml") == 5)
        // A note has no data; its text finds it.
        #expect(line([Element(tag: "text", attributes: ["text": "Thinks"])], source, "plantuml") == 6)
    }

    @Test func plantUMLStartAndEndStates() {
        let source = "@startuml\n[*] --> Idle\nstate Running\nIdle --> Running : start\nRunning --> [*]\n@enduml"
        #expect(line([entity(".start.", line: 378, classes: ["start_entity"])], source, "plantuml") == 2)
        #expect(line([entity(".end.", line: 381, classes: ["end_entity"])], source, "plantuml") == 5)
        #expect(line([entity("Running", line: 379)], source, "plantuml") == 3)
    }

    @Test func plantUMLActivityActionsMapByTheirText() {
        let source = "@startuml\nstart\n:Read;\nif (ok?) then (yes)\n  :Write;\nendif\nstop\n@enduml"
        #expect(line([Element(tag: "text", attributes: ["text": "Write"]), Element(tag: "g")], source, "plantuml") == 5)
        #expect(line([Element(tag: "rect"), Element(tag: "g")], source, "plantuml") == nil)
        // A whole word comes before a part of a longer word.
        let longer = "@startuml\n:ReWrite;\n:Write;\n@enduml"
        #expect(line([Element(tag: "text", attributes: ["text": "Write"])], longer, "plantuml") == 3)
    }

    @Test func plantUMLSkipsCommentsAndLinesOutsideTheBlock() {
        let source = "' Animal is described below\n@startuml\n/' Animal\n'/\nclass Animal\n@enduml"
        #expect(line([entity("Animal", line: 9999)], source, "plantuml") == 5)
    }

    // MARK: Mermaid

    private let rootID = "mermaid-ebc90957-1374-47ef-aa85-c6de293f4105"

    private func mermaid(_ chain: [Element], _ source: String) -> Int? {
        DiagramSourceMap.line(for: [chain + [Element(tag: "svg", id: rootID)]], source: source, renderer: "mermaid")
    }

    private func node(_ local: String) -> Element {
        Element(tag: "g", id: "\(rootID)-\(local)", classes: ["node", "default"])
    }

    @Test func mermaidFlowchartNodesAndEdges() {
        let source = """
        flowchart TD
            A[Start] --> B{Is it?}
            B -->|Yes| C[OK]
            B -->|No| D[End]
        """
        #expect(mermaid([Element(tag: "p"), Element(tag: "foreignObject"), Element(tag: "g", classes: ["label"]), node("flowchart-A-0")], source) == 2)
        #expect(mermaid([node("flowchart-D-5")], source) == 4)
        #expect(mermaid([Element(tag: "path", attributes: ["data-edge": "true", "data-id": "L_B_C_0"])], source) == 3)
        #expect(mermaid([Element(tag: "g", classes: ["label"], attributes: ["data-id": "L_B_D_0"])], source) == 4)
    }

    @Test func mermaidNamesWithUnderscoresAndHyphens() {
        let source = "flowchart LR\n    first_step --> second_step\n    second_step --> LINE-ITEM"
        #expect(mermaid([Element(tag: "path", attributes: ["data-edge": "true", "data-id": "L_first_step_second_step_0"])], source) == 2)
        #expect(mermaid([node("flowchart-LINE-ITEM-2")], source) == 3)
    }

    @Test func mermaidClassDiagramPrefersTheClassDeclaration() {
        let source = """
        classDiagram
            Animal <|-- Duck
            class Animal {
                +int age
            }
            class Duck {
                +swim()
            }
        """
        #expect(mermaid([node("classId-Animal-0")], source) == 3)
        #expect(mermaid([node("classId-Duck-1")], source) == 6)
        #expect(mermaid([Element(tag: "path", attributes: ["data-edge": "true", "data-id": "id_Animal_Duck_1"])], source) == 2)
    }

    @Test func mermaidStateDiagram() {
        let source = """
        stateDiagram-v2
            [*] --> Idle
            Idle --> Running : start
            Running --> Idle : stop
            Running --> [*]
        """
        #expect(mermaid([node("state-root_start-0")], source) == 2)
        #expect(mermaid([node("state-Idle-2")], source) == 2)
        #expect(mermaid([node("state-Running-3")], source) == 3)
        #expect(mermaid([node("state-root_end-3")], source) == 5)
        #expect(mermaid([Element(tag: "g", classes: ["label"], attributes: ["data-id": "edge2"])], source) == 4)
    }

    @Test func mermaidERDiagram() {
        let source = """
        erDiagram
            CUSTOMER ||--o{ ORDER : places
            ORDER ||--|{ LINE-ITEM : contains
            CUSTOMER {
                string name
            }
        """
        #expect(mermaid([node("entity-CUSTOMER-0")], source) == 4)
        #expect(mermaid([node("entity-LINE-ITEM-2")], source) == 3)
        #expect(mermaid([Element(tag: "path", attributes: ["data-edge": "true", "data-id": "id_entity-ORDER-1_entity-LINE-ITEM-2_1"])], source) == 3)
    }

    @Test func mermaidSequenceDiagram() {
        let source = """
        ---
        title: Greeting
        ---
        sequenceDiagram
            %% Alice starts
            participant Alice
            actor Bob
            Alice->>Bob: Hello
            Bob-->>Alice: Hi
            Alice->>Bob: Bye
            Note right of Bob: Thinks
        """
        #expect(mermaid([Element(tag: "rect"), Element(tag: "g", attributes: ["data-et": "participant", "data-id": "Alice"])], source) == 6)
        #expect(mermaid([Element(tag: "rect", classes: ["actor", "actor-bottom"], attributes: ["name": "Bob"])], source) == 7)
        #expect(mermaid([Element(tag: "line", attributes: ["data-et": "life-line", "data-id": "Bob"])], source) == 7)
        let bye = Element(tag: "line", attributes: ["data-et": "message", "data-id": "i2", "data-from": "Alice", "data-to": "Bob"])
        #expect(mermaid([bye], source) == 10)
        #expect(mermaid([Element(tag: "g", attributes: ["data-et": "note", "data-id": "i3"])], source) == 11)
    }

    @Test func mermaidMessageBetweenTheSameParticipants() {
        let source = "sequenceDiagram\n    participant Alice\n    actor Bob\n    Alice->>Bob: Hello\n    Bob-->>Alice: Hi\n"
        let hi = Element(tag: "line", classes: ["messageLine1"], attributes: ["data-et": "message", "data-id": "i1", "data-from": "Bob", "data-to": "Alice"])
        #expect(mermaid([hi], source) == 5)
    }

    @Test func nothingMapsForAnUnknownElement() {
        #expect(mermaid([Element(tag: "rect"), Element(tag: "g", classes: ["root"])], "flowchart TD\n    A --> B") == nil)
        #expect(DiagramSourceMap.line(for: [], source: "flowchart TD", renderer: "mermaid") == nil)
    }

    @Test func wholeWordsOnly() {
        #expect(DiagramSourceMap.mentions("Order --> OrderLine", any: ["Order"]))
        #expect(!DiagramSourceMap.mentions("OrderLine --> Item", any: ["Order"]))
        #expect(DiagramSourceMap.mentions("A-->B", any: ["B"]))
        #expect(!DiagramSourceMap.mentions("A_B", any: ["B"]))
    }
}
