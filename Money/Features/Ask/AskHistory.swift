import Foundation
import MoneyCore
import Observation

/// Ask's past chats, so the person can go back to one (Ask › History). Kept in one file on this device, readable only
/// while it's unlocked, and never synced, put in a backup (the app's own or the device's) or sent anywhere. The demo
/// keeps its chats in memory only. Off in Settings means nothing is saved and what was saved is deleted.
@MainActor @Observable
final class AskHistory {
    typealias Chat = SavedChat<AskMessage>
    typealias Archive = ChatArchive<AskMessage>

    static let enabledKey = "ask.history"

    /// Saving chats; on unless the person turned it off.
    var enabled: Bool {
        didSet {
            UserDefaults.standard.set(enabled, forKey: Self.enabledKey)
            if !enabled { removeAll() }
        }
    }

    private var archive = Archive()
    @ObservationIgnored private let file: URL?
    /// False while the saved file can't be opened (the app started in the background with the phone locked). Nothing
    /// is written then, so the saved chats aren't replaced by an empty list.
    @ObservationIgnored private var loaded = true

    init(persistent: Bool) {
        file = persistent ? Self.defaultFile : nil
        enabled = UserDefaults.standard.object(forKey: Self.enabledKey) as? Bool ?? true
        guard let file else { return }
        // Turned off (perhaps while in the demo): whatever was saved before goes.
        guard enabled else { try? FileManager.default.removeItem(at: file); return }
        load()
    }

    /// Reads the saved chats if they couldn't be read at launch. Ask calls this when it opens.
    func loadIfNeeded() {
        if !loaded { load() }
    }

    private func load() {
        guard let file else { return }
        if let saved = Archive.read(from: file) {
            archive = saved
            loaded = true
        } else {
            loaded = false
        }
    }

    static var defaultFile: URL? {
        try? FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
            .appendingPathComponent("ask-history.json")
    }

    /// Newest first.
    var chats: [Chat] { archive.chats }

    func chats(matching query: String) -> [Chat] {
        archive.matching(query) { $0.question + "\n" + $0.answer }
    }

    func save(_ chat: Chat) {
        guard enabled else { return }
        loadIfNeeded()
        guard loaded else { return }
        archive.save(chat)
        #if DEBUG
        // Every answer, chart and source must come back exactly as it was saved.
        if (try? archive.encoded()).flatMap(Archive.decoded) != archive { print("Ask history: a chat didn't read back the same") }
        #endif
        write()
    }

    func delete(_ id: UUID) {
        loadIfNeeded()
        guard loaded else { return }
        archive.remove(id)
        write()
    }

    func removeAll() {
        archive.removeAll()
        if let file { try? FileManager.default.removeItem(at: file) }
        loaded = true
    }

    private func write() {
        guard let file else { return }
        try? archive.write(to: file)
    }
}
