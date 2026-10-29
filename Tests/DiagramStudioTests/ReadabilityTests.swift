import Foundation
import Testing
@testable import DiagramStudio

/// The readability summary on samples whose figures were counted by hand.
struct ReadabilityTests {
    /// Three sentences in the prose, with front matter, a heading, a diagram
    /// fence, inline code and a link around them.
    ///
    /// | Sentence | Words | Syllables |
    /// |---|---|---|
    /// | The cat sat on the mat. | 6 | 6 |
    /// | The report was written by the team. | 7 | 1+2+1+2+1+1+1 = 9 |
    /// | We like simple words because they help readers. | 8 | 1+1+2+1+2+1+1+2 = 11 |
    ///
    /// 21 words, 3 sentences and 26 syllables: 7 words and 1.238 syllables
    /// per sentence and word. Flesch-Kincaid: 0.39 × 7 + 11.8 × 1.238 −
    /// 15.59 = 1.75. Flesch reading ease: 206.835 − 1.015 × 7 − 84.6 ×
    /// 1.238 = 94.99. One sentence is passive.
    static let english = """
    ---
    title: A sample
    checks: Strict
    ---

    # A heading that is not a sentence

    The cat sat on the mat `x = 1`. The report was written by [the team](https://example.com/team).

    ```mermaid
    graph TD
      A[This is not prose.] --> B
    ```

    We like simple words because they help readers.
    """

    @Test func countsAnEnglishSample() throws {
        let summary = try #require(Readability.summary(of: Self.english, language: "en"))
        #expect(summary.sentences == 3)
        #expect(summary.words == 21)
        #expect(summary.syllables == 26)
        #expect(summary.longestSentence == 8)
        #expect(summary.averageSentenceLength == 7)
        #expect(summary.distribution == [3, 0, 0, 0, 0])
        #expect(summary.passiveSentences == 1)
        guard case .english(let grade, let ease) = summary.level else { Issue.record("No English level"); return }
        #expect(abs(grade - 1.7495) < 0.001)
        #expect(abs(ease - 94.987) < 0.001)
        #expect(summary.levelText == "Grade 2 (very easy)")
    }

    /// | Sentence | Words | Syllables |
    /// |---|---|---|
    /// | De kat zit op de mat. | 6 | 6 |
    /// | Het rapport wordt door de commissie geschreven. | 7 | 1+2+1+1+1+3+3 = 12 |
    /// | Wij schrijven korte zinnen voor iedereen. | 6 | 1+2+2+2+1+3 = 11 |
    ///
    /// 19 words, 3 sentences and 29 syllables: 6.333 words per sentence and
    /// 1.526 syllables per word. Flesch-Douma: 206.835 − 0.93 × 6.333 − 77
    /// × 1.526 = 83.42, about A2. One sentence is passive.
    static let dutch = """
    - De kat zit op de mat.
    - Het rapport wordt door de commissie geschreven.

    > Wij schrijven korte zinnen voor iedereen.
    """

    @Test func countsADutchSample() throws {
        let summary = try #require(Readability.summary(of: Self.dutch, language: "nl"))
        #expect(summary.sentences == 3)
        #expect(summary.words == 19)
        #expect(summary.syllables == 29)
        #expect(summary.longestSentence == 7)
        #expect(summary.passiveSentences == 1)
        guard case .dutch(let douma) = summary.level else { Issue.record("No Dutch level"); return }
        #expect(abs(douma - 83.4187) < 0.001)
        #expect(summary.levelText == "About A2")
    }

    /// One long Dutch sentence of 30 words and 74 syllables (2, 1, 5, 5, 2,
    /// 1, 1, 3, 4, 3, 4, 1, 2, 1, 1, 3, 2, 1, 3, 5, 2, 1, 3, 1, 4, 2, 2, 4,
    /// 3, 2): Flesch-Douma 206.835 − 0.93 × 30 − 77 × 74 / 30 = −11.00,
    /// about C2, and the distribution's last bucket.
    @Test func placesALongDutchSentence() throws {
        let sentence = "Wanneer de gemeentelijke organisatie besluit om de bestaande regelgeving aangaande vergunningen te herzien, " +
            "dient zij voorafgaand daaraan de betrokken belanghebbenden tijdig en volledig te informeren over alle mogelijke gevolgen daarvan."
        let words = Readability.words(in: sentence)
        #expect(words.count == 30)
        #expect(words.map(Readability.dutchSyllables) == [2, 1, 5, 5, 2, 1, 1, 3, 4, 3, 4, 1, 2, 1, 1, 3, 2, 1, 3, 5, 2, 1, 3, 1, 4, 2, 2, 4, 3, 2])
        let summary = try #require(Readability.summary(of: sentence, language: "nl"))
        #expect(summary.syllables == 74)
        #expect(summary.distribution == [0, 0, 0, 0, 1])
        #expect(summary.longestSentence == 30)
        guard case .dutch(let douma) = summary.level else { Issue.record("No Dutch level"); return }
        #expect(abs(douma - -10.9983) < 0.001)
        #expect(summary.levelText == "About C2")
    }

    @Test func countsSyllables() {
        let english: [String: Int] = ["the": 1, "cat": 1, "report": 2, "written": 2, "simple": 2, "because": 2, "like": 1, "readers": 2,
                                      "team": 1, "they": 1, "table": 2, "make": 1, "makes": 1, "walked": 1, "wanted": 2, "boxes": 2,
                                      "yellow": 2, "readability": 5, "2024": 1]
        for (word, count) in english { #expect(Readability.englishSyllables(word) == count, "\(word)") }
        let dutch: [String: Int] = ["kat": 1, "rapport": 2, "commissie": 3, "geschreven": 3, "iedereen": 3, "wij": 1, "schrijven": 2,
                                    "ideeën": 3, "nieuw": 1, "eeuw": 1, "beïnvloeden": 4, "huis": 1]
        for (word, count) in dutch { #expect(Readability.dutchSyllables(word) == count, "\(word)") }
    }

    @Test func splitsSentences() {
        #expect(Readability.sentences(in: "One. Two! Three? Four") == ["One.", "Two!", "Three?", "Four"])
        #expect(Readability.sentences(in: "Use e.g. this one. And 3.5 is fine.") == ["Use e.g. this one.", "And 3.5 is fine."])
        #expect(Readability.sentences(in: "He said “stop.” Then he left.") == ["He said “stop.”", "Then he left."])
        #expect(Readability.words(in: "It’s well-known — isn’t it? (Yes.)") == ["It’s", "well-known", "isn’t", "it", "Yes"])
    }

    @Test func leavesOutWhatTheChecksLeaveOut() {
        let markdown = """
        +++
        title = "T"
        +++
        Text with `code here` and ![an image](a.png) and <https://example.com> and <b>bold</b>.

        <div>
        Not prose.
        </div>

        | Name | Value |
        |---|:---:|
        | Cell one | Cell two |

        [ref]: https://example.com
        ***
            indented line in a paragraph
        ~~~
        code
        ~~~
        """
        #expect(Readability.blocks(of: markdown) == ["Text with and and and bold .", "Name", "Value", "Cell one", "Cell two", "indented line in a paragraph"])
    }

    @Test func otherLanguagesGetCountsOnly() throws {
        let summary = try #require(Readability.summary(of: "Le chat dort. Il fait beau.", language: "fr"))
        #expect(summary.sentences == 2)
        #expect(summary.levelText == nil)
        #expect(summary.passiveSentences == nil)
        #expect(Readability.summary(of: "# Only a heading\n\n```\ncode\n```\n", language: "en") == nil)
    }

    @Test func readsThePassivePatternOfTheBuiltInRules() throws {
        let english = try #require(Readability.passivePattern(for: .english))
        func matches(_ pattern: NSRegularExpression, _ text: String) -> Bool {
            pattern.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil
        }
        #expect(matches(english, "The report was written by the team."))
        #expect(matches(english, "It is not checked."))
        #expect(!matches(english, "I am interested in it."))
        #expect(!matches(english, "We wrote the report."))
        let dutch = try #require(Readability.passivePattern(for: .dutch))
        #expect(matches(dutch, "Het rapport wordt door de commissie geschreven."))
        #expect(matches(dutch, "Het huis is gisteren gebouwd."))
        #expect(!matches(dutch, "Hij is gisteren gegaan."))
        #expect(Readability.passivePattern(for: .other) == nil)
    }

    @Test func labelsTheLevels() {
        #expect(Readability.easeLabel(95) == "very easy")
        #expect(Readability.easeLabel(65) == "plain")
        #expect(Readability.easeLabel(55) == "fairly difficult")
        #expect(Readability.easeLabel(10) == "very difficult")
        #expect(Readability.cefr(douma: 85) == "A2")
        #expect(Readability.cefr(douma: 70) == "B1")
        #expect(Readability.cefr(douma: 55) == "B2")
        #expect(Readability.cefr(douma: 40) == "C1")
        let summary = ReadabilitySummary(words: 180, sentences: 10, syllables: 270, longestSentence: 30, distribution: [0, 2, 3, 3, 2],
                                         passiveSentences: 2, level: .english(grade: 9.2, ease: 55))
        #expect(summary.levelText == "Grade 9 (fairly difficult)")
        #expect(summary.passiveShare == 0.2)
        #expect(ReadabilitySummary(words: 10, sentences: 1, syllables: 15, longestSentence: 10, distribution: [1, 0, 0, 0, 0],
                                   passiveSentences: 0, level: .dutch(douma: 60)).levelText == "About B2")
    }
}
