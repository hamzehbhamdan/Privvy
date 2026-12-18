import Foundation
import os

private let log = Logger(subsystem: AppIdentity.main.baseID, category: "devicesync")

/// Where a sync cycle reads and writes: the store, the extras (settings and files kept outside the store) and sync's
/// own files. The app passes the real ones; tests pass fakes that can stop at any step.
public struct DeviceSyncIO: Sendable {
    /// The store's payload and a mark of the saves it includes.
    public var exportStore: @Sendable () async throws -> (BackupPayload, UInt64)
    /// Writes a merged payload in one save, unless something was saved since the mark. False: nothing was written.
    public var writeStore: @Sendable (BackupPayload, UInt64) async throws -> Bool
    public var readExtras: @Sendable () async throws -> SyncExtras
    /// Makes the extras hold these values, leaving the folders named unknown as they are.
    public var writeExtras: @Sendable (SyncExtras) async throws -> Void
    /// Saves the state, returning once it's on disk.
    public var saveState: @Sendable (DeviceSyncState) async throws -> Void
    public var undoExists: @Sendable () async -> Bool
    /// The undo copy that's there, or nil: kept aside while a rebind replaces it, put back if the merge isn't saved.
    public var loadUndo: @Sendable () async -> UndoCopy?
    public var saveUndo: @Sendable (UndoCopy) async throws -> Void
    public var deleteUndo: @Sendable () async -> Void
    /// The journal of an apply that didn't finish, or nil.
    public var readJournal: @Sendable () async throws -> DeviceSyncJournal?
    public var saveJournal: @Sendable (DeviceSyncJournal) async throws -> Void
    public var deleteJournal: @Sendable () async throws -> Void

    public init(exportStore: @escaping @Sendable () async throws -> (BackupPayload, UInt64),
                writeStore: @escaping @Sendable (BackupPayload, UInt64) async throws -> Bool,
                readExtras: @escaping @Sendable () async throws -> SyncExtras,
                writeExtras: @escaping @Sendable (SyncExtras) async throws -> Void,
                saveState: @escaping @Sendable (DeviceSyncState) async throws -> Void,
                undoExists: @escaping @Sendable () async -> Bool,
                loadUndo: @escaping @Sendable () async -> UndoCopy?,
                saveUndo: @escaping @Sendable (UndoCopy) async throws -> Void,
                deleteUndo: @escaping @Sendable () async -> Void,
                readJournal: @escaping @Sendable () async throws -> DeviceSyncJournal?,
                saveJournal: @escaping @Sendable (DeviceSyncJournal) async throws -> Void,
                deleteJournal: @escaping @Sendable () async throws -> Void) {
        self.exportStore = exportStore
        self.writeStore = writeStore
        self.readExtras = readExtras
        self.writeExtras = writeExtras
        self.saveState = saveState
        self.undoExists = undoExists
        self.loadUndo = loadUndo
        self.saveUndo = saveUndo
        self.deleteUndo = deleteUndo
        self.readJournal = readJournal
        self.saveJournal = saveJournal
        self.deleteJournal = deleteJournal
    }
}

/// The extras as read on this device, and the folders among them it can't read just now: a damaged file, a
/// statement-format library that was set aside (`ImportLibraryFile`), or a file that can't be opened on a device that
/// isn't locked. Sync treats an unknown folder as if it weren't there at all: it doesn't send it, doesn't take the
/// other device's, and never stamps anything in it as deleted.
public struct SyncExtras: Equatable, Sendable {
    public var values: [String: Data]
    /// Folders such as "placelist/", as in `EditKeys.extraFolders`. Includes every locked folder.
    public var unknownFolders: Set<String>
    /// Unknown folders whose files can't be opened just now: an iPhone that's locked. Unlike a damaged file, what they
    /// hold is known to sync, and the phone will read it again once unlocked, so their stamps are kept as they are
    /// (`DeviceSyncApply.observe`) and a first sync waits for the unlock.
    public var lockedFolders: Set<String>
    /// Keys whose values are here but don't travel from this device (Ask's conversations outside the last 90 days or
    /// the newest 100). Sync leaves them out of what it observes, so they're never sent and never marked deleted (the
    /// other device keeps its copy), and forgets their stamps; what the other device sends of them is still taken.
    public var keptBack: Set<String>

    public init(_ values: [String: Data] = [:], unknownFolders: Set<String> = [], lockedFolders: Set<String> = [],
                keptBack: Set<String> = []) {
        self.values = values
        self.unknownFolders = unknownFolders.union(lockedFolders)
        self.lockedFolders = lockedFolders
        self.keptBack = keptBack
    }
}

extension SyncExtras {
    /// The folders that can't be read for a reason no unlock fixes: a damaged or set-aside file, or one a Mac can't
    /// open.
    public var unreadableFolders: Set<String> { unknownFolders.subtracting(lockedFolders) }

    /// Whether sync may let go of a folder that can't be read (end a damaged file's damage, a set-aside library's
    /// set-aside), given its state as saved. Only once that state holds no stamp in the folder: none is left to mark
    /// deleted, so whatever is read from then on (nothing, or what was saved since) takes nothing from the other device,
    /// and the other device's values come back. Sync forgets those stamps in the first cycle that reads the folder as
    /// unknown; a save in the meantime doesn't let go.
    public static func mayLetGo(_ folder: String, after saved: DeviceSyncState) -> Bool {
        !saved.stamps.stamps.keys.contains { $0.hasPrefix(folder) }
    }

    /// Whether a folder kept unknown on purpose (Ask's while its switch was off) may be read again: as `mayLetGo`, and
    /// the saved state comes from a look that found it unknown (`DeviceSyncState.unknownAtLastLook`), so the next look
    /// that reads it takes its values as new to sync (`EditKeys.yieldOnReturn`), never as edits made now.
    public static func mayReturn(_ folder: String, after saved: DeviceSyncState) -> Bool {
        mayLetGo(folder, after: saved) && saved.unknownAtLastLook?.contains(folder) == true
    }
}

/// How one folder of extras (the place lists, the saved statement layouts) read on this device.
public enum SyncFolderRead<Value: Sendable>: Sendable {
    /// What the folder holds now.
    case read(Value)
    /// Its file can't be opened while this iPhone is locked (`SyncExtras.lockedFolders`): its stamps are kept, and a
    /// merge is held for the unlock.
    case locked
    /// What it holds isn't known here (`SyncExtras.unknownFolders`): its stamps are forgotten, none is marked deleted,
    /// and no merge is held for it. Anything unreadable on a device that isn't locked, where no unlock would help.
    case unknown
}

extension SyncFolderRead: Equatable where Value: Equatable {}

/// A bundle ready to send, and the state it was made from (stamps observed, new imports claimed). The caller saves the
/// state.
public struct DeviceSyncPrepared: Sendable {
    public var state: DeviceSyncState
    public var bundle: DeviceSyncBundle
    public var data: Data
}

/// A merge that was saved: the state as saved, what it did, and the data before and after (for the first sync's
/// summary).
public struct DeviceSyncMerged: Sendable {
    public var state: DeviceSyncState
    public var report: MergeReport
    public var changed: Bool
    /// True when this merge was the first sync.
    public var isFirstSync: Bool
    public var before: BackupPayload
    public var after: BackupPayload
    /// Folders that were locked during this merge, so nothing of them was taken: merge the same bundle again once
    /// they can be read, or a newer edit of the other device's waiting in it is missed.
    public var lockedFolders: Set<String> = []
}

public enum DeviceSyncApplyResult: Sendable {
    /// Something was saved here while the merge was worked out, so nothing was written: export and merge again.
    case retry
    case merged(DeviceSyncMerged)
}

/// Written just before a merge reaches the store and deleted once the store, the state and the extras all hold it. If
/// the app stops in between, the next cycle finds it and brings sync's records in line with what the store holds, so
/// merged values are never taken for edits made here.
public struct DeviceSyncJournal: Codable, Sendable {
    /// The state as observed from the store just before the merge.
    public var before: DeviceSyncState
    /// The merge's state, peer and time included.
    public var after: DeviceSyncState
    public var extrasBefore: [String: Data]
    public var extrasAfter: [String: Data]
    /// Items the merge adds to the store and takes out of it: evidence of whether the store write happened.
    public var addedItems: [String]
    public var removedItems: [String]
    /// Digests of the store's data before the merge and of the merged data (`DeviceSyncMerge.digest`). A store that
    /// matches one of them settles the journal exactly. Nil in a journal from before they were kept.
    public var storeBefore: String?
    public var storeAfter: String?

    public init(before: DeviceSyncState, after: DeviceSyncState, extrasBefore: [String: Data], extrasAfter: [String: Data],
                addedItems: [String], removedItems: [String], storeBefore: String? = nil, storeAfter: String? = nil) {
        self.before = before
        self.after = after
        self.extrasBefore = extrasBefore
        self.extrasAfter = extrasAfter
        self.addedItems = addedItems
        self.removedItems = removedItems
        self.storeBefore = storeBefore
        self.storeAfter = storeAfter
    }

    public func save(to url: URL) throws {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .secondsSince1970
        let data = try e.encode(self)
        // The store's protection class, like the state, so a cycle in the background can read it.
        try data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        var target = url
        try target.setResourceValues(values)
    }

    /// Nil when there's no journal. Throws `DeviceSyncError.filesUnavailable` when it's there but can't be opened yet (a
    /// locked iPhone) and `DeviceSyncJournal.Damaged` when it can't be read at all.
    public static func read(from url: URL) throws -> DeviceSyncJournal? {
        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch {
            if DeviceSyncState.isNoSuchFile(error) { return nil }
            throw DeviceSyncError.filesUnavailable
        }
        let d = JSONDecoder()
        d.dateDecodingStrategy = .secondsSince1970
        guard let journal = try? d.decode(DeviceSyncJournal.self, from: data) else { throw Damaged() }
        return journal
    }

    /// Deletes the journal. One that isn't there is already deleted.
    public static func delete(at url: URL) throws {
        do {
            try FileManager.default.removeItem(at: url)
        } catch where DeviceSyncState.isNoSuchFile(error) {
            return
        }
    }

    /// The journal is there but isn't one: sync stops until it's turned off and on, like a damaged state.
    public struct Damaged: Error, Equatable, Sendable {
        public init() {}
    }
}

/// One sync cycle's work on this device, with every read and write through `DeviceSyncIO`: settle an apply that was
/// cut short, record this device's edits, make the bundle to send, and merge and apply what arrived.
///
/// An apply goes: the undo copy (first sync only, and never over one from this session; one from before a start-over
/// is replaced), the journal, the store (one save), the state (awaited), the extras, then the journal is deleted.
/// Wherever the app stops, the next cycle's `recover` finds the journal and gives each synced value the stamp that
/// matches what the store and extras hold: the merged stamp for a merged value, the earlier one for a value the merge
/// didn't reach, none for a later edit. So nothing merged is stamped as an edit here, and a newer edit on the other
/// device still wins.
public enum DeviceSyncApply {
    /// Claims new imports, ends this device's removals of what it holds again, and records its edits. Before the first
    /// sync every value is a baseline.
    ///
    /// A folder in `unknownFolders` can't be read here just now, so what's missing from it says nothing: its stamps are
    /// forgotten rather than marked deleted, and nothing in it is stamped. Once it reads again its values are stamped
    /// as new and the other device's values this device lacks come back, since there's no stamp here to say they went.
    ///
    /// A folder in `lockedFolders` (a locked iPhone) isn't read either, but its stamps are kept as they are: once it's
    /// unlocked, a value still as it was isn't taken for a new edit, so a newer edit on the other device still wins.
    ///
    /// A folder in `EditKeys.yieldOnReturn` (Ask's) that was unknown at the last look and reads again now gets
    /// return stamps for what it holds rather than new ones (`returnDate`): its values are new to sync, not edits made
    /// just now. They lose to every real or baseline stamp the other device holds, and to an earlier return there (a
    /// later return is dated earlier), and never take the place of a value it holds without one (one it keeps back, an
    /// Ask conversation older than 90 days, say). One exception: where two return stamps meet, an Ask conversation kept
    /// beats its tombstone, on either side (`DeviceSyncMerge.winner`). So what the other device holds wins (what it
    /// changed or deleted while the folder was unknown here, its copy of what both held from the first sync, and what it
    /// keeps back), what only this device holds still goes, and a delete made while the folder was away, on either
    /// device, never takes a conversation the other one kept. (Its stamps were forgotten while it was unknown, so this
    /// device's deletions from then come back, or for what the other device keeps back, stay here only.) A start-over
    /// in between keeps the folder away (`startingOver`): the first sync that follows is still its return. A start-over
    /// after it keeps the return stamps of values still as they were (`DeviceSyncState.returnStamps`), so they still
    /// yield.
    ///
    /// Keys in `keptBack` (`SyncExtras.keptBack`) are left out like an unknown folder's: their stamps are forgotten and
    /// none is marked deleted.
    public static func observe(_ state: inout DeviceSyncState, payload: BackupPayload, extras: [String: Data],
                               unknownFolders: Set<String> = [], lockedFolders: Set<String> = [],
                               keptBack: Set<String> = [], now: Date) {
        state.claimNewImports(payload.items, now: now)
        state.dropRemovalsOfWhatItHolds(payload.items)
        let baseline = state.firstSyncAt == nil && state.stamps.stamps.isEmpty
        let kept = state.stamps.stamps.filter { isIn(lockedFolders, $0.key) }
        let unread = unknownFolders.union(lockedFolders)
        forget(unread, in: &state.stamps)
        for key in keptBack { state.stamps.stamps[key] = nil }
        let wasUnknown = state.unknownAtLastLook ?? []
        let returning = EditKeys.yieldOnReturn.filter { wasUnknown.contains($0) && !unread.contains($0) }
        let stampedBefore = returning.isEmpty ? [] : Set(state.stamps.stamps.keys)
        var values = current(payload, extras, unknownFolders: unread)
        for key in keptBack { values[key] = nil }
        state.stamps.observe(values, parents: EditKeys.parents(payload), deviceID: state.deviceID, now: now,
                             baseline: baseline)
        // The first look after a start-over: a value that was dated as a return and is still as it was gets that stamp
        // back (`DeviceSyncState.returnStamps`), so it still yields. One changed, gone or kept back meanwhile doesn't,
        // nor one in a folder unknown now: the look that reads it again is a return anyway. (A first sync waits for a
        // locked folder, so this look never finds one.)
        for (key, s) in state.returnStamps ?? [:] where !isIn(unread, key) {
            if let fresh = state.stamps.stamps[key], !fresh.deleted, fresh.valueHash == s.valueHash {
                state.stamps.stamps[key] = s
            }
        }
        state.returnStamps = nil
        if !returning.isEmpty {
            // From this device's latest time, so a later return here is dated earlier even if the clock went back.
            let returnedAt = returnDate(max(now, state.stamps.maxSeen))
            for (key, s) in state.stamps.stamps where !s.deleted && !stampedBefore.contains(key) && isIn(returning, key) {
                state.stamps.stamps[key] = SyncStamp(editedAt: returnedAt, deviceID: s.deviceID, deleted: false,
                                                     valueHash: s.valueHash)
            }
        }
        state.stamps.stamps.merge(kept) { _, kept in kept }
        // A folder unknown now, or unknown before and only locked now (not read yet), is still away.
        let away = unknownFolders.subtracting(lockedFolders).union(wasUnknown.intersection(lockedFolders))
        state.unknownAtLastLook = away.isEmpty ? nil : away
    }

    /// A returning folder's stamp date: as far before the baseline as `now` is after it. A baseline stamp (both
    /// devices' values from before the first sync) would tie with the other device's, and a tie can go to this device
    /// (the phone's, or the larger hash), bringing a deletion made while the folder was unknown here to the other device.
    /// This date loses every tie instead: to a real edit, to a baseline, and to a stamp from an earlier return (one the
    /// other device took from this one, say), since a later return is dated earlier still.
    static func returnDate(_ now: Date) -> Date {
        SyncStamp.baselineDate.addingTimeInterval(-now.timeIntervalSince(SyncStamp.baselineDate))
    }

    /// A first sync needs every folder: one made while some are locked would make its undo copy, and its first
    /// stamps, without them.
    private static func requireUnlockedForFirstSync(_ s: DeviceSyncState, _ read: SyncExtras) throws {
        guard read.lockedFolders.isEmpty || s.firstSyncAt != nil else {
            log.notice("first sync waits for an unlock, locked count \(read.lockedFolders.count)")
            throw DeviceSyncError.filesUnavailable
        }
    }

    /// The synced values: the store's fields and the extras that may travel, less any folder that can't be read.
    static func current(_ payload: BackupPayload, _ extras: [String: Data], unknownFolders: Set<String> = []) -> [String: Data] {
        var out = EditKeys.extract(payload)
        for (key, value) in extras where EditKeys.isSyncable(key) && out[key] == nil && !isIn(unknownFolders, key) {
            out[key] = value
        }
        return out
    }

    /// True when `key` is in one of `folders`.
    static func isIn(_ folders: Set<String>, _ key: String) -> Bool {
        !folders.isEmpty && folders.contains { key.hasPrefix($0) }
    }

    private static func forget(_ folders: Set<String>, in book: inout StampBook) {
        guard !folders.isEmpty else { return }
        book.stamps = book.stamps.filter { key, _ in !isIn(folders, key) }
    }

    /// Settles an apply that was cut short, then observes and makes the bundle.
    public static func prepare(_ state: DeviceSyncState, io: DeviceSyncIO, now: Date) async throws -> DeviceSyncPrepared {
        var s = try await recover(state, io: io)
        let (payload, _) = try await io.exportStore()
        let read = try await io.readExtras(), extras = read.values
        try requireUnlockedForFirstSync(s, read)
        observe(&s, payload: payload, extras: extras, unknownFolders: read.unknownFolders, lockedFolders: read.lockedFolders,
                keptBack: read.keptBack, now: now)
        // Each bundle of a session is made later than the one before, even if the clock went back meanwhile, so the
        // other device can tell one that arrives late (`DeviceSyncPolicy.isStale`).
        let madeAt = max(now, s.stamps.maxSeen.addingTimeInterval(0.001))
        s.stamps.maxSeen = madeAt
        let bundle = DeviceSyncBundle.make(payload: payload, state: s, extras: extras, now: madeAt)
        return DeviceSyncPrepared(state: s, bundle: bundle, data: try DeviceSyncCodec.encode(bundle))
    }

    /// Mac, over Nearby: an iPhone's hello was let in, and the reply is about to be made. The binding is decided here,
    /// before the reply, so the reply already carries what the merge will keep: a different iPhone than the one this
    /// Mac synced with starts the records over now (a new session, what it received from the old one its own), as
    /// `mergeAndApply` would as it binds. Otherwise the iPhone it synced with merges on the very session the reply
    /// carries. The undo copy from the earlier first sync stays until the new first sync replaces it. Returns the state
    /// to make the reply from, saved if it changed.
    public static func admit(_ peer: String, state: DeviceSyncState, io: DeviceSyncIO) async throws -> DeviceSyncState {
        var s = try await recover(state, io: io)
        if DeviceSyncPolicy.bindsAfresh(s, peer: peer) {
            s = s.startingOverForAnotherDevice()
            try await io.saveState(s)
            log.notice("Sync starts over: another device")
        } else if s.releaseCopies(notFrom: peer) {
            try await io.saveState(s)
        }
        return s
    }

    /// Merges the other device's bundle and applies it. The state saved records `remote`'s device as the peer and now
    /// as the last sync.
    public static func mergeAndApply(_ remote: DeviceSyncBundle, state: DeviceSyncState, io: DeviceSyncIO,
                                     now: Date) async throws -> DeviceSyncApplyResult {
        var s = try await recover(state, io: io)
        // A state from before sessions were kept gets one here. It's saved with this merge (or not at all) before any
        // bundle carries it, so the other device never sees two sessions for records that didn't start over.
        if s.sessionID == nil { s.sessionID = UUID().uuidString }
        // About to bind a device other than the one this one synced with (on any transport): never a silent rebind.
        // The records start over, as when sync is turned off and on (a new session, this device's own removals of
        // what it owns and its own claims kept), and what it received from the old device is its own from now on, so
        // this is a fresh first sync with an undo copy of this device as it is now. This device keeps its ID. Until the
        // merge is saved, the old records and the earlier peer's undo copy stay as they were. (Over Nearby the Mac
        // decides this as it lets the iPhone in, before its reply: `admit`.) The same device (bound, or let go by a new
        // code) carries on, unless it started over itself: then this one starts over with it, the same way but keeping
        // its own session, so the other doesn't start over again, and what it received stays that device's.
        let rebinding = DeviceSyncPolicy.bindsAfresh(s, peer: remote.deviceID)
        let following = !rebinding && DeviceSyncPolicy.peerStartedOver(s, bundle: remote)
        let startsOver = rebinding || following
        if rebinding { s = s.startingOverForAnotherDevice() }
        if following { s = s.startingOverWithPeer() }
        // Binding a device other than the one its copies came from (sync was off in between): they're its own now.
        if !rebinding { s.releaseCopies(notFrom: remote.deviceID) }
        if rebinding { log.notice("Sync starts over: another device") }
        if following { log.notice("Sync starts over: the other device started over") }
        let (payload, mark) = try await io.exportStore()
        let read = try await io.readExtras(), extras = read.values
        // Locked (an iPhone): a first sync, or the first after a start-over, waits for the unlock, with no undo copy.
        try requireUnlockedForFirstSync(s, read)
        observe(&s, payload: payload, extras: extras, unknownFolders: read.unknownFolders, lockedFolders: read.lockedFolders,
                keptBack: read.keptBack, now: now)
        let wasFirst = s.firstSyncAt == nil

        let local = SyncSide(payload: payload, state: s, extras: extras, unknownFolders: read.unknownFolders)
        let outcome = DeviceSyncMerge.merge(local: local, remote: remote, now: now)
        var next = outcome.state
        if next.peerDeviceID == nil {
            next.peerDeviceID = remote.deviceID
            next.lastPeerDeviceID = nil
        }
        // The newest bundle merged counts within one session (`DeviceSyncPolicy.isStale`). The first with a session
        // after bundles without one (a Mac a new code let go, then started over as it bound this device) starts the
        // count again: those were dated by its last session, its new one by its clock again, which may be earlier.
        if let session = remote.sessionID {
            if session != next.peerSessionID { next.peerBundleAt = nil }
            next.peerSessionID = session
        }
        next.peerBundleAt = max(next.peerBundleAt ?? remote.createdAt, remote.createdAt)
        if !next.receivedItemIDs.isEmpty { next.receivedFrom = remote.deviceID }
        next.lastSyncAt = now
        let isFirstSync = wasFirst && next.firstSyncAt != nil
        var merged = DeviceSyncMerged(state: next, report: outcome.report, changed: outcome.changed,
                                      isFirstSync: isFirstSync, before: payload, after: outcome.payload,
                                      lockedFolders: read.lockedFolders)

        // Just before the first merge, a copy to undo it with, made even when this merge changes nothing here: what
        // arrives in the merges after it is the first sync too (on a start-over, what the other device kept). One
        // that's there from this session is from before an earlier try that may have reached the store: it's the true
        // "before", so it stays. One from before a start-over (another session: this device's records started over
        // since, as `admit` does; or this merge follows the other device's start-over) is from before the earlier
        // first sync: it's replaced, and put back if this merge isn't saved.
        var madeUndo = false
        var replaced: UndoCopy?
        func earlierCopy() async -> (copy: UndoCopy?, keep: Bool) {
            guard await io.undoExists() else { return (nil, false) }
            let copy = await io.loadUndo()
            // A copy that can't be read, or one from before sessions were kept, counts as this session's.
            let sameSession = copy.map { $0.state.sessionID == nil || $0.state.sessionID == s.sessionID } ?? true
            return (copy, !startsOver && sameSession)
        }
        func copyForUndo() async throws {
            guard wasFirst, outcome.changed || isFirstSync else { return }
            let earlier = await earlierCopy()
            if earlier.keep { return }
            replaced = earlier.copy
            // The copy it replaces rides inside the new one until the merge is saved, so a stop before then (no journal
            // yet, or none at all when nothing changes here) can't leave a copy from after the earlier first sync.
            var held = earlier.copy
            held?.replaced = nil
            let copy = UndoCopy(payload: payload, extras: extras, state: s, savedAt: now, replaced: held)
            try await io.saveUndo(copy)
            madeUndo = true
            // The state this merge saves (and returns) names the copy it wrote (`settleUndo`).
            next.undoCopyID = copy.id
            merged.state = next
        }
        /// Takes the new copy back (the merge wasn't saved), putting back the one it replaced.
        func undoTheCopy() async {
            guard madeUndo else { return }
            if let replaced { try? await io.saveUndo(replaced) } else { await io.deleteUndo() }
        }

        guard outcome.changed else {
            try await copyForUndo()
            do {
                try await io.saveState(next)
            } catch {
                await undoTheCopy()
                throw error
            }
            // Started over with no first sync yet (nothing came to sync): the copy from before the earlier one goes.
            if wasFirst, !madeUndo, !(await earlierCopy()).keep { await io.deleteUndo() }
            return .merged(merged)
        }
        // An extra changed while the merge was worked out: start again rather than write over it.
        guard try await io.readExtras() == read else { return .retry }

        try await copyForUndo()
        let beforeItems = Set(payload.items.map(\.id)), afterItems = Set(outcome.payload.items.map(\.id))
        do {
            try await io.saveJournal(DeviceSyncJournal(before: s, after: next, extrasBefore: extras, extrasAfter: outcome.extras,
                                                       addedItems: afterItems.subtracting(beforeItems).sorted(),
                                                       removedItems: beforeItems.subtracting(afterItems).sorted(),
                                                       storeBefore: outcome.storeBefore, storeAfter: outcome.storeAfter))
        } catch {
            await undoTheCopy()
            throw error
        }
        let written: Bool
        do {
            written = try await io.writeStore(outcome.payload, mark)
        } catch {
            // A failed save is rolled back: nothing reached the store.
            try? await io.deleteJournal()
            await undoTheCopy()
            throw error
        }
        guard written else {
            try await io.deleteJournal()
            await undoTheCopy()
            return .retry
        }
        try await io.saveState(next)
        if outcome.extras != extras {
            try await io.writeExtras(SyncExtras(outcome.extras, unknownFolders: read.unknownFolders,
                                                lockedFolders: read.lockedFolders))
        }
        try await io.deleteJournal()
        return .merged(merged)
    }

    // MARK: Recovering

    /// If an apply was cut short, finishes it or takes it back, whichever matches the store, saves the state and deletes
    /// the journal. Without a journal, returns the state as it is. Safe to run again if it's cut short itself.
    public static func recover(_ state: DeviceSyncState, io: DeviceSyncIO) async throws -> DeviceSyncState {
        let settled = try await settleJournal(state, io: io)
        try await settleUndo(settled, io: io)
        return settled
    }

    /// A copy holding the one it replaced (`UndoCopy.replaced`) was made by a merge that may not have been saved. It
    /// stays if the state names it (`undoCopyID`: that merge was saved), and otherwise gives way to the copy it replaced,
    /// the one from before the earlier first sync, so an interrupted rebind never leaves a copy from after the first
    /// sync. Saving the replacement is the whole step, so it's safe to run again. (A copy the state names keeps the
    /// one inside it until the copy goes: nothing is written for it.)
    static func settleUndo(_ state: DeviceSyncState, io: DeviceSyncIO) async throws {
        guard await io.undoExists(), let copy = await io.loadUndo(), let earlier = copy.replaced?.first,
              state.undoCopyID != copy.id else { return }
        try await io.saveUndo(earlier)
    }

    private static func settleJournal(_ state: DeviceSyncState, io: DeviceSyncIO) async throws -> DeviceSyncState {
        guard let journal = try await io.readJournal() else { return state }
        let (payload, _) = try await io.exportStore()
        let read = try await io.readExtras(), unknown = read.unknownFolders
        // Locked (an iPhone): what the merge wrote to those folders can't be checked, and their stamps would describe
        // nothing. It waits for the unlock, as the whole cycle did before.
        guard read.lockedFolders.isEmpty else {
            log.notice("apply cut short waits for an unlock, locked count \(read.lockedFolders.count)")
            throw DeviceSyncError.filesUnavailable
        }
        var extras = read.values

        let written = storeWasWritten(journal, payload: payload)
        if written {
            var settled = settle(extras, before: journal.extrasBefore, after: journal.extrasAfter)
            // A folder that can't be read now is left as it is.
            for key in Set(settled.keys).union(extras.keys) where isIn(unknown, key) { settled[key] = extras[key] }
            if settled != extras {
                try await io.writeExtras(SyncExtras(settled, unknownFolders: unknown))
                extras = settled
            }
        }
        var r = written ? journal.after : journal.before
        r.stamps = reconcile(before: journal.before.stamps, after: journal.after.stamps,
                             current: current(payload, extras, unknownFolders: unknown))
        forget(unknown, in: &r.stamps)
        // What changed outside the cycle meanwhile (a removal, a new pairing) is kept.
        for (id, removal) in state.removals where r.removals[id].map(removal.supersedes) ?? true {
            r.removals[id] = removal
        }
        // A new code made meanwhile let the peer go: kept, remembering the peer. Never an older binding put back over a
        // merge that bound another device (a rebind cut short after its store write).
        if state.peerDeviceID == nil, let bound = journal.before.peerDeviceID {
            r.peerDeviceID = nil
            r.lastPeerDeviceID = bound
        }
        try await io.saveState(r)
        try await io.deleteJournal()
        let writtenCount = written ? 1 : 0
        log.notice("recovered an apply cut short, written count \(writtenCount, privacy: .public)")
        return r
    }

    /// Whether the store holds the merge. Its write is one save, so it either happened or didn't. A store that matches
    /// the merged data or the data from before exactly settles it. Otherwise (something was saved since) its items and
    /// values are compared with the two sides of the journal and the side more of them match wins; a tie counts as not
    /// written, since merging again is always safe.
    static func storeWasWritten(_ j: DeviceSyncJournal, payload: BackupPayload) -> Bool {
        if let exact = storeMatches(j, payload: payload) { return exact }
        var yes = 0, no = 0
        let items = Set(payload.items.map(\.id))
        for id in j.addedItems { if items.contains(id) { yes += 1 } else { no += 1 } }
        for id in j.removedItems { if items.contains(id) { no += 1 } else { yes += 1 } }
        let values = EditKeys.extract(payload)
        let keys = Set(j.before.stamps.stamps.keys).union(j.after.stamps.stamps.keys).filter { !EditKeys.isAllowedExtra($0) }
        for key in keys {
            let b = j.before.stamps.stamps[key], a = j.after.stamps.stamps[key]
            guard !sameValue(a, b) else { continue }
            let h = values[key].map(EditKeys.hash)
            let fitsAfter = fits(h, a), fitsBefore = fits(h, b)
            if fitsAfter && !fitsBefore { yes += 1 } else if fitsBefore && !fitsAfter { no += 1 }
        }
        return yes > no
    }

    /// True when the store holds exactly the merged data, false when it holds exactly the data from before, nil when it
    /// matches neither (or the journal has no digests).
    static func storeMatches(_ j: DeviceSyncJournal, payload: BackupPayload) -> Bool? {
        guard let now = DeviceSyncMerge.digest(payload) else { return nil }
        if now == j.storeAfter { return true }
        if now == j.storeBefore { return false }
        return nil
    }

    /// Each synced value gets the stamp that describes it: the merge's when it holds the merged value, the earlier one
    /// when it holds the value from before, and otherwise either (it was edited since, and `observe` stamps that).
    static func reconcile(before: StampBook, after: StampBook, current: [String: Data]) -> StampBook {
        var out = StampBook(stamps: [:], maxSeen: max(before.maxSeen, after.maxSeen))
        for key in Set(before.stamps.keys).union(after.stamps.keys) {
            let b = before.stamps[key], a = after.stamps[key]
            let h = current[key].map(EditKeys.hash)
            if fits(h, a) {
                out.stamps[key] = a
            } else if fits(h, b) {
                out.stamps[key] = b
            } else {
                out.stamps[key] = a ?? b
            }
        }
        return out
    }

    /// The extras with the merge's values put in where they still hold the value from before it (a value changed here
    /// since is kept).
    static func settle(_ current: [String: Data], before: [String: Data], after: [String: Data]) -> [String: Data] {
        var out = current
        for key in Set(before.keys).union(after.keys) where before[key] != after[key] && current[key] == before[key] {
            out[key] = after[key]
        }
        return out
    }

    /// Whether a stamp describes a value (by hash), or its absence.
    static func fits(_ hash: String?, _ stamp: SyncStamp?) -> Bool {
        guard let stamp else { return hash == nil }
        guard let hash else { return stamp.deleted }
        return !stamp.deleted && stamp.valueHash == hash
    }

    private static func sameValue(_ a: SyncStamp?, _ b: SyncStamp?) -> Bool {
        switch (a, b) {
        case (nil, nil): true
        case let (a?, b?): a.deleted == b.deleted && (a.deleted || a.valueHash == b.valueHash)
        default: false
        }
    }
}
