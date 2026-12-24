import Testing
@testable import OkWhisprCore

@Suite struct TranscriptJoinerTests {

    /// A joiner that inserted a dictation into app 1 at time 100.
    private var joiner: TranscriptJoiner {
        var joiner = TranscriptJoiner()
        joiner.didInsert(into: 1, at: 100)
        return joiner
    }

    @Test func firstDictationIsUnchanged() {
        #expect(TranscriptJoiner().textToInsert("Hallo.", app: 1, language: "de", pressedAt: 0) == "Hallo.")
    }

    @Test func directContinuationGetsASpace() {
        #expect(joiner.textToInsert("Hallo.", app: 1, language: "de", pressedAt: 101) == " Hallo.")
        #expect(joiner.textToInsert("Hallo.", app: 1, language: "de", pressedAt: 130) == " Hallo.")
    }

    @Test func longPauseOrOtherAppIsANewText() {
        #expect(joiner.textToInsert("Hallo.", app: 1, language: "de", pressedAt: 130.1) == "Hallo.")
        #expect(joiner.textToInsert("Hallo.", app: 2, language: "de", pressedAt: 101) == "Hallo.")
        #expect(joiner.textToInsert("Hallo.", app: nil, language: "de", pressedAt: 101) == "Hallo.")
    }

    @Test func typingInBetweenResets() {
        var joiner = joiner
        joiner.userTyped()
        #expect(joiner.textToInsert("Hallo.", app: 1, language: "de", pressedAt: 101) == "Hallo.")
    }

    @Test(arguments: ["zh", "ja"])
    func languagesWithoutSpaces(language: String) {
        #expect(joiner.textToInsert("你好", app: 1, language: language, pressedAt: 101) == "你好")
    }

    @Test func openingPunctuationGetsASpace() {
        #expect(joiner.textToInsert("¿Cómo?", app: 1, language: "es", pressedAt: 101) == " ¿Cómo?")
        #expect(joiner.textToInsert("„Ja“", app: 1, language: "de", pressedAt: 101) == " „Ja“")
    }

    @Test func closingPunctuationAndWhitespaceStayAttached() {
        #expect(joiner.textToInsert(", und", app: 1, language: "de", pressedAt: 101) == ", und")
        #expect(joiner.textToInsert(" und", app: 1, language: "de", pressedAt: 101) == " und")
        #expect(joiner.textToInsert("", app: 1, language: "de", pressedAt: 101) == "")
    }
}
