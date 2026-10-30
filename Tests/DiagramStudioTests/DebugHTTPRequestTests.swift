#if DEBUG
import Foundation
import Testing
@testable import DiagramStudio

private let token = String(repeating: "ab", count: 32)
private let policy = DebugRequestPolicy(token: token, port: 4711)

private func request(_ headers: [String], body: String = "{}", method: String = "POST") -> Data {
    let lines = ["\(method) /windows HTTP/1.1"] + headers + ["Content-Length: \(body.utf8.count)"]
    return Data((lines.joined(separator: "\r\n") + "\r\n\r\n" + body).utf8)
}

private let goodHeaders = ["Host: 127.0.0.1:4711", "Authorization: Bearer \(token)", "Content-Type: application/json"]

private func parsed(_ data: Data) -> DebugHTTPRequest? {
    if case .complete(let request) = DebugHTTPRequest.parse(data) { return request }
    return nil
}

private func isInvalid(_ data: Data) -> Bool {
    if case .invalid = DebugHTTPRequest.parse(data) { return true }
    return false
}

/// A whole request parses into its method, path, headers and body.
@Test func debugRequestParses() throws {
    let request = try #require(parsed(request(goodHeaders, body: #"{"a": 1}"#)))
    #expect(request.method == "POST")
    #expect(request.path == "/windows")
    #expect(request.headers["host"] == "127.0.0.1:4711")
    #expect(request.body == Data(#"{"a": 1}"#.utf8))
}

/// Every prefix of a request is incomplete, so partial reads work.
@Test func debugRequestPrefixesAreIncomplete() {
    let data = request(goodHeaders, body: #"{"text": "Hello"}"#)
    for count in 0..<data.count {
        #expect(DebugHTTPRequest.parse(data.prefix(count)) == .incomplete)
    }
    #expect(parsed(data) != nil)
}

/// Content-Length must be plain digits within the limit.
@Test func debugRequestRejectsBadContentLength() {
    for value in ["-1", "-100", "abc", "", "+5", "0x10", " 1 2", "1.5", "99999999999999999999", "\(DebugHTTPRequest.maximumBodySize + 1)"] {
        let data = Data("POST /windows HTTP/1.1\r\nContent-Length: \(value)\r\n\r\n".utf8)
        #expect(isInvalid(data), "Content-Length \(value)")
    }
    #expect(isInvalid(Data("POST / HTTP/1.1\r\nContent-Length: 1\r\nContent-Length: 1\r\n\r\nx".utf8)))
    #expect(isInvalid(Data("POST / HTTP/1.1\r\nTransfer-Encoding: chunked\r\n\r\n".utf8)))
}

/// Headers without an end and malformed request lines are rejected.
@Test func debugRequestRejectsMalformedHeaders() {
    #expect(isInvalid(Data(repeating: UInt8(ascii: "a"), count: DebugHTTPRequest.maximumHeaderSize + 1)))
    #expect(isInvalid(Data("GARBAGE\r\n\r\n".utf8)))
    #expect(isInvalid(Data("POST windows HTTP/1.1\r\n\r\n".utf8)))
    #expect(isInvalid(Data("POST /windows HTTP/1.1\r\nno colon\r\n\r\n".utf8)))
    #expect(isInvalid(Data("POST /windows HTTP/1.1\r\nX: \u{e9}\r\n\r\n".utf8)))
}

/// A request with the token, the right Host and JSON may run.
@Test func debugPolicyAcceptsGoodRequest() throws {
    #expect(policy.rejection(of: try #require(parsed(request(goodHeaders)))) == nil)
    let localhost = ["Host: localhost:4711", "Authorization: Bearer \(token)", "Content-Type: application/json; charset=utf-8"]
    #expect(policy.rejection(of: try #require(parsed(request(localhost)))) == nil)
}

/// Requests without the token, from a web page, to another host, or
/// without JSON are rejected.
@Test func debugPolicyRejectsBadRequests() throws {
    func status(_ headers: [String], method: String = "POST") throws -> Int? {
        policy.rejection(of: try #require(parsed(request(headers, method: method))))?.status
    }
    #expect(try status(["Host: 127.0.0.1:4711", "Content-Type: application/json"]) == 401)
    #expect(try status(["Host: 127.0.0.1:4711", "Authorization: Bearer \(token)0", "Content-Type: application/json"]) == 401)
    #expect(try status(["Host: 127.0.0.1:4711", "Authorization: Bearer \(token.dropLast())", "Content-Type: application/json"]) == 401)
    #expect(try status(["Host: 127.0.0.1:4711", "Authorization: \(token)", "Content-Type: application/json"]) == 401)
    #expect(try status(goodHeaders + ["Origin: http://example.com"]) == 403)
    #expect(try status(["Host: evil.example:4711", "Authorization: Bearer \(token)", "Content-Type: application/json"]) == 403)
    #expect(try status(["Host: 127.0.0.1:80", "Authorization: Bearer \(token)", "Content-Type: application/json"]) == 403)
    #expect(try status(["Authorization: Bearer \(token)", "Content-Type: application/json"]) == 403)
    #expect(try status(["Host: 127.0.0.1:4711", "Authorization: Bearer \(token)", "Content-Type: text/plain"]) == 415)
    #expect(try status(["Host: 127.0.0.1:4711", "Authorization: Bearer \(token)"]) == 415)
    #expect(try status(goodHeaders, method: "GET") == 405)
}

/// The token is 32 random bytes as hexadecimal.
@Test func debugTokenIsRandom() {
    let first = DebugRequestPolicy.makeToken(), second = DebugRequestPolicy.makeToken()
    #expect(first.count == 64 && first.allSatisfy(\.isHexDigit))
    #expect(first != second)
}

/// The port file has the port and the token, and only the user can read it.
@Test func debugPortFileIsPrivate() throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let path = directory.appendingPathComponent("port").path
    try "old".write(toFile: path, atomically: false, encoding: .utf8)
    try policy.writePortFile(path)
    #expect(try String(contentsOfFile: path, encoding: .utf8) == "4711\n\(token)\n")
    let permissions = try FileManager.default.attributesOfItem(atPath: path)[.posixPermissions] as? Int
    #expect(permissions == 0o600)
    #expect(try FileManager.default.contentsOfDirectory(atPath: directory.path) == ["port"])
}

/// A reply with a number that JSON cannot hold is still JSON. Before, such
/// a number raised an exception that stopped the server.
@Test func debugReplyWithInfiniteNumbersIsJSON() throws {
    let body: [String: Any] = ["size": [CGFloat.greatestFiniteMagnitude * 10, -Double.infinity], "nan": Double.nan,
                               "nested": ["ok": 1.5, "flag": true, "name": "a"], "url": URL(string: "https://example.com")!]
    let reply = try #require(JSONSerialization.jsonObject(with: DebugJSON.data(body)) as? [String: Any])
    #expect(reply["size"] as? [String] == ["infinity", "-infinity"])
    #expect(reply["nan"] as? String == "nan")
    let nested = try #require(reply["nested"] as? [String: Any])
    #expect(nested["ok"] as? Double == 1.5)
    #expect(nested["flag"] as? Bool == true)
    #expect(nested["name"] as? String == "a")
    #expect(reply["url"] as? String == "https://example.com")
}
#endif
