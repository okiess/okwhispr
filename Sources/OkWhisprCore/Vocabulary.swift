import Foundation

/// Corrects names that the speech model does not know.
public struct Vocabulary: Equatable, Sendable {

    public struct Entry: Codable, Equatable, Identifiable, Sendable {
        public var id: UUID
        /// What the model writes, e.g. "okwhisper".
        public var heard: String
        /// What should be written instead, e.g. "OkWhispr".
        public var written: String

        public init(id: UUID = UUID(), heard: String, written: String) {
            self.id = id
            self.heard = heard
            self.written = written
        }

        /// The words of `heard`. "ok whisper" also matches "Ok-Whisper".
        fileprivate var heardWords: [String] {
            heard.components(separatedBy: CharacterSet(charactersIn: "-").union(.whitespacesAndNewlines))
                .filter { !$0.isEmpty }
        }
    }

    public static let defaultEntries = [
        Entry(heard: "okwhisper", written: "OkWhispr"),
        Entry(heard: "ok whisper", written: "OkWhispr"),
    ]

    public var entries: [Entry]

    public init(entries: [Entry]) {
        self.entries = entries
    }

    /// Replaces whole words and ignores upper and lower case. All entries are
    /// applied in one pass, so a replacement is never replaced again. If several
    /// entries match at one place, the longest wins.
    public func apply(to text: String) -> String {
        let usable = entries
            .filter { !$0.heardWords.isEmpty && !$0.written.trimmingCharacters(in: .whitespaces).isEmpty }
            .sorted { $0.heard.count > $1.heard.count }
        guard !usable.isEmpty else { return text }

        let alternatives = usable.map { entry in
            "(" + entry.heardWords.map(NSRegularExpression.escapedPattern).joined(separator: "[\\s-]+") + ")"
        }
        let pattern = "(?<![\\p{L}\\p{N}])(?:" + alternatives.joined(separator: "|") + ")(?![\\p{L}\\p{N}])"
        guard let regex = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive) else { return text }

        var result = text
        let matches = regex.matches(in: text, range: NSRange(text.startIndex..., in: text))
        for match in matches.reversed() {
            guard let index = usable.indices.first(where: { match.range(at: $0 + 1).location != NSNotFound }),
                  let range = Range(match.range, in: result) else { continue }
            result.replaceSubrange(range, with: usable[index].written)
        }
        return result
    }
}
