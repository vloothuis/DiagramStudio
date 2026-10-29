import Compression
import Foundation

/// Reads and writes zip files in memory, for the Import and Export of the
/// Checks window. It reads plain files that are stored or compressed with
/// deflate, and refuses the rest: encrypted entries, symbolic links, paths
/// that leave the archive's folder, zip64 and archives over the limits. It
/// never writes a file itself; the caller decides where the contents go.
enum ZipArchive {
    struct Limits {
        var entries = 5000
        var fileSize = 10_000_000
        var totalSize = 50_000_000
        var archiveSize = 50_000_000
    }

    enum Failure: LocalizedError, Equatable {
        case notZip
        case tooLarge
        case unsafePath(String)
        case link(String)
        case encrypted(String)
        case unsupported(String)
        case damaged(String)

        var errorDescription: String? {
            switch self {
            case .notZip: String(localized: "The file is not a zip archive.")
            case .tooLarge: String(localized: "The archive is too large. A style can be at most 10 MB per file and 50 MB in all.")
            case .unsafePath(let path): String(localized: "The archive has a file outside its own folder: \(path).")
            case .link(let path): String(localized: "The archive has a symbolic link: \(path). Styles cannot have links.")
            case .encrypted(let path): String(localized: "The archive has an encrypted file: \(path).")
            case .unsupported(let path): String(localized: "The archive has a file in a form that Diagram Studio cannot read: \(path).")
            case .damaged(let path): String(localized: "The archive is damaged at \(path).")
            }
        }
    }

    // MARK: Reading

    /// The files of a zip archive by their relative paths. Folders, the
    /// `__MACOSX` folder of Finder's archives and `.DS_Store` files are left out.
    static func read(_ data: Data, limits: Limits = Limits()) throws -> [String: Data] {
        guard data.count <= limits.archiveSize else { throw Failure.tooLarge }
        let bytes = [UInt8](data)
        guard let end = endOfCentralDirectory(bytes) else { throw Failure.notZip }
        let count = Int(u16(bytes, end + 10))
        let directorySize = Int(u32(bytes, end + 12))
        var offset = Int(u32(bytes, end + 16))
        guard count != 0xFFFF, offset != 0xFFFF_FFFF, offset + directorySize <= end else { throw Failure.unsupported("zip64") }
        guard count <= limits.entries else { throw Failure.tooLarge }
        var files: [String: Data] = [:]
        var total = 0
        for _ in 0..<count {
            guard offset + 46 <= bytes.count, u32(bytes, offset) == 0x0201_4B50 else { throw Failure.damaged(String(offset)) }
            let madeBy = u16(bytes, offset + 4)
            let flags = u16(bytes, offset + 8)
            let method = u16(bytes, offset + 10)
            let crc = u32(bytes, offset + 16)
            let compressedSize = Int(u32(bytes, offset + 20))
            let size = Int(u32(bytes, offset + 24))
            let nameLength = Int(u16(bytes, offset + 28))
            let extraLength = Int(u16(bytes, offset + 30))
            let commentLength = Int(u16(bytes, offset + 32))
            let attributes = u32(bytes, offset + 38)
            let localOffset = Int(u32(bytes, offset + 42))
            guard offset + 46 + nameLength <= bytes.count else { throw Failure.damaged(String(offset)) }
            let nameBytes = bytes[(offset + 46)..<(offset + 46 + nameLength)]
            let name = String(decoding: nameBytes, as: UTF8.self)
            offset += 46 + nameLength + extraLength + commentLength

            let path = try safePath(name)
            // A Unix mode in the high half of the attributes: refuse links and
            // anything that is not a plain file or folder.
            if madeBy >> 8 == 3 {
                let type = (attributes >> 16) & 0o170000
                if type == 0o120000 { throw Failure.link(name) }
                if type != 0, type != 0o100000, type != 0o040000 { throw Failure.unsupported(name) }
            }
            if name.hasSuffix("/") { continue }
            if flags & 1 != 0 { throw Failure.encrypted(name) }
            guard compressedSize != 0xFFFF_FFFF, size != 0xFFFF_FFFF, localOffset != 0xFFFF_FFFF else { throw Failure.unsupported(name) }
            guard size <= limits.fileSize else { throw Failure.tooLarge }
            total += size
            guard total <= limits.totalSize else { throw Failure.tooLarge }
            if path.split(separator: "/").contains(where: { $0 == "__MACOSX" || $0 == ".DS_Store" }) { continue }

            guard localOffset + 30 <= bytes.count, u32(bytes, localOffset) == 0x0403_4B50 else { throw Failure.damaged(name) }
            let start = localOffset + 30 + Int(u16(bytes, localOffset + 26)) + Int(u16(bytes, localOffset + 28))
            guard start + compressedSize <= bytes.count else { throw Failure.damaged(name) }
            let stored = Data(bytes[start..<(start + compressedSize)])
            let contents: Data
            switch method {
            case 0: contents = stored
            case 8: contents = try inflate(stored, size: size, name: name)
            default: throw Failure.unsupported(name)
            }
            guard contents.count == size, crc32(contents) == crc else { throw Failure.damaged(name) }
            guard files[path] == nil else { throw Failure.damaged(name) }
            files[path] = contents
        }
        return files
    }

    /// A relative path without `.` and `..`, or an error for a path that is
    /// absolute or leaves the archive's folder.
    static func safePath(_ name: String) throws -> String {
        guard !name.isEmpty, !name.hasPrefix("/"), !name.contains("\\"), !name.contains("\0"),
              !(name.count >= 2 && name.dropFirst().first == ":") else { throw Failure.unsafePath(name) }
        var parts: [Substring] = []
        for part in name.split(separator: "/", omittingEmptySubsequences: true) {
            if part == "." { continue }
            if part == ".." { throw Failure.unsafePath(name) }
            parts.append(part)
        }
        guard !parts.isEmpty else { throw Failure.unsafePath(name) }
        return parts.joined(separator: "/")
    }

    private static func endOfCentralDirectory(_ bytes: [UInt8]) -> Int? {
        guard bytes.count >= 22 else { return nil }
        let lowest = max(0, bytes.count - 22 - 0xFFFF)
        var index = bytes.count - 22
        while index >= lowest {
            if u32(bytes, index) == 0x0605_4B50 { return index }
            index -= 1
        }
        return nil
    }

    private static func inflate(_ data: Data, size: Int, name: String) throws -> Data {
        if size == 0 { return Data() }
        var output = Data(count: size)
        let written = output.withUnsafeMutableBytes { target in
            data.withUnsafeBytes { source in
                compression_decode_buffer(target.bindMemory(to: UInt8.self).baseAddress!, size,
                                          source.bindMemory(to: UInt8.self).baseAddress!, data.count, nil, COMPRESSION_ZLIB)
            }
        }
        guard written == size else { throw Failure.damaged(name) }
        return output
    }

    // MARK: Writing

    /// A zip archive with the files, compressed with deflate where that
    /// makes them smaller. The files are plain files that only their owner
    /// can change, and not executable.
    static func write(_ files: [(path: String, data: Data)], date: Date = Date()) -> Data {
        var archive = Data()
        var directory = Data()
        let (time, day) = dosDate(date)
        for file in files {
            let name = Data(file.path.utf8)
            let crc = crc32(file.data)
            let compressed = deflate(file.data)
            let (method, stored): (UInt16, Data) = compressed.map { $0.count < file.data.count ? (8, $0) : (0, file.data) } ?? (0, file.data)
            let offset = UInt32(archive.count)
            archive.append(le32(0x0403_4B50))
            archive.append(le16(20)); archive.append(le16(0x0800)); archive.append(le16(method))
            archive.append(le16(time)); archive.append(le16(day))
            archive.append(le32(crc)); archive.append(le32(UInt32(stored.count))); archive.append(le32(UInt32(file.data.count)))
            archive.append(le16(UInt16(name.count))); archive.append(le16(0))
            archive.append(name)
            archive.append(stored)

            directory.append(le32(0x0201_4B50))
            directory.append(le16(0x031E)); directory.append(le16(20)); directory.append(le16(0x0800)); directory.append(le16(method))
            directory.append(le16(time)); directory.append(le16(day))
            directory.append(le32(crc)); directory.append(le32(UInt32(stored.count))); directory.append(le32(UInt32(file.data.count)))
            directory.append(le16(UInt16(name.count))); directory.append(le16(0)); directory.append(le16(0))
            directory.append(le16(0)); directory.append(le16(0))
            directory.append(le32(UInt32(0o100644) << 16))
            directory.append(le32(offset))
            directory.append(name)
        }
        let directoryOffset = UInt32(archive.count)
        archive.append(directory)
        archive.append(le32(0x0605_4B50))
        archive.append(le16(0)); archive.append(le16(0))
        archive.append(le16(UInt16(files.count))); archive.append(le16(UInt16(files.count)))
        archive.append(le32(UInt32(directory.count))); archive.append(le32(directoryOffset))
        archive.append(le16(0))
        return archive
    }

    private static func deflate(_ data: Data) -> Data? {
        guard !data.isEmpty else { return nil }
        let capacity = data.count + data.count / 10 + 64
        var output = Data(count: capacity)
        let written = output.withUnsafeMutableBytes { target in
            data.withUnsafeBytes { source in
                compression_encode_buffer(target.bindMemory(to: UInt8.self).baseAddress!, capacity,
                                          source.bindMemory(to: UInt8.self).baseAddress!, data.count, nil, COMPRESSION_ZLIB)
            }
        }
        guard written > 0 else { return nil }
        return output.prefix(written)
    }

    private static func dosDate(_ date: Date) -> (UInt16, UInt16) {
        let parts = Calendar(identifier: .gregorian).dateComponents(in: .current, from: date)
        let time = UInt16((parts.hour ?? 0) << 11 | (parts.minute ?? 0) << 5 | (parts.second ?? 0) / 2)
        let day = UInt16(max(0, (parts.year ?? 1980) - 1980) << 9 | (parts.month ?? 1) << 5 | (parts.day ?? 1))
        return (time, day)
    }

    // MARK: Bytes

    private static let crcTable: [UInt32] = (0..<256).map { index in
        var value = UInt32(index)
        for _ in 0..<8 { value = value & 1 == 1 ? 0xEDB8_8320 ^ (value >> 1) : value >> 1 }
        return value
    }

    static func crc32(_ data: Data) -> UInt32 {
        var crc: UInt32 = 0xFFFF_FFFF
        for byte in data { crc = crcTable[Int((crc ^ UInt32(byte)) & 0xFF)] ^ (crc >> 8) }
        return crc ^ 0xFFFF_FFFF
    }

    private static func u16(_ bytes: [UInt8], _ offset: Int) -> UInt16 {
        guard offset + 2 <= bytes.count else { return 0 }
        return UInt16(bytes[offset]) | UInt16(bytes[offset + 1]) << 8
    }

    private static func u32(_ bytes: [UInt8], _ offset: Int) -> UInt32 {
        guard offset + 4 <= bytes.count else { return 0 }
        return UInt32(bytes[offset]) | UInt32(bytes[offset + 1]) << 8 | UInt32(bytes[offset + 2]) << 16 | UInt32(bytes[offset + 3]) << 24
    }

    private static func le16(_ value: UInt16) -> Data { Data([UInt8(value & 0xFF), UInt8(value >> 8)]) }
    private static func le32(_ value: UInt32) -> Data { Data((0..<4).map { UInt8((value >> (8 * $0)) & 0xFF) }) }
}
