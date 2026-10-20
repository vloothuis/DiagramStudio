import Foundation

/// The text of a document and the kind of file it is. It holds no window or
/// editor state, so it can back a SwiftUI file document.
struct DiagramDocument: Equatable {
    enum Kind {
        case plantUML, markdown

        /// Files ending in `.md` or `.markdown` are Markdown; anything else is diagram source.
        init(url: URL) {
            self = ["md", "markdown"].contains(url.pathExtension.lowercased()) ? .markdown : .plantUML
        }

        var defaultFileName: String { self == .markdown ? "Document.md" : "Diagram.puml" }
    }

    static let starter = """
    @startuml
    title A small example
    Alice -> Bob: Hello
    Bob --> Alice: Hi there
    @enduml
    """

    var text: String
    var kind: Kind

    var isMarkdown: Bool { kind == .markdown }

    init(text: String = starter, kind: Kind = .plantUML) {
        self.text = text
        self.kind = kind
    }

    /// The document to show for a file. A file that cannot be read keeps its
    /// kind but shows the starter diagram.
    init(launchURL: URL?) {
        self.init(text: launchURL.flatMap { try? String(contentsOf: $0, encoding: .utf8) } ?? Self.starter,
                  kind: launchURL.map(Kind.init(url:)) ?? .plantUML)
    }

    /// Markdown for document export. A single diagram exports as a document
    /// that contains just that diagram.
    var exportMarkdown: String { isMarkdown ? text : "```plantuml\n\(text)\n```\n" }

    /// Replaces the code of a diagram block. Returns nil when the block no
    /// longer fits the text.
    func replacingCode(of block: MarkdownDiagramBlock, with code: String) -> String? {
        let nsText = text as NSString
        guard NSMaxRange(block.range) <= nsText.length else { return nil }
        return nsText.replacingCharacters(in: block.range, with: code)
    }
}
