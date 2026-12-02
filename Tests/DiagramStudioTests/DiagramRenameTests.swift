import Testing
@testable import DiagramStudioCore

struct DiagramRenameTests {
    private typealias Element = DiagramHitElement
    private static let svg = Element(tag: "svg", id: "m")

    private func target(_ element: Element, _ source: String, _ renderer: String) -> DiagramRename? {
        DiagramRename.target(for: [[Element(tag: "text"), element, Self.svg]], source: source, renderer: renderer)
    }

    private func entity(_ name: String) -> Element {
        Element(tag: "g", classes: ["entity"], attributes: ["data-qualified-name": name])
    }

    private let classes = """
    @startuml
    ' Animal is the base
    class Animal {
      +age: int
    }
    class "Long Duck" as Duck
    Animal <|-- Duck
    Duck --> Animal : Animal food
    note "Animal" as N1
    @enduml
    """

    @Test func plantUMLIdentifierRenamesEveryOccurrenceAsOneEdit() throws {
        let rename = try #require(target(entity("Animal"), classes, "plantuml"))
        #expect(rename.currentName == "Animal" && rename.label == nil)
        let result = try rename.renamed(in: classes, to: "Beast", renderer: "plantuml").get()
        #expect(result == """
        @startuml
        ' Animal is the base
        class Beast {
          +age: int
        }
        class "Long Duck" as Duck
        Beast <|-- Duck
        Duck --> Beast : Animal food
        note "Animal" as N1
        @enduml
        """)
    }

    @Test func plantUMLAliasRenamesTheLabel() throws {
        let rename = try #require(target(entity("Duck"), classes, "plantuml"))
        #expect(rename.label == "Long Duck")
        let result = try rename.renamed(in: classes, to: "Short Duck", renderer: "plantuml").get()
        #expect(result.contains(#"class "Short Duck" as Duck"#))
        #expect(rename.renamed(in: classes, to: #"A"B"#, renderer: "plantuml") == .failure(.invalidName))
        for separator in ["\n", "\r", "\u{2028}", "\u{2029}", "\u{0085}"] {
            #expect(rename.renamed(in: classes, to: "A\(separator)B", renderer: "plantuml") == .failure(.invalidName))
        }
        let identifier = try #require(target(entity("Animal"), classes, "plantuml"))
        #expect(identifier.renamed(in: classes, to: "A\u{2028}B", renderer: "plantuml") == .failure(.invalidName))
        #expect(identifier.renamed(in: classes, to: "A.*", renderer: "plantuml") == .failure(.invalidName))
    }

    @Test func namesAreCheckedBeforeTheRename() throws {
        let rename = try #require(target(entity("Animal"), classes, "plantuml"))
        #expect(rename.renamed(in: classes, to: "Duck", renderer: "plantuml") == .failure(.nameInUse))
        #expect(rename.renamed(in: classes, to: "Big Animal", renderer: "plantuml") == .failure(.invalidName))
        #expect(rename.renamed(in: classes, to: "a.b", renderer: "plantuml") == .failure(.invalidName))
        #expect(rename.renamed(in: classes, to: "Animal", renderer: "plantuml") == .failure(.unchanged))
    }

    @Test func linksAndUnknownNamesGiveNoTarget() {
        let link = Element(tag: "g", classes: ["link"], attributes: ["data-entity-1": "e1", "data-entity-2": "e2", "data-qualified-name": "x"])
        #expect(target(link, classes, "plantuml") == nil)
        #expect(target(entity("Missing"), classes, "plantuml") == nil)
        #expect(target(entity(".start."), classes, "plantuml") == nil)
    }

    private let flow = """
    flowchart TD
        A[Start] --> B{Is it?}
        B -->|Yes| C[OK]
        B --> End
        End --> A
    """

    @Test func mermaidNodeWithALabelRenamesTheLabel() throws {
        let node = Element(tag: "g", id: "m-flowchart-A-0", classes: ["node"])
        let rename = try #require(target(node, flow, "mermaid"))
        #expect(rename.identifier == "A" && rename.label == "Start")
        #expect(try rename.renamed(in: flow, to: "Begin", renderer: "mermaid").get().contains("A[Begin] --> B{Is it?}"))
        #expect(rename.renamed(in: flow, to: "Be]gin", renderer: "mermaid") == .failure(.invalidName))
        let question = try #require(target(Element(tag: "g", id: "m-flowchart-B-1", classes: ["node"]), flow, "mermaid"))
        #expect(question.label == "Is it?")
    }

    @Test func mermaidNodeWithoutALabelRenamesTheIdentifier() throws {
        let node = Element(tag: "g", id: "m-flowchart-End-3", classes: ["node"])
        let rename = try #require(target(node, flow, "mermaid"))
        #expect(rename.label == nil)
        let result = try rename.renamed(in: flow, to: "Done", renderer: "mermaid").get()
        #expect(result.contains("B --> Done") && result.contains("Done --> A"))
    }

    @Test func mermaidParticipantsAndMessages() throws {
        let sequence = """
        sequenceDiagram
            participant A as Alice
            actor Bob
            A->>Bob: Hello Bob
        """
        let alice = try #require(target(Element(tag: "g", attributes: ["data-et": "participant", "data-id": "A"]), sequence, "mermaid"))
        #expect(alice.label == "Alice")
        #expect(try alice.renamed(in: sequence, to: "Alicia", renderer: "mermaid").get().contains("participant A as Alicia"))
        let bob = try #require(target(Element(tag: "g", attributes: ["data-et": "participant", "data-id": "Bob"]), sequence, "mermaid"))
        let result = try bob.renamed(in: sequence, to: "Robert", renderer: "mermaid").get()
        #expect(result.contains("actor Robert") && result.contains("A->>Robert: Hello Bob"))
        #expect(target(Element(tag: "g", attributes: ["data-et": "message", "data-id": "i0"]), sequence, "mermaid") == nil)
    }
}
