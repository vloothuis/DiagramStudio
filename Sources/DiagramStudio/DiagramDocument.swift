import Foundation
import UniformTypeIdentifiers

extension UTType {
    /// PlantUML source, declared in Info.plist for `.puml`, `.plantuml`, `.pu`, `.iuml` and `.wsd`.
    static let plantUMLSource = UTType(importedAs: "com.plantuml.source", conformingTo: .plainText)
    /// Markdown, declared in Info.plist for `.md` and `.markdown`.
    static let markdownText = UTType(importedAs: "net.daringfireball.markdown", conformingTo: .plainText)
    /// Mermaid source, declared in Info.plist for `.mmd` and `.mermaid`.
    static let mermaidSource = UTType(importedAs: "org.mermaid-js.mermaid", conformingTo: .plainText)
}

/// Why a file could not be opened as a document.
enum DocumentReadError: LocalizedError, Equatable {
    case notUTF8(fileName: String?)
    case notAFile(fileName: String?)

    var errorDescription: String? {
        switch self {
        case .notUTF8(let fileName): return "\(Self.name(fileName)) could not be opened because it is not UTF-8 text."
        case .notAFile(let fileName): return "\(Self.name(fileName)) could not be opened because it is not a text file."
        }
    }

    var recoverySuggestion: String? {
        switch self {
        case .notUTF8: return "Diagram Studio opens UTF-8 text only. Save the file as UTF-8 in another editor, then open it again."
        case .notAFile: return "Choose a PlantUML, Mermaid or Markdown file."
        }
    }

    private static func name(_ fileName: String?) -> String { fileName.map { "“\($0)”" } ?? "The file" }
}

/// The text of a document and the kind of file it is. It holds no window or
/// editor state, so it can back a SwiftUI file document.
struct DiagramDocument: Equatable {
    enum Kind {
        case plantUML, mermaid, markdown

        /// Files ending in `.md`, `.markdown` or another Markdown extension the
        /// system knows are Markdown, and `.mmd` and `.mermaid` files are
        /// Mermaid; anything else is PlantUML source.
        init(url: URL) {
            let pathExtension = url.pathExtension.lowercased()
            let type = UTType(filenameExtension: pathExtension)
            if ["md", "markdown"].contains(pathExtension) || type?.conforms(to: .markdownText) == true {
                self = .markdown
            } else if ["mmd", "mermaid"].contains(pathExtension) || type?.conforms(to: .mermaidSource) == true {
                self = .mermaid
            } else {
                self = .plantUML
            }
        }

        /// Markdown and Mermaid content types are what they say; any other
        /// text is PlantUML source.
        init(contentType: UTType) {
            if contentType.conforms(to: .markdownText) { self = .markdown }
            else if contentType.conforms(to: .mermaidSource) { self = .mermaid }
            else { self = .plantUML }
        }

        /// The type a new document of this kind is saved as.
        var contentType: UTType {
            switch self {
            case .plantUML: return .plantUMLSource
            case .mermaid: return .mermaidSource
            case .markdown: return .markdownText
            }
        }

        /// The renderer of a diagram file, or nil for Markdown, whose fences
        /// name their own renderers.
        var rendererID: String? {
            switch self {
            case .plantUML: return "plantuml"
            case .mermaid: return "mermaid"
            case .markdown: return nil
            }
        }
    }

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
        return nsText.replacingCharacters(in: block.range, with: code)
    }
}
