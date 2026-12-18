import Foundation
import MoneyCore
import Observation
#if os(iOS)
import UIKit
#endif

/// Ask's conversations and learned wordings on this device, in one protected file beside the store. Kept until the
/// person deletes them (a conversation's own delete, or Settings). Deletions are kept as tombstones (`deleted`, messages
/// emptied) so sync can carry them later. The demo's store is in memory only: nothing it says is kept.
@MainActor @Observable
final class AskChatStore {
    private(set) var data: AskConversations
    /// Bumps when every conversation goes at once (Delete all conversations, Delete everything): an open Ask starts over.
    private(set) var generation = 0
    /// Nil for the demo: nothing is written.
    private let file: URL?
    /// False until the file has been read, or found not to be there. An iPhone locked since this process started can't
    /// read it yet: it's read again once the iPhone unlocks, and nothing is saved over it until then.
    @ObservationIgnored private var loaded = false
    @ObservationIgnored private var unlockObserver: NSObjectProtocol?

    init(file: URL?) {
        self.file = file
        data = AskConversations(all: [], learned: LearnedWordings())
        loadIfNeeded()
        #if os(iOS)
        if !loaded {
            unlockObserver = NotificationCenter.default.addObserver(
                forName: UIApplication.protectedDataDidBecomeAvailableNotification, object: nil, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.loadIfNeeded() }
            }
        }
        #endif
    }

    /// Reads the file once it can be read. Anything said while it couldn't be is kept beside what it holds.
    private func loadIfNeeded() {
        guard !loaded else { return }
        guard let file else { loaded = true; return }
        let saved: Data
        do {
            saved = try Data(contentsOf: file)
        } catch {
            // No file yet is a fresh start. Any other failure (a locked iPhone) is tried again later.
            if Self.isNoSuchFile(error) { loaded = true; stopWaiting() }
            return
        }
        loaded = true
        stopWaiting()
        if var decoded = try? JSONDecoder().decode(AskConversations.self, from: saved) {
            decoded.merge(data)
            data = decoded
            if !data.all.isEmpty || !data.learned.entries.isEmpty { save() }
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

    private func stopWaiting() {
        if let unlockObserver { NotificationCenter.default.removeObserver(unlockObserver) }
        unlockObserver = nil
    }

    private static func isNoSuchFile(_ error: Error) -> Bool {
        let e = error as NSError
        if e.domain == NSCocoaErrorDomain, e.code == NSFileReadNoSuchFileError || e.code == NSFileNoSuchFileError { return true }
        if e.domain == NSPOSIXErrorDomain, e.code == Int(ENOENT) { return true }
        if let under = e.userInfo[NSUnderlyingErrorKey] as? Error { return isNoSuchFile(under) }
        return false
    }

    /// The real store's file. Never the old `ask-history.json` (OldChats).
    static var defaultFile: URL? { AppProfile.supportFile("ask-conversations.json") }

    /// The conversations not deleted, newest first.
    var conversations: [AskConversation] {
        data.all.filter { !$0.deleted }.sorted { $0.updated > $1.updated }
    }

    func conversation(_ id: UUID) -> AskConversation? { data.live(id) }

    var learned: LearnedWordings { data.learned }

    // The rules (who may start a conversation, what a delete leaves, when a pick teaches) are AskConversations' own,
    // tested in MoneyCore; the store reads, writes and saves.

    /// Adds a message to conversation `id`. Only the person's own words start one: an app reply that arrives after its
    /// conversation was deleted, or after everything was, is dropped.
    func append(_ m: AskChatMessage, to id: UUID) {
        loadIfNeeded()
        if data.append(m, to: id) { save() }
    }

    /// Changes a stored message in place (a friendly line arriving, a green word changed on an answer).
    func update(_ messageID: UUID, in id: UUID, _ change: (inout AskChatMessage) -> Void) {
        loadIfNeeded()
        if data.update(messageID, in: id, change) { save() }
    }

    /// A guess the person picked: these exact words (typos fixed) ask that question next time, while conversation `id`
    /// is still there. (In the demo, only while it runs.)
    func learn(_ normalized: String, kind: QuestionKind, in id: UUID, at: Date = Date()) {
        loadIfNeeded()
        guard data.live(id) != nil else { return }
        data.learn(normalized, kind: kind, in: id, at: at)
        save()
    }

    /// The person said these words are not this question ("How did I do?" answered No): never answered at once as it.
    func reject(_ normalized: String, kind: QuestionKind, in id: UUID, at: Date = Date()) {
        loadIfNeeded()
        guard data.live(id) != nil else { return }
        data.reject(normalized, kind: kind, in: id, at: at)
        save()
    }

    /// Leaves a tombstone: the id, the dates and `deleted`; nothing the person wrote.
    func delete(_ id: UUID, at: Date = Date()) {
        loadIfNeeded()
        data.delete(id, at: at)
        save()
    }

    func deleteAll(at: Date = Date()) {
        loadIfNeeded()
        data.deleteAll(at: at)
        save()
        removeAside()
        generation += 1
    }

    func forgetWordings() {
        loadIfNeeded()
        data.learned = LearnedWordings()
        save()
    }

    private func save() {
        guard loaded, let file, let encoded = try? JSONEncoder().encode(data) else { return }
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
        loaded = true
        stopWaiting()
        generation += 1
    }

    /// A conversations file this build couldn't read was moved aside: it still holds conversations, so Delete all
    /// conversations stays offered.
    var hasUnreadableCopy: Bool {
        guard let file else { return false }
        return FileManager.default.fileExists(atPath: Self.aside(file).path)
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
