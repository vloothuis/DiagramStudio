import Foundation
import UniformTypeIdentifiers

extension UTType {
    /// PlantUML source, declared in Info.plist for `.puml`, `.plantuml`, `.pu`, `.iuml` and `.wsd`.
    static let plantUMLSource = UTType(importedAs: "com.plantuml.source", conformingTo: .plainText)
    /// Markdown, declared in Info.plist for `.md` and `.markdown`.
    static let markdownText = UTType(importedAs: "net.daringfireball.markdown", conformingTo: .plainText)
}

/// The text of a document and the kind of file it is. It holds no window or
/// editor state, so it can back a SwiftUI file document.
struct DiagramDocument: Equatable {
    enum Kind {
        case plantUML, markdown

        /// Files ending in `.md`, `.markdown` or another Markdown extension the
        /// system knows are Markdown; anything else is diagram source.
        init(url: URL) {
            let pathExtension = url.pathExtension.lowercased()
            let isMarkdown = ["md", "markdown"].contains(pathExtension)
                || UTType(filenameExtension: pathExtension)?.conforms(to: .markdownText) == true
            self = isMarkdown ? .markdown : .plantUML
        }

        /// Markdown content types are Markdown; any other text is diagram source.
        init(contentType: UTType) {
            self = contentType.conforms(to: .markdownText) ? .markdown : .plantUML
        }

        /// The type a new document of this kind is saved as.
        var contentType: UTType { self == .markdown ? .markdownText : .plantUMLSource }
    }

    /// The types the app opens and saves. Plain text opens as diagram source.
    static let contentTypes: [UTType] = [.plantUMLSource, .markdownText, .plainText]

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

    /// Reads a file's contents, which must be UTF-8 text.
    init(data: Data, contentType: UTType) throws {
        guard let text = String(data: data, encoding: .utf8) else { throw CocoaError(.fileReadInapplicableStringEncoding) }
        self.init(text: text, kind: Kind(contentType: contentType))
    }

    /// The file contents to save.
    var data: Data { Data(text.utf8) }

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
