import CloudKit
import Foundation
import os
import Synchronization

private let log = Logger(subsystem: "com.example.money", category: "devicesync")

/// Sync over the person's own iCloud: the private CloudKit database of container `iCloud.com.example.money`, zone
/// `DeviceSync`, driven by CKSyncEngine (which also wakes the app with pushes when another device uploads).
///
/// Version 2 only (design §6). Every record it writes comes from an `ICloudRecords2` builder, from bytes already sealed
/// by `BundleSeal`, `EpochRecord` or the recovery seals: this transport never sees a key, never opens or decrypts
/// anything, and never reads a v1 record. Each v1 record it sees is deleted: after every fetch, a delete of each v1
/// name the zone is known to hold goes in the engine's pending changes, unless one is pending already. One that fails
/// for good leaves the name known, so the next fetch queues it again.
///
/// - `upload(_:)` puts a sealed bundle up: its chunks, then its manifest, and deletes leftover chunks of a longer
///   earlier bundle of the same group and device. `publish(epoch:groupID:)` and `publish(recovery:banks:groupID:)`
///   put up the group's single records and wait for the server to confirm them.
/// - What other devices put up goes into the inbox (`ICloudInbox2`, on disk) and is listed by `ready(group:)` once the
///   running engine finished a fetch (so after it checked the iCloud account). The caller reads each bundle's header,
///   opens it, merges it, then calls `accept(_:)` (the rollback mark) and `consume(_:)`. A bundle is never handed over
///   by itself: until it's consumed it's listed again, across relaunches too (at-least-once).
/// - The names of every record in the zone are kept (names only), so the caller can tell whether a group's epoch record
///   is still there (`hasEpochRecord(groupID:)`), which groups hold data it can't read, and which v1 records are left.
///   A full fetch (a first one, or after this device's iCloud files were reset) replaces them with what it saw, so a
///   record deleted meanwhile is gone from them; `fetchNow()` says when one finished.
///
/// Files, all next to `stateURL`, with the store's protection class (`completeFileProtectionUntilFirstUserAuthentication`)
/// and excluded from backup: the CKSyncEngine state, the ledger (`-upload.bin`: the generation, this device's change
/// tags and device IDs, the zone's record names) and the inbox (`-inbox.bin`). If any of them is there but can't be read
/// yet (an iPhone not unlocked since it started), nothing starts and each call tries again later. If one doesn't
/// decode, they're deleted and the transport starts over with a full fetch, keeping the generation and the marks.
///
/// The app needs the iCloud (CloudKit) capability with this container, or CloudKit stops the process when the engine
/// or `accountStatus()` touches the container.
public final class ICloudTransport: CKSyncEngineDelegate, @unchecked Sendable {
    public typealias AccountChange = CKSyncEngine.Event.AccountChange.ChangeType

    private let stateURL: URL
    private let ledgerURL: URL
    private let inboxURL: URL
    private let zoneID = ICloudChunks.zoneID()
    private let onAccountChange: @Sendable (AccountChange) -> Void
    private let onArrival: @Sendable () -> Void
    private let state = Mutex(Running())
    /// Held while a call changes the engine's pending records, so two of them can't interleave.
    private let scheduling = Mutex(())

    /// One sealed bundle being uploaded by this process.
    private struct Outgoing {
        var group: String
        var device: String
        var chunkCount: Int
        var byteCount: Int
        /// The records still to save, by name.
        var unsaved: [String: CKRecord]
        var started: ContinuousClock.Instant
    }

    private struct Running {
        var engine: CKSyncEngine?
        /// False until the ledger and inbox were read from disk, which happens with the first engine.
        var loaded = false
        var books = ICloudBooks()
        var outgoing: Outgoing?
        /// The single records (epoch, recovery) being published, by name, until the server confirms this copy.
        var singles: [String: CKRecord] = [:]
        /// Failures CKSyncEngine doesn't retry, per record (see `ICloudSending`).
        var failures: [String: Int] = [:]
        /// The deletes whose last send failed for good: never confirmed by "no longer pending" (`ICloudFailedDeletes`).
        var failedDeletes = ICloudFailedDeletes()
        /// Explicit fetches running (`fetchNow`): records fetched then are the caller's to list, not news.
        var fetching = 0
        /// Another device's record came in through a fetch nobody asked for (a push).
        var arrived = false

        mutating func forgetAll() {
            books.forgetAll()
            outgoing = nil
            singles = [:]
            failures = [:]
            failedDeletes = ICloudFailedDeletes()
            arrived = false
        }

        /// The unsaved copy of a record of this device, wherever it's held.
        func unsaved(_ name: String) -> CKRecord? { outgoing?.unsaved[name] ?? singles[name] }

        mutating func setUnsaved(_ name: String, _ record: CKRecord?) {
            if outgoing?.unsaved[name] != nil {
                outgoing?.unsaved[name] = record
            } else if singles[name] != nil {
                singles[name] = record
            }
        }

        var unsavedNames: Set<String> { Set((outgoing?.unsaved.keys).map(Array.init) ?? []).union(singles.keys) }
    }

    private struct StoredEngineState: Codable {
        var serialization: CKSyncEngine.State.Serialization
    }

    /// Starts the sync engine right away on a background task, so pushes from other devices are handled from launch on.
    /// Nothing is read from disk on the caller's thread.
    /// - Parameters:
    ///   - onAccountChange: called on an iCloud sign-in, sign-out or account switch, after this transport reacted to it
    ///     (on a sign-out or a switch it has already forgotten its state). Given here, so no event at launch can come
    ///     before it.
    ///   - onArrival: called when another device's record came in through a fetch the caller didn't start (a push), so
    ///     it can list what's ready.
    public init(stateURL: URL, onAccountChange: @escaping @Sendable (AccountChange) -> Void = { _ in },
                onArrival: @escaping @Sendable () -> Void = {}) {
        self.stateURL = stateURL
        self.ledgerURL = ICloudFiles.sibling(of: stateURL, "upload")
        self.inboxURL = ICloudFiles.sibling(of: stateURL, "inbox")
        self.onAccountChange = onAccountChange
        self.onArrival = onArrival
        Task.detached { [self] in _ = engine() }
    }

    public static func accountStatus() async -> CKAccountStatus {
        (try? await CKContainer(identifier: ICloudChunks.containerID).accountStatus()) ?? .couldNotDetermine
    }

    /// Deletes the files a transport for `stateURL` keeps. Only for when none is running, such as leaving iCloud while
    /// it couldn't be reached.
    public static func deleteLocalFiles(stateURL: URL) {
        ICloudFiles.removeAll(stateURL: stateURL)
    }

    // MARK: Uploading

    /// The generation for this device's next bundle, saved before it's handed out (it only grows), or nil while the
    /// files can't be read.
    public func nextGeneration() -> UInt64? {
        guard engine() != nil else { return nil }
        return state.withLock { s in
            let generation = s.books.ledger.nextGeneration(now: Date())
            s.books.ledger.generation = generation
            persistLedger(s.books.ledger)
            return generation
        }
    }

    /// Uploads a sealed bundle (`ICloudRecords2.records(for:zoneID:)`: chunks, then the manifest), each record on top of
    /// its last known server copy. Chunks of an earlier, longer bundle of the same group and device are deleted. A bundle
    /// still on its way is replaced. Waits for this send; failures are logged, and CKSyncEngine retries the ones it can.
    public func upload(_ sealed: SealedBundle) async {
        guard let engine = engine() else {
            log.error("icloud upload skipped: sync files unavailable")
            return
        }
        let group = ICloudRecords2.hex(sealed.header.groupID)
        let device = sealed.header.deviceID.hex
        let fresh = ICloudRecords2.records(for: sealed, zoneID: zoneID)
        let byteCount = sealed.manifest.count + sealed.chunks.reduce(0) { $0 + $1.count }
        let planned: (chunkCount: Int, leftoverCount: Int) = scheduling.withLock { _ in
            let plan: (saves: [CKRecord.ID], deletes: [CKRecord.ID], dropped: [CKRecord.ID], needsZone: Bool) =
                state.withLock { s in
                    s.books.uploading()
                    let dropped = (s.outgoing?.unsaved.keys).map(Array.init) ?? []
                    var unsaved: [String: CKRecord] = [:]
                    for item in fresh {
                        let name = item.recordID.recordName
                        unsaved[name] = ICloudRecords2.rebased(item, onto: base(name, in: s))
                        s.failures[name] = nil
                    }
                    let leftovers = leftoverChunks(group: group, device: device, keeping: sealed.chunks.count, in: s)
                    s.outgoing = Outgoing(group: group, device: device, chunkCount: sealed.chunks.count,
                                          byteCount: byteCount, unsaved: unsaved, started: .now)
                    s.books.ledger.ownDevices.insert(device)
                    persistLedger(s.books.ledger)
                    let kept = Set(unsaved.keys)
                    return (fresh.map(\.recordID), leftovers.map(recordID),
                            dropped.filter { !kept.contains($0) }.map(recordID), !s.books.ledger.zoneReady)
                }
            if plan.needsZone {
                engine.state.add(pendingDatabaseChanges: [.saveZone(CKRecordZone(zoneID: zoneID))])
            }
            engine.state.remove(pendingRecordZoneChanges: plan.saves.map { .deleteRecord($0) }
                + plan.deletes.map { .saveRecord($0) } + plan.dropped.map { .saveRecord($0) })
            engine.state.add(pendingRecordZoneChanges: plan.saves.map { .saveRecord($0) }
                + plan.deletes.map { .deleteRecord($0) })
            return (sealed.chunks.count, plan.deletes.count)
        }
        log.info("icloud upload queued: \(planned.chunkCount) chunks, \(byteCount) bytes, \(planned.leftoverCount) leftover chunks to delete")
        await send(engine)
    }

    /// Puts up the group's epoch record (`EpochRecord.encoded()`, one per group, replacing the last) and waits for the
    /// server to confirm it. Throws if it isn't confirmed yet (CKSyncEngine keeps trying).
    public func publish(epoch: Data, groupID: Data) async throws {
        try await publish(saving: [ICloudRecords2.record(epoch: epoch, groupID: groupID, zoneID: zoneID)], deleting: [])
    }

    /// Puts up the group's recovery seals (the sync key's and the bank logins'), or deletes the one given as nil, and
    /// waits for the server. Throws if anything isn't confirmed yet.
    public func publish(recovery: Data?, banks: Data?, groupID: Data) async throws {
        let hex = ICloudRecords2.hex(groupID)
        var saves: [CKRecord] = []
        var deletes: [String] = []
        if let recovery {
            saves.append(ICloudRecords2.record(recovery: recovery, groupID: groupID, zoneID: zoneID))
        } else {
            deletes.append(ICloudRecords2.recoveryPrefix + hex)
        }
        if let banks {
            saves.append(ICloudRecords2.record(recoveryBanks: banks, groupID: groupID, zoneID: zoneID))
        } else {
            deletes.append(ICloudRecords2.recoveryBanksPrefix + hex)
        }
        try await publish(saving: saves, deleting: deletes)
    }

    private func publish(saving records: [CKRecord], deleting names: [String]) async throws {
        guard let engine = engine() else { throw DeviceSyncError.filesUnavailable }
        let saveIDs = records.map(\.recordID)
        let deleteIDs = names.map(recordID)
        scheduling.withLock { _ in
            let needsZone: Bool = state.withLock { s in
                for item in records {
                    let name = item.recordID.recordName
                    s.singles[name] = ICloudRecords2.rebased(item, onto: base(name, in: s))
                    s.failures[name] = nil
                }
                for name in names { s.singles[name] = nil }
                s.failedDeletes.asking(Set(names))
                return !s.books.ledger.zoneReady
            }
            if needsZone, !saveIDs.isEmpty {
                engine.state.add(pendingDatabaseChanges: [.saveZone(CKRecordZone(zoneID: zoneID))])
            }
            engine.state.remove(pendingRecordZoneChanges: saveIDs.map { .deleteRecord($0) }
                + deleteIDs.map { .saveRecord($0) })
            engine.state.add(pendingRecordZoneChanges: saveIDs.map { .saveRecord($0) } + deleteIDs.map { .deleteRecord($0) })
        }
        try await engine.sendChanges()
        // An engine replaced meanwhile (the account changed) sent in another account, or not at all: nothing confirmed.
        guard isCurrent(engine) else {
            log.error("icloud publish not confirmed: account changed")
            throw DeviceSyncError.connectionFailed
        }
        let unconfirmed = state.withLock { s in saveIDs.filter { s.singles[$0.recordName] != nil }.count }
        let pendingDeletes = pending(deletes: Set(deleteIDs), in: engine)
        // A delete dropped after a failure CKSyncEngine doesn't retry is no longer pending, but didn't happen.
        let deletesDone = state.withLock { $0.failedDeletes.confirms(Set(names), pendingLeft: pendingDeletes) }
        guard unconfirmed == 0, deletesDone else {
            let pendingCount = unconfirmed + pendingDeletes
            log.error("icloud publish not confirmed: \(pendingCount) records pending")
            throw DeviceSyncError.connectionFailed
        }
    }

    // MARK: Fetching and the inbox

    /// Fetches what changed in iCloud now. Returns whether a full fetch (one that read the whole zone) finished since
    /// the last call, so the caller can treat a missing epoch record as deleted.
    @discardableResult
    public func fetchNow() async throws -> Bool {
        guard let engine = engine() else { throw DeviceSyncError.filesUnavailable }
        state.withLock { $0.fetching += 1 }
        defer { state.withLock { $0.fetching -= 1 } }
        try await engine.fetchChanges()
        return state.withLock { s in s.books.deliveryOpen && s.books.takeFullFetch() }
    }

    /// What's whole in the inbox for one group: its epoch record first, then bundles, then the recovery seals. Empty
    /// until the running engine finished a fetch.
    public func ready(group: Data) -> [ICloudReady] {
        state.withLock { s in s.books.deliveryOpen ? s.books.inbox.ready(group: ICloudRecords2.hex(group)) : [] }
    }

    /// The recovery seals of every group in the inbox (for a restore, before this device has a group).
    public func recoverySeals() -> [Data] {
        state.withLock { s in
            guard s.books.deliveryOpen else { return [] }
            return s.books.inbox.ready().compactMap { if case .recovery(let d) = $0 { return d }; return nil }
        }
    }

    /// The rollback mark held for the device and group a bundle's header names.
    public func mark(for header: BundleHeader) -> SyncMark? {
        state.withLock { $0.books.inbox.mark(for: header) }
    }

    /// Raises the mark for the header's device and group. Only after the bundle opened and was merged.
    public func accept(_ header: BundleHeader) {
        state.withLock { s in
            s.books.inbox.accept(header)
            persistInbox(&s)
        }
    }

    /// Drops a bundle's pieces from the inbox: it was merged, or refused for good.
    public func consume(_ header: BundleHeader) {
        state.withLock { s in
            s.books.inbox.consume(group: ICloudRecords2.hex(header.groupID), device: header.deviceID.hex,
                                  chunkCount: header.chunkCount)
            persistInbox(&s)
        }
    }

    /// Drops every piece that isn't of `group` (and, for bundles, one of `members`). Marks stay.
    public func prune(keeping group: Data, members: Set<SyncDeviceID>) {
        state.withLock { s in
            let before = s.books.inbox.pieces.count
            s.books.inbox.prune(keeping: group, members: members)
            if s.books.inbox.pieces.count != before { persistInbox(&s) }
        }
    }

    /// Whether the zone holds `groupID`'s epoch record, as last fetched: unknown until a fetch finished since this
    /// transport started, or since a sign-out or a reset (`ICloudBooks.epochPresence`).
    public func epochRecordPresence(groupID: Data) -> EpochRecordPresence {
        state.withLock { $0.books.epochPresence(ofGroup: ICloudRecords2.hex(groupID)) }
    }

    /// What a fetch, a confirmed save or a look-up said of `groupID`'s epoch record since the last fetch began or this
    /// device's last upload: true there, false deleted, nil nothing (`ICloudBooks.epochHeard`).
    public func epochRecordHeard(groupID: Data) -> Bool? {
        state.withLock { $0.books.epochHeard[ICloudRecords2.hex(groupID)] }
    }

    /// Asks the server for `groupID`'s epoch record by its ID, with no fields (nothing of it is read): true if it's
    /// there. Not there (`unknownItem`), or the whole zone gone (`zoneNotFound`), is false, and the record counts as
    /// deleted from then on. Any other error is thrown and changes nothing.
    public func lookUpEpochRecord(groupID: Data) async throws -> Bool {
        guard engine() != nil else { throw DeviceSyncError.filesUnavailable }
        let name = ICloudRecords2.epochPrefix + ICloudRecords2.hex(groupID)
        let id = recordID(name)
        let found: Bool
        do {
            let database = CKContainer(identifier: ICloudChunks.containerID).privateCloudDatabase
            switch try await database.records(for: [id], desiredKeys: []).first(where: { $0.key == id })?.value {
            case .success?: found = true
            case .failure(let error)?: throw error
            case nil: throw DeviceSyncError.connectionFailed
            }
        } catch let error where Self.isGone(error) {
            found = false
        }
        state.withLock { s in
            if found {
                s.books.saw(name)
            } else {
                s.books.gone(name)
                persistInbox(&s)
            }
            _ = persistLedger(s.books.ledger)
        }
        return found
    }

    /// A look-up's answer that the record, or its whole zone, isn't on the server.
    static func isGone(_ error: Error) -> Bool {
        guard let error = error as? CKError else { return false }
        return error.code == .unknownItem || error.code == .zoneNotFound
    }

    /// The groups (hex) that hold at least one manifest or chunk in the zone, as last fetched.
    public func groupsWithBundles() -> Set<String> {
        state.withLock { s in
            Set(s.books.ledger.serverNames.compactMap { name -> String? in
                switch ICloudRecords2.parse(name: name) {
                case .manifest(let g, _)?, .chunk(let g, _, _)?: g
                default: nil
                }
            })
        }
    }

    /// The format of a manifest of `group` in the inbox that this version can't read, if there's one.
    public func newerFormat(group: Data) -> Int? {
        let hex = ICloudRecords2.hex(group)
        let manifests: [Data] = state.withLock { s in
            s.books.inbox.pieces.values.compactMap { piece in
                if case .manifest(hex, _, let payload) = piece { return payload }
                return nil
            }
        }
        for payload in manifests {
            if case DeviceSyncError.unsupportedVersion(let v)? = Result(catching: { try BundleSeal.header(ofManifest: payload) })
                .failureError { return v }
        }
        return nil
    }

    // MARK: Removing

    /// Leaving iCloud: deletes this device's own bundles (manifests and chunks), never the group's epoch record or
    /// recovery seals, then forgets everything this transport kept but the generation and marks, and stops. The next
    /// transport starts with a full fetch. Throws if iCloud couldn't be reached; nothing local is forgotten then.
    public func removeMyBundles() async throws {
        guard let engine = engine() else { throw DeviceSyncError.filesUnavailable }
        let names: Set<String> = state.withLock { s in
            var names = s.books.ledger.ownBundleNames()
            if let out = s.outgoing { names.formUnion(out.unsaved.keys) }
            s.outgoing = nil
            return names
        }
        try await delete(names, engine: engine)
        reset(restartEngine: false)
        log.info("icloud bundles removed: \(names.count) records")
    }

    /// Deletes every record of a group by its ID (32 lowercase hex characters): "Delete old copy". Throws if iCloud
    /// couldn't be reached or a deletion is still pending.
    public func removeRecords(groupID: String) async throws {
        guard let engine = engine() else { throw DeviceSyncError.filesUnavailable }
        let names: Set<String> = state.withLock { s in
            let known = Array(s.books.ledger.serverNames.union(s.books.inbox.pieces.keys).union(s.unsavedNames))
            let names = Set(ICloudRecords2.recordNames(ofGroup: groupID, among: known))
            if s.outgoing?.group == groupID { s.outgoing = nil }
            for name in names { s.singles[name] = nil }
            return names
        }
        try await delete(names, engine: engine)
        log.info("icloud group removed: \(names.count) records")
    }

    /// The device IDs this device has put bundles up under, as the ledger knows them (lowercase hex).
    public func ownDevices() -> Set<String> {
        state.withLock { $0.books.ledger.ownDevices }
    }

    /// Deletes `device`'s bundles (manifests and chunks, in any group) left in iCloud when leaving it couldn't delete
    /// them (final review, minor 1). Their names are known only from a fetch, so one runs first if none finished since
    /// this transport started. Returns how many were found and deleted (none there: 0), and throws if iCloud couldn't be
    /// reached, a delete failed or is still pending, or the account changed: the caller keeps it owed.
    @discardableResult
    public func removeBundles(device: String) async throws -> Int {
        guard let engine = engine() else { throw DeviceSyncError.filesUnavailable }
        try await fetchIfNeeded(for: engine)
        let names: Set<String> = state.withLock { s in
            Set(s.books.ledger.serverNames.union(s.books.ledger.systemFields.keys).filter { name in
                switch ICloudRecords2.parse(name: name) {
                case .manifest(_, let d)?, .chunk(_, let d, _)?: d == device
                default: false
                }
            })
        }
        try await delete(names, engine: engine)
        if !names.isEmpty { log.info("icloud old bundles removed: \(names.count) records") }
        return names.count
    }

    /// Runs a fetch if none finished since `engine` started, and throws unless `engine` is still the running one and a
    /// fetch finished: names known from another engine's fetch (another account's) say nothing about this one.
    private func fetchIfNeeded(for engine: CKSyncEngine) async throws {
        if !state.withLock({ $0.books.deliveryOpen }) { try await fetchNow() }
        guard isCurrent(engine), state.withLock({ $0.books.deliveryOpen }) else {
            throw DeviceSyncError.connectionFailed
        }
    }

    /// Whether the signed-in account holds either of `groupID`'s recovery seals, looked up by ID (a delete can't tell:
    /// one of a record that isn't there succeeds too). Throws on any error but "not there".
    public func recoverySealsFound(groupID: Data) async throws -> Bool {
        let hex = ICloudRecords2.hex(groupID)
        let ids = [ICloudRecords2.recoveryPrefix + hex, ICloudRecords2.recoveryBanksPrefix + hex].map(recordID)
        let database = CKContainer(identifier: ICloudChunks.containerID).privateCloudDatabase
        let results: [CKRecord.ID: Result<CKRecord, Error>]
        do {
            results = try await database.records(for: ids, desiredKeys: [])
        } catch let error where Self.isGone(error) {
            return false
        }
        var found = false
        for id in ids {
            switch results[id] {
            case .success?: found = true
            case .failure(let error)?: if !Self.isGone(error) { throw error }
            case nil: throw DeviceSyncError.connectionFailed
            }
        }
        return found
    }

    /// The signed-in iCloud account's user record name in this app's container, or nil if it can't be had now. Only
    /// to tell one account from another (`ICloudOwedDeletes.account`); never logged.
    public static func accountName() async -> String? {
        try? await CKContainer(identifier: ICloudChunks.containerID).userRecordID().recordName
    }

    /// Deletes `names` and waits for the server. Confirmed only if none is pending, none failed for good
    /// (`ICloudFailedDeletes`), and `engine` is still the running one (an account change replaces it).
    private func delete(_ names: Set<String>, engine: CKSyncEngine) async throws {
        guard !names.isEmpty else { return }
        let ids = names.sorted().map(recordID)
        scheduling.withLock { _ in
            state.withLock { $0.failedDeletes.asking(names) }
            engine.state.remove(pendingRecordZoneChanges: ids.map { .saveRecord($0) })
            engine.state.add(pendingRecordZoneChanges: ids.map { .deleteRecord($0) })
        }
        try await engine.sendChanges()
        guard isCurrent(engine) else {
            log.error("icloud removal not confirmed: account changed")
            throw DeviceSyncError.connectionFailed
        }
        let leftCount = pending(deletes: Set(ids), in: engine)
        guard state.withLock({ $0.failedDeletes.confirms(names, pendingLeft: leftCount) }) else {
            log.error("icloud removal incomplete: \(leftCount) deletions pending")
            throw DeviceSyncError.connectionFailed
        }
    }

    private func pending(deletes ids: Set<CKRecord.ID>, in engine: CKSyncEngine) -> Int {
        engine.state.pendingRecordZoneChanges.filter {
            if case .deleteRecord(let id) = $0 { return ids.contains(id) }
            return false
        }.count
    }

    // MARK: CKSyncEngineDelegate

    public func handleEvent(_ event: CKSyncEngine.Event, syncEngine: CKSyncEngine) async {
        guard isCurrent(syncEngine) else { return }
        switch event {
        case .stateUpdate(let update):
            saveEngineState(update.stateSerialization, from: syncEngine)
        case .accountChange(let change):
            handleAccountChange(change.changeType)
        case .fetchedDatabaseChanges(let changes):
            handleZoneDeletions(changes.deletions.map(\.zoneID))
        case .fetchedRecordZoneChanges(let changes):
            handleFetched(changes, engine: syncEngine)
        case .didFetchChanges:
            fetchFinished(syncEngine)
        case .sentDatabaseChanges(let sent):
            handleSentZones(sent)
        case .sentRecordZoneChanges(let sent):
            handleSent(sent, engine: syncEngine)
        case .didSendChanges:
            requeueDroppedSaves(syncEngine)
        case .willFetchChanges:
            state.withLock { $0.books.fetchStarting() }
        case .willFetchRecordZoneChanges, .didFetchRecordZoneChanges, .willSendChanges:
            break
        @unknown default:
            break
        }
    }

    /// The next records to send, in `ICloudChunks.sendOrder`. The batch is served from one snapshot of what this device
    /// is putting up, and a manifest goes only with every unsaved chunk of its bundle. A pending save whose record isn't
    /// held (from before a relaunch, or replaced) is removed rather than sent empty; if a newer upload had just queued
    /// it, `requeueDroppedSaves` restores it.
    public func nextRecordZoneChangeBatch(_ context: CKSyncEngine.SendChangesContext,
                                          syncEngine: CKSyncEngine) async -> CKSyncEngine.RecordZoneChangeBatch? {
        guard isCurrent(syncEngine) else { return nil }
        let scope = context.options.scope
        let pending = syncEngine.state.pendingRecordZoneChanges.filter { scope.contains($0) }
            .sorted { Self.sendOrder($0) < Self.sendOrder($1) }
        guard !pending.isEmpty else { return nil }
        let snapshot: (held: [String: CKRecord], manifest: String?, chunks: Set<String>) = state.withLock { s in
            var held = s.singles
            for (name, item) in s.outgoing?.unsaved ?? [:] { held[name] = item }
            let manifest = s.outgoing.map { ICloudRecords2.manifestName(group: $0.group, device: $0.device) }
            let chunks = Set((s.outgoing?.unsaved.keys).map(Array.init) ?? []).subtracting(manifest.map { [$0] } ?? [])
            return (held, manifest, chunks)
        }
        let batch = await CKSyncEngine.RecordZoneChangeBatch(pendingChanges: pending) { id in
            if id.zoneID.zoneName == ICloudChunks.zoneName, let item = snapshot.held[id.recordName] { return item }
            syncEngine.state.remove(pendingRecordZoneChanges: [.saveRecord(id)])
            return nil
        }
        guard var batch else { return nil }
        if let manifest = snapshot.manifest,
           let index = batch.recordsToSave.firstIndex(where: { $0.recordID.recordName == manifest }),
           !ICloudSending.manifestMayGo(unsavedChunks: snapshot.chunks,
                                        batch: Set(batch.recordsToSave.map(\.recordID.recordName))) {
            batch.recordsToSave.remove(at: index)
        }
        guard !batch.recordsToSave.isEmpty || !batch.recordIDsToDelete.isEmpty else { return nil }
        return batch
    }

    // MARK: Engine

    /// The running engine, made on first use after reading the ledger and inbox (once) and the engine state, or nil
    /// while any of those files is there but can't be read yet (the next call tries again). It's created under the
    /// lock, so its first events find it current.
    private func engine() -> CKSyncEngine? {
        state.withLock { s in
            if let engine = s.engine { return engine }
            let opening = ICloudFiles.open(stateURL: stateURL, engineState: StoredEngineState.self,
                                           books: s.loaded ? s.books : nil)
            guard case .start(let books, let stored, let startedOver) = opening.startup else {
                log.error("icloud not started, files unavailable: ledger \(opening.ledger.kind, privacy: .public) code \(opening.ledger.code), inbox \(opening.inbox.kind, privacy: .public) code \(opening.inbox.code), engine state \(opening.engineState.kind, privacy: .public) code \(opening.engineState.code)")
                return nil
            }
            if startedOver {
                s.forgetAll()
                s.books = books
                log.error("icloud files unreadable, deleted and started over: ledger \(opening.ledger.kind, privacy: .public), inbox \(opening.inbox.kind, privacy: .public), engine state \(opening.engineState.kind, privacy: .public)")
            } else if !s.loaded {
                s.books = books
            }
            s.loaded = true
            let database = CKContainer(identifier: ICloudChunks.containerID).privateCloudDatabase
            var configuration = CKSyncEngine.Configuration(database: database,
                                                           stateSerialization: stored?.serialization,
                                                           delegate: self)
            configuration.automaticallySync = true
            let engine = CKSyncEngine(configuration)
            s.books.engineStarted(fresh: stored == nil)
            s.engine = engine
            return engine
        }
    }

    private func isCurrent(_ engine: CKSyncEngine) -> Bool {
        state.withLock { $0.engine === engine }
    }

    private func send(_ engine: CKSyncEngine) async {
        do {
            try await engine.sendChanges()
        } catch {
            let code = Self.errorCode(error)
            log.error("icloud send failed, code \(code)")
        }
    }

    /// Saves the engine state, but only once the inbox and ledger are on disk: the state's change token moves past every
    /// record fetched so far, and a relaunch would never fetch them again.
    private func saveEngineState(_ serialization: CKSyncEngine.State.Serialization, from engine: CKSyncEngine) {
        state.withLock { s in
            guard s.engine === engine else { return }
            if !s.books.engineStateMaySave { persistInbox(&s) }
            guard s.books.engineStateMaySave, persistLedger(s.books.ledger) else {
                log.error("icloud engine state held back: inbox or ledger not on disk")
                return
            }
            do {
                try ICloudFiles.save(StoredEngineState(serialization: serialization), to: stateURL)
            } catch {
                log.error("icloud engine state not saved, code \((error as NSError).code)")
            }
        }
    }

    /// Forgets everything kept for iCloud but the generation and the marks, and replaces the files, so a relaunch can't
    /// load the old ones even if a write fails. The next engine starts with a full fetch. Then starts it if asked.
    private func reset(restartEngine: Bool) {
        state.withLock { s in
            s.engine = nil
            s.forgetAll()
            ICloudFiles.remove(stateURL)
            replaceBooks(&s)
        }
        if restartEngine { _ = engine() }
    }

    // MARK: Sending

    /// The ID pending changes use for one of this zone's records.
    private func recordID(_ name: String) -> CKRecord.ID {
        CKRecord.ID(recordName: name, zoneID: zoneID)
    }

    /// The last known server copy of a record of this device (ID, type and change tag only).
    private func base(_ name: String, in s: Running) -> CKRecord? {
        s.books.ledger.systemFields[name].flatMap(Self.record(fromSystemFields:))
    }

    /// Chunk indexes at or above `count` that this device's bundle in this group had, from what the server confirmed
    /// and what's on its way.
    private func leftoverChunks(group: String, device: String, keeping count: Int, in s: Running) -> [String] {
        var known = s.books.ledger.ownBundleNames()
        if let out = s.outgoing { known.formUnion(out.unsaved.keys) }
        return known.filter { name in
            guard case .chunk(group, device, let index)? = ICloudRecords2.parse(name: name) else { return false }
            return Int(index) >= count
        }.sorted()
    }

    private func handleSent(_ sent: CKSyncEngine.Event.SentRecordZoneChanges, engine: CKSyncEngine) {
        var needsZone = false
        var failureCodes: [Int] = []
        let finished: Outgoing? = state.withLock { s in
            for saved in sent.savedRecords where saved.recordID.zoneID.zoneName == ICloudChunks.zoneName {
                let name = saved.recordID.recordName
                let fields = Self.systemFields(of: saved)
                s.books.ledger.systemFields[name] = fields
                s.books.saw(name)
                guard let current = s.unsaved(name) else { continue }
                if let landed = ICloudRecords2.payload(of: saved), landed == ICloudRecords2.payload(of: current) {
                    s.setUnsaved(name, nil)
                    s.failures[name] = nil
                } else {
                    // An older copy of this name landed: the newer one goes on top of its change tag.
                    s.setUnsaved(name, ICloudRecords2.rebased(current, onto: Self.record(fromSystemFields: fields)))
                }
            }
            for failure in sent.failedRecordSaves where failure.record.recordID.zoneID.zoneName == ICloudChunks.zoneName {
                let name = failure.record.recordID.recordName
                let current = s.unsaved(name)
                switch failure.error.code {
                case .networkFailure, .networkUnavailable, .zoneBusy, .serviceUnavailable, .notAuthenticated,
                     .operationCancelled, .requestRateLimited:
                    continue  // CKSyncEngine keeps these pending and retries them itself.
                case .serverRecordChanged:
                    // The server's copy changed since the change tag sent: these values go on top of the server's copy.
                    if let server = failure.error.serverRecord {
                        let fields = Self.systemFields(of: server)
                        s.books.ledger.systemFields[name] = fields
                        if let current {
                            s.setUnsaved(name, ICloudRecords2.rebased(current, onto: Self.record(fromSystemFields: fields)))
                        }
                    }
                case .zoneNotFound:
                    needsZone = true
                    s.books.ledger.zoneReady = false
                    s.books.ledger.systemFields = [:]
                    if let current { s.setUnsaved(name, ICloudRecords2.rebased(current, onto: nil)) }
                case .unknownItem:
                    s.books.ledger.systemFields[name] = nil
                    if let current { s.setUnsaved(name, ICloudRecords2.rebased(current, onto: nil)) }
                case .batchRequestFailed:
                    continue  // Only another record of its batch failed: queued again, not counted.
                default:
                    failureCodes.append(failure.error.code.rawValue)
                }
                // CKSyncEngine dropped its pending change: `requeueDroppedSaves` queues it again, a limited number of
                // times.
                if current != nil { s.failures[name, default: 0] += 1 }
            }
            for id in sent.deletedRecordIDs where id.zoneID.zoneName == ICloudChunks.zoneName {
                s.books.gone(id.recordName)
                s.failedDeletes.deleted(id.recordName)
            }
            for (id, error) in sent.failedRecordDeletes where id.zoneID.zoneName == ICloudChunks.zoneName {
                // Gone already counts as deleted; CKSyncEngine retries some codes itself; any other drops the delete,
                // which is then never confirmed (final review, I1).
                switch s.failedDeletes.failed(id.recordName, code: error.code) {
                case .gone: s.books.gone(id.recordName)
                case .retried: break
                case .failed: failureCodes.append(error.code.rawValue)
                }
            }
            var done: Outgoing?
            if let out = s.outgoing, out.unsaved.isEmpty {
                s.outgoing = nil
                done = out
            }
            persistLedger(s.books.ledger)
            persistInbox(&s)
            return done
        }
        if needsZone { engine.state.add(pendingDatabaseChanges: [.saveZone(CKRecordZone(zoneID: zoneID))]) }
        requeueDroppedSaves(engine)
        for code in failureCodes { log.error("icloud record not sent, code \(code)") }
        if let finished {
            let elapsedMs = Int((ContinuousClock.now - finished.started) / .milliseconds(1))
            log.info("icloud uploaded: \(finished.chunkCount) chunks, \(finished.byteCount) bytes in \(elapsedMs) ms")
        }
    }

    /// Queues again every record this device is putting up that isn't confirmed saved and is no longer pending
    /// (`ICloudSending.savesToRequeue`). Runs after each batch result and at the end of each send. Idempotent.
    private func requeueDroppedSaves(_ engine: CKSyncEngine) {
        let pendingSaves = Set(engine.state.pendingRecordZoneChanges.compactMap { change -> String? in
            guard case .saveRecord(let id) = change, id.zoneID.zoneName == ICloudChunks.zoneName else { return nil }
            return id.recordName
        })
        let names: Set<String> = state.withLock { s in
            guard s.engine === engine else { return [] }
            return ICloudSending.savesToRequeue(unsaved: s.unsavedNames, pendingSaves: pendingSaves, failures: s.failures)
        }
        guard !names.isEmpty else { return }
        engine.state.add(pendingRecordZoneChanges: names.sorted().map { .saveRecord(recordID($0)) })
        log.info("icloud requeued \(names.count) records")
    }

    private func handleSentZones(_ sent: CKSyncEngine.Event.SentDatabaseChanges) {
        let codes: [Int] = state.withLock { s in
            if sent.savedZones.contains(where: { $0.zoneID.zoneName == ICloudChunks.zoneName }) {
                s.books.ledger.zoneReady = true
            }
            let failed = sent.failedZoneSaves.filter { $0.zone.zoneID.zoneName == ICloudChunks.zoneName }
            if !failed.isEmpty { s.books.ledger.zoneReady = false }
            persistLedger(s.books.ledger)
            return failed.map(\.error.code.rawValue)
        }
        for code in codes { log.error("icloud zone not saved, code \(code)") }
    }

    // MARK: Fetching

    /// Records that came in: every name is known from now on. This device's own manifests and chunks only keep their
    /// change tags; the group's single records keep theirs too (the main writes them) and go to the inbox; every other
    /// v2 record goes to the inbox. A record that doesn't read (an unknown type, a name off its layout, a payload over
    /// its cap) is dropped, and a v1 record is only a name, deleted at once (`deleteV1`).
    private func handleFetched(_ changes: CKSyncEngine.Event.FetchedRecordZoneChanges, engine: CKSyncEngine) {
        let (receivedCount, v1): (Int, Set<String>) = state.withLock { s in
            var received = 0
            var v1: Set<String> = []
            for modification in changes.modifications {
                let item = modification.record
                guard item.recordID.zoneID.zoneName == ICloudChunks.zoneName else { continue }
                let name = item.recordID.recordName
                s.books.saw(name)
                guard let piece = ICloudRecords2.piece(from: item) else {
                    s.books.inbox.remove(recordName: name)
                    continue
                }
                switch piece {
                case .legacy(let recordName):
                    v1.insert(recordName)
                    continue
                case .manifest(_, let device, _), .chunk(_, let device, _, _):
                    if s.books.ledger.ownDevices.contains(device) {
                        s.books.ledger.systemFields[name] = Self.systemFields(of: item)
                        continue
                    }
                case .epoch, .recovery, .recoveryBanks:
                    s.books.ledger.systemFields[name] = Self.systemFields(of: item)
                }
                if s.books.inbox.receive(piece) {
                    received += 1
                } else {
                    log.error("icloud record not kept: inbox full")
                }
            }
            for deletion in changes.deletions where deletion.recordID.zoneID.zoneName == ICloudChunks.zoneName {
                s.books.gone(deletion.recordID.recordName)
            }
            if s.fetching == 0, received > 0 { s.arrived = true }
            persistLedger(s.books.ledger)
            persistInbox(&s)
            return (received, v1)
        }
        deleteV1(v1, engine: engine)
        if receivedCount > 0 { log.info("icloud fetched \(receivedCount) records") }
    }

    /// The running engine finished a fetch, so it has checked the iCloud account: what's whole may be listed. After a
    /// full fetch, what it didn't see is gone. Every v1 record the zone is still known to hold is deleted again
    /// (`deleteV1`): one whose delete failed for good is tried once more.
    private func fetchFinished(_ engine: CKSyncEngine) {
        let (news, v1): (Bool, Set<String>) = state.withLock { s in
            guard s.engine === engine else { return (false, []) }
            s.books.fetchFinished()
            persistLedger(s.books.ledger)
            persistInbox(&s)
            defer { s.arrived = false }
            return (s.arrived && s.fetching == 0, s.books.ledger.v1Names())
        }
        deleteV1(v1, engine: engine)
        if news { onArrival() }
    }

    /// Puts a delete of each of `names` (v1 records) in the engine's pending changes, unless one is pending already. The
    /// engine sends it on its own (`automaticallySync`): a confirmed delete, or a record found gone, forgets the name
    /// (`handleSent`); one that fails for good leaves it known, for the next fetch. Nothing waits for it.
    private func deleteV1(_ names: Set<String>, engine: CKSyncEngine) {
        guard !names.isEmpty else { return }
        let ids: [CKRecord.ID] = scheduling.withLock { _ in
            guard isCurrent(engine) else { return [] }
            let pending = Set(engine.state.pendingRecordZoneChanges)
            let ids = names.sorted().map(recordID).filter { !pending.contains(.deleteRecord($0)) }
            engine.state.add(pendingRecordZoneChanges: ids.map { .deleteRecord($0) })
            return ids
        }
        if !ids.isEmpty { log.info("icloud v1 records being deleted: \(ids.count)") }
    }

    /// The sync zone was deleted, purged from iCloud settings, or reset along with the person's encrypted data. Every
    /// record in it is gone, the group's epoch record included.
    private func handleZoneDeletions(_ zones: [CKRecordZone.ID]) {
        guard zones.contains(where: { $0.zoneName == ICloudChunks.zoneName }) else { return }
        state.withLock { s in
            let open = s.books.deliveryOpen
            s.forgetAll()
            if open { s.books.fetchFinished() }
            replaceBooks(&s)
        }
        log.notice("icloud sync zone was deleted")
    }

    private func handleAccountChange(_ change: AccountChange) {
        switch change {
        case .signIn:
            state.withLock { s in
                s.books.ledger.zoneReady = false
                persistLedger(s.books.ledger)
            }
            log.notice("icloud account signed in")
        case .signOut, .switchAccounts:
            reset(restartEngine: true)
            log.notice("icloud account signed out or switched; local iCloud state forgotten")
        @unknown default:
            reset(restartEngine: true)
            log.notice("icloud account changed; local iCloud state forgotten")
        }
        onAccountChange(change)
    }

    // MARK: Helpers

    @discardableResult
    private func persistLedger(_ ledger: ICloudUploadLedger) -> Bool {
        do {
            try ICloudFiles.save(ledger, to: ledgerURL)
            return true
        } catch {
            log.error("icloud ledger not saved, code \((error as NSError).code)")
            return false
        }
    }

    /// Writes the emptied books after a wipe; the old files are deleted first (`ICloudFiles.replaceBooks`).
    private func replaceBooks(_ s: inout Running) {
        let failed = ICloudFiles.replaceBooks(with: s.books, ledgerURL: ledgerURL, inboxURL: inboxURL)
        s.books.inboxWritten(failed.inboxError == nil)
        if let code = failed.ledgerError { log.error("icloud ledger not saved, code \(code)") }
        if let code = failed.inboxError { log.error("icloud inbox not saved, code \(code)") }
    }

    /// Writes the inbox and records whether it's on disk, which gates saving the engine state.
    private func persistInbox(_ s: inout Running) {
        do {
            try ICloudFiles.save(s.books.inbox, to: inboxURL)
            s.books.inboxWritten(true)
        } catch {
            s.books.inboxWritten(false)
            log.error("icloud inbox not saved, code \((error as NSError).code)")
        }
    }

    private static func sendOrder(_ change: CKSyncEngine.PendingRecordZoneChange) -> (Int, Int) {
        switch change {
        case .saveRecord(let id): ICloudChunks.sendOrder(id.recordName, isSave: true)
        case .deleteRecord(let id): ICloudChunks.sendOrder(id.recordName, isSave: false)
        @unknown default: (5, 0)
        }
    }

    private static func systemFields(of item: CKRecord) -> Data {
        let coder = NSKeyedArchiver(requiringSecureCoding: true)
        item.encodeSystemFields(with: coder)
        coder.finishEncoding()
        return coder.encodedData
    }

    private static func record(fromSystemFields data: Data) -> CKRecord? {
        guard let coder = try? NSKeyedUnarchiver(forReadingFrom: data) else { return nil }
        coder.requiresSecureCoding = true
        defer { coder.finishDecoding() }
        return CKRecord(coder: coder)
    }

    private static func errorCode(_ error: any Error) -> Int {
        (error as? CKError)?.code.rawValue ?? (error as NSError).code
    }
}

private extension Result {
    var failureError: Failure? {
        if case .failure(let e) = self { return e }
        return nil
    }
}
