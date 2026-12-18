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
    /// An answer shown while the reader was unsure, with its "How did I do?" row not yet answered. Cleared by a tap.
    public var asksHowDidIDo: Bool
    /// The words that were answered, kept with the row so Yes and No are about them (not the nearest message above).
    public var askedWords: String?

    public init(id: UUID = UUID(), from: From, at: Date, text: String, line: String? = nil, turn: String,
                kindID: String? = nil, sentence: String? = nil, choices: [String] = [], asksHowDidIDo: Bool = false,
                askedWords: String? = nil) {
        self.id = id
        self.from = from
        self.at = at
        self.text = text
        self.line = line
        self.turn = turn
        self.kindID = kindID
        self.sentence = sentence
        self.choices = choices
        self.asksHowDidIDo = asksHowDidIDo
        self.askedWords = askedWords
    }

    /// A file from before a field was added still reads: what can sensibly be empty is.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        from = try c.decode(From.self, forKey: .from)
        at = try c.decode(Date.self, forKey: .at)
        text = try c.decode(String.self, forKey: .text)
        line = try c.decodeIfPresent(String.self, forKey: .line)
        turn = try c.decodeIfPresent(String.self, forKey: .turn) ?? (from == .person ? "person" : "reply")
        kindID = try c.decodeIfPresent(String.self, forKey: .kindID)
        sentence = try c.decodeIfPresent(String.self, forKey: .sentence)
        choices = try c.decodeIfPresent([String].self, forKey: .choices) ?? []
        asksHowDidIDo = try c.decodeIfPresent(Bool.self, forKey: .asksHowDidIDo) ?? false
        askedWords = try c.decodeIfPresent(String.self, forKey: .askedWords)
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

    /// A file from before a field was added still reads: no messages is none, and not deleted.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        created = try c.decode(Date.self, forKey: .created)
        updated = try c.decode(Date.self, forKey: .updated)
        title = try c.decodeIfPresent(String.self, forKey: .title) ?? ""
        messages = try c.decodeIfPresent([AskChatMessage].self, forKey: .messages) ?? []
        deleted = try c.decodeIfPresent(Bool.self, forKey: .deleted) ?? false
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

    /// A file from before a field was added still reads: nothing stored is none.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        all = try c.decodeIfPresent([AskConversation].self, forKey: .all) ?? []
        learned = try c.decodeIfPresent(LearnedWordings.self, forKey: .learned) ?? LearnedWordings()
    }

    // MARK: The store's rules

    /// The conversation `id`, unless it was deleted.
    public func live(_ id: UUID) -> AskConversation? {
        all.first { $0.id == id && !$0.deleted }
    }

    /// Adds a message to conversation `id`. Only the person's own words start a conversation (titled by them): an app
    /// reply that arrives after its conversation was deleted, or after everything was, is dropped. False when dropped.
    @discardableResult
    public mutating func append(_ m: AskChatMessage, to id: UUID) -> Bool {
        if let i = all.firstIndex(where: { $0.id == id }) {
            guard !all[i].deleted else { return false }
            // The "How did I do?" row is for the latest answer only: the next message ends every earlier one's, as a tap does.
            for j in all[i].messages.indices where all[i].messages[j].asksHowDidIDo { all[i].messages[j].asksHowDidIDo = false }
            all[i].messages.append(m)
            all[i].updated = max(all[i].updated, m.at)
        } else {
            guard m.from == .person else { return false }
            all.append(AskConversation(id: id, created: m.at, updated: m.at, title: AskConversation.titled(m.text),
                                       messages: [m], deleted: false))
        }
        return true
    }

    /// Changes a stored message in place (a friendly line arriving, a green word changed on an answer). False when the
    /// conversation is gone or deleted, or has no such message.
    @discardableResult
    public mutating func update(_ messageID: UUID, in id: UUID, _ change: (inout AskChatMessage) -> Void) -> Bool {
        guard let i = all.firstIndex(where: { $0.id == id && !$0.deleted }),
              let j = all[i].messages.firstIndex(where: { $0.id == messageID }) else { return false }
        change(&all[i].messages[j])
        return true
    }

    /// A guess the person picked: these exact words (typos fixed) ask that question next time. Only while conversation
    /// `id` is still there: a pick answered after a delete teaches nothing.
    public mutating func learn(_ normalized: String, kind: QuestionKind, in id: UUID, at: Date) {
        guard live(id) != nil else { return }
        learned.learn(normalized, kind: kind, at: at)
    }

    /// The person said these words are not this kind. Only while conversation `id` is still there, like `learn`.
    public mutating func reject(_ normalized: String, kind: QuestionKind, in id: UUID, at: Date) {
        guard live(id) != nil else { return }
        learned.reject(normalized, kind: kind, at: at)
    }

    /// Leaves a tombstone: the id, the dates and `deleted`; nothing the person wrote (not even the title).
    public mutating func delete(_ id: UUID, at: Date) {
        guard let i = all.firstIndex(where: { $0.id == id }) else { return }
        all[i].deleted = true
        all[i].messages = []
        all[i].title = ""
        all[i].updated = max(all[i].updated, at)
    }

    /// A tombstone for every conversation not already deleted (learned wordings are kept).
    public mutating func deleteAll(at: Date) {
        for c in all where !c.deleted { delete(c.id, at: at) }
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
