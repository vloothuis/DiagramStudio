import Foundation
import Testing
import DiagramStudioCore
@testable import DiagramStudio

/// One draft of each type, with a sample that it flags.
private enum Drafts {
    static func make(_ kind: ValeRuleDraft.Kind) -> (draft: ValeRuleDraft, sample: String) {
        var draft = ValeRuleDraft()
        draft.kind = kind
        draft.name = "Test\(kind.rawValue.capitalized)"
        draft.message = kind.defaultMessage
        switch kind {
        case .existence:
            draft.words = ["utilize", "e.g."]
            return (draft, "We utilize this, e.g. here.\n")
        case .substitution:
            draft.pairs = [.init(from: "utilize", to: "use")]
            return (draft, "Please utilize it.\n")
        case .occurrence:
            draft.phrase = "very"
            draft.maximum = 1
            draft.scope = .sentence
            return (draft, "It is very very good.\n")
        case .consistency:
            draft.pairs = [.init(from: "colour", to: "color")]
            return (draft, "The colour of the house and the color of the car.\n")
        case .capitalization:
            draft.capitals = .sentence
            return (draft, "# This Is A Heading In Title Case\n\nSome text.\n")
        case .metric:
            draft.formula = .sentenceLength
            draft.limit = 5
            return (draft, "This sentence has far more than five words in it, so it is long.\n")
        }
    }
}

struct ValeRuleDraftTests {
    @Test(arguments: ValeRuleDraft.Kind.allCases)
    func writesAndReadsEachType(_ kind: ValeRuleDraft.Kind) throws {
        var (draft, _) = Drafts.make(kind)
        draft.summary = "A rule for tests."
        draft.language = "nl"
        draft.link = "https://example.com/rule"
        draft.level = .error
        #expect(draft.problems.isEmpty)
        let yaml = draft.yaml
        #expect(yaml.contains("extends: \(kind.rawValue)\n"))
        #expect(yaml.contains("level: error\n"))
        #expect(yaml.contains("# Language: nl\n"))
        let read = try #require(ValeRuleDraft.read(yaml, name: draft.name))
        #expect(read == draft)
    }

    @Test func writesTheKeysOfEachType() {
        // Words get word boundaries next to letters only, so "e.g." matches.
        #expect(Drafts.make(.existence).draft.yaml.contains("nonword: true\nvocab: false\nignorecase: true\ntokens:\n  - \"\\\\butilize\\\\b\"\n  - \"\\\\be\\\\.g\\\\.\"\n"))
        #expect(Drafts.make(.substitution).draft.yaml.contains("action:\n  name: replace\nswap:\n  \"\\\\butilize\\\\b\": \"use\"\n"))
        #expect(Drafts.make(.occurrence).draft.yaml.contains("scope: sentence\nmax: 1\ntoken: \"very\"\n"))
        #expect(Drafts.make(.consistency).draft.yaml.contains("either:\n  \"\\\\bcolour\\\\b\": \"\\\\bcolor\\\\b\"\n"))
        var patterns = Drafts.make(.existence).draft
        patterns.usesPatterns = true
        #expect(!patterns.yaml.contains("nonword"))
        #expect(Drafts.make(.capitalization).draft.yaml.contains("match: $sentence\nscope: heading\n"))
        #expect(Drafts.make(.metric).draft.yaml.contains("formula: \"words / sentences\"\ncondition: \"> 5\"\n"))
        var title = Drafts.make(.capitalization).draft
        title.capitals = .title
        #expect(title.yaml.contains("match: $title\nstyle: AP\n"))
        var ease = Drafts.make(.metric).draft
        ease.formula = .fleschReadingEase
        ease.limit = 60
        #expect(ease.yaml.contains("condition: \"< 60\"\n"))
    }

    @Test func typedTextCannotAddKeys() throws {
        var (draft, _) = Drafts.make(.existence)
        draft.message = "Bad\"\nlevel: error\n# \\"
        draft.summary = "One\nTwo"
        draft.words = ["a\"b", "x\u{0007}y"]
        let yaml = draft.yaml
        let keys = yaml.split(separator: "\n").filter { !$0.hasPrefix("#") && !$0.hasPrefix(" ") }.map { $0.split(separator: ":")[0] }
        #expect(keys == ["extends", "message", "level", "nonword", "vocab", "ignorecase", "tokens"])
        #expect(yaml.contains("message: \"Bad\\\" level: error # \\\\\"\n"))
        #expect(yaml.contains("\\u0007"))
        #expect(yaml.hasPrefix("# One\n# Two\n#\n"))
    }

    /// Accepted words do not hide the findings of a new rule. Vale refuses
    /// the key for occurrence and metric rules, and a capitalisation rule
    /// uses accepted words as its exceptions.
    @Test func writesVocabFalse() throws {
        for kind in ValeRuleDraft.Kind.allCases {
            let yaml = Drafts.make(kind).draft.yaml
            #expect(yaml.contains("\nvocab: false\n") == [.existence, .substitution, .consistency].contains(kind), "\(kind)")
        }
        // A rule that the form wrote before has no key, and keeps Vale's
        // default when it is saved again.
        let before = """
            # Made with the rule form of Diagram Studio.
            extends: existence
            message: "x"
            level: warning
            nonword: true
            ignorecase: true
            tokens:
              - "\\\\butilize\\\\b"

            """
        let old = try #require(ValeRuleDraft.read(before, name: "Old"))
        #expect(old.usesVocabulary && old.words == ["utilize"])
        #expect(old.yaml == before)
        let new = try #require(ValeRuleDraft.read(Drafts.make(.existence).draft.yaml, name: "New"))
        #expect(!new.usesVocabulary)
        #expect(ValeRuleDraft.read(before + "vocab: maybe\n", name: "Odd") == nil)
    }

    @Test func checksTheFields() {
        var draft = ValeRuleDraft()
        #expect(draft.problems == [.name, .words])
        draft.name = "Bad name"
        draft.message = " "
        draft.link = "javascript:alert(1)"
        #expect(draft.problems == [.name, .message, .link, .words])
        draft.kind = .occurrence
        draft.maximum = 0
        #expect(draft.problems.contains(.phrase))
        #expect(draft.problems.contains(.maximum))
        draft.kind = .substitution
        draft.pairs = [.init(from: "a", to: " ")]
        #expect(draft.problems.contains(.pairs))
    }

    @Test func keepsPatternsAndRefusesUnknownKeys() throws {
        var draft = Drafts.make(.existence).draft
        draft.usesPatterns = true
        draft.words = ["colou?r", "\\bfoo\\b"]
        #expect(ValeRuleDraft.read(draft.yaml, name: draft.name) == draft)
        // Keys that the form does not know open in a text editor instead.
        #expect(ValeRuleDraft.read(draft.yaml + "nonword: true\n", name: draft.name) == nil)
        #expect(ValeRuleDraft.read("extends: existence\nmessage: |\n  block\ntokens:\n  - a\n", name: "X") == nil)
        #expect(ValeRuleDraft.read("extends: script\nmessage: x\n", name: "X") == nil)
        // With nonword, only the patterns that the form writes can be read.
        #expect(ValeRuleDraft.read("extends: existence\nmessage: x\nnonword: true\ntokens:\n  - \"a.*b\"\n", name: "X") == nil)
        let plain = try #require(ValeRuleDraft.read("extends: existence\nmessage: x\ntokens:\n  - \"utilize\"\n", name: "X"))
        #expect(plain.words == ["utilize"] && !plain.usesPatterns)
    }

    @Test func boundsWordsNextToLettersOnly() {
        #expect(ValeRuleDraft.boundedPattern("e.g.") == "\\be\\.g\\.")
        #expect(ValeRuleDraft.boundedPattern(".NET") == "\\.NET\\b")
        #expect(ValeRuleDraft.boundedPattern("C++") == "\\bC\\+\\+")
        for word in ["e.g.", ".NET", "C++", "word", "two words"] {
            #expect(ValeRuleDraft.unboundedPattern(ValeRuleDraft.boundedPattern(word)) == word)
        }
        #expect(ValeRuleDraft.unboundedPattern("\\bword") == nil)
    }

    @Test func splitsPairsAtTheFirstColon() {
        #expect(RuleEditor.pairs("utilize: use\nno colon\n a : b: c \n: x") == [.init(from: "utilize", to: "use"), .init(from: "a", to: "b: c")])
    }
}

/// The rules that the form writes, run with the pinned Vale as the sample
/// field runs them.
@Suite(.enabled(if: ValeTestSupport.program != nil, Comment(rawValue: ValeTestSupport.missing)))
struct RulePreviewTests {
    private func preview(_ draft: ValeRuleDraft, _ sample: String) async throws -> ValeRulePreview.Outcome {
        await ValeRulePreview.run(yaml: draft.yaml, ruleName: draft.name, sample: sample, program: try #require(ValeTestSupport.program),
                                  profile: try #require(BuiltInVale.profile), timeout: .seconds(30))
    }

    @Test(arguments: ValeRuleDraft.Kind.allCases)
    func valeAcceptsEachType(_ kind: ValeRuleDraft.Kind) async throws {
        let (draft, sample) = Drafts.make(kind)
        let outcome = try await preview(draft, sample)
        guard case .findings(let findings) = outcome else {
            Issue.record("Vale did not accept the \(kind) rule: \(outcome)\n\(draft.yaml)")
            return
        }
        #expect(!findings.isEmpty, "\(kind) found nothing in: \(sample)")
        #expect(findings.allSatisfy { $0.rule == "\(ValeRulePreview.styleName).\(draft.name)" })
    }

    @Test func showsTheFindingsOfTheSample() async throws {
        let (draft, sample) = Drafts.make(.existence)
        guard case .findings(let findings) = try await preview(draft, sample) else { Issue.record("no findings"); return }
        #expect(findings.map(\.match) == ["utilize", "e.g."])
        #expect(findings.map(\.message) == ["Avoid “utilize”.", "Avoid “e.g.”."])
        #expect(findings.allSatisfy { $0.severity == .warning })
    }

    @Test func givesTheReplacementAsAFix() async throws {
        let (draft, sample) = Drafts.make(.substitution)
        guard case .findings(let findings) = try await preview(draft, sample) else { Issue.record("no findings"); return }
        #expect(findings.count == 1)
        #expect(findings.first?.match == "utilize")
        #expect(findings.first?.fixes == ["use"])
        #expect(findings.first?.message == "Use 'use' instead of 'utilize'.")
    }

    @Test func reportsARuleThatValeRefuses() async throws {
        let outcome = await ValeRulePreview.run(yaml: "extends: existence\nmessage: \"x\"\nnonword: true\ntokens:\n  - \"(unclosed\"\n", ruleName: "Broken", sample: "Text (here).\n",
                                                program: try #require(ValeTestSupport.program), profile: try #require(BuiltInVale.profile), timeout: .seconds(30))
        guard case .invalid(let message) = outcome else {
            Issue.record("Vale accepted a broken rule: \(outcome)")
            return
        }
        #expect(!message.isEmpty)
    }

    @Test func needsAProgram() async {
        #expect(await ValeRulePreview.run(yaml: "", ruleName: "X", sample: "", program: nil) == .unavailable)
        #expect(await ValeRulePreview.run(yaml: "", ruleName: "../X", sample: "", program: URL(fileURLWithPath: "/usr/bin/true")) == .unavailable)
    }
}
