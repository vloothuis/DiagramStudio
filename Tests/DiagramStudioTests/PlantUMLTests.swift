import Foundation
import Testing
@testable import DiagramStudio

struct PlantUMLEncoderTests {
    /// PlantUML always writes whole 4-character groups, so its own encodings
    /// can end in extra "0" characters. The encoder leaves them out, like
    /// Base64 without padding. PlantUML decodes both forms.
    @Test(arguments: [
        ("Bob -> Alice : hello", "SyfFKj2rKt3CoKnELR1Io4ZDoSa70000"),
        ("@startuml\nBob -> Alice : hello\n@enduml", "SoWkIImgAStDuNBAJrBGjLDmpCbCJbMmKiX8pSd9vt98pKi1IW80"),
    ])
    func matchesPlantUMLEncoding(source: String, plantUML: String) throws {
        let encoded = try PlantUMLServer.encode(source)
        #expect(plantUML.hasPrefix(encoded))
        #expect(plantUML.count - encoded.count < 4)
        #expect(plantUML.dropFirst(encoded.count).allSatisfy { $0 == "0" })
    }

    @Test func usesURLSafeAlphabet() throws {
        let source = (0..<200).map { "Node\($0) -> Node\($0 * 7 % 13) : ünïcødé \($0)" }.joined(separator: "\n")
        let encoded = try PlantUMLServer.encode(source)
        let allowed = Set("0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz-_")
        #expect(!encoded.isEmpty)
        #expect(encoded.allSatisfy { allowed.contains($0) })
    }
}

struct PlantUMLDiagnosticsTests {
    private let fallback = "The diagram source could not be rendered. Check the highlighted source."

    private func summary(_ text: String) -> String { PlantUMLDiagnostics.summary(from: Data(text.utf8)) }

    @Test func extractsSyntaxErrorWithLine() {
        let html = "<html><head><style>p { color: red }</style><script>alert(1)</script></head><body><p>Welcome to PlantUML!</p><p>Syntax Error? (Assumed diagram type: sequence) on line 3</p></body></html>"
        #expect(summary(html) == "Line 3: Syntax Error? (Assumed diagram type: sequence) on line 3. Check the highlighted diagram source.")
    }

    @Test func extractsSyntaxErrorWithoutLine() {
        #expect(summary("Syntax error") == "Syntax error. Check the highlighted diagram source.")
    }

    @Test func doesNotDoubleTrailingPeriod() {
        withKnownIssue("The match keeps the period, and summary appends another one.") {
            #expect(summary("Syntax error.") == "Syntax error. Check the highlighted diagram source.")
        }
    }

    @Test func extractsIncludeError() {
        #expect(summary("<p>Error line 2 in file: x</p><p>cannot include &quot;missing.puml&quot;</p>")
            == "Line 2: Could not include ‘\"missing.puml\"’. Check that the file exists and is accessible.")
    }

    @Test func decodesEntitiesAndCollapsesWhitespace() {
        #expect(summary("syntax&nbsp;error\n\n  near &lt;b&gt; &amp; &#39;x&#39;") == "syntax error near <b> & 'x'. Check the highlighted diagram source.")
    }

    @Test func fallsBackForUnknownOrEmptyText() {
        #expect(summary("") == fallback)
        #expect(summary("<html><body>   </body></html>") == fallback)
        #expect(summary("Something else went wrong") == fallback)
        #expect(PlantUMLDiagnostics.summary(from: Data([0xFF, 0xFE, 0xFD])) == fallback)
    }

    @Test func findsLineNumber() {
        #expect(PlantUMLDiagnostics.lineNumber(in: "Error on LINE 12 here") == 12)
        #expect(PlantUMLDiagnostics.lineNumber(in: "No number") == nil)
        #expect(PlantUMLDiagnostics.lineNumber(in: "pipeline 4") == nil)
    }
}
