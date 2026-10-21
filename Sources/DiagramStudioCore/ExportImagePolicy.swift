import Foundation

/// Decides which images an exported document may contain, so an export never
/// carries files from outside the document's folder or loads remote images.
/// Allowed are data URLs of raster images, and image files in the document's
/// folder or below it, after symbolic links are followed, whose extension and
/// content are those of a PNG, JPEG, GIF, BMP or TIFF image. Remote images
/// become links; all others are left out.
package struct ExportImagePolicy {
    package enum Decision: Equatable {
        /// The source is a data URL of an allowed type and stays as it is.
        case keep
        /// The file's contents as a data URL.
        case embed(String)
        case link
        case drop
    }

    package let baseDirectory: URL?
    /// Larger files are left out rather than read into memory.
    package static let maximumFileSize = 50 * 1024 * 1024
    package static let fileExtensions: Set = ["png", "jpg", "jpeg", "gif", "bmp", "tif", "tiff"]
    package static let dataURLTypes = ["image/png", "image/jpeg", "image/gif", "image/bmp", "image/tiff"]

    package init(baseDirectory: URL?) {
        self.baseDirectory = baseDirectory
    }

    package func decision(for source: String) -> Decision {
        let source = source.trimmingCharacters(in: .whitespaces)
        if let scheme = source.range(of: #"^[A-Za-z][A-Za-z0-9+.-]*:"#, options: .regularExpression).map({ source[$0].dropLast().lowercased() }) {
            switch scheme {
            case "http", "https": return .link
            case "data":
                let type = source.dropFirst(5).prefix { $0 != ";" && $0 != "," }.lowercased()
                return Self.dataURLTypes.contains(type) ? .keep : .drop
            default: return .drop
            }
        }
        guard !source.hasPrefix("/"), let baseDirectory,
              let base = Self.realPath(baseDirectory.path),
              let path = Self.realPath(baseDirectory.appendingPathComponent(source.removingPercentEncoding ?? source).path),
              path.hasPrefix(base.hasSuffix("/") ? base : base + "/"),
              Self.fileExtensions.contains(URL(fileURLWithPath: path).pathExtension.lowercased()),
              let size = (try? FileManager.default.attributesOfItem(atPath: path))?[.size] as? Int, size <= Self.maximumFileSize,
              let data = FileManager.default.contents(atPath: path), let type = Self.imageType(of: data) else { return .drop }
        return .embed("data:\(type);base64,\(data.base64EncodedString())")
    }

    /// The image type that the data starts with, if it is an allowed one.
    package static func imageType(of data: Data) -> String? {
        let bytes = [UInt8](data.prefix(8))
        if bytes.starts(with: [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]) { return "image/png" }
        if bytes.starts(with: [0xFF, 0xD8, 0xFF]) { return "image/jpeg" }
        if bytes.starts(with: Array("GIF87a".utf8)) || bytes.starts(with: Array("GIF89a".utf8)) { return "image/gif" }
        if bytes.starts(with: [0x42, 0x4D]) { return "image/bmp" }
        if bytes.starts(with: [0x49, 0x49, 0x2A, 0x00]) || bytes.starts(with: [0x4D, 0x4D, 0x00, 0x2A]) { return "image/tiff" }
        return nil
    }

    /// The path with `.`, `..` and symbolic links resolved, or nil when there
    /// is no such file.
    private static func realPath(_ path: String) -> String? {
        guard let resolved = realpath(path, nil) else { return nil }
        defer { free(resolved) }
        return String(cString: resolved)
    }
}
