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
        #expect(summary("Syntax error.") == "Syntax error. Check the highlighted diagram source.")
    }

    /// The error image that PlantUML's server returns: the welcome text, the
    /// failing line in "[From string (line N)]" and the error text in red.
    @Test func extractsErrorTextFromErrorImage() {
        let svg = """
            <svg><g><text fill="#000">Welcome to PlantUML!</text><text fill="#000">[From string (line 3) ]</text>\
            <text fill="#33FF02">@startuml</text><text fill="#33FF02">Bob -&gt; Alice: line 9</text>\
            <text fill="#33FF02" text-decoration="wavy underline">!if %f()</text>\
            <text x="9.6" fill="#F00" font-size="14">Unknown built-in function &quot;f&quot;</text></g></svg>
            """
        #expect(summary(svg) == "Line 3: Unknown built-in function \"f\". Check the highlighted diagram source.")
        #expect(summary(svg.replacingOccurrences(of: "Unknown built-in function &quot;f&quot;", with: "cannot include missing.puml"))
            == "Line 3: Could not include ‘missing.puml’. Check that the file exists and is accessible.")
    }

    @Test func editorMessageLeavesOutLineAndAdvice() {
        #expect(PlantUMLDiagnostics.editorMessage(for: "Line 3: Syntax error. Check the highlighted diagram source.") == "Syntax error.")
        #expect(PlantUMLDiagnostics.editorMessage(for: "Syntax error on line 2") == "Syntax error on line 2")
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

struct PlantUMLEngineTests {
    /// Settings in a temporary defaults domain and files in a temporary folder.
    private final class Setup {
        let defaults: UserDefaults
        let suite = "DiagramStudioTests.\(UUID().uuidString)"
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)

        init() throws {
            defaults = try #require(UserDefaults(suiteName: suite))
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        }

        deinit {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: folder)
        }

        func file(_ name: String, executable: Bool) throws -> String {
            let url = folder.appendingPathComponent(name)
            try Data().write(to: url)
            try FileManager.default.setAttributes([.posixPermissions: executable ? 0o755 : 0o644], ofItemAtPath: url.path)
            return url.path
        }
    }

    @Test func prefersTheNativeEngine() throws {
        let setup = try Setup()
        let native = try setup.file("plantuml", executable: true)
        setup.defaults.set(native, forKey: PlantUMLEngine.nativePathKey)
        setup.defaults.set(try setup.file("plantuml.jar", executable: false), forKey: PlantUMLEngine.jarPathKey)
        #expect(try PlantUMLEngine.current(defaults: setup.defaults) == .native(native))
    }

    @Test func fallsBackToTheJAR() throws {
        let setup = try Setup()
        let jar = try setup.file("plantuml.jar", executable: false)
        let java = try setup.file("java", executable: true)
        setup.defaults.set(setup.folder.appendingPathComponent("gone").path, forKey: PlantUMLEngine.nativePathKey)
        setup.defaults.set(jar, forKey: PlantUMLEngine.jarPathKey)
        #expect(try PlantUMLEngine.current(defaults: setup.defaults, javaCandidates: ["/nonexistent/java", java]) == .jar(java: java, jar: jar))
        #expect(message { try PlantUMLEngine.current(defaults: setup.defaults, javaCandidates: []) } == RendererError.javaMissing.localizedDescription)
    }

    @Test func namesTheMissingFile() throws {
        let setup = try Setup()
        #expect(message { try PlantUMLEngine.current(defaults: setup.defaults) } == RendererError.jarMissing.localizedDescription)

        let native = setup.folder.appendingPathComponent("plantuml").path
        setup.defaults.set(native, forKey: PlantUMLEngine.nativePathKey)
        #expect(message { try PlantUMLEngine.current(defaults: setup.defaults) }?.contains(native) == true)

        let jar = setup.folder.appendingPathComponent("plantuml.jar").path
        setup.defaults.set(jar, forKey: PlantUMLEngine.jarPathKey)
        #expect(message { try PlantUMLEngine.current(defaults: setup.defaults) } == "The PlantUML JAR was not found at \(jar). Choose another JAR in Settings.")
    }

    private func message(_ body: () throws -> PlantUMLEngine) -> String? {
        do { _ = try body(); return nil } catch { return error.localizedDescription }
    }
}
