#if DEBUG
import Foundation
import Security

/// One HTTP/1.1 request to the debug control server, with its body. The
/// parser is strict: it rejects anything it does not need to understand.
struct DebugHTTPRequest: Equatable {
    /// The largest request line and headers, up to the empty line.
    static let maximumHeaderSize = 16 << 10
    /// The largest body.
    static let maximumBodySize = 1 << 20

    let method: String
    let path: String
    /// The header values by lowercased name.
    let headers: [String: String]
    let body: Data

    enum ParseResult: Equatable {
        /// More data must arrive first.
        case incomplete
        case complete(DebugHTTPRequest)
        /// The request is malformed or too large; close the connection.
        case invalid(String)
    }

    /// Parses the data that has arrived on a connection so far.
    static func parse(_ data: Data) -> ParseResult {
        let bytes = [UInt8](data)
        guard let end = headerEnd(bytes) else {
            return bytes.count > maximumHeaderSize ? .invalid("The headers are too large.") : .incomplete
        }
        guard end <= maximumHeaderSize else { return .invalid("The headers are too large.") }
        guard bytes[..<end].allSatisfy({ $0 < 0x80 }), let head = String(bytes: bytes[..<end], encoding: .ascii) else {
            return .invalid("The headers are not ASCII.")
        }
        let lines = head.components(separatedBy: "\r\n")
        let requestLine = lines[0].split(separator: " ", omittingEmptySubsequences: false)
        guard requestLine.count == 3, !requestLine[0].isEmpty, requestLine[1].hasPrefix("/"),
              requestLine[2] == "HTTP/1.1" || requestLine[2] == "HTTP/1.0" else { return .invalid("Bad request line.") }
        var headers: [String: String] = [:]
        for line in lines.dropFirst() {
            guard let colon = line.firstIndex(of: ":") else { return .invalid("Bad header line.") }
            let name = line[..<colon].lowercased()
            guard !name.isEmpty, !name.contains(where: { $0 == " " || $0 == "\t" }) else { return .invalid("Bad header name.") }
            // A repeated header could mean different things to different
            // readers, so the server takes none.
            guard headers[name] == nil else { return .invalid("Repeated header \(name).") }
            headers[name] = line[line.index(after: colon)...].trimmingCharacters(in: CharacterSet(charactersIn: " \t"))
        }
        guard headers["transfer-encoding"] == nil else { return .invalid("Transfer-Encoding is not supported.") }
        var length = 0
        if let value = headers["content-length"] {
            // Digits only: no sign, no spaces, no hex. Seven digits are
            // more than the largest body, and cannot overflow.
            guard !value.isEmpty, value.count <= 7, value.allSatisfy({ $0.isASCII && $0.isNumber }), let number = Int(value) else {
                return .invalid("Bad Content-Length.")
            }
            length = number
        }
        guard length <= maximumBodySize else { return .invalid("The body is too large.") }
        let bodyStart = end + 4
        guard bytes.count - bodyStart >= length else { return .incomplete }
        return .complete(DebugHTTPRequest(method: String(requestLine[0]), path: String(requestLine[1]), headers: headers,
                                          body: Data(bytes[bodyStart..<bodyStart + length])))
    }

    /// The offset of the empty line that ends the headers.
    private static func headerEnd(_ bytes: [UInt8]) -> Int? {
        guard bytes.count >= 4 else { return nil }
        for index in 0...(bytes.count - 4) where bytes[index] == 13 && bytes[index + 1] == 10 && bytes[index + 2] == 13 && bytes[index + 3] == 10 {
            return index
        }
        return nil
    }
}

/// Decides whether the server may run a request. Only a client that read the
/// token from the port file gets through. Browsers cannot: a web page cannot
/// set the Authorization header without a CORS preflight, which the server
/// does not answer, and the Origin and Host checks stop requests from other
/// sites and DNS rebinding.
struct DebugRequestPolicy {
    let token: String
    let port: UInt16

    /// A new random token: 32 bytes as hexadecimal.
    static func makeToken() -> String {
        var bytes = [UInt8](repeating: 0, count: 32)
        let status = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        precondition(status == errSecSuccess, "SecRandomCopyBytes failed")
        return bytes.map { String(format: "%02x", $0) }.joined()
    }

    /// The status and the message of the rejection, or nil when the request
    /// may run.
    func rejection(of request: DebugHTTPRequest) -> (status: Int, message: String)? {
        guard request.method == "POST" else { return (405, "Use POST.") }
        guard request.headers["origin"] == nil else { return (403, "Requests from web pages are not allowed.") }
        let hosts = ["127.0.0.1:\(port)", "localhost:\(port)"]
        guard let host = request.headers["host"]?.lowercased(), hosts.contains(host) else { return (403, "Bad Host header.") }
        guard let authorization = request.headers["authorization"],
              Self.constantTimeEqual(authorization, "Bearer \(token)") else { return (401, "Missing or wrong token.") }
        let mediaType = request.headers["content-type"]?.split(separator: ";").first?.trimmingCharacters(in: .whitespaces).lowercased()
        guard mediaType == "application/json" else { return (415, "The Content-Type must be application/json.") }
        return nil
    }

    /// Compares two strings in a time that does not depend on where they
    /// differ, so the time of a reply does not reveal the token.
    static func constantTimeEqual(_ given: String, _ expected: String) -> Bool {
        let given = Array(given.utf8), expected = Array(expected.utf8)
        var difference = UInt8(given.count == expected.count ? 0 : 1)
        for index in expected.indices {
            difference |= expected[index] ^ (index < given.count ? given[index] : 0)
        }
        return difference == 0
    }

    /// Writes the port and the token to the file, as two lines. Only the
    /// user can read it: the file gets mode 0600 when it is created, under a
    /// temporary name, and then replaces the old file in one step.
    func writePortFile(_ path: String) throws {
        let url = URL(fileURLWithPath: path)
        let temporary = url.deletingLastPathComponent().appendingPathComponent(".\(url.lastPathComponent).\(UUID().uuidString)").path
        let descriptor = open(temporary, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)
        guard descriptor >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        do {
            try handle.write(contentsOf: Data("\(port)\n\(token)\n".utf8))
            try handle.close()
            guard rename(temporary, path) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        } catch {
            unlink(temporary)
            throw error
        }
    }
}

/// The JSON of a reply. JSONSerialization raises an Objective-C exception
/// for a number that is infinite or not a number, and for a value that JSON
/// has no type for. Such an exception unwinds through the main queue and
/// stops the server, so the reply gets such numbers as the strings
/// "infinity", "-infinity" and "nan", and other values as their description.
enum DebugJSON {
    static func data(_ body: [String: Any]) -> Data {
        let safe = value(body)
        guard JSONSerialization.isValidJSONObject(safe), let data = try? JSONSerialization.data(withJSONObject: safe, options: [.sortedKeys]) else {
            return Data("{}".utf8)
        }
        return data
    }

    static func value(_ value: Any) -> Any {
        switch value {
        case let dictionary as [String: Any]: return dictionary.mapValues(Self.value)
        case let array as [Any]: return array.map(Self.value)
        case is String, is NSNull, is Bool: return value
        case let number as NSNumber:
            // A Bool is an NSNumber too; it was handled above.
            let double = number.doubleValue
            if double.isNaN { return "nan" }
            if double.isInfinite { return double > 0 ? "infinity" : "-infinity" }
            return number
        default: return "\(value)"
        }
    }
}
#endif
