import Foundation
import MoneyCore
import Observation
#if os(iOS)
import UIKit
#endif

/// Ask's conversations and learned wordings on this device, in one protected file beside the store. Kept until the
/// person deletes them (a conversation's own delete, or Settings). Deletions are kept as tombstones (`deleted`, messages
/// emptied) so sync carries them. The demo's store is in memory only: nothing it says is kept.
///
/// With device sync on and this device's "Sync Ask conversations" switch on (`syncIsOn`), sync reads and writes it
/// (`syncRead`, `applySynced`): conversations from the last 90 days, at most 100, the learned wordings and the
/// rejections, in sync's encrypted bundles and nowhere else.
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
    /// Told after a change made here is saved (never after sync's own writes), so sync sends it.
    @ObservationIgnored var onChange: (() -> Void)?
    /// The Ask values sync's last read handed over (`syncRead`): its write keeps what changed here since.
    @ObservationIgnored private var syncCollected: [String: Data]?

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
            if !data.all.isEmpty || !data.learned.isEmpty { save() }
        } else {
            // A file this build can't read (a newer one's, or damaged) is moved aside, not written over: one copy,
            // the latest, which the deletes below remove too.
            let aside = Self.aside(file)
            if FileManager.default.fileExists(atPath: aside.path) {
                _ = try? FileManager.default.replaceItemAt(aside, withItemAt: file)
            } else {
                try? FileManager.default.moveItem(at: file, to: aside)
            }
            // What sync held of it isn't here: unknown to sync until it lets go (`syncRead`).
            AppProfile.defaults.removeObject(forKey: Self.syncLetGoKey)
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
        if data.append(m, to: id) { saveChange() }
    }

    /// Changes a stored message in place (a friendly line arriving, a green word changed on an answer).
    func update(_ messageID: UUID, in id: UUID, _ change: (inout AskChatMessage) -> Void) {
        loadIfNeeded()
        if data.update(messageID, in: id, change) { saveChange() }
    }

    /// A guess the person picked: these exact words (typos fixed) ask that question next time, while conversation `id`
    /// is still there. (In the demo, only while it runs.)
    func learn(_ normalized: String, kind: QuestionKind, in id: UUID, at: Date = Date()) {
        loadIfNeeded()
        guard data.live(id) != nil else { return }
        data.learn(normalized, kind: kind, in: id, at: at)
        saveChange()
    }

    /// The person said these words are not this question ("How did I do?" answered No): never answered at once as it.
    func reject(_ normalized: String, kind: QuestionKind, in id: UUID, at: Date = Date()) {
        loadIfNeeded()
        guard data.live(id) != nil else { return }
        data.reject(normalized, kind: kind, in: id, at: at)
        saveChange()
    }

    /// Leaves a tombstone: the id, the dates and `deleted`; nothing the person wrote.
    func delete(_ id: UUID, at: Date = Date()) {
        loadIfNeeded()
        data.delete(id, at: at)
        saveChange()
    }

    /// A tombstone for every conversation: with sync on, they go from the other device too.
    func deleteAll(at: Date = Date()) {
        loadIfNeeded()
        data.deleteAll(at: at)
        saveChange()
        removeAside()
        generation += 1
    }

    /// Every learned wording and rejection goes: with sync on, each is a deletion on the other device too.
    func forgetWordings() {
        loadIfNeeded()
        data.learned = LearnedWordings()
        saveChange()
    }

    private func save() {
        guard loaded, let file, let encoded = try? JSONEncoder().encode(data) else { return }
        try? encoded.write(to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    /// A change made here: saved, and sync told.
    private func saveChange() {
        save()
        if loaded, file != nil { onChange?() }
    }
}

extension AskChatStore {
    /// Whether conversation `id` was deleted (from the list, or Settings), so nothing more is added to it.
    func isDeleted(_ id: UUID) -> Bool {
        data.all.contains { $0.id == id && $0.deleted }
    }

    /// Delete everything: the file goes, with every conversation and learned wording in it. Like the other values sync
    /// carries outside the store, nothing is marked deleted for the other device: Delete everything turns sync off
    /// first, and the other device keeps its copies.
    func wipe() {
        data = AskConversations(all: [], learned: LearnedWordings())
        if let file { try? FileManager.default.removeItem(at: file) }
        removeAside()
        loaded = true
        stopWaiting()
        syncCollected = nil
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
        AppProfile.defaults.removeObject(forKey: Self.syncLetGoKey)
    }
}

// MARK: - Sync

extension AskChatStore {
    /// This device's "Sync Ask conversations" switch (Settings › Sync). On unless turned off. Each device's own: it never
    /// syncs.
    nonisolated static let syncKey = "ask.syncConversations"
    /// Set when the switch is turned off, until sync lets go of that time (`AskSyncSwitch.offPending`).
    nonisolated static let syncOffPendingKey = "ask.syncOffPending"
    /// Set once sync let go of what it held from a conversations file that was set aside (`letSyncGoOfAside`).
    static let syncLetGoKey = "ask.syncLetGoOfAside"

    /// The switch as the person set it.
    nonisolated static var syncIsOn: Bool { syncSwitch.on }

    /// The switch as sync reads it: off, or turned off since sync last let go of that, Ask is unknown to sync.
    nonisolated static var syncSwitch: AskSyncSwitch {
        let d = AppProfile.defaults
        return AskSyncSwitch(on: d.object(forKey: syncKey) as? Bool ?? true, offPending: d.bool(forKey: syncOffPendingKey))
    }

    /// What Delete all conversations and Forget learned wordings reach now, with device sync on or off (`syncOn`) and
    /// its state as it stands (`AskSyncSwitch.carriesDeletes`).
    static func deletesReach(syncOn: Bool, state: DeviceSyncState?) -> AskConversationsNote.Reach {
        let s = syncSwitch
        guard syncOn, s.on else { return .thisDevice }
        return s.carriesDeletes(after: state) ? .bothDevices : .thisDeviceForNow
    }

    /// The switch's setter (Settings › Sync on both devices). Turning it off is remembered before the switch changes, so
    /// sync never reads Ask in between.
    nonisolated static func setSync(_ on: Bool) {
        var s = syncSwitch
        s.set(on)
        store(s)
    }

    /// After a sync look's state was saved: ends a time the switch was off once sync holds nothing of Ask from before it
    /// (`AskSyncSwitch.letGo`). True if it ended now.
    nonisolated static func letSyncGoOfOffTime(after saved: DeviceSyncState) -> Bool {
        var s = syncSwitch
        guard s.letGo(after: saved) else { return false }
        store(s)
        return true
    }

    private nonisolated static func store(_ s: AskSyncSwitch) {
        let d = AppProfile.defaults
        if s.offPending { d.set(true, forKey: syncOffPendingKey) } else { d.removeObject(forKey: syncOffPendingKey) }
        d.set(s.on, forKey: syncKey)
    }

    /// How sync reads Ask here (`DeviceSyncExtras.collect`).
    enum SyncRead {
        /// The switch is off here (or was turned off since sync last let go of that), or this is the demo's store: Ask is
        /// unknown to sync.
        case off
        /// The file couldn't be read yet (an iPhone not unlocked since it started).
        case notYet
        /// A file this build couldn't read was set aside, and sync hasn't let go of what it held of it.
        case unreadable
        /// The values sync carries (every conversation's: those it doesn't send are `keptBack`).
        case ready([String: Data], keptBack: Set<String>)
    }

    func syncRead(now: Date = Date()) -> SyncRead {
        guard file != nil, Self.syncSwitch.readsAsk else { return .off }
        loadIfNeeded()
        guard loaded else { return .notYet }
        if hasUnreadableCopy, !AppProfile.defaults.bool(forKey: Self.syncLetGoKey) { return .unreadable }
        let values = DeviceSyncExtrasCodec.encode(.init(ask: data))
        syncCollected = values
        return .ready(values, keptBack: DeviceSyncExtrasCodec.askKeptBack(data, now: now))
    }

    /// Whether sync can write here now: on, and the file read.
    var syncCanWrite: Bool {
        loadIfNeeded()
        return file != nil && loaded && Self.syncIsOn
    }

    /// Sync's write after a merge: the Ask values it settled (`DeviceSyncExtrasCodec.askApplied`). Anything said here
    /// since sync read it stays. Not a change made here: sync isn't told.
    func applySynced(_ extras: [String: Data]) {
        let next = DeviceSyncExtrasCodec.askApplied(extras, collected: syncCollected, to: data)
        guard next != data else { return }
        data = next
        save()
    }

    /// Ask values put back from Undo first sync's copy, or a restore: added to what's here, never in its place.
    func putBackSynced(_ extras: [String: Data]) {
        let next = DeviceSyncExtrasCodec.askPutBack(extras, to: data)
        guard next != data else { return }
        data = next
        save()
    }

    /// Sync no longer holds anything from the conversations file that was set aside (`SyncExtras.mayLetGo`): from now
    /// on what's here syncs, and the other device's conversations come back. The set-aside file stays until Delete all
    /// conversations. True if it let go now.
    func letSyncGoOfAside() -> Bool {
        guard hasUnreadableCopy, !AppProfile.defaults.bool(forKey: Self.syncLetGoKey) else { return false }
        AppProfile.defaults.set(true, forKey: Self.syncLetGoKey)
        return true
    }
}

/// What Settings says about what Ask keeps.
enum AskConversationsNote {
    /// What deleting conversations or forgetting wordings here reaches (`AskChatStore.deletesReach`).
    enum Reach {
        /// Device sync or this device's "Sync Ask conversations" is off.
        case thisDevice
        /// Both devices: the other one when they sync.
        case bothDevices
        /// The switch is on again, but sync hasn't read Ask here since (or since it couldn't be read): what's deleted or
        /// forgotten isn't deleted on the other device, and its recent copies come back, as long as Ask syncs there.
        /// (With both switches off at once, the one back first wins: conversations it deleted meanwhile are deleted on
        /// the other too.)
        case thisDeviceForNow
    }

    /// Under Ask: what it keeps, and whether it syncs (device sync on, and this device's switch).
    static func text(reach: Reach, other: String) -> String {
        let kept = "Ask keeps your conversations on this \(Device.model) until you delete them. When you pick one of its guesses, it remembers those words for next time."
        guard reach != .thisDevice else { return kept + " Nothing leaves this \(Device.model)." }
        return kept + " Conversations from the last 90 days and the words it learned sync with your \(other), encrypted, and go nowhere else."
    }

    /// The switch's name in Settings › Sync.
    static let syncTitle = "Sync Ask conversations"

    /// Under the switch.
    static func syncNote(other: String) -> String {
        "Your Ask conversations from the last 90 days (up to 100), the words Ask learned and the answers you said were wrong sync with your \(other). Off, nothing of Ask goes to or comes from this \(Device.model). What you delete or have Ask forget while it's off stays on your \(other) as long as Ask syncs there: the words and the recent conversations come back from it when you turn it on again, and changes made here meanwhile to conversations your \(other) also has can be replaced by its copy."
    }

    /// What Delete all conversations says it does. Only conversations both devices have are deleted on the other one:
    /// any only it holds stay there.
    static func deleteAllMessage(reach: Reach, other: String) -> String {
        let here = "Every Ask conversation on this \(Device.model) is deleted"
        let wordings = " The wordings Ask learned stay until you forget them."
        switch reach {
        case .thisDevice: return here + ". This can't be undone." + wordings
        case .bothDevices: return here + ", and the ones your \(other) also has are deleted there when they sync. This can't be undone." + wordings
        case .thisDeviceForNow: return here + ". This can't be undone. " + notSyncedAgain(other) + " so the ones your \(other) also has stay there, and the recent ones come back here when it does, as long as Ask syncs on your \(other) too." + wordings
        }
    }

    /// What Forget learned wordings says it does.
    static func forgetMessage(reach: Reach, other: String) -> String {
        let here = "Ask forgets the wordings it learned from the guesses you picked, and the answers you said were wrong"
        switch reach {
        case .thisDevice: return here + ". Your conversations stay."
        case .bothDevices: return here + ", on this \(Device.model) and on your \(other) when they sync. Your conversations stay."
        case .thisDeviceForNow: return here + ", on this \(Device.model). " + notSyncedAgain(other) + " so your \(other) keeps them, and they come back here when it does. Your conversations stay."
        }
    }

    private static func notSyncedAgain(_ other: String) -> String {
        "Ask hasn't synced with your \(other) again yet,"
    }
}
