import CoreSpotlight
import DiagramStudioCore
import Foundation

/// Tells Spotlight what PlantUML, Mermaid and Markdown files contain: their
/// title, the text inside their diagrams and the names in them, from
/// `SpotlightMetadata`. It reads only the file that Spotlight passes, and
/// renders nothing.
@objc(ImportExtension)
final class ImportExtension: CSImportExtension {
    /// Only the start of a larger file is read, so an import stays quick.
    static let maximumSize = 4 << 20

    override func update(_ attributes: CSSearchableItemAttributeSet, forFileAt contentURL: URL) throws {
        let scoped = contentURL.startAccessingSecurityScopedResource()
        defer { if scoped { contentURL.stopAccessingSecurityScopedResource() } }
        let file = try FileHandle(forReadingFrom: contentURL)
        defer { try? file.close() }
        let data = try file.read(upToCount: Self.maximumSize) ?? Data()
        let metadata = SpotlightMetadata(text: String(decoding: data, as: UTF8.self), kind: DocumentKind(url: contentURL))
        if let title = metadata.title { attributes.title = title }
        attributes.textContent = metadata.textContent
        if !metadata.keywords.isEmpty { attributes.keywords = metadata.keywords }
    }
}
