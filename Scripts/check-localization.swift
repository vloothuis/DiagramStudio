// Finds Swift string literals that look like user-facing text but are not
// localised. Scripts/check-localization.sh runs it; see README.md.
//
// Usage: check-localization <stringsdata folder> <source file>...
//
// The compiler writes a .stringsdata file for each source file when it is
// passed -emit-localized-strings. It lists every literal that the compiler
// passes to a localising API: SwiftUI's LocalizedStringKey, String(localized:),
// LocalizedStringResource and the App Intents types. A literal in that list is
// localised. Any other literal is reported when it looks like text for people:
// it starts with a capital letter and a lowercase one, or it holds two words.
//
// Not reported:
// - code between #if DEBUG and its #else or #endif, and the #else part of
//   #if !DEBUG; debug-only text needs no translation;
// - literals passed to logging and assertion functions;
// - literals on a line that ends with, or follows a line that is, the
//   comment "// Not localised", with an optional reason after it.
import Foundation

struct Location: Hashable {
    let line: Int
    let column: Int
}

struct Literal {
    let line: Int
    let columns: Set<Int>
    let text: String
    let prefix: String
}

/// The literals in a source file: their text, with each interpolation as
/// "%", and the code before them on their line.
func literals(in source: String) -> [Literal] {
    let lines = activeLines(source)
    let scalars = Array(lines.joined(separator: "\n").unicodeScalars)
    var found: [Literal] = []
    var index = 0, line = 1, lineStart = 0

    func column(_ position: Int) -> Set<Int> {
        let characters = position - lineStart + 1
        let utf8 = String(String.UnicodeScalarView(scalars[lineStart..<position])).utf8.count + 1
        return [characters, utf8]
    }
    func peek(_ offset: Int = 0) -> Unicode.Scalar? {
        index + offset < scalars.count ? scalars[index + offset] : nil
    }
    func advance() {
        if scalars[index] == "\n" { line += 1; lineStart = index + 1 }
        index += 1
    }

    // Scans code until the end, or until the unmatched ")" that closes an
    // interpolation.
    func scanCode(insideInterpolation: Bool) {
        var depth = 0
        while let scalar = peek() {
            if scalar == "/" && peek(1) == "/" {
                while let next = peek(), next != "\n" { advance() }
            } else if scalar == "/" && peek(1) == "*" {
                var nesting = 0
                repeat {
                    if peek() == "/" && peek(1) == "*" { nesting += 1; advance() }
                    else if peek() == "*" && peek(1) == "/" { nesting -= 1; advance() }
                    advance()
                } while nesting > 0 && peek() != nil
            } else if scalar == "\"" || (scalar == "#" && (peek(1) == "\"" || peek(1) == "#")) {
                scanString()
            } else if scalar == "(" {
                depth += 1; advance()
            } else if scalar == ")" {
                if insideInterpolation && depth == 0 { advance(); return }
                depth -= 1; advance()
            } else {
                advance()
            }
        }
    }

    func scanString() {
        let start = index, startLine = line
        let columns = column(start)
        var hashes = 0
        while peek() == "#" { hashes += 1; advance() }
        let multiline = peek() == "\"" && peek(1) == "\"" && peek(2) == "\""
        for _ in 0..<(multiline ? 3 : 1) { advance() }
        var text = ""
        let closing = String(repeating: "\"", count: multiline ? 3 : 1) + String(repeating: "#", count: hashes)
        let escape = "\\" + String(repeating: "#", count: hashes)
        func matches(_ string: String) -> Bool {
            for (offset, scalar) in string.unicodeScalars.enumerated() where peek(offset) != scalar { return false }
            return true
        }
        while peek() != nil {
            if matches(closing) {
                for _ in closing.unicodeScalars { advance() }
                break
            }
            if matches(escape) {
                for _ in escape.unicodeScalars { advance() }
                if peek() == "(" {
                    advance()
                    text += "%"
                    scanCode(insideInterpolation: true)
                } else if let scalar = peek() {
                    text += scalar == "n" ? "\n" : String(scalar)
                    advance()
                }
                continue
            }
            if !multiline && peek() == "\n" { break }
            text.unicodeScalars.append(peek()!)
            advance()
        }
        let lineText = lines[startLine - 1]
        let prefix = String(String.UnicodeScalarView(Array(lineText.unicodeScalars).prefix(columns.min()! - 1)))
        found.append(Literal(line: startLine, columns: columns, text: text, prefix: prefix))
    }

    scanCode(insideInterpolation: false)
    return found
}

/// The source's lines, with the debug-only ones left empty so that line
/// numbers stay the same.
func activeLines(_ source: String) -> [String] {
    // For each open #if: whether its current branch is debug-only.
    var stack: [(kind: String, debugOnly: Bool)] = []
    return source.components(separatedBy: "\n").map { line in
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        let outerDebug = stack.contains { $0.debugOnly }
        if trimmed.hasPrefix("#if ") {
            let condition = trimmed.dropFirst(4).trimmingCharacters(in: .whitespaces)
            let kind = condition == "DEBUG" ? "debug" : condition == "!DEBUG" ? "release" : "other"
            stack.append((kind, kind == "debug"))
            return ""
        }
        if trimmed.hasPrefix("#else") || trimmed.hasPrefix("#elseif"), let last = stack.popLast() {
            stack.append((last.kind, last.kind == "release"))
            return ""
        }
        if trimmed.hasPrefix("#endif") {
            _ = stack.popLast()
            return ""
        }
        return outerDebug || stack.contains(where: { $0.debugOnly }) ? "" : line
    }
}

/// Whether the text reads like words for people rather than code, a key or
/// an identifier.
func looksUserFacing(_ text: String) -> Bool {
    let words = text.replacingOccurrences(of: "%", with: " ")
    if words.range(of: #"[{}();=<>\\]|^\s*[\.#/]|\$\{|https?:"#, options: .regularExpression) != nil { return false }
    // A path, a file name or a header name, such as Content-Type.
    if !words.contains(" "), words.range(of: #"[/._]|\p{L}-\p{L}"#, options: .regularExpression) != nil { return false }
    let trimmed = words.trimmingCharacters(in: CharacterSet.letters.inverted)
    if trimmed.range(of: #"^\p{Lu}\p{Ll}+(\P{L}|$)"#, options: .regularExpression) != nil { return true }
    return words.range(of: #"\p{L}{2,} \p{L}{2,}"#, options: .regularExpression) != nil
}

/// Calls whose literals are for developers or name resources, not for people.
let developerCalls = ["print(", "fatalError(", "preconditionFailure(", "precondition(", "assertionFailure(", "assert(",
                      "NSLog(", "Logger(", ".debug(", ".notice(", ".fault(", "os_log(", "bundledPage(", "forResource:", "reason:", "comment:"]

let arguments = CommandLine.arguments.dropFirst()
guard let folder = arguments.first else {
    print("Usage: check-localization <stringsdata folder> <source file>...")
    exit(2)
}

struct StringsData: Decodable {
    struct Entry: Decodable {
        struct Position: Decodable { let startingLine: Int; let startingColumn: Int }
        let location: Position
    }
    let source: String
    let tables: [String: [Entry]]
}

// The localised literals of each source file, by its path.
var localised: [String: Set<Location>] = [:]
for name in (try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? [] where name.hasSuffix(".stringsdata") {
    guard let data = FileManager.default.contents(atPath: folder + "/" + name),
          let strings = try? JSONDecoder().decode(StringsData.self, from: data) else { continue }
    let path = URL(fileURLWithPath: strings.source).standardizedFileURL.path
    for entry in strings.tables.values.joined() {
        localised[path, default: []].insert(Location(line: entry.location.startingLine, column: entry.location.startingColumn))
    }
}

var problems = 0
for path in arguments.dropFirst() {
    guard let source = try? String(contentsOfFile: path, encoding: .utf8) else { continue }
    let lines = source.components(separatedBy: "\n")
    let known = localised[URL(fileURLWithPath: path).standardizedFileURL.path] ?? []
    for literal in literals(in: source) where looksUserFacing(literal.text) {
        if literal.columns.contains(where: { known.contains(Location(line: literal.line, column: $0)) }) { continue }
        if developerCalls.contains(where: { literal.prefix.contains($0) }) { continue }
        // A literal passed straight to String(localized:) is localised, also in
        // code that this build leaves out, such as the Buttermilk editor
        // without BUTTERMILK_PACKAGE, where the compiler does not list it.
        if literal.prefix.range(of: #"String\(localized: ?$"#, options: .regularExpression) != nil { continue }
        // A comparison, or a value in a dictionary with string keys, such as
        // JSON, is code.
        if literal.prefix.range(of: #"(==|!=|": ?)\s*$"#, options: .regularExpression) != nil { continue }
        let line = lines[literal.line - 1]
        let previous = literal.line > 1 ? lines[literal.line - 2].trimmingCharacters(in: .whitespaces) : ""
        if line.contains("// Not localised") || previous.hasPrefix("// Not localised") { continue }
        let shown = literal.text.replacingOccurrences(of: "\n", with: "\\n")
        print("\(path):\(literal.line): \"\(shown)\" is not localised")
        problems += 1
    }
}
if problems > 0 {
    print("\(problems) literals look user-facing but are not localised. Localise them, or end the line with // Not localised.")
    exit(1)
}
