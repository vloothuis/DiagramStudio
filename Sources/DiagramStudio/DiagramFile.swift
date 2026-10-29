import SwiftUI
import UniformTypeIdentifiers

/// The file document of a window. SwiftUI opens, saves and autosaves it, and
/// it hands the text to a `DiagramDocumentModel` for editing and rendering.
/// SwiftUI may read files off the main thread, so the model is created on the
/// main actor when the window first uses it.
final class DiagramFile: @preconcurrency ReferenceFileDocument, @unchecked Sendable {
    // Sendable: `loaded` never changes, and `model` is only used on the main actor.
    static var readableContentTypes: [UTType] { DiagramDocument.contentTypes }
    static var writableContentTypes: [UTType] { DiagramDocument.contentTypes }

    private let loaded: DiagramDocument
    @MainActor lazy var model = DiagramDocumentModel(document: loaded)

    init(document: DiagramDocument = DiagramDocument()) {
        loaded = document
    }

    convenience init(configuration: ReadConfiguration) throws {
        let fileName = configuration.file.filename ?? configuration.file.preferredFilename
        guard let data = configuration.file.regularFileContents else { throw DocumentReadError.notAFile(fileName: fileName) }
        self.init(document: try DiagramDocument(data: data, contentType: configuration.contentType, fileName: fileName))
    }

    /// SwiftUI takes snapshots on the main thread before it writes them.
    @MainActor func snapshot(contentType: UTType) throws -> DiagramDocument {
        model.onSave()
        return model.document
    }

    func fileWrapper(snapshot: DiagramDocument, configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: snapshot.data)
    }
}
