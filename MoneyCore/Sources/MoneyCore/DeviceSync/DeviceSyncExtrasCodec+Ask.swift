import Foundation

/// Ask's conversations, learned wordings and "How did I do?" rejections as extras, in one folder (`ask/`) that each
/// device's own switch, "Sync Ask conversations", turns on and off: off, the app reports the folder unknown
/// (`SyncExtras.unknownFolders`), so nothing of it is sent, taken or marked deleted there.
///
/// One key per thing that changes on its own, so two devices' changes never overwrite each other:
/// - `ask/conv/<conversation>`: its own fields (created, deleted, title, updated). A deleted conversation is a
///   tombstone (no title, no messages) under the same key, so its delete is the newer stamp there and beats every
///   older copy: wherever it wins, the conversation's messages are dropped. (Where two return stamps meet, a copy kept
///   beats the tombstone instead: `askConversationDeleted`, `DeviceSyncMerge.winner`.)
/// - `ask/msg/<conversation>/<message>`: one message. Two devices adding to one conversation keep both. A message that
///   changes in place (its friendly line, a re-answer from a tapped blank, the "How did I do?" row, the words asked) is
///   written again, so its key gets a new stamp and the newer edit wins. Order comes from each message's own time.
/// - `ask/wording/<words>`: the question learned for those words (`LearnedWordings.Entry`).
/// - `ask/rejected/<kind>/<words>`: when the person said those words aren't that question. One key per pair, so two
///   devices' rejections for the same words both survive.
///
/// Every value is canonical JSON, byte-exact both ways like the other folders. The app hands over every value it holds
/// and names the conversations that don't travel (`askKeptBack`): only those updated in the last 90 days, at most 100
/// of them, sync, and every tombstone, however old. A forgotten wording or a conversation's messages are stamped
/// deletions; ageing out never is.
///
/// Whenever `AskChatMessage` (or `AskFields`, `LearnedWordings.Entry`) gains a field, bump the sync format version
/// (`DeviceSyncBundle.currentVersion`): an older build would decode a message without the field, encode it differently, take that
/// for an edit and send it back without the field, stripping it on the newer device.
extension DeviceSyncExtrasCodec {
    public static let askPrefix = "ask/"
    public static let askConversationPrefix = "ask/conv/"
    public static let askMessagePrefix = "ask/msg/"
    public static let askWordingPrefix = "ask/wording/"
    public static let askRejectedPrefix = "ask/rejected/"

    /// Conversations updated within this many days sync; older ones stay on the device they're on.
    public static let askSyncDays = 90
    /// Of those, at most this many conversations not deleted sync, the most recently updated first. A deleted one (a
    /// tombstone, a few bytes) always goes, however old, and isn't counted: a delete reaches a device that syncs months
    /// later, and an old copy elsewhere never brings it back.
    public static let askSyncMost = 100

    /// A conversation's own fields, as its key holds them.
    struct AskFields: Codable, Equatable {
        var created: Date
        var deleted: Bool
        var title: String
        var updated: Date
    }

    // MARK: Encoding

    static func encodeAsk(_ a: AskConversations, into out: inout [String: Data]) {
        for c in a.all {
            let id = c.id.uuidString
            let fields = AskFields(created: c.created, deleted: c.deleted, title: c.deleted ? "" : c.title, updated: c.updated)
            out[askConversationPrefix + id] = json(fields)
            guard !c.deleted else { continue }
            for m in c.messages { out[askMessageKey(id, m.id)] = json(m) }
        }
        for (words, entry) in a.learned.entries where isWordingKey(words) {
            out[askWordingPrefix + words] = json(entry)
        }
        for (words, kinds) in a.learned.rejected where isWordingKey(words) {
            for (kind, at) in kinds where isKindID(kind) { out[askRejectedPrefix + kind + "/" + words] = json(at) }
        }
    }

    static func askMessageKey(_ conversation: String, _ message: UUID) -> String {
        askMessagePrefix + conversation + "/" + message.uuidString
    }

    // MARK: Decoding

    /// What the Ask keys hold. Unknown keys, wrongly typed values and broken JSON are left out, never guessed at. A
    /// tombstone keeps none of its conversation's messages. Messages whose conversation's own key isn't there (which
    /// sync never leaves) are kept as a conversation of their own rather than dropped.
    static func decodeAsk(_ extras: [String: Data]) -> AskConversations {
        var fields: [UUID: AskFields] = [:]
        var messages: [UUID: [AskChatMessage]] = [:]
        var learned = LearnedWordings()
        for (key, data) in extras where key.hasPrefix(askPrefix) {
            if let s = rest(key, after: askConversationPrefix) {
                if let id = askUUID(s), let f = value(AskFields.self, data) { fields[id] = f }
            } else if let s = rest(key, after: askMessagePrefix) {
                guard let slash = s.firstIndex(of: "/"), let cid = askUUID(String(s[..<slash])),
                      let mid = askUUID(String(s[s.index(after: slash)...])),
                      let m = value(AskChatMessage.self, data), m.id == mid else { continue }
                messages[cid, default: []].append(m)
            } else if let words = rest(key, after: askWordingPrefix) {
                if isWordingKey(words), let entry = value(LearnedWordings.Entry.self, data) { learned.entries[words] = entry }
            } else if let s = rest(key, after: askRejectedPrefix), let slash = s.firstIndex(of: "/") {
                let kind = String(s[..<slash]), words = String(s[s.index(after: slash)...])
                if isKindID(kind), isWordingKey(words), let at = value(Date.self, data) {
                    learned.rejected[words, default: [:]][kind] = at
                }
            }
        }
        var all: [AskConversation] = []
        for id in Set(fields.keys).union(messages.keys) {
            let ms = (messages[id] ?? []).sorted { $0.at != $1.at ? $0.at < $1.at : $0.id.uuidString < $1.id.uuidString }
            if let f = fields[id] {
                if f.deleted {
                    all.append(AskConversation(id: id, created: f.created, updated: f.updated, title: "", messages: [],
                                               deleted: true))
                } else {
                    // Two devices each added a message: whichever fields won, `updated` is the latest message's time.
                    let updated = max(f.updated, ms.last?.at ?? f.updated)
                    all.append(AskConversation(id: id, created: f.created, updated: updated, title: f.title, messages: ms))
                }
            } else if let first = ms.first, let last = ms.last {
                let titled = ms.first { $0.from == .person } ?? first
                all.append(AskConversation(id: id, created: first.at, updated: last.at,
                                           title: AskConversation.titled(titled.text), messages: ms))
            }
        }
        all.sort { $0.updated != $1.updated ? $0.updated > $1.updated : $0.id.uuidString < $1.id.uuidString }
        return AskConversations(all: all, learned: learned)
    }

    // MARK: What travels

    /// The keys of the conversations that don't travel from here as of `now`: those not deleted that were updated more
    /// than 90 days ago or are beyond the 100 most recently updated. Tombstones always travel. Sync leaves the kept-back
    /// keys out of what it observes, so they're neither sent nor marked deleted (the other device keeps its copy), while
    /// what the other device sends of them is still taken (`SyncExtras.keptBack`).
    public static func askKeptBack(_ a: AskConversations, now: Date) -> Set<String> {
        let since = now.addingTimeInterval(-Double(askSyncDays) * 86_400)
        let open = a.all.filter { !$0.deleted && $0.updated >= since }
            .sorted { $0.updated != $1.updated ? $0.updated > $1.updated : $0.id.uuidString < $1.id.uuidString }
        let travelling = Set(open.prefix(askSyncMost).map(\.id))
        var out = Set<String>()
        for c in a.all {
            let travels = c.deleted || travelling.contains(c.id)
            guard !travels else { continue }
            let id = c.id.uuidString
            out.insert(askConversationPrefix + id)
            if !c.deleted { for m in c.messages { out.insert(askMessageKey(id, m.id)) } }
        }
        return out
    }

    // MARK: Applying

    /// The Ask store after a merge settled `merged` (the extras it writes; only the Ask folder is read). `collected` is
    /// the Ask folder as this device's last read handed it over: a value changed here since (a reply that landed while
    /// the merge was worked out) is kept, as an apply cut short is settled (`DeviceSyncApply.settle`), and goes with the
    /// next bundle. Nil: the store as it is now counts as what was read.
    ///
    /// Wordings kept under a key sync can't carry (an older normalization's) stay as they are. A conversation here whose
    /// keys all went is kept as a tombstone, so a reply that arrives for it later is still dropped.
    public static func askApplied(_ merged: [String: Data], collected: [String: Data]?,
                                  to local: AskConversations) -> AskConversations {
        var current: [String: Data] = [:]
        encodeAsk(local, into: &current)
        let after = merged.filter { $0.key.hasPrefix(askPrefix) }
        let before = collected.map { $0.filter { $0.key.hasPrefix(askPrefix) } } ?? current
        var out = decodeAsk(DeviceSyncApply.settle(current, before: before, after: after))

        for (words, entry) in local.learned.entries where !isWordingKey(words) { out.learned.entries[words] = entry }
        for (words, kinds) in local.learned.rejected {
            for (kind, at) in kinds where !isWordingKey(words) || !isKindID(kind) { out.learned.rejected[words, default: [:]][kind] = at }
        }
        let kept = Set(out.all.map(\.id))
        for c in local.all where !kept.contains(c.id) {
            out.all.append(AskConversation(id: c.id, created: c.created, updated: c.updated, title: "", messages: [],
                                           deleted: true))
        }
        return out
    }

    /// Ask values put back from outside a merge (Undo first sync's copy, a restore's): added to what's here, never in
    /// place of it, so nothing said since is lost. Messages are the union, a delete is final, wordings merge
    /// (`AskConversations.merge`).
    public static func askPutBack(_ extras: [String: Data], to local: AskConversations) -> AskConversations {
        var out = local
        out.merge(decodeAsk(extras))
        return out
    }

    // MARK: Helpers

    /// Words as `LearnedWordings.key` stores them, so a lookup finds them. No key holds a "/" (it's punctuation).
    static func isWordingKey(_ words: String) -> Bool {
        !words.isEmpty && !words.contains("/") && LearnedWordings.key(words) == words
    }

    static func isKindID(_ kind: String) -> Bool { !kind.isEmpty && !kind.contains("/") }

    /// For a conversation's own key (`ask/conv/<id>`) and a value that reads: whether it's the conversation's
    /// tombstone. Nil for every other key, and for no value or one that doesn't read (`DeviceSyncMerge.winner`).
    static func askConversationDeleted(_ key: String, _ data: Data?) -> Bool? {
        guard let data, let id = rest(key, after: askConversationPrefix), askUUID(id) != nil,
              let fields = value(AskFields.self, data) else { return nil }
        return fields.deleted
    }

    private static func askUUID(_ s: String) -> UUID? {
        guard let id = UUID(uuidString: s), id.uuidString == s else { return nil }
        return id
    }
}
