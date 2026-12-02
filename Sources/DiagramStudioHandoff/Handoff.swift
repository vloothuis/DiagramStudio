import Darwin
import Foundation

/// The local channel between the `diagramstudio` tool and the app. See
/// docs/agent-handoff-design.md for the design and the threat model.
public enum Handoff {
    /// The commands the app answers. There are no others.
    public enum Command: String, Codable, Sendable {
        case open, show, wait
    }

    public struct Request: Codable, Equatable, Sendable {
        public var command: Command
        public var path: String
        public var activate: Bool?

        public init(command: Command, path: String, activate: Bool? = nil) {
            self.command = command
            self.path = path
            self.activate = activate
        }
    }

    public struct Reply: Codable, Equatable, Sendable {
        public var text: String?
        public var error: String?

        public init(text: String? = nil, error: String? = nil) {
            self.text = text
            self.error = error
        }
    }

    public struct Failure: Error, CustomStringConvertible, Equatable {
        public let description: String
        public init(_ description: String) { self.description = description }
    }

    /// The longest request line the app reads.
    public static let maximumRequestLength = 64 * 1024

    /// The file extensions the app opens, as in Info.plist.
    public static let extensions: Set<String> = ["puml", "plantuml", "pu", "iuml", "wsd", "mmd", "mermaid", "md", "markdown"]

    /// The user's private temporary folder, which macOS makes with mode 0700.
    public static var userTemporaryFolder: URL {
        let length = confstr(_CS_DARWIN_USER_TEMP_DIR, nil, 0)
        if length > 0 {
            var buffer = [CChar](repeating: 0, count: length)
            if confstr(_CS_DARWIN_USER_TEMP_DIR, &buffer, length) > 0 {
                return URL(fileURLWithPath: String(cString: buffer), isDirectory: true)
            }
        }
        return FileManager.default.temporaryDirectory
    }

    /// The socket of the app with this bundle identifier.
    /// The folder named after the bundle identifier belongs to WebKit and is
    /// open to others, so the socket has its own folder. Socket paths may be
    /// 103 bytes at most, so the name is the identifier's last part, such as
    /// `diagramstudio.sock` or `debug.sock`.
    public static func socketURL(bundleIdentifier: String, in folder: URL = userTemporaryFolder) -> URL {
        let name = bundleIdentifier.split(separator: ".").last.map(String.init) ?? "app"
        return folder.appendingPathComponent("DiagramStudioAgent", isDirectory: true).appendingPathComponent("\(name).sock")
    }

    /// Makes the socket's folder with mode 0700, or checks an existing one:
    /// it must be a real folder of this user that nobody else can open.
    public static func prepareFolder(_ folder: URL) throws {
        if mkdir(folder.path, 0o700) != 0, errno != EEXIST {
            throw Failure("Cannot make \(folder.path): \(String(cString: strerror(errno)))") // Not localised
        }
        var info = stat()
        guard lstat(folder.path, &info) == 0 else { throw Failure("Cannot read \(folder.path).") } // Not localised
        guard info.st_mode & S_IFMT == S_IFDIR else { throw Failure("\(folder.path) is not a folder.") } // Not localised
        guard info.st_uid == getuid() else { throw Failure("\(folder.path) belongs to another user.") } // Not localised
        guard info.st_mode & 0o077 == 0 else { throw Failure("Other users can open \(folder.path).") } // Not localised
    }

    /// Checks a path that a client asks the app to open or read. It must be
    /// absolute and, after symbolic links, a regular file with an extension
    /// that the app opens. Returns the resolved file URL.
    public static func checkedFile(_ path: String) throws -> URL {
        guard path.hasPrefix("/") else { throw Failure("The path must be absolute.") } // Not localised
        guard !path.contains("\0") else { throw Failure("The path is not valid.") } // Not localised
        let url = URL(fileURLWithPath: path).standardizedFileURL.resolvingSymlinksInPath()
        guard extensions.contains(url.pathExtension.lowercased()) else {
            throw Failure("Diagram Studio opens .puml, .mmd and .md files, not \(url.lastPathComponent).") // Not localised
        }
        var info = stat()
        guard stat(url.path, &info) == 0 else { throw Failure("\(url.path) does not exist.") } // Not localised
        guard info.st_mode & S_IFMT == S_IFREG else { throw Failure("\(url.path) is not a regular file.") } // Not localised
        return url
    }

    /// Text for a terminal: control characters other than line feed and tab,
    /// such as escape sequences, and U+0085, U+2028 and U+2029 become
    /// `\u{…}`, so text cannot move the cursor or change the terminal.
    public static func terminalSafe(_ text: String) -> String {
        var result = ""
        result.unicodeScalars.reserveCapacity(text.unicodeScalars.count)
        for scalar in text.unicodeScalars {
            let value = scalar.value
            if scalar == "\n" || scalar == "\t" || !(value < 0x20 || value == 0x7F || (0x80...0x9F).contains(value) || value == 0x2028 || value == 0x2029) {
                result.unicodeScalars.append(scalar)
            } else {
                result += "\\u{\(String(value, radix: 16))}"
            }
        }
        return result
    }

    // MARK: Lines of JSON

    public static func encode<T: Encodable>(_ value: T) throws -> Data {
        var data = try JSONEncoder().encode(value)
        data.append(0x0A)
        return data
    }

    public static func decode<T: Decodable>(_ type: T.Type, from line: Data) throws -> T {
        try JSONDecoder().decode(type, from: line)
    }

    // MARK: Sockets

    private static func address(_ url: URL) throws -> sockaddr_un {
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(url.path.utf8)
        let capacity = MemoryLayout.size(ofValue: address.sun_path)
        guard bytes.count < capacity else { throw Failure("The socket path is too long: \(url.path)") } // Not localised
        withUnsafeMutableBytes(of: &address.sun_path) { buffer in
            buffer.copyBytes(from: bytes)
            buffer[bytes.count] = 0
        }
        address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        return address
    }

    /// Connects to the socket. Returns the descriptor.
    public static func connect(to url: URL) throws -> Int32 {
        var address = try address(url)
        let socket = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        guard socket >= 0 else { throw Failure("Cannot make a socket.") } // Not localised
        ignoreBrokenPipe(socket)
        let result = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.connect(socket, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        guard result == 0 else {
            close(socket)
            throw Failure("Cannot connect to \(url.path).") // Not localised
        }
        return socket
    }

    /// Listens on the socket after it removes an old socket file. Only the
    /// user can connect: the folder has mode 0700 and the socket 0600.
    public static func listen(at url: URL) throws -> Int32 {
        try prepareFolder(url.deletingLastPathComponent())
        var address = try address(url)
        unlink(url.path)
        let socket = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        guard socket >= 0 else { throw Failure("Cannot make a socket.") } // Not localised
        // The umask is process-wide, so changing it here would race with other
        // threads that make files. The folder's mode 0700 already keeps others
        // out while the socket briefly has the default mode.
        let result = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(socket, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        guard result == 0, chmod(url.path, 0o600) == 0, Darwin.listen(socket, 16) == 0 else {
            close(socket)
            throw Failure("Cannot listen on \(url.path).") // Not localised
        }
        return socket
    }

    /// A write to a closed connection then fails instead of ending the process.
    public static func ignoreBrokenPipe(_ socket: Int32) {
        var on: Int32 = 1
        setsockopt(socket, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
    }

    /// Whether the process at the other end runs as this user.
    public static func peerIsCurrentUser(_ socket: Int32) -> Bool {
        var uid: uid_t = 0
        var gid: gid_t = 0
        return getpeereid(socket, &uid, &gid) == 0 && uid == getuid()
    }

    /// Reads up to the first line break. Returns nil at the end of the
    /// stream or when the line is longer than `limit`.
    public static func readLine(_ socket: Int32, limit: Int) -> Data? {
        var line = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while true {
            let count = read(socket, &buffer, buffer.count)
            if count < 0, errno == EINTR { continue }
            guard count > 0 else { return nil }
            if let end = buffer[0..<count].firstIndex(of: 0x0A) {
                line.append(contentsOf: buffer[0..<end])
                return line.count <= limit ? line : nil
            }
            line.append(contentsOf: buffer[0..<count])
            if line.count > limit { return nil }
        }
    }

    public static func writeAll(_ socket: Int32, _ data: Data) -> Bool {
        data.withUnsafeBytes { buffer in
            var offset = 0
            while offset < buffer.count {
                let count = write(socket, buffer.baseAddress! + offset, buffer.count - offset)
                if count < 0, errno == EINTR { continue }
                guard count > 0 else { return false }
                offset += count
            }
            return true
        }
    }
}
