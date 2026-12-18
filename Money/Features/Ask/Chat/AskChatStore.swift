import Foundation
import MoneyCore
import Observation

/// Ask's conversations and learned wordings on this device, in one protected file beside the store. Kept until the
/// person deletes them (a conversation's own delete, or Settings). Deletions are kept as tombstones (`deleted`, messages
/// emptied) so sync can carry them later. The demo's store is in memory only: nothing it says is kept.
@MainActor @Observable
final class AskChatStore {
    private(set) var data: AskConversations
    /// Nil for the demo: nothing is written.
    private let file: URL?

    init(file: URL?) {
        self.file = file
        data = AskConversations(all: [], learned: LearnedWordings())
        guard let file, let saved = try? Data(contentsOf: file) else { return }
        if let decoded = try? JSONDecoder().decode(AskConversations.self, from: saved) {
            data = decoded
        } else {
            // A file this build can't read (a newer one's, or damaged) is moved aside, not written over: one copy,
            // the latest, which the deletes below remove too.
            let aside = Self.aside(file)
            if FileManager.default.fileExists(atPath: aside.path) {
                _ = try? FileManager.default.replaceItemAt(aside, withItemAt: file)
            } else {
                try? FileManager.default.moveItem(at: file, to: aside)
            }
        }
    }

    /// The real store's file. Never the old `ask-history.json` (OldChats).
    static var defaultFile: URL? { AppProfile.supportFile("ask-conversations.json") }

    /// The conversations not deleted, newest first.
    var conversations: [AskConversation] {
        data.all.filter { !$0.deleted }.sorted { $0.updated > $1.updated }
    }

    func conversation(_ id: UUID) -> AskConversation? {
        data.all.first { $0.id == id && !$0.deleted }
    }

    var learned: LearnedWordings { data.learned }

    /// Adds a message to conversation `id`. Only the person's own words start a conversation (titled by them): an
    /// app reply that arrives after its conversation was deleted, or after everything was, is dropped.
    func append(_ m: AskChatMessage, to id: UUID) {
        if let i = data.all.firstIndex(where: { $0.id == id }) {
            guard !data.all[i].deleted else { return }
            data.all[i].messages.append(m)
            data.all[i].updated = max(data.all[i].updated, m.at)
        } else {
            guard m.from == .person else { return }
            data.all.append(AskConversation(id: id, created: m.at, updated: m.at, title: AskConversation.titled(m.text),
                                            messages: [m], deleted: false))
        }
        save()
    }

    /// Changes a stored message in place (a friendly line arriving, a green word changed on an answer).
    func update(_ messageID: UUID, in id: UUID, _ change: (inout AskChatMessage) -> Void) {
        guard let i = data.all.firstIndex(where: { $0.id == id && !$0.deleted }),
              let j = data.all[i].messages.firstIndex(where: { $0.id == messageID }) else { return }
        change(&data.all[i].messages[j])
        save()
    }

    /// A guess the person picked: these exact words (typos fixed) ask that question next time. (In the demo, only
    /// while it runs.)
    /// Only while conversation `id` is still there: a pick answered after a delete teaches nothing.
    func learn(_ normalized: String, kind: QuestionKind, in id: UUID, at: Date = Date()) {
        guard conversation(id) != nil else { return }
        data.learned.learn(normalized, kind: kind, at: at)
        save()
    }

    /// Leaves a tombstone (see `tombstone`).
    func delete(_ id: UUID, at: Date = Date()) {
        guard let i = data.all.firstIndex(where: { $0.id == id }) else { return }
        tombstone(i, at: at)
        save()
    }

    func deleteAll(at: Date = Date()) {
        for i in data.all.indices where !data.all[i].deleted { tombstone(i, at: at) }
        save()
        removeAside()
    }

    /// The id, the dates and `deleted`; nothing the person wrote (not even the title).
    private func tombstone(_ i: Int, at: Date) {
        data.all[i].deleted = true
        data.all[i].messages = []
        data.all[i].title = ""
        data.all[i].updated = max(data.all[i].updated, at)
    }

    func forgetWordings() {
        data.learned = LearnedWordings()
        save()
    }

    private func save() {
        guard let file, let encoded = try? JSONEncoder().encode(data) else { return }
        try? encoded.write(to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }
}

extension AskChatStore {
    /// Whether conversation `id` was deleted (from the list, or Settings), so nothing more is added to it.
    func isDeleted(_ id: UUID) -> Bool {
        data.all.contains { $0.id == id && $0.deleted }
    }

    /// Delete everything: the file goes, with every conversation and learned wording in it.
    func wipe() {
        data = AskConversations(all: [], learned: LearnedWordings())
        if let file { try? FileManager.default.removeItem(at: file) }
        removeAside()
    }

    /// Where an unreadable conversations file is moved.
    private static func aside(_ file: URL) -> URL {
        file.deletingPathExtension().appendingPathExtension("unreadable.json")
    }

    /// An unreadable copy holds conversations too: deleting them deletes it.
    private func removeAside() {
        if let file { try? FileManager.default.removeItem(at: Self.aside(file)) }
    }
}

/// What Settings says about what Ask keeps.
enum AskConversationsNote {
    static var text: String {
        "Ask keeps your conversations on this \(Device.model) until you delete them. When you pick one of its guesses, it remembers those words for next time. Nothing leaves this \(Device.model)."
    }
}
