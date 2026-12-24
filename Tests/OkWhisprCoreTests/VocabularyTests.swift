import Testing
@testable import OkWhisprCore

@Suite struct VocabularyTests {

    private func apply(_ pairs: [(String, String)], to text: String) -> String {
        Vocabulary(entries: pairs.map { .init(heard: $0.0, written: $0.1) }).apply(to: text)
    }

    @Test func defaultsKnowTheAppName() {
        let vocabulary = Vocabulary(entries: Vocabulary.defaultEntries)
        #expect(vocabulary.apply(to: "Diesen Text habe ich über okwhisper gesprochen.")
            == "Diesen Text habe ich über OkWhispr gesprochen.")
        #expect(vocabulary.apply(to: "Ok Whisper, Ok-Whisper und OKWHISPER.") == "OkWhispr, OkWhispr und OkWhispr.")
    }

    @Test func onlyWholeWordsAreReplaced() {
        #expect(apply([("rex", "Rex")], to: "rex, Trex und rexen, (rex)") == "Rex, Trex und rexen, (Rex)")
    }

    @Test func umlautsCountAsLetters() {
        #expect(apply([("bung", "X")], to: "Übung bung") == "Übung X")
        #expect(apply([("käse", "Käse")], to: "KÄSE und Käsekuchen") == "Käse und Käsekuchen")
    }

    @Test func longestEntryWins() {
        #expect(apply([("claude", "Claude"), ("claude code", "Claude Code")], to: "claude code und claude")
            == "Claude Code und Claude")
    }

    @Test func replacementsAreNotReplacedAgain() {
        #expect(apply([("a", "b"), ("b", "c")], to: "a b") == "b c")
    }

    @Test func specialCharactersAreLiteral() {
        #expect(apply([("c++", "C++"), ("price", "$1 \\0")], to: "c++ price") == "C++ $1 \\0")
    }

    @Test func emptyEntriesAreIgnored() {
        #expect(apply([("", "x"), (" - ", "x"), ("wort", " ")], to: "ein wort - hier") == "ein wort - hier")
        #expect(apply([], to: "text") == "text")
    }
}
