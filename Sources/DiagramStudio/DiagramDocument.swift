import DiagramStudioCore
import Foundation
import UniformTypeIdentifiers

/// Why a file could not be opened as a document.
enum DocumentReadError: LocalizedError, Equatable {
    case notUTF8(fileName: String?)
    case notAFile(fileName: String?)

    var errorDescription: String? {
        switch self {
        case .notUTF8(let fileName): return String(localized: "\(Self.name(fileName)) could not be opened because it is not UTF-8 text.")
        case .notAFile(let fileName): return String(localized: "\(Self.name(fileName)) could not be opened because it is not a text file.")
        }
    }

    var recoverySuggestion: String? {
        switch self {
        case .notUTF8: return String(localized: "Diagram Studio opens UTF-8 text only. Save the file as UTF-8 in another editor, then open it again.")
        case .notAFile: return String(localized: "Choose a PlantUML, Mermaid or Markdown file.")
        }
    }

    private static func name(_ fileName: String?) -> String { fileName.map { String(localized: "“\($0)”") } ?? String(localized: "The file") }
}

/// The text of a document and the kind of file it is. It holds no window or
/// editor state, so it can back a SwiftUI file document.
struct DiagramDocument: Equatable {
    typealias Kind = DocumentKind

    /// The types the app opens and saves. Plain text opens as PlantUML source.
    static let contentTypes: [UTType] = [.plantUMLSource, .mermaidSource, .markdownText, .plainText]

    static let starter = """
    @startuml
    title A small example
    Alice -> Bob: Hello
    Bob --> Alice: Hi there
    @enduml
    """

    static let mermaidStarter = """
    ---
    title: A small example
    ---
    sequenceDiagram
        Alice->>Bob: Hello
        Bob-->>Alice: Hi there
    """

    var text: String
    var kind: Kind

    var isMarkdown: Bool { kind == .markdown }

    init(text: String = starter, kind: Kind = .plantUML) {
        self.text = text
        self.kind = kind
    }

    /// Reads a file's contents, which must be UTF-8 text. The file name is
    /// only used in the error message.
    init(data: Data, contentType: UTType, fileName: String? = nil) throws {
        guard let text = String(data: data, encoding: .utf8) else { throw DocumentReadError.notUTF8(fileName: fileName) }
        self.init(text: text, kind: Kind(contentType: contentType))
    }

    /// The file contents to save.
    var data: Data { Data(text.utf8) }

    /// Markdown for document export. A single diagram exports as a document
    /// that contains just that diagram.
    var exportMarkdown: String { kind.rendererID.map { "```\($0)\n\(text)\n```\n" } ?? text }

    /// Replaces the code of a diagram block. Returns nil when the block no
    /// longer fits the text.
    func replacingCode(of block: MarkdownDiagramBlock, with code: String) -> String? {
        let nsText = text as NSString
        guard NSMaxRange(block.range) <= nsText.length else { return nil }
        // In an empty block the closing fence may follow the opening line
        // directly. New code then needs its own line.
        let atClosing = block.range.length == 0 && block.range.location < nsText.length
            && ![0x0A, 0x0D].contains(nsText.character(at: block.range.location))
        return nsText.replacingCharacters(in: block.range, with: atClosing && !code.isEmpty ? code + "\n" : code)
    }
}
