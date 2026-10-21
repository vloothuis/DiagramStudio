import Foundation

/// Reads the files that a PlantUML diagram includes with `!include`,
/// `!includesub` or `!theme … from`. Diagrams come from documents that other
/// people send, so only text files in the document's folder or below it can
/// be read. A path must stay in that folder after `..` and symbolic links are
/// resolved. Absolute paths, `~` and URLs are refused. Without a folder, as
/// for text from Services or Shortcuts and for untitled documents, nothing
/// can be included. One loader serves one render, and limits how much it reads.
package final class PlantUMLFileLoader {
    /// A file for the engine. The engine gives the id back as `from` when
    /// the file includes another one.
    package struct File: Equatable {
        package let id: String
        package let text: String
    }

    package enum Refusal: Error, Equatable {
        case noFolder
        case outsideFolder
        case notFound
        case notText
        case tooLarge
    }

    package static let maximumFileSize = 1 << 20
    package static let maximumTotalSize = 8 << 20
    package static let maximumFiles = 200

    /// The folder with symbolic links resolved, or nil when nothing may be read.
    private let root: String?
    private var files = 0
    private var bytes = 0

    package init(folder: URL?) {
        root = folder.flatMap { Self.realPath($0.path) }
    }

    /// The file at `path`, relative to the file with the id `from`, or to the
    /// document's folder when `from` is nil.
    package func file(_ path: String, from: String?) throws -> File {
        guard let root else { throw Refusal.noFolder }
        guard Self.isRelative(path), from.map(Self.isRelative) ?? true else { throw Refusal.outsideFolder }
        let base = from.map { ($0 as NSString).deletingLastPathComponent } ?? ""
        let candidate = ((root as NSString).appendingPathComponent(base) as NSString).appendingPathComponent(path)
        guard let resolved = Self.realPath(candidate) else { throw Refusal.notFound }
        let prefix = root.hasSuffix("/") ? root : root + "/"
        guard resolved.hasPrefix(prefix) else { throw Refusal.outsideFolder }
        let url = URL(fileURLWithPath: resolved)
        let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
        guard values?.isRegularFile == true else { throw Refusal.notFound }
        guard let size = values?.fileSize, size <= Self.maximumFileSize, files < Self.maximumFiles,
              bytes + size <= Self.maximumTotalSize else { throw Refusal.tooLarge }
        guard let data = try? Data(contentsOf: url) else { throw Refusal.notFound }
        guard data.count <= Self.maximumFileSize else { throw Refusal.tooLarge }
        guard !data.contains(0), let text = String(data: data, encoding: .utf8) else { throw Refusal.notText }
        files += 1
        bytes += data.count
        return File(id: String(resolved.dropFirst(prefix.count)), text: text)
    }

    /// A path that names a file below a folder: not absolute, not in a home
    /// folder and not a URL such as `https:` or a drive such as `C:`.
    static func isRelative(_ path: String) -> Bool {
        !path.isEmpty && !path.hasPrefix("/") && !path.hasPrefix("~") && !path.contains("\0")
            && path.range(of: #"^[A-Za-z][A-Za-z0-9+.-]*:"#, options: .regularExpression) == nil
    }

    /// The path with `.`, `..` and every symbolic link resolved, or nil when
    /// nothing exists there.
    private static func realPath(_ path: String) -> String? {
        guard let resolved = realpath(path, nil) else { return nil }
        defer { free(resolved) }
        return String(cString: resolved)
    }
}
