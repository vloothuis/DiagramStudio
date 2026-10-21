import Foundation
import UniformTypeIdentifiers

extension UTType {
    /// PlantUML source, declared in Info.plist for `.puml`, `.plantuml`, `.pu`, `.iuml` and `.wsd`.
    package static let plantUMLSource = UTType(importedAs: "com.plantuml.source", conformingTo: .plainText)
    /// Markdown, declared in Info.plist for `.md` and `.markdown`.
    package static let markdownText = UTType(importedAs: "net.daringfireball.markdown", conformingTo: .plainText)
    /// Mermaid source, declared in Info.plist for `.mmd` and `.mermaid`.
    package static let mermaidSource = UTType(importedAs: "org.mermaid-js.mermaid", conformingTo: .plainText)
}

/// The kind of file a document is.
package enum DocumentKind {
    case plantUML, mermaid, markdown

    /// Files ending in `.md`, `.markdown` or another Markdown extension the
    /// system knows are Markdown, and `.mmd` and `.mermaid` files are
    /// Mermaid; anything else is PlantUML source.
    package init(url: URL) {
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
    package init(contentType: UTType) {
        if contentType.conforms(to: .markdownText) { self = .markdown }
        else if contentType.conforms(to: .mermaidSource) { self = .mermaid }
        else { self = .plantUML }
    }

    /// The type a new document of this kind is saved as.
    package var contentType: UTType {
        switch self {
        case .plantUML: return .plantUMLSource
        case .mermaid: return .mermaidSource
        case .markdown: return .markdownText
        }
    }

    /// The renderer of a diagram file, or nil for Markdown, whose fences
    /// name their own renderers.
    package var rendererID: String? {
        switch self {
        case .plantUML: return "plantuml"
        case .mermaid: return "mermaid"
        case .markdown: return nil
        }
    }
}
