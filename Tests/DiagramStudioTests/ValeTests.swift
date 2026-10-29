import Foundation
import Testing
@testable import DiagramStudio
@testable import DiagramStudioCore

/// Finds a Vale for the tests: DIAGRAM_STUDIO_VALE, or the release that
/// Scripts/build-vale.sh put in .ignored/vale-build of this checkout or of
/// the main checkout above a worktree.
enum ValeTestSupport {
    static let program: URL? = {
        if let path = ProcessInfo.processInfo.environment["DIAGRAM_STUDIO_VALE"], FileManager.default.isExecutableFile(atPath: path) {
            return URL(fileURLWithPath: path)
        }
        var architecture = utsname()
        uname(&architecture)
        let machine = withUnsafeBytes(of: &architecture.machine) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
        var folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        while folder.path != "/" {
            let vale = folder.appendingPathComponent(".ignored/vale-build/vale-\(BuiltInVale.version)-\(machine)/vale")
            if FileManager.default.isExecutableFile(atPath: vale.path) { return vale }
            folder.deleteLastPathComponent()
        }
        return nil
    }()

    static let missing = "Vale \(BuiltInVale.version) is missing: run Scripts/build-vale.sh, or set DIAGRAM_STUDIO_VALE to a vale program."

    static func temporaryFolder(_ name: String) throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("\(name)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }
}

/// The built-in style, run with Vale as the app runs it: under the sandbox
/// profile, with the app's configuration for the language and the output
/// template.
@Suite(.enabled(if: ValeTestSupport.program != nil, Comment(rawValue: ValeTestSupport.missing)))
struct BuiltInStyleTests {
    private static let emDash = "\u{2014}"

    private func style() throws -> ValeStyle {
        try #require(BuiltInVale.styleFolder.flatMap { ValeStyle.read($0, isBuiltIn: true) })
    }

    /// The findings of the built-in style, with only the rules in `rules`
    /// when it is not empty.
    /// `accepted` are the words of a vocabulary, as Add to Accepted Words
    /// writes them.
    private func run(_ input: String, language: String, rules: Set<String> = [], settings: ChecksSettings = ChecksSettings(),
                     accepted: [String] = []) async throws -> [CheckerFinding] {
        let folder = try ValeTestSupport.temporaryFolder("BuiltInStyleTests")
        defer { try? FileManager.default.removeItem(at: folder) }
        let style = try style()
        var settings = settings
        if !rules.isEmpty {
            for rule in style.rules where !rules.contains(rule.name) { settings.setRule(rule, enabled: false) }
        }
        var stylesPaths = [try #require(BuiltInVale.stylesFolder).path]
        var vocabulary: ValeConfiguration.Vocabulary?
        if !accepted.isEmpty {
            let styles = folder.appendingPathComponent("Styles", isDirectory: true)
            let words = ValeVocabulary.folder(stylesFolder: styles, name: "Test")
            try FileManager.default.createDirectory(at: words, withIntermediateDirectories: true)
            try (accepted.joined(separator: "\n") + "\n").write(to: words.appendingPathComponent("accept.txt"), atomically: true, encoding: .utf8)
            stylesPaths.append(styles.path)
            vocabulary = ValeConfiguration.Vocabulary(name: "Test", rejects: false)
        }
        let configuration = folder.appendingPathComponent("vale.ini")
        guard let text = ValeConfiguration.text(for: ValeLanguage(code: language), styles: [style], settings: settings,
                                                stylesPaths: stylesPaths, vocabulary: vocabulary) else { return [] }
        try text.write(to: configuration, atomically: true, encoding: .utf8)
        let invocation = ValeInvocation(program: try #require(ValeTestSupport.program), profile: try #require(BuiltInVale.profile),
                                        configuration: configuration, isProject: false, directory: folder, environment: ["HOME": folder.path])
        let run = await CheckerSession.run(invocation.executable, arguments: invocation.arguments, input: input,
                                           environment: invocation.environment, directory: invocation.directory, timeout: .seconds(30))
        guard case .finished(let result) = run else { Issue.record("Vale did not finish: \(run)"); return [] }
        #expect(result.error.isEmpty, "\(String(decoding: result.error, as: UTF8.self))")
        guard case .findings(let findings) = ValeOutput.read(result.output, error: result.error) else {
            Issue.record("Vale's output is not its JSON: \(String(decoding: result.output, as: UTF8.self))")
            return []
        }
        return findings
    }

    /// The text that a finding underlines.
    private func text(of finding: CheckerFinding, in input: String) -> String {
        let lines = input.split(separator: "\n", omittingEmptySubsequences: false).map { Array($0) }
        let line = lines[finding.line - 1]
        let endLine = finding.endLine ?? finding.line
        let end = finding.endColumn ?? finding.column
        if endLine == finding.line { return String(line[(finding.column - 1)..<min(end, line.count)]) }
        return String(line[(finding.column - 1)...]) + "\n" + String(lines[endLine - 1][..<end])
    }

    /// The samples of the old awk checkers, as the editor serialises Markdown.
    private var english: String { """
    ---
    title: The CEFR test
    ---

    # Plain Language Check

    The report was written by the team and it is based on the data that we collected over many months from numerous sources across the whole country and abroad in order to facilitate decisions.

    We are interested in the results. The file is not used to store data. Data is stored in the cloud.

    The API (Application Programming Interface) is fine, but the SDK is not explained. The SDK again.

    Use `utilize the API was written` in code, and see [the docs](https://example.com/utilize-path) for more.

    This tool \(Self.emDash) like others \(Self.emDash) is useful. Prices are approx. 5 euros, e.g. for J. Smith.

    ```plantuml
    Alice -> Bob : The data was written by Alice \(Self.emDash) utilize it
    ```

    * The change was approved.

    | Column | Value |
    |---|---|
    | The table is updated | yes |

    Ünïcode wörds \(Self.emDash) and then the TLA.
    """ }

    private var dutch: String { """
    # Controle van eenvoudige taal

    Het rapport wordt door de commissie geschreven. De gegevens worden verwerkt en opgeslagen. Het besluit is gisteren genomen.

    Hij is gisteren naar huis gegaan. Wat is er gebeurd? Dat is twee jaar geleden. Er zijn twee gebieden.

    Wij vinden dat het rapport geschreven wordt. Het is gezond. De wijziging is doorgevoerd.

    Indien u vragen heeft, kunt u middels dit formulier contact opnemen met betrekking tot de aanvraag bij het UWV of de Belastingdienst (BD) en de BD.

    Deze zin is erg lang omdat hij veel woorden bevat die allemaal achter elkaar staan zonder dat er een punt komt en dat maakt het lezen voor veel mensen echt moeilijk en vermoeiend.

    Gebruik `indien` in code, bijv. in een voorbeeld, en zie [de pagina](https://example.com/indien).
    """ }

    /// Text that none of the rules should flag: the false positives that the
    /// awk checkers avoided, and more. Link texts, table cells and list items
    /// are prose, so they are checked; their URLs are not.
    private var englishClean: String { """
    ---
    title: It was written in order to facilitate things
    tags: [SDK, API]
    ---

    # Release notes

    We are interested in the results and we are tired of waiting. She is used to it.

    The team is based in Utrecht. It is supposed to work. The page is red and the list is long.

    * Short item without a full stop
    * Another item: the tool is ready

    | Name | Used |
    | --- | --- |
    | Report | The server keeps it |

    The HTML and CSS are fine. Version II and III follow. The US and UK teams agree. PNG files are images.

    The World Health Organization (WHO) agrees, and the WHO says so.

    Use `the data was written` and `SDK` in code.

    ```mermaid
    graph TD
      A[It was written in order to facilitate the SDK] --> B
    ```

    See [the docs](https://example.com/in-order-to/numerous) and the next part.

    <!-- A comment that was written in order to facilitate things. -->

    [ref]: https://example.com/numerous "It was written"
    """ }

    private var dutchClean: String { """
    # Notities

    Hij is gisteren naar huis gegaan. Wat is er gebeurd? Dat is twee jaar geleden. Er zijn twee gebieden.

    Het is gezond. Het huis is geel. Zij is ziek geweest. Het ligt in de bedoeling dat we morgen beginnen.

    De Wereldgezondheidsorganisatie (WHO) zegt dat ook, en de WHO weet het.

    ```mermaid
    graph TD
      A[Indien het rapport wordt geschreven] --> B
    ```

    Gebruik `middels` in code en zie [de pagina](https://example.com/indien).
    """ }

    @Test func listsTheRulesForEachLanguage() throws {
        let style = try style()
        #expect(style.rules.map(\.name).sorted() == ["Abbreviations", "Afkortingen", "DifficultWords", "EmDashes", "LangStreepje", "LangeZinnen",
                                                       "LijdendeVorm", "LongSentences", "MoeilijkeWoorden", "PassiveVoice"])
        #expect(style.languages == ["en", "nl"])
        #expect(style.rules.allSatisfy { !$0.languages.isEmpty && !$0.summary.isEmpty && !$0.example.isEmpty })
        // The examples are written with escapes in the files, not with the characters.
        #expect(style.rules.first { $0.name == "EmDashes" }?.example.contains(Self.emDash) == true)
        #expect(style.rules.first { $0.name == "DifficultWords" }?.kind == "substitution")
    }

    @Test func findsLongSentences() async throws {
        let findings = try await run(english, language: "en", rules: ["LongSentences"])
        #expect(findings.map(\.line) == [7])
        #expect(findings.first?.message.hasPrefix("This sentence has 34 words.") == true)
        #expect(findings.first?.severity == .warning)
        #expect(findings.first?.rule == "DiagramStudio.LongSentences")
        let dutchFindings = try await run(dutch, language: "nl", rules: ["LangeZinnen"])
        #expect(dutchFindings.map(\.line) == [9, 11])
        #expect(dutchFindings.last?.message.hasPrefix("Deze zin heeft 33 woorden.") == true)
        // Other languages get no long sentence rule.
        #expect(try await run(english, language: "fr", rules: ["LongSentences", "LangeZinnen"]).isEmpty)
    }

    @Test func marksTheWordsAfterTheLimit() async throws {
        let words = Array(repeating: "word", count: 26).joined(separator: " ")
        let findings = try await run("\(words) end.\n", language: "en", rules: ["LongSentences"])
        #expect(findings.first.map { [$0.line, $0.column, $0.endLine, $0.endColumn] } == [1, 126, 1, 133])
        #expect(findings.first?.message.hasPrefix("This sentence has 27 words.") == true)
    }

    @Test func findsPassiveVoiceInEnglish() async throws {
        let findings = try await run(english, language: "en", rules: ["PassiveVoice"])
        #expect(findings.map { text(of: $0, in: english) } == ["was written", "is stored", "is not explained", "was approved", "is updated"])
        #expect(findings.allSatisfy { $0.severity == .note })
    }

    @Test func findsPassiveVoiceInDutch() async throws {
        let findings = try await run(dutch, language: "nl", rules: ["LijdendeVorm"])
        #expect(findings.map { text(of: $0, in: dutch) } == ["wordt door de commissie geschreven", "worden verwerkt", "is gisteren genomen", "geschreven wordt", "is doorgevoerd"])
    }

    @Test func findsEmDashesOutsideCode() async throws {
        let findings = try await run(english, language: "en", rules: ["EmDashes"])
        #expect(findings.map(\.line) == [15, 15, 27])
        #expect(findings.allSatisfy { text(of: $0, in: english) == Self.emDash })
        // Columns count characters: the line starts with two letters that are two bytes each in UTF-8.
        #expect(findings.last?.column == 15)
        let dutchFindings = try await run("Een zin \(Self.emDash) met een streepje.", language: "nl", rules: ["LangStreepje"])
        #expect(dutchFindings.first?.message.hasPrefix("Lang streepje.") == true)
        // Other languages get the English message.
        #expect(try await run("Une phrase \(Self.emDash) avec un tiret.", language: "fr").count == 1)
    }

    @Test func findsAbbreviationsThatAreNotWrittenOut() async throws {
        let findings = try await run(english, language: "en", rules: ["Abbreviations"])
        #expect(findings.map { text(of: $0, in: english) } == ["SDK", "TLA"])
        let dutchFindings = try await run(dutch, language: "nl", rules: ["Afkortingen"])
        #expect(dutchFindings.map { text(of: $0, in: dutch) } == ["UWV"])
    }

    /// Units with decimal and binary prefixes, and units of time, are not
    /// abbreviations, with or without a number before them.
    @Test func leavesUnitsAlone() async throws {
        let english = "The disk has 16GB and 2 TB, or 1.5TB in MB and KB, at 3 GHz and 20ms. The KiB, the GBs, 10Gbit, 4 PB and 100 MHz links. The SDK is new."
        let findings = try await run(english, language: "en", rules: ["Abbreviations"])
        #expect(findings.map { text(of: $0, in: english) } == ["SDK"])
        let dutch = "De schijf heeft 16GB en 2 TB, ongeveer 1,5TB in MB en KB, op 3 GHz in 20ms. De SDK is nieuw."
        let dutchFindings = try await run(dutch, language: "nl", rules: ["Afkortingen"])
        #expect(dutchFindings.map { text(of: $0, in: dutch) } == ["SDK"])
    }

    /// Vale drops a finding whose text contains an accepted word, for any
    /// rule. The built-in rules other than scripts have `vocab: false`, so
    /// an accepted word does not turn them off.
    @Test func keepsFindingsOfAcceptedWords() async throws {
        let english = "We utilize the tool. The file was written by Alice. It works \(Self.emDash) mostly."
        let findings = try await run(english, language: "en", rules: ["DifficultWords", "PassiveVoice", "EmDashes"],
                                     accepted: ["utilize", "written", "works"])
        #expect(Set(findings.compactMap(\.rule)) == ["DiagramStudio.DifficultWords", "DiagramStudio.PassiveVoice", "DiagramStudio.EmDashes"])
        let dutch = "Wij gebruiken het indien nodig. Het rapport wordt geschreven. Het werkt \(Self.emDash) meestal."
        let dutchFindings = try await run(dutch, language: "nl", rules: ["MoeilijkeWoorden", "LijdendeVorm", "LangStreepje"],
                                          accepted: ["indien", "geschreven", "werkt"])
        #expect(Set(dutchFindings.compactMap(\.rule)) == ["DiagramStudio.MoeilijkeWoorden", "DiagramStudio.LijdendeVorm", "DiagramStudio.LangStreepje"])
        // Each rule has the key, except scripts, for which Vale refuses it.
        for rule in try style().rules {
            let text = try String(contentsOf: rule.file, encoding: .utf8)
            #expect(text.contains("\nvocab: false\n") == !text.contains("\nextends: script\n"), "\(rule.name)")
        }
    }

    @Test func findsDifficultWordsWithSuggestions() async throws {
        let findings = try await run(english, language: "en", rules: ["DifficultWords"])
        #expect(Set(findings.map { text(of: $0, in: english) }) == ["facilitate", "in order to", "numerous"])
        #expect(findings.contains { $0.message == "'facilitate' is a difficult word. Try 'help' or 'make possible'." })
        let dutchFindings = try await run(dutch, language: "nl", rules: ["MoeilijkeWoorden"])
        #expect(Set(dutchFindings.map { text(of: $0, in: dutch) }) == ["Indien", "middels", "met betrekking tot"])
        #expect(dutchFindings.allSatisfy { $0.line == 9 })
        #expect(dutchFindings.contains { $0.message == "'Indien' is een moeilijk woord. Probeer 'Als'." })
    }

    @Test func leavesCleanTextAlone() async throws {
        let english = try await run(englishClean, language: "en")
        #expect(english.isEmpty, "\(english.map { "\($0.line):\($0.column) \(text(of: $0, in: englishClean)) \($0.rule ?? "")" })")
        let dutch = try await run(dutchClean, language: "nl")
        #expect(dutch.isEmpty, "\(dutch.map { "\($0.line):\($0.column) \(text(of: $0, in: dutchClean)) \($0.rule ?? "")" })")
    }

    @Test func keepsTheLanguagesApart() async throws {
        // English text checked as Dutch gets only the Dutch rules, and the other way round.
        let asDutch = try await run(english, language: "nl")
        #expect(asDutch.allSatisfy { ["DiagramStudio.LangeZinnen", "DiagramStudio.LijdendeVorm", "DiagramStudio.LangStreepje",
                                      "DiagramStudio.Afkortingen", "DiagramStudio.MoeilijkeWoorden"].contains($0.rule ?? "") })
        let asEnglish = try await run(dutch, language: "en")
        #expect(asEnglish.allSatisfy { !($0.rule ?? "").contains("Lange") && !($0.rule ?? "").contains("Lijdende") })
    }

    @Test func usesTheRuleSettings() async throws {
        let style = try style()
        var settings = ChecksSettings()
        let passive = try #require(style.rules.first { $0.name == "PassiveVoice" })
        settings.setRule(passive, level: .some(.error))
        let findings = try await run(english, language: "en", rules: ["PassiveVoice"], settings: settings)
        #expect(findings.count == 5)
        #expect(findings.allSatisfy { $0.severity == .error })
        settings.setRule(passive, enabled: false)
        #expect(try await run(english, language: "en", rules: ["PassiveVoice"], settings: settings).isEmpty)
    }
}

/// The parts around Vale that need no Vale: reading rules, the
/// configuration files and the command.
struct ValeConfigurationTests {
    private func builtIn() throws -> ValeStyle {
        try #require(BuiltInVale.styleFolder.flatMap { ValeStyle.read($0, isBuiltIn: true) })
    }

    /// The build script, the notices and the app name the same release.
    @Test func pinsOneVersion() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let script = try String(contentsOf: root.appendingPathComponent("Scripts/build-vale.sh"), encoding: .utf8)
        #expect(script.contains("\nversion=\(BuiltInVale.version)\n"))
        let components = try String(contentsOf: root.appendingPathComponent("WebEditor/notices/components.json"), encoding: .utf8)
        #expect(components.contains("\"name\": \"Vale\",\n   \"version\": \"\(BuiltInVale.version)\""))
    }

    @Test func readsARule() throws {
        let text = """
        # Flags weasel words.
        # More text.
        #
        # Language: en
        # Example: It is \\u2014 very \\"good\\"
        extends: existence
        message: "'%s' is a weasel word." # a comment
        link: https://example.com/weasel
        level: error
        tokens:
          - very
          - quite
        """
        let rule = try #require(ValeRuleFile.parse(text, name: "Weasel", style: "Mine", file: URL(fileURLWithPath: "/x/Weasel.yml")))
        #expect(rule.id == "Mine.Weasel")
        #expect(rule.kind == "existence")
        #expect(rule.level == .error)
        #expect(rule.message == "'%s' is a weasel word.")
        #expect(rule.link == URL(string: "https://example.com/weasel"))
        #expect(rule.summary == "Flags weasel words. More text.")
        #expect(rule.languages == ["en"])
        #expect(rule.example == "It is \u{2014} very \"good\"")
        // Without an example comment, the first entry of the list.
        let swap = try #require(ValeRuleFile.parse("extends: substitution\nswap:\n  utilize: use\n", name: "S", style: "M", file: URL(fileURLWithPath: "/x/S.yml")))
        #expect(swap.example == "utilize \u{2192} use")
        #expect(swap.level == .warning)
        #expect(ValeRuleFile.parse("message: no type\n", name: "X", style: "M", file: URL(fileURLWithPath: "/x/X.yml")) == nil)
    }

    @Test func writesAConfigurationForEachLanguage() throws {
        let style = try builtIn()
        let english = try #require(ValeConfiguration.text(for: .english, styles: [style], settings: ChecksSettings(), stylesPaths: ["/app/Styles", "/user/Styles"]))
        #expect(english.contains("StylesPath = /app/Styles\nStylesPath = /user/Styles\n"))
        #expect(english.contains("IgnoredScopes = code, tt, frontmatter"))
        #expect(english.contains("BasedOnStyles = DiagramStudio"))
        #expect(english.contains("DiagramStudio.LangeZinnen = NO"))
        #expect(!english.contains("DiagramStudio.LongSentences ="))
        let dutch = try #require(ValeConfiguration.text(for: .dutch, styles: [style], settings: ChecksSettings(), stylesPaths: ["/a"]))
        #expect(dutch.contains("DiagramStudio.LongSentences = NO"))
        #expect(!dutch.contains("DiagramStudio.LangeZinnen ="))
        // Other languages get only the em dash rule.
        let other = try #require(ValeConfiguration.text(for: .other, styles: [style], settings: ChecksSettings(), stylesPaths: ["/a"]))
        #expect(!other.contains("DiagramStudio.EmDashes ="))
        #expect(other.contains("DiagramStudio.PassiveVoice = NO"))
    }

    @Test func leavesOutStylesThatAreOffOrForOtherLanguages() throws {
        let style = try builtIn()
        let folder = try ValeTestSupport.temporaryFolder("ValeConfigurationTests")
        defer { try? FileManager.default.removeItem(at: folder) }
        let mine = folder.appendingPathComponent("Mine")
        try FileManager.default.createDirectory(at: mine, withIntermediateDirectories: true)
        try "extends: existence\nmessage: x\nlevel: warning\ntokens:\n  - foo\n".write(to: mine.appendingPathComponent("Foo.yml"), atomically: true, encoding: .utf8)
        try "{\"languages\": [\"nl\"], \"version\": \"1.2\", \"homepage\": \"https://example.com\"}".write(to: mine.appendingPathComponent("meta.json"), atomically: true, encoding: .utf8)
        let user = try #require(ValeStyle.styles(in: folder).first)
        #expect(user.version == "1.2")
        #expect(user.languages == ["nl"])
        var settings = ChecksSettings()
        #expect(ValeConfiguration.text(for: .english, styles: [style, user], settings: settings, stylesPaths: ["/a"])?.contains("BasedOnStyles = DiagramStudio\n") == true)
        #expect(ValeConfiguration.text(for: .dutch, styles: [style, user], settings: settings, stylesPaths: ["/a"])?.contains("BasedOnStyles = DiagramStudio, Mine\n") == true)
        settings.styleLanguages["Mine"] = []
        settings.builtInStyleEnabled = false
        let rule = try #require(user.rules.first)
        settings.setRule(rule, level: .some(.suggestion))
        let english = try #require(ValeConfiguration.text(for: .english, styles: [style, user], settings: settings, stylesPaths: ["/a"]))
        #expect(english.contains("BasedOnStyles = Mine\n"))
        #expect(english.contains("Mine.Foo = suggestion"))
        settings.disabledStyles = ["Mine"]
        #expect(ValeConfiguration.text(for: .english, styles: [style, user], settings: settings, stylesPaths: ["/a"]) == nil)
    }

    @Test func leavesOutRuleNamesThatCouldChangeTheConfiguration() throws {
        let folder = try ValeTestSupport.temporaryFolder("ValeConfigurationTests")
        defer { try? FileManager.default.removeItem(at: folder) }
        let mine = folder.appendingPathComponent("Mine")
        try FileManager.default.createDirectory(at: mine, withIntermediateDirectories: true)
        let rule = "extends: existence\nmessage: x\nlevel: warning\ntokens:\n  - foo\n"
        let names = ["Foo", "A\nStylesPath = evil", "B = error", "[*.md]", "C]", "D\rE"]
        for name in names {
            try rule.write(to: mine.appendingPathComponent(name + ".yml"), atomically: true, encoding: .utf8)
        }
        let style = try #require(ValeStyle.styles(in: folder).first)
        #expect(style.rules.map(\.name) == ["Foo"])
        #expect(Set(style.skippedFiles) == Set(names.dropFirst().map { $0 + ".yml" }))
        // Rules that are off write their names; only Foo may appear.
        var settings = ChecksSettings()
        settings.styleLanguages["Mine"] = []
        for rule in style.rules { settings.setRule(rule, enabled: false) }
        let text = try #require(ValeConfiguration.text(for: .english, styles: [style], settings: settings, stylesPaths: ["/a"]))
        #expect(text.contains("Mine.Foo = NO"))
        #expect(!text.contains("evil") && !text.contains("[*.md]") && !text.contains("B = error"))
    }

    @Test func refusesValuesThatCouldChangeTheConfiguration() throws {
        // Names that ValeStyle would leave out, given straight to the writer.
        let file = URL(fileURLWithPath: "/x/Foo.yml")
        func style(_ name: String, rule: String) -> ValeStyle {
            let rule = ValeRule(style: name, name: rule, kind: "existence", message: "", level: .warning, link: nil, summary: "", languages: [], example: "", file: file)
            return ValeStyle(name: name, folder: URL(fileURLWithPath: "/x"), isBuiltIn: false, rules: [rule], languages: [], version: nil, summary: nil, homepage: nil)
        }
        var settings = ChecksSettings()
        let bad = style("Mine", rule: "Foo\nStylesPath = /tmp")
        settings.setRule(try #require(bad.rules.first), enabled: false)
        let text = try #require(ValeConfiguration.text(for: .english, styles: [bad], settings: settings, stylesPaths: ["/a"]))
        #expect(!text.contains("/tmp"))
        #expect(ValeConfiguration.text(for: .english, styles: [style("Mine]\n[*", rule: "Foo")], settings: settings, stylesPaths: ["/a"]) == nil)
        for path in ["/a\nBasedOnStyles = Evil", "/a=b", "/[a]", "/a\rb"] {
            #expect(ValeConfiguration.text(for: .english, styles: [style("Mine", rule: "Foo")], settings: settings, stylesPaths: [path]) == nil)
        }
        #expect(ValeConfiguration.isSafe("/Users/me/Library/Application Support/x/Vale/Styles"))
    }

    @Test func findsTheProjectConfigurationAbove() throws {
        let folder = try ValeTestSupport.temporaryFolder("ValeProject")
        defer { try? FileManager.default.removeItem(at: folder) }
        let deep = folder.appendingPathComponent("docs/guide", isDirectory: true)
        try FileManager.default.createDirectory(at: deep, withIntermediateDirectories: true)
        #expect(ValeProjectConfiguration.find(from: deep).map { $0.path.hasPrefix(folder.path) } != true)
        try "StylesPath = styles\n".write(to: folder.appendingPathComponent(".vale.ini"), atomically: true, encoding: .utf8)
        #expect(ValeProjectConfiguration.find(from: deep)?.standardizedFileURL == folder.appendingPathComponent(".vale.ini").standardizedFileURL)
        // A closer one wins, with the names that Vale looks for.
        try "StylesPath = s\n".write(to: deep.appendingPathComponent("_vale"), atomically: true, encoding: .utf8)
        #expect(ValeProjectConfiguration.find(from: deep)?.lastPathComponent == "_vale")
        // A folder of that name is not a configuration.
        try FileManager.default.removeItem(at: deep.appendingPathComponent("_vale"))
        try FileManager.default.createDirectory(at: deep.appendingPathComponent("vale.ini"), withIntermediateDirectories: true)
        #expect(ValeProjectConfiguration.find(from: deep)?.lastPathComponent == ".vale.ini")
    }

    @Test func runsValeInTheSandboxWithoutTheNetwork() throws {
        let program = URL(fileURLWithPath: "/app/Contents/Helpers/vale")
        let app = ValeInvocation(program: program, profile: URL(fileURLWithPath: "/r/vale.sb"),
                                 configuration: URL(fileURLWithPath: "/s/vale-en.ini"), isProject: false, directory: URL(fileURLWithPath: "/d"),
                                 environment: ["VALE_STYLES_PATH": "/x", "VALE_CONFIG_PATH": "/y", "HOME": "/h", "DIAGRAM_STUDIO_LANGUAGE": "en"])
        #expect(app.executable.path == "/usr/bin/sandbox-exec")
        #expect(app.arguments == ["-f", "/r/vale.sb", "-D", "BINARY=/app/Contents/Helpers/vale", "/app/Contents/Helpers/vale",
                                  "--config=/s/vale-en.ini", "--output=JSON", "--ext=.md", "--no-exit", "--no-global"])
        #expect(!app.arguments.contains("sync"))
        #expect(app.environment == ["HOME": "/h", "DIAGRAM_STUDIO_LANGUAGE": "en"])
        // A project's configuration is read as on the command line, with the global one.
        let project = ValeInvocation(program: program, profile: URL(fileURLWithPath: "/r/vale.sb"),
                                     configuration: URL(fileURLWithPath: "/p/.vale.ini"), isProject: true, directory: URL(fileURLWithPath: "/p"),
                                     environment: ["VALE_STYLES_PATH": "/x"])
        #expect(!project.arguments.contains("--no-global"))
        #expect(project.arguments.contains("--config=/p/.vale.ini"))
        #expect(project.environment["VALE_STYLES_PATH"] == "/x")
    }

    @Test(.enabled(if: ValeTestSupport.program != nil, Comment(rawValue: ValeTestSupport.missing)))
    func valeCannotReachTheNetworkOrWrite() async throws {
        let program = try #require(ValeTestSupport.program)
        let profile = try #require(BuiltInVale.profile)
        let folder = try ValeTestSupport.temporaryFolder("ValeSandbox")
        defer { try? FileManager.default.removeItem(at: folder) }
        // `vale sync` would download packages; under the profile it cannot.
        try "StylesPath = styles\nPackages = Google\n".write(to: folder.appendingPathComponent(".vale.ini"), atomically: true, encoding: .utf8)
        let run = await CheckerSession.run(ValeInvocation.sandbox, arguments: ["-f", profile.path, "-D", "BINARY=\(program.path)", program.path,
                                                                             "--config=\(folder.path)/.vale.ini", "sync"],
                                           input: "", environment: ["HOME": folder.path], directory: folder, timeout: .seconds(30))
        guard case .finished(let result) = run else { Issue.record("Vale did not finish"); return }
        #expect(result.exit != .exited(0))
        #expect(!FileManager.default.fileExists(atPath: folder.appendingPathComponent("styles/Google").path))
    }
}

struct ValeStyleImportTests {
    private func folder() throws -> URL { try ValeTestSupport.temporaryFolder("ValeStyleImportTests") }

    private let rule = Data("extends: existence\nmessage: \"Avoid '%s'.\"\nlevel: warning\ntokens:\n  - very\n".utf8)

    @Test func readsTheUsualLayouts() throws {
        // A package zip with the style in a folder, and Vale's vocabularies.
        let package = try ValeStyleImport.styles(in: ["Plain/Very.yml": rule, "Plain/meta.json": Data("{}".utf8), "Plain/README.md": Data("x".utf8),
                                                      "Plain/run.sh": Data("echo".utf8), "config/vocabularies/X/accept.txt": Data("x".utf8)], name: "Plain-1.0")
        #expect(package.styles.map(\.name) == ["Plain"])
        #expect(package.styles.first?.files.keys.sorted() == ["README.md", "Very.yml", "meta.json"])
        // Rules at the top take the name of the zip or folder.
        #expect(try ValeStyleImport.styles(in: ["Very.yml": rule], name: "Dutch").styles.map(\.name) == ["Dutch"])
        // A project with a styles folder, and the built-in style of an Export, which is left out.
        let project = try ValeStyleImport.styles(in: ["repo/styles/Nederlands/Very.yml": rule, "repo/.vale.ini": Data(), "repo/Styles/DiagramStudio/Very.yml": rule], name: "repo")
        #expect(project.styles.map(\.name) == ["Nederlands"])
        #expect(throws: ValeStyleImport.Failure.noStyle) { try ValeStyleImport.styles(in: ["notes.txt": Data(), "x.yml": Data("a: b\n".utf8)], name: "x") }
        #expect(throws: ValeStyleImport.Failure.invalidName("Vale")) { try ValeStyleImport.styles(in: ["Vale/Very.yml": rule], name: "x") }
        #expect(throws: ValeStyleImport.Failure.invalidName("My Style")) { try ValeStyleImport.styles(in: ["My Style/Very.yml": rule], name: "x") }
    }

    @Test func leavesOutRulesWithUnsafeNames() throws {
        // Names that could add lines or sections to the app's .vale.ini.
        let zip = ZipArchive.write([(path: "Plain/Very.yml", data: rule), (path: "Plain/X\nStylesPath = evil.yml", data: rule),
                                    (path: "Plain/Y = error.yml", data: rule), (path: "Plain/[Z].yml", data: rule),
                                    (path: "Plain/words.txt", data: Data("a".utf8))])
        let result = try ValeStyleImport.styles(in: ZipArchive.read(zip), name: "x")
        let style = try #require(result.styles.first)
        #expect(style.files.keys.sorted() == ["Very.yml", "words.txt"])
        #expect(style.ruleCount == 1)
        #expect(style.skippedFiles == ["X\nStylesPath = evil.yml", "Y = error.yml", "[Z].yml"].sorted())
        // A style with only such rules is refused.
        let only = ZipArchive.write([(path: "Plain/A=B.yml", data: rule)])
        #expect(throws: ValeStyleImport.Failure.invalidRuleName("A=B.yml")) { try ValeStyleImport.styles(in: ZipArchive.read(only), name: "x") }
        // And so is a style folder with such a name.
        let folderName = ZipArchive.write([(path: "Plain]\n[*/Very.yml", data: rule)])
        #expect(throws: ValeStyleImport.Failure.invalidName("Plain]\n[*")) { try ValeStyleImport.styles(in: ZipArchive.read(folderName), name: "x") }
    }

    @Test func refusesPathsOutsideTheArchive() throws {
        for path in ["../Evil/Very.yml", "Plain/../../Very.yml", "/etc/Very.yml", "C:/Very.yml", "Plain\\..\\Very.yml"] {
            let zip = ZipArchive.write([(path: path, data: rule)])
            #expect(throws: ZipArchive.Failure.unsafePath(path)) { try ZipArchive.read(zip) }
        }
    }

    @Test func refusesSymbolicLinks() throws {
        let folder = try folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let style = folder.appendingPathComponent("Linked", isDirectory: true)
        try FileManager.default.createDirectory(at: style, withIntermediateDirectories: true)
        try rule.write(to: style.appendingPathComponent("Very.yml"))
        try FileManager.default.createSymbolicLink(atPath: style.appendingPathComponent("Secret.yml").path, withDestinationPath: "/etc/hosts")
        #expect(throws: ValeStyleImport.Failure.link("Secret.yml")) { try ValeStyleImport.read(style) }
        // The same as a zip, made with zip -y, which stores the link.
        let zip = folder.appendingPathComponent("Linked.zip")
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/zip")
        process.arguments = ["-q", "-r", "-y", zip.path, "Linked"]
        process.currentDirectoryURL = folder
        try process.run()
        process.waitUntilExit()
        #expect(throws: ZipArchive.Failure.link("Linked/Secret.yml")) { try ValeStyleImport.read(zip) }
        // A link to a whole folder.
        let other = folder.appendingPathComponent("Other", isDirectory: true)
        try FileManager.default.createSymbolicLink(at: other, withDestinationURL: style)
        #expect(throws: ValeStyleImport.Failure.link("Other")) { try ValeStyleImport.read(other) }
    }

    @Test func refusesLargeAndDamagedArchives() throws {
        let big = ZipArchive.write([(path: "S/Very.yml", data: Data(count: 2000))])
        #expect(throws: ZipArchive.Failure.tooLarge) { try ZipArchive.read(big, limits: ZipArchive.Limits(fileSize: 1000)) }
        #expect(throws: ZipArchive.Failure.notZip) { try ZipArchive.read(Data("not a zip".utf8)) }
        var damaged = ZipArchive.write([(path: "S/Very.yml", data: rule)])
        damaged[40] ^= 0xFF
        #expect(throws: (any Error).self) { try ZipArchive.read(damaged) }
    }

    @Test func readsZipsMadeByOtherTools() throws {
        let folder = try folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let style = folder.appendingPathComponent("Plain", isDirectory: true)
        try FileManager.default.createDirectory(at: style, withIntermediateDirectories: true)
        try rule.write(to: style.appendingPathComponent("Very.yml"))
        try Data(String(repeating: "a long line of text\n", count: 200).utf8).write(to: style.appendingPathComponent("README.md"))
        let zip = folder.appendingPathComponent("Plain.zip")
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        process.arguments = ["-c", "-k", "--keepParent", style.path, zip.path]
        try process.run()
        process.waitUntilExit()
        let result = try ValeStyleImport.read(zip)
        #expect(result.styles.map(\.name) == ["Plain"])
        #expect(result.styles.first?.files["README.md"]?.count == 4000)
    }

    @Test func installsWithoutExecutableFiles() throws {
        let folder = try folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let style = ValeStyleImport.Style(name: "Plain", files: ["Very.yml": rule, "README.md": Data("x".utf8)], ruleCount: 1)
        try ValeStyleImport.install(style, in: folder)
        let installed = folder.appendingPathComponent("Plain/Very.yml")
        #expect(!FileManager.default.isExecutableFile(atPath: installed.path))
        // Again, in place of the old one.
        try ValeStyleImport.install(ValeStyleImport.Style(name: "Plain", files: ["Other.yml": rule], ruleCount: 1), in: folder)
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.appendingPathComponent("Plain").path) == ["Other.yml"])
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path) == ["Plain"])
    }

    @MainActor
    @Test func exportsAndImportsAgain() throws {
        let folder = try folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let defaults = try #require(UserDefaults(suiteName: "ValeStyleImportTests-\(UUID().uuidString)"))
        let source = folder.appendingPathComponent("Plain", isDirectory: true)
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        try rule.write(to: source.appendingPathComponent("Very.yml"))

        let first = ChecksLibrary(root: folder.appendingPathComponent("One"), defaults: defaults)
        #expect(try first.importStyles(from: source) == ["Plain"])
        let style = try #require(first.userStyles.first)
        first.setLevel(.error, of: try #require(style.rules.first))
        first.setLanguages(["nl"], of: style)
        let builtInRule = try #require(first.builtInStyle?.rules.first { $0.name == "PassiveVoice" })
        first.setEnabled(builtInRule, false)
        let archive = try first.exportArchive()
        let files = try ZipArchive.read(archive)
        #expect(files.keys.contains("Styles/Plain/Very.yml"))
        #expect(files.keys.contains("Styles/DiagramStudio/LongSentences.yml"))
        #expect(files.keys.contains("Checks.json"))
        let configuration = String(decoding: try #require(files[".vale.ini"]), as: UTF8.self)
        #expect(configuration.contains("StylesPath = Styles\n"))
        #expect(configuration.contains("DiagramStudio.PassiveVoice = NO"))

        let zip = folder.appendingPathComponent("Checks.zip")
        try archive.write(to: zip)
        let second = ChecksLibrary(root: folder.appendingPathComponent("Two"), defaults: defaults)
        #expect(try second.importStyles(from: zip) == ["Plain"])
        #expect(second.userStyles.map(\.name) == ["Plain"])
        #expect(second.settings == first.settings)
    }
}

@MainActor
struct ChecksMigrationTests {
    private func defaults(_ enabled: [String]) throws -> UserDefaults {
        let defaults = try #require(UserDefaults(suiteName: "ChecksMigrationTests-\(UUID().uuidString)"))
        defaults.set(enabled, forKey: CheckerSettings.key)
        return defaults
    }

    @Test func movesTheBuiltInCheckersToTheStyle() throws {
        let defaults = try defaults(["built-in:Long Sentences", "built-in:Passive Voice", "Mine/Spelling"])
        let settings = ChecksLibrary.migrate(ChecksSettings(), defaults: defaults)
        #expect(defaults.bool(forKey: ChecksLibrary.checkDocumentKey))
        #expect(defaults.bool(forKey: ChecksLibrary.migratedKey))
        #expect(settings.builtInStyleEnabled)
        #expect(Set(settings.rules.filter { $0.value.enabled == false }.keys) == [
            "DiagramStudio.EmDashes", "DiagramStudio.LangStreepje", "DiagramStudio.Abbreviations", "DiagramStudio.Afkortingen",
            "DiagramStudio.DifficultWords", "DiagramStudio.MoeilijkeWoorden",
        ])
        #expect(CheckerSettings.enabled(in: defaults) == ["Mine/Spelling"])
    }

    @Test func keepsOnlyScriptsOn() throws {
        let defaults = try defaults(["Vale"])
        let settings = ChecksLibrary.migrate(ChecksSettings(), defaults: defaults)
        #expect(defaults.bool(forKey: ChecksLibrary.checkDocumentKey))
        #expect(!settings.builtInStyleEnabled)
        #expect(settings.rules.isEmpty)
        #expect(CheckerSettings.enabled(in: defaults) == ["Vale"])
    }

    @Test func leavesNewUsersWithChecksOff() throws {
        let defaults = try defaults([])
        let settings = ChecksLibrary.migrate(ChecksSettings(), defaults: defaults)
        #expect(!defaults.bool(forKey: ChecksLibrary.checkDocumentKey))
        #expect(settings == ChecksSettings())
        #expect(defaults.bool(forKey: ChecksLibrary.migratedKey))
    }

    @Test func migratesOnce() throws {
        let folder = try ValeTestSupport.temporaryFolder("ChecksMigrationTests")
        defer { try? FileManager.default.removeItem(at: folder) }
        let defaults = try defaults(["built-in:Em Dashes"])
        let library = ChecksLibrary(root: folder, defaults: defaults)
        #expect(library.checkDocument)
        #expect(library.settings.isEnabled(try #require(library.builtInStyle)))
        #expect(FileManager.default.fileExists(atPath: folder.appendingPathComponent("Checks.json").path))
        // A later change of the old key is not migrated again.
        defaults.set(["built-in:Long Sentences"], forKey: CheckerSettings.key)
        let again = ChecksLibrary(root: folder, defaults: defaults)
        #expect(again.settings == library.settings)
    }

    @Test func makesANewScriptFromTheTemplate() throws {
        let folder = try ValeTestSupport.temporaryFolder("ChecksNewScript")
        defer { try? FileManager.default.removeItem(at: folder) }
        let template = try #require(BuiltInScripts.checkerTemplate)
        let first = try ChecksLibrary.copyTemplate(template, to: folder)
        let second = try ChecksLibrary.copyTemplate(template, to: folder)
        #expect(first.lastPathComponent == "New Checker.zsh")
        #expect(second.lastPathComponent == "New Checker 2.zsh")
        #expect(FileManager.default.isExecutableFile(atPath: second.path))
    }
}
