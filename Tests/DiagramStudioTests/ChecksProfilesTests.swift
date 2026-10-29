import Foundation
import Testing
import DiagramStudioCore
@testable import DiagramStudio

@MainActor
private func library(_ name: String) throws -> (ChecksLibrary, URL) {
    let folder = try ValeTestSupport.temporaryFolder(name)
    let defaults = try #require(UserDefaults(suiteName: "\(name)-\(UUID().uuidString)"))
    defaults.set(true, forKey: ChecksLibrary.migratedKey)
    return (ChecksLibrary(root: folder, defaults: defaults), folder)
}

struct ProfileResolutionTests {
    private let profiles = ChecksProfile.builtIn + [ChecksProfile(id: "my-checks", name: "My Checks", settings: ChecksSettings()),
                                                    ChecksProfile(id: "p-1", name: "Strict", settings: ChecksSettings())]
    private let folder = URL(fileURLWithPath: "/tmp/docs")
    private let project = URL(fileURLWithPath: "/tmp/.vale.ini")

    @Test func readsTheFrontMatter() {
        #expect(ChecksProfiles.frontMatterProfile(in: "---\ntitle: X\nchecks: Strict\n---\n\nText") == "Strict")
        #expect(ChecksProfiles.frontMatterProfile(in: "---\nchecks: \"Everything Off\"\n---\n") == "Everything Off")
        #expect(ChecksProfiles.frontMatterProfile(in: "+++\nchecks = 'strict' # mine\n+++\n") == "strict")
        #expect(ChecksProfiles.frontMatterProfile(in: "---\nchecksum: 3\n---\n") == nil)
        #expect(ChecksProfiles.frontMatterProfile(in: "Text\n\nchecks: Strict\n") == nil)
    }

    @Test func aProjectWinsOverTheFrontMatterAndTheDefault() {
        let markdown = "---\nchecks: Strict\n---\n"
        #expect(ChecksProfiles.resolve(folder: folder, markdown: markdown, profiles: profiles, defaultProfile: "my-checks", findProject: { _ in project }).resolution == .project(project))
        let named = ChecksProfiles.resolve(folder: folder, markdown: markdown, profiles: profiles, defaultProfile: "my-checks", findProject: { _ in nil })
        #expect(named.resolution.profile?.id == "p-1")
        #expect(named.resolution == .profile(profiles[3], fromFrontMatter: true))
        let plain = ChecksProfiles.resolve(folder: folder, markdown: "Text", profiles: profiles, defaultProfile: "my-checks", findProject: { _ in nil })
        #expect(plain.resolution == .profile(profiles[2], fromFrontMatter: false))
        // An untitled document has no folder, so no project.
        #expect(ChecksProfiles.resolve(folder: nil, markdown: markdown, profiles: profiles, defaultProfile: "my-checks", findProject: { _ in project }).resolution.profile?.id == "p-1")
    }

    @Test func namesAProfileByNameOrIdInAnyCase() {
        for name in ["strict", "STRICT", "p-1", "everything-off", "Everything off"] {
            let result = ChecksProfiles.resolve(folder: nil, markdown: "---\nchecks: \(name)\n---\n", profiles: profiles, defaultProfile: "my-checks")
            #expect(result.unknown == nil, "\(name)")
        }
    }

    @Test func anUnknownProfileFallsBackToTheDefault() {
        let result = ChecksProfiles.resolve(folder: nil, markdown: "---\nchecks: Missing\n---\n", profiles: profiles, defaultProfile: "my-checks")
        #expect(result.resolution == .profile(profiles[2], fromFrontMatter: false))
        #expect(result.unknown == "Missing")
    }
}

@MainActor
struct ChecksProfileLibraryTests {
    @Test func readsSettingsFromBeforeProfiles() throws {
        var settings = ChecksSettings()
        settings.builtInStyleEnabled = false
        let file = try JSONDecoder().decode(ChecksFile.self, from: settings.encoded())
        #expect(file.profiles.map(\.id) == [ChecksProfile.myChecksID])
        #expect(file.profiles.first?.settings == settings)
        #expect(ChecksFile.legacySettings(settings.encoded()) == settings)
        #expect(ChecksFile.legacySettings(ChecksFile().encoded()) == nil)
    }

    @Test func leavesOutUnsafeAndRepeatedProfiles() throws {
        let json = #"{"defaultProfile":"a","profiles":[{"id":"a","name":"A","settings":{}},{"id":"a","name":"Again","settings":{}},{"id":"../x","name":"X","settings":{}},{"id":"plain-language","name":"Mine","settings":{}},{"id":"b","name":" B","settings":{}}]}"#
        let file = try JSONDecoder().decode(ChecksFile.self, from: Data(json.utf8))
        #expect(file.profiles.map(\.id) == ["a"])
    }

    @Test func makesRenamesAndDeletesProfiles() throws {
        let (checks, folder) = try library("ChecksProfiles")
        defer { try? FileManager.default.removeItem(at: folder) }
        #expect(checks.profiles.map(\.id) == [ChecksProfile.plainLanguageID, ChecksProfile.everythingOffID, ChecksProfile.myChecksID])
        #expect(checks.defaultProfile.id == ChecksProfile.myChecksID)

        // A profile that comes with the app does not change.
        checks.editedProfileID = ChecksProfile.plainLanguageID
        #expect(!checks.canEdit)
        let builtInRule = try #require(checks.builtInStyle?.rules.first)
        checks.setEnabled(builtInRule, false)
        #expect(checks.settings.isEnabled(builtInRule))

        let copy = try checks.duplicate(checks.editedProfile)
        #expect(copy.name == "Plain Language Copy")
        #expect(checks.editedProfileID == copy.id && checks.canEdit)
        checks.setEnabled(builtInRule, false)
        #expect(!checks.settings.isEnabled(builtInRule))

        #expect(throws: ChecksLibrary.ProfileFailure.nameTaken("my checks")) { try checks.newProfile(named: "my checks") }
        #expect(throws: ChecksLibrary.ProfileFailure.invalidName) { try checks.newProfile(named: " Padded") }
        try checks.rename(copy, to: "Strict")
        checks.setDefault(try #require(checks.profile(copy.id)))

        // The file keeps it all.
        let defaults = try #require(UserDefaults(suiteName: "ChecksProfiles-again-\(UUID().uuidString)"))
        defaults.set(true, forKey: ChecksLibrary.migratedKey)
        let again = ChecksLibrary(root: folder, defaults: defaults)
        #expect(again.defaultProfile.name == "Strict")
        #expect(!again.defaultProfile.settings.isEnabled(builtInRule))

        checks.delete(try #require(checks.profile(copy.id)))
        #expect(checks.defaultProfile.id == ChecksProfile.myChecksID)
        #expect(checks.editedProfileID == ChecksProfile.myChecksID)
        checks.delete(try #require(checks.profile(ChecksProfile.plainLanguageID)))
        #expect(checks.profile(ChecksProfile.plainLanguageID) != nil)
    }

    @Test func writesAConfigurationPerProfile() throws {
        let (checks, folder) = try library("ChecksProfileConfigurations")
        defer { try? FileManager.default.removeItem(at: folder) }
        let off = try #require(checks.profile(ChecksProfile.everythingOffID))
        #expect(checks.configuration(for: .english, profile: off) == nil)
        let plain = try #require(checks.configuration(for: .english, profile: checks.profile(ChecksProfile.plainLanguageID)))
        #expect(plain.lastPathComponent == "vale-plain-language-en.ini")
        let mine = try #require(checks.configuration(for: .dutch))
        #expect(mine.lastPathComponent == "vale-my-checks-nl.ini")
    }

    @Test func profilesThatComeWithTheAppLeaveUserStylesOff() throws {
        let (checks, folder) = try library("ChecksProfileStyles")
        defer { try? FileManager.default.removeItem(at: folder) }
        try checks.newStyle(named: "Mine")
        var draft = ValeRuleDraft()
        draft.name = "Avoid"
        draft.words = ["utilize"]
        try checks.saveRule(draft, in: try #require(checks.userStyles.first))
        let mine = try #require(checks.userStyles.first)
        #expect(checks.settings.isEnabled(mine))
        let text = try String(contentsOf: try #require(checks.configuration(for: .english)), encoding: .utf8)
        #expect(text.contains("BasedOnStyles = DiagramStudio, Mine"))
        let plain = try String(contentsOf: try #require(checks.configuration(for: .english, profile: checks.profile(ChecksProfile.plainLanguageID))), encoding: .utf8)
        #expect(plain.contains("BasedOnStyles = DiagramStudio\n"))
    }

    @Test func exportsAndImportsProfiles() throws {
        let (first, folder) = try library("ChecksProfileExport")
        defer { try? FileManager.default.removeItem(at: folder) }
        let strict = try first.newProfile(named: "Strict")
        let rule = try #require(first.builtInStyle?.rules.first { $0.name == "PassiveVoice" })
        first.setEnabled(rule, false)
        first.setDefault(strict)
        try first.addToVocabulary("Diagram Studio", list: .accept)
        let archive = try first.exportArchive()
        let files = try ZipArchive.read(archive)
        #expect(files["Styles/config/vocabularies/DiagramStudio/accept.txt"].map { String(decoding: $0, as: UTF8.self) } == "Diagram Studio\n")
        let configuration = String(decoding: try #require(files[".vale.ini"]), as: UTF8.self)
        #expect(configuration.contains("Vocab = DiagramStudio\n"))
        #expect(configuration.contains("DiagramStudio.PassiveVoice = NO"))

        let zip = folder.appendingPathComponent("Checks.zip")
        try archive.write(to: zip)
        let (second, other) = try library("ChecksProfileImport")
        defer { try? FileManager.default.removeItem(at: other) }
        #expect(try second.importStyles(from: zip) == [])
        let imported = try #require(second.profiles.first { $0.name == "Strict" })
        #expect(!imported.settings.isEnabled(rule))
        // The user's default stays.
        #expect(second.defaultProfile.id == ChecksProfile.myChecksID)
    }
}

struct VocabularyTests {
    @Test func addsWordsAndMovesThemBetweenLists() throws {
        let folder = try ValeTestSupport.temporaryFolder("Vocabulary")
        defer { try? FileManager.default.removeItem(at: folder) }
        let vocabulary = ValeVocabulary(folder: ValeVocabulary.folder(stylesFolder: folder, name: "Mine"))
        try vocabulary.add("e.g.", to: .accept)
        try vocabulary.add("Diagram Studio", to: .accept)
        try vocabulary.add("Diagram Studio", to: .accept)
        #expect(vocabulary.entries(.accept) == ["e\\.g\\.", "Diagram Studio"])
        try "# Words we avoid\nutilise\n".write(to: vocabulary.folder.appendingPathComponent("reject.txt"), atomically: true, encoding: .utf8)
        try vocabulary.add("e.g.", to: .reject)
        #expect(vocabulary.entries(.accept) == ["Diagram Studio"])
        #expect(vocabulary.entries(.reject) == ["utilise", "e\\.g\\."])
        #expect(try String(contentsOf: vocabulary.folder.appendingPathComponent("reject.txt"), encoding: .utf8).hasPrefix("# Words we avoid\n"))
        #expect(throws: ValeVocabulary.Failure.invalidWord) { try vocabulary.add("two\nlines", to: .accept) }
        #expect(throws: ValeVocabulary.Failure.invalidWord) { try vocabulary.add("", to: .accept) }
    }

    @Test func findsAProjectVocabulary() throws {
        let folder = try ValeTestSupport.temporaryFolder("ProjectVocabulary")
        defer { try? FileManager.default.removeItem(at: folder) }
        let ini = folder.appendingPathComponent(".vale.ini")
        try "StylesPath = styles\nVocab = Base, Team\n\n[*.md]\nVocab = Other\n".write(to: ini, atomically: true, encoding: .utf8)
        let vocabulary = try #require(ValeVocabulary.project(configuration: ini))
        #expect(vocabulary.folder.path.hasSuffix("styles/config/vocabularies/Base"))
        #expect(vocabulary.isWritable)
        try "StylesPath = styles\n".write(to: ini, atomically: true, encoding: .utf8)
        #expect(ValeVocabulary.project(configuration: ini) == nil)
        try "StylesPath = styles\nVocab = ../x\n".write(to: ini, atomically: true, encoding: .utf8)
        #expect(ValeVocabulary.project(configuration: ini) == nil)
    }

    @Test func writesTheVocabularyIntoTheConfiguration() throws {
        let style = try #require(BuiltInVale.styleFolder.flatMap { ValeStyle.read($0, isBuiltIn: true) })
        let accept = try #require(ValeConfiguration.text(for: .english, styles: [style], settings: ChecksSettings(), stylesPaths: ["/s"],
                                                         vocabulary: .init(name: "DiagramStudio", rejects: false)))
        #expect(accept.contains("Vocab = DiagramStudio\n"))
        #expect(!accept.contains("Vale.Avoid"))
        #expect(accept.contains("BasedOnStyles = DiagramStudio\n"))
        let reject = try #require(ValeConfiguration.text(for: .english, styles: [style], settings: ChecksSettings(), stylesPaths: ["/s"],
                                                         vocabulary: .init(name: "DiagramStudio", rejects: true)))
        #expect(reject.contains("BasedOnStyles = Vale, DiagramStudio\n") || reject.contains("BasedOnStyles = DiagramStudio, Vale\n"))
        #expect(reject.contains("Vale.Spelling = NO"))
        let unsafe = try #require(ValeConfiguration.text(for: .english, styles: [style], settings: ChecksSettings(), stylesPaths: ["/s"],
                                                         vocabulary: .init(name: "a\nb", rejects: false)))
        #expect(!unsafe.contains("Vocab"))
    }
}

/// The app's vocabulary changes what Vale finds.
@MainActor
@Suite(.enabled(if: ValeTestSupport.program != nil, Comment(rawValue: ValeTestSupport.missing)))
struct VocabularyValeTests {
    private func findings(_ checks: ChecksLibrary, _ input: String) async throws -> [CheckerFinding] {
        let configuration = try #require(checks.configuration(for: .english))
        let invocation = ValeInvocation(program: try #require(ValeTestSupport.program), profile: try #require(BuiltInVale.profile), configuration: configuration,
                                        isProject: false, directory: configuration.deletingLastPathComponent(), environment: ["HOME": NSTemporaryDirectory()])
        let run = await CheckerSession.run(invocation.executable, arguments: invocation.arguments, input: input, environment: invocation.environment,
                                           directory: invocation.directory, timeout: .seconds(30))
        guard case .finished(let result) = run, case .findings(let findings) = ValeOutput.read(result.output, error: result.error) else {
            Issue.record("Vale failed: \(run)")
            return []
        }
        return findings
    }

    @Test func acceptedWordsHideOnlyRulesWithoutVocabFalse() async throws {
        let (checks, folder) = try library("VocabularyVale")
        defer { try? FileManager.default.removeItem(at: folder) }
        try checks.newStyle(named: "Mine")
        var draft = ValeRuleDraft()
        draft.kind = .substitution
        draft.name = "Plain"
        draft.pairs = [.init(from: "utilize", to: "use")]
        try checks.saveRule(draft, in: try #require(checks.userStyles.first))
        // A rule without `vocab: false`, as the form wrote them before.
        draft.name = "Older"
        draft.usesVocabulary = true
        try checks.saveRule(draft, in: try #require(checks.userStyles.first))
        let text = "We utilize the frobnicator.\n"
        #expect(try await findings(checks, text).contains { $0.rule == "Mine.Plain" })
        #expect(try await findings(checks, text).contains { $0.rule == "Mine.Older" })
        try checks.addToVocabulary("utilize", list: .accept)
        // Vale drops the finding of the older rule only.
        #expect(try await findings(checks, text).contains { $0.rule == "Mine.Plain" })
        #expect(try await !findings(checks, text).contains { $0.rule == "Mine.Older" })
        try checks.addToVocabulary("frobnicator", list: .reject)
        #expect(try await findings(checks, text).contains { $0.rule == "Vale.Avoid" && $0.match == "frobnicator" })
    }
}

struct FindingIgnoreTests {
    @Test func keepsIgnoredFindingsWithTheFile() throws {
        let folder = try ValeTestSupport.temporaryFolder("FindingIgnores")
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("Doc.md")
        try "# Title\n\nWe utilize it.\n".write(to: file, atomically: true, encoding: .utf8)
        #expect(FindingIgnoreStore.read(file).isEmpty)
        let finding = CheckerFinding(line: 3, column: 4, endLine: 3, endColumn: 10, severity: .warning, message: "m", rule: "Mine.Plain")
        let key = IgnoredFinding(rule: "Mine.Plain", finding: finding, text: "# Title\n\nWe utilize it.\n")
        #expect(key == IgnoredFinding(rule: "Mine.Plain", match: "utilize", context: "We utilize it."))
        try FindingIgnoreStore.write([key], to: file)
        #expect(FindingIgnoreStore.read(file) == [key])
        // The Markdown does not change.
        #expect(try String(contentsOf: file, encoding: .utf8) == "# Title\n\nWe utilize it.\n")
        try FindingIgnoreStore.write([], to: file)
        #expect(getxattr(file.path, FindingIgnoreStore.attribute, nil, 0, 0, 0) < 0)
        // Removing an attribute that is not there is fine.
        try FindingIgnoreStore.write([], to: file)
    }

    @Test func keepsAtMostTheLimit() throws {
        let folder = try ValeTestSupport.temporaryFolder("FindingIgnoreLimit")
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("Doc.md")
        try Data().write(to: file)
        let many = Set((0..<(FindingIgnoreStore.limit + 20)).map { IgnoredFinding(rule: "R", match: "w\($0)", context: "c") })
        try FindingIgnoreStore.write(many, to: file)
        #expect(FindingIgnoreStore.read(file).count == FindingIgnoreStore.limit)
    }

    @Test func usesValesMatchWhenItHasOne() {
        var finding = CheckerFinding(line: 1, column: 1, severity: .note, message: "m", rule: nil)
        finding.match = "Whole"
        #expect(IgnoredFinding(rule: "x", finding: finding, text: "Whole line\n").match == "Whole")
        finding.match = nil
        #expect(IgnoredFinding(rule: "x", finding: finding, text: "Whole line\n").match == "W")
        #expect(IgnoredFinding(rule: "x", finding: CheckerFinding(line: 9, column: 1, severity: .note, message: "m", rule: nil), text: "One\n").context == "")
    }
}

struct ValeOutputTests {
    @Test func readsFindingsWithFixes() throws {
        let json = #"""
        {"stdin.md":[
          {"Action":{"Name":"replace","Params":["use","apply"]},"Span":[4,10],"Check":"Mine.Plain","Message":"Use 'use'.","Severity":"warning","Match":"utilize","Line":3},
          {"Action":{"Name":"remove","Params":null},"Span":[1,4],"Check":"Mine.Very","Message":"Cut it.","Severity":"suggestion","Match":"very","Line":1},
          {"Action":{"Name":"","Params":null},"Span":[2,2],"Check":"Mine.Other","Message":"Hm.","Severity":"error","Match":"x","Line":1}
        ]}
        """#
        guard case .findings(let findings) = ValeOutput.read(Data(json.utf8)) else { Issue.record("not read"); return }
        #expect(findings.map(\.rule) == ["Mine.Very", "Mine.Other", "Mine.Plain"])
        #expect(findings.map(\.fixes) == [[""], [], ["use", "apply"]])
        #expect(findings.map(\.severity) == [.note, .error, .warning])
        #expect(findings[2].column == 4 && findings[2].endColumn == 10 && findings[2].match == "utilize")
    }

    @Test func readsAFailure() {
        let error = Data(#"{"Line":7,"Path":"/a/Styles/Mine/Bad.yml","Text":"Invalid pattern","Code":"E201","Span":6}"#.utf8)
        guard case .failure(let failure) = ValeOutput.read(Data(), error: error) else { Issue.record("not a failure"); return }
        #expect(failure.description == "Bad.yml, line 7: Invalid pattern")
        #expect(ValeOutput.read(Data("\n".utf8)) == .findings([]))
        #expect(ValeOutput.read(Data("1:1: not json".utf8)) == .unreadable)
        #expect(ValeOutput.read(Data(), error: Data("panic".utf8)) == .unreadable)
    }

    @Test func keepsTheCapitalsOfTheText() {
        #expect(FindingFix.replacement("use", for: "Utilize") == "Use")
        #expect(FindingFix.replacement("use", for: "utilize") == "use")
        #expect(FindingFix.replacement("use", for: "UTILIZE") == "use")
        #expect(FindingFix.replacement("", for: "Very") == "")
    }
}
