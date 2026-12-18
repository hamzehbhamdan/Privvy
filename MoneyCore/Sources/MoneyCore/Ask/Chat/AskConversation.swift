import Foundation

/// One message in a stored conversation. An app answer keeps its `kindID` and the question restated as a
/// `sentence`, so a reopened conversation can rebuild the answer above (see `Questions.above(from:)`).
public struct AskChatMessage: Codable, Sendable, Identifiable, Equatable {
    public enum From: String, Codable, Sendable { case person, app }

    public var id: UUID
    public var from: From
    public var at: Date
    public var text: String
    public var line: String?
    /// "answer", "guesses", "askBack", "confirm", "cantAnswer", "notMatched", "reply" or "person".
    public var turn: String
    public var kindID: String?
    public var sentence: String?
    public var choices: [String]

    public init(id: UUID = UUID(), from: From, at: Date, text: String, line: String? = nil, turn: String,
                kindID: String? = nil, sentence: String? = nil, choices: [String] = []) {
        self.id = id
        self.from = from
        self.at = at
        self.text = text
        self.line = line
        self.turn = turn
        self.kindID = kindID
        self.sentence = sentence
        self.choices = choices
    }
}

/// A conversation. A deleted one stays as a tombstone (`deleted`, no messages, no title) so the delete reaches other
/// devices.
public struct AskConversation: Codable, Sendable, Identifiable, Equatable {
    public var id: UUID
    public var created: Date
    public var updated: Date
    public var title: String
    public var messages: [AskChatMessage]
    public var deleted: Bool

    public init(id: UUID = UUID(), created: Date, updated: Date, title: String,
                messages: [AskChatMessage] = [], deleted: Bool = false) {
        self.id = id
        self.created = created
        self.updated = updated
        self.title = title
        self.messages = messages
        self.deleted = deleted
    }

    /// The first question as a title: at most 60 characters, cut at a word.
    public static func titled(_ firstWords: String) -> String {
        let s = firstWords.trimmingCharacters(in: .whitespacesAndNewlines)
        guard s.count > 60 else { return s }
        let head = Array(s.prefix(60))
        if let space = head.lastIndex(of: " "), space > 0 {
            let cut = String(head[..<space]).trimmingCharacters(in: .whitespaces)
            if !cut.isEmpty { return cut + "…" }
        }
        return String(s.prefix(59)) + "…"
    }

    /// Merge two copies of the same conversation: the winner by (deleted, updated, title), a max over a total order,
    /// supplies the own fields and `updated`, so merging is commutative and associative. Messages are the union by
    /// id; none, and no title, when the winner is deleted.
    fileprivate static func merged(_ a: AskConversation, _ b: AskConversation) -> AskConversation {
        var out = beats(b, a) ? b : a
        out.created = min(a.created, b.created)
        if out.deleted {
            out.messages = []
            out.title = ""
            return out
        }
        var byID: [UUID: AskChatMessage] = [:]
        for m in a.messages + b.messages {
            if let have = byID[m.id], !precedes(have, m) { continue }
            byID[m.id] = m
        }
        out.messages = byID.values.sorted {
            $0.at != $1.at ? $0.at < $1.at : $0.id.uuidString < $1.id.uuidString
        }
        return out
    }

    private static func precedes(_ x: AskChatMessage, _ y: AskChatMessage) -> Bool {
        if x.at != y.at { return x.at < y.at }
        if x.text != y.text { return x.text < y.text }
        let kx = [x.line ?? "", x.sentence ?? "", x.kindID ?? "", x.turn, x.choices.joined(separator: "\u{1F}")]
        let ky = [y.line ?? "", y.sentence ?? "", y.kindID ?? "", y.turn, y.choices.joined(separator: "\u{1F}")]
        for (p, q) in zip(kx, ky) where p != q { return p < q }
        return false
    }

    /// Greatest by (deleted, updated, title).
    private static func beats(_ x: AskConversation, _ y: AskConversation) -> Bool {
        if x.deleted != y.deleted { return x.deleted }
        if x.updated != y.updated { return x.updated > y.updated }
        return x.title > y.title
    }
}

/// Everything stored for Ask chat: the conversations and the wordings the person has confirmed.
public struct AskConversations: Codable, Sendable, Equatable {
    public var all: [AskConversation]
    public var learned: LearnedWordings

    public init(all: [AskConversation] = [], learned: LearnedWordings = LearnedWordings()) {
        self.all = all
        self.learned = learned
    }

    /// Per conversation id: messages are the union, the other fields come from the winning copy, and a delete is
    /// final. Newest `updated` first afterwards. The same result whichever device merges.
    public mutating func merge(_ other: AskConversations) {
        var byID: [UUID: AskConversation] = [:]
        for c in all + other.all {
            byID[c.id] = byID[c.id].map { AskConversation.merged($0, c) } ?? c
        }
        all = byID.values.sorted {
            $0.updated != $1.updated ? $0.updated > $1.updated : $0.id.uuidString < $1.id.uuidString
        }
        learned.merge(other.learned)
    }
}

extension Questions {
    /// The answer above, rebuilt from a stored app message: its sentence read again for its kind. Nil when the kind
    /// is unknown or there's no sentence.
    public func above(from m: AskChatMessage) async -> ChatAbove? {
        guard let id = m.kindID, let kind = QuestionKind.named(id), let sentence = m.sentence else { return nil }
        let reading = await read(sentence.lowercased(), for: kind, fill: nil)
        return ChatAbove(kind: kind, reading: reading)
    }
}
