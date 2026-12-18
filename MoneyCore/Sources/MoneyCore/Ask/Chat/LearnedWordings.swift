import Foundation

/// Wordings the person has confirmed by picking one of the chat's guesses.
/// An exact (normalized) wording maps to the kind of question it meant, so
/// next time the chat goes straight to it. Small, Codable, and mergeable
/// for sync.
public struct LearnedWordings: Codable, Sendable, Equatable {
    public struct Entry: Codable, Sendable, Equatable {
        public var kindID: String
        public var learned: Date
        public var uses: Int

        public init(kindID: String, learned: Date, uses: Int) {
            self.kindID = kindID
            self.learned = learned
            self.uses = uses
        }

        /// A file from before a field was added still reads: a missing `uses` is one.
        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            kindID = try c.decode(String.self, forKey: .kindID)
            learned = try c.decode(Date.self, forKey: .learned)
            uses = try c.decodeIfPresent(Int.self, forKey: .uses) ?? 1
        }
    }

    public var entries: [String: Entry]

    public init(entries: [String: Entry] = [:]) {
        self.entries = entries
    }

    /// A file from before a field was added still reads: no `entries` is none.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        entries = try c.decodeIfPresent([String: Entry].self, forKey: .entries) ?? [:]
    }

    /// Lowercased; punctuation removed except `$`, `'` and a `.` between
    /// digits; whitespace collapsed and trimmed. A curly apostrophe (iPhone's smart punctuation) is the straight one.
    public static func key(_ normalized: String) -> String {
        let chars = Array(normalized.lowercased().replacingOccurrences(of: "\u{2019}", with: "'")
            .replacingOccurrences(of: "\u{2018}", with: "'"))
        var out = ""
        for (i, c) in chars.enumerated() {
            if c.isLetter || c.isNumber || c == "$" || c == "'" {
                out.append(c)
            } else if c == ".", i > 0, i + 1 < chars.count,
                      chars[i - 1].isNumber, chars[i + 1].isNumber {
                out.append(c)
            } else if c.isWhitespace {
                out.append(" ")
            } else if !c.isPunctuation && !c.isSymbol {
                out.append(c)
            }
        }
        return out.split(whereSeparator: { $0 == " " }).joined(separator: " ")
    }

    /// The kind this wording was learned as; nil if unknown or the kind no
    /// longer exists (old data never crashes).
    public func kind(for normalized: String) -> QuestionKind? {
        guard let entry = entries[Self.key(normalized)] else { return nil }
        return QuestionKind.named(entry.kindID)
    }

    public mutating func learn(_ normalized: String, kind: QuestionKind, at: Date) {
        let k = Self.key(normalized)
        let uses = (entries[k]?.uses ?? 0) + 1
        entries[k] = Entry(kindID: kind.id, learned: at, uses: uses)
    }

    /// Per key, keep the greatest entry by (learned, uses, kindID), so the
    /// result is the same whichever device merges.
    public mutating func merge(_ other: LearnedWordings) {
        for (k, theirs) in other.entries {
            if let mine = entries[k], !Self.precedes(mine, theirs) { continue }
            entries[k] = theirs
        }
    }

    private static func precedes(_ a: Entry, _ b: Entry) -> Bool {
        if a.learned != b.learned { return a.learned < b.learned }
        if a.uses != b.uses { return a.uses < b.uses }
        return a.kindID < b.kindID
    }
}
