import Foundation

/// Decides whether a transcript needs a leading space, because it continues the
/// previous dictation at the same place.
public struct TranscriptJoiner: Sendable {

    /// A longer pause is treated as a new text.
    static let maximumPause = 30.0
    /// Languages that are written without spaces between sentences.
    private static let languagesWithoutSpaces: Set<String> = ["zh", "ja"]

    /// Characters that belong directly behind the previous word.
    private static let closingPunctuation: Set<Character> = [".", ",", ";", ":", "!", "?", "…", ")"]

    private struct Insertion {
        var app: Int32
        var time: Double
    }

    private var last: Insertion?

    public init() {}

    /// Returns the text to insert. `pressedAt` is when the dictation started, so
    /// a long dictation does not count as a pause.
    public func textToInsert(_ text: String, app: Int32?, language: String, pressedAt: Double) -> String {
        guard let last, last.app == app,
              pressedAt - last.time <= Self.maximumPause,
              !Self.languagesWithoutSpaces.contains(language),
              let first = text.first, !first.isWhitespace, !Self.closingPunctuation.contains(first)
        else { return text }
        return " " + text
    }

    /// Remembers that a dictation was inserted.
    public mutating func didInsert(into app: Int32?, at time: Double) {
        last = app.map { Insertion(app: $0, time: time) }
    }

    /// The user typed something, so the cursor may be anywhere: after a sent
    /// message, in another field, or behind a space.
    public mutating func userTyped() {
        last = nil
    }
}
