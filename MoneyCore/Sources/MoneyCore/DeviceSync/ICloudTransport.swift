import CloudKit
import Foundation
import os
import Synchronization

private let log = Logger(subsystem: "com.example.money", category: "devicesync")

/// Sync over the person's own iCloud: the private CloudKit database of container `iCloud.com.example.money`, zone
/// `DeviceSync`, driven by CKSyncEngine (which also wakes the app with pushes when the other device uploads).
///
/// - `upload(_:)` puts this device's latest bundle up as chunk records and a manifest (`ICloudChunks`), every byte in
///   `encryptedValues`: end-to-end encrypted only with Advanced Data Protection on; otherwise Apple holds the keys.
/// - When the other device's manifest and every chunk of its generation are in and the SHA-256 matches, the bundle is
///   handed to `onRemoteBundle`, once per new generation in a run, and never before the running engine finished a
///   fetch (so after it checked the iCloud account). That runs on its own task, never inside a CKSyncEngine callback,
///   so it may call back into this transport. It counts as delivered only once the app calls `acknowledge(_:)` with
///   its `Handover` (merged, or replaced by a newer one): until then its pieces stay on disk, and a relaunch hands it
///   over again (at-least-once).
///
/// Files, all next to `stateURL`, with the store's protection class (`completeFileProtectionUntilFirstUserAuthentication`)
/// and excluded from backup: the CKSyncEngine state, the upload ledger (`-upload.bin`: last uploaded SHA-256, its chunk
/// count, the generation, this device's record change tags) and the inbox (`-inbox.bin`: the other device's records
/// until its bundle is whole). If any of them is there but can't be read yet (an iPhone not unlocked since it started),
/// nothing starts: `upload` logs and returns, `fetchNow` and `removeMyRecords` throw `.filesUnavailable`, and each
/// later call tries again. If one was read but doesn't decode, all three are deleted and sync starts over from nothing
/// (`ICloudBooks.startup`). Record contents of an upload live only in memory: after a relaunch the pending saves for
/// them are dropped and the next cycle uploads afresh.
///
/// The app needs the iCloud (CloudKit) capability with this container, or CloudKit stops the process when the engine
/// or `accountStatus()` touches the container.
public final class ICloudTransport: CKSyncEngineDelegate, @unchecked Sendable {
    public typealias AccountChange = CKSyncEngine.Event.AccountChange.ChangeType

    private let deviceID: String
    private let role: DeviceRole
    private let stateURL: URL
    private let ledgerURL: URL
    private let inboxURL: URL
    private let zoneID = ICloudChunks.zoneID()
    private let onAccountChange: @Sendable (AccountChange) -> Void
    private let onRemoteBundle: @Sendable (Data, Handover) async -> Void
    private let state = Mutex(Running())
    /// Held while an upload or removal changes the engine's pending records, so two of them can't interleave.
    private let scheduling = Mutex(())

    /// One bundle being uploaded by this process.
    private struct Outgoing {
        var sha: Data
        var generation: Int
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
        /// The generation of each record as last handed to CKSyncEngine, to tell a save of a superseded bundle from the
        /// current one's if the server's copy doesn't carry it.
        var handedOut: [String: Int] = [:]
        /// Failures CKSyncEngine doesn't retry, per record of the bundle being uploaded (see `ICloudSending`).
        var failures: [String: Int] = [:]
        var delivering = false
        /// Bumped whenever local state is wiped, so a delivery that started before can't mark the new inbox.
        var epoch = 0

        /// After a sign-out, an account switch, a deleted zone or removed records.
        mutating func forgetAll() {
            books.forgetAll()
            outgoing = nil
            handedOut = [:]
            failures = [:]
            epoch += 1
        }
    }

    /// Names a bundle handed to `onRemoteBundle`, for `acknowledge(_:)`. One from before local state was wiped (an
    /// account switch, removed records) acknowledges nothing.
    public struct Handover: Sendable, Hashable {
        let deviceID: String
        let generation: Int
        let epoch: Int
    }

    private struct StoredEngineState: Codable {
        var serialization: CKSyncEngine.State.Serialization
    }

    /// Starts the sync engine right away on a background task, so pushes from the other device are handled from launch
    /// on. Nothing is read from disk on the caller's thread.
    /// - Parameters:
    ///   - onAccountChange: called on an iCloud sign-in, sign-out or account switch, after this transport reacted to it
    ///     (on a sign-out or a switch it has already forgotten its state and caches). Given here, so no event at launch
    ///     can come before it.
    ///   - onRemoteBundle: gets each new whole bundle from the other device, with the handover to acknowledge once the
    ///     app is done with it. Not acknowledged, it isn't handed over again in this run, but is after a relaunch.
    public init(deviceID: String, role: DeviceRole, stateURL: URL,
                onAccountChange: @escaping @Sendable (AccountChange) -> Void = { _ in },
                onRemoteBundle: @escaping @Sendable (Data, Handover) async -> Void) {
        self.deviceID = deviceID
        self.role = role
        self.stateURL = stateURL
        self.ledgerURL = ICloudFiles.sibling(of: stateURL, "upload")
        self.inboxURL = ICloudFiles.sibling(of: stateURL, "inbox")
        self.onAccountChange = onAccountChange
        self.onRemoteBundle = onRemoteBundle
        // No delivery here: a bundle kept from before a quit waits for the engine's first fetch, which comes after it
        // checked the account.
        Task.detached { [self] in _ = engine() }
    }

    public static func accountStatus() async -> CKAccountStatus {
        (try? await CKContainer(identifier: ICloudChunks.containerID).accountStatus()) ?? .couldNotDetermine
    }

    /// Deletes the files a transport for `stateURL` keeps. Only for when none is running, such as turning sync off
    /// while `removeMyRecords()` couldn't reach iCloud.
    public static func deleteLocalFiles(stateURL: URL) {
        ICloudFiles.removeAll(stateURL: stateURL)
    }

    // MARK: Public calls

    /// Uploads this device's bundle, unless it's the one last uploaded (same SHA-256) or already on its way. Chunk
    /// records left over from an earlier, longer bundle are deleted. Waits for this send; failures are logged, and
    /// CKSyncEngine retries the ones it can.
    public func upload(_ bundle: Data) async {
        guard !bundle.isEmpty else { return }
        guard let engine = engine() else {
            log.error("icloud upload skipped: sync files unavailable")
            return
        }
        let sha = ICloudChunks.sha256(bundle)
        let planned: (chunkCount: Int, leftoverCount: Int)? = scheduling.withLock { _ in
            let plan = state.withLock { s in plan(bundle, sha: sha, in: &s) }
            guard let plan else { return nil }
            if plan.needsZone {
                engine.state.add(pendingDatabaseChanges: [.saveZone(CKRecordZone(zoneID: zoneID))])
            }
            engine.state.remove(pendingRecordZoneChanges: plan.saves.map { .deleteRecord($0) }
                + plan.deletes.map { .saveRecord($0) })
            engine.state.add(pendingRecordZoneChanges: plan.saves.map { .saveRecord($0) }
                + plan.deletes.map { .deleteRecord($0) })
            return (plan.chunkCount, plan.deletes.count)
        }
        if let planned {
            log.info("icloud upload queued: \(planned.chunkCount) chunks, \(bundle.count) bytes, \(planned.leftoverCount) leftover chunks to delete")
        }
        do {
            try await engine.sendChanges()
        } catch {
            let code = Self.errorCode(error)
            log.error("icloud send failed, code \(code)")
        }
    }

    /// Fetches what changed in iCloud now. A bundle that this completes is handed to `onRemoteBundle` on its own task,
    /// which may still be running when this returns.
    public func fetchNow() async throws {
        guard let engine = engine() else { throw DeviceSyncError.filesUnavailable }
        try await engine.fetchChanges()
        scheduleDelivery()
    }

    /// Deletes this device's records from iCloud (the other device's stay), then forgets everything this transport kept
    /// and stops its engine. Throws if iCloud couldn't be reached or a deletion is still pending; nothing local is
    /// forgotten then.
    public func removeMyRecords() async throws {
        guard let engine = engine() else { throw DeviceSyncError.filesUnavailable }
        let ids: [CKRecord.ID] = scheduling.withLock { _ in
            let names = state.withLock { s in
                let chunks = s.books.ledger.leftoverChunkIndices(deviceID: deviceID, newCount: 0,
                                                                 inFlightCount: s.outgoing?.chunkCount ?? 0)
                s.outgoing = nil
                return chunks.map { ICloudChunks.chunkName(deviceID: deviceID, index: $0) }
                    + [ICloudChunks.manifestName(deviceID: deviceID)]
            }
            let ids = names.map(recordID)
            engine.state.remove(pendingRecordZoneChanges: ids.map { .saveRecord($0) })
            engine.state.add(pendingRecordZoneChanges: ids.map { .deleteRecord($0) })
            return ids
        }
        try await engine.sendChanges(CKSyncEngine.SendChangesOptions(scope: .recordIDs(ids)))
        let wanted = Set(ids)
        let left = engine.state.pendingRecordZoneChanges.filter {
            if case .deleteRecord(let id) = $0 { return wanted.contains(id) }
            return false
        }
        guard left.isEmpty else {
            log.error("icloud removal incomplete: \(left.count) deletions pending")
            throw DeviceSyncError.connectionFailed
        }
        reset(restartEngine: false)
        log.info("icloud records removed: \(ids.count) records")
    }

    /// The app is done with a bundle it was handed (merged it, or a newer one replaced it): it's delivered from now on,
    /// on disk too, and its pieces go. Safe to call more than once; one from before a wipe does nothing.
    public func acknowledge(_ handover: Handover) {
        state.withLock { s in
            guard s.epoch == handover.epoch else { return }
            s.books.acknowledge(deviceID: handover.deviceID, generation: handover.generation)
            persistInbox(&s)
        }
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
            handleFetched(changes)
        case .didFetchChanges:
            openDeliveries(after: syncEngine)
        case .sentDatabaseChanges(let sent):
            handleSentZones(sent)
        case .sentRecordZoneChanges(let sent):
            handleSent(sent, engine: syncEngine)
        case .didSendChanges:
            requeueDroppedSaves(syncEngine)
        case .willFetchChanges, .willFetchRecordZoneChanges, .didFetchRecordZoneChanges, .willSendChanges:
            break
        @unknown default:
            break
        }
    }

    /// The next records to send: chunk saves in order, then deletions, then the manifest. The whole batch is served
    /// from one snapshot of the bundle being uploaded, so an upload that lands meanwhile can't mix generations into it,
    /// and the manifest goes only if every unsaved chunk of its generation is in the batch with that generation. A
    /// pending save whose record isn't in the snapshot (from before a relaunch, or replaced by a newer bundle) is
    /// removed rather than sent empty; if a newer upload had just queued it, `requeueDroppedSaves` restores it.
    public func nextRecordZoneChangeBatch(_ context: CKSyncEngine.SendChangesContext,
                                          syncEngine: CKSyncEngine) async -> CKSyncEngine.RecordZoneChangeBatch? {
        guard isCurrent(syncEngine) else { return nil }
        let scope = context.options.scope
        let pending = syncEngine.state.pendingRecordZoneChanges.filter { scope.contains($0) }
            .sorted { Self.sendOrder($0) < Self.sendOrder($1) }
        guard !pending.isEmpty else { return nil }
        let snapshot: (generation: Int, held: [String: CKRecord])? = state.withLock { s in
            s.outgoing.map { ($0.generation, $0.unsaved) }
        }
        let held = snapshot?.held ?? [:]
        let batch = await CKSyncEngine.RecordZoneChangeBatch(pendingChanges: pending) { id in
            if id.zoneID.zoneName == ICloudChunks.zoneName, let item = held[id.recordName] { return item }
            syncEngine.state.remove(pendingRecordZoneChanges: [.saveRecord(id)])
            return nil
        }
        guard var batch else { return nil }
        let manifest = ICloudChunks.manifestName(deviceID: deviceID)
        if let index = batch.recordsToSave.firstIndex(where: { $0.recordID.recordName == manifest }) {
            let entries = batch.recordsToSave.map { (name: $0.recordID.recordName, generation: Self.generation(of: $0)) }
            let mayGo = ICloudSending.manifestMayGo(manifestGeneration: Self.generation(of: batch.recordsToSave[index]),
                                                    snapshotGeneration: snapshot?.generation ?? .min,
                                                    unsavedChunks: Set(held.keys.filter { $0 != manifest }),
                                                    batch: entries)
            if !mayGo { batch.recordsToSave.remove(at: index) }
        }
        guard !batch.recordsToSave.isEmpty || !batch.recordIDsToDelete.isEmpty else { return nil }
        if let generation = snapshot?.generation {
            let names = batch.recordsToSave.map(\.recordID.recordName)
            state.withLock { s in
                for name in names { s.handedOut[name] = generation }
            }
        }
        return batch
    }

    // MARK: Engine

    /// The running engine, made on first use after reading the ledger and inbox (once) and the engine state, or nil
    /// while any of those files is there but can't be read yet (the next call tries again). A file that doesn't decode
    /// makes it start over from nothing (`ICloudBooks.startup`). It's created under the lock, so its first events find
    /// it current.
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
                log.error("icloud files damaged, deleted and started over: ledger \(opening.ledger.kind, privacy: .public), inbox \(opening.inbox.kind, privacy: .public), engine state \(opening.engineState.kind, privacy: .public)")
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
            s.books.engineStarted()
            s.engine = engine
            return engine
        }
    }

    private func isCurrent(_ engine: CKSyncEngine) -> Bool {
        state.withLock { $0.engine === engine }
    }

    /// Saves the engine state, but only once the inbox is on disk: the state's change token moves past every record
    /// fetched so far, and a relaunch would never fetch them again.
    private func saveEngineState(_ serialization: CKSyncEngine.State.Serialization, from engine: CKSyncEngine) {
        state.withLock { s in
            guard s.engine === engine else { return }
            if !s.books.engineStateMaySave { persistInbox(&s) }
            guard s.books.engineStateMaySave else {
                log.error("icloud engine state held back: inbox not on disk")
                return
            }
            do {
                try ICloudFiles.save(StoredEngineState(serialization: serialization), to: stateURL)
            } catch {
                log.error("icloud engine state not saved, code \((error as NSError).code)")
            }
        }
    }

    /// Forgets everything kept for iCloud (the engine state, the inbox and the ledger, all but its generation number,
    /// which only grows) and replaces the files, so a relaunch can't load the old ones even if a write fails. Then
    /// starts a fresh engine if asked.
    private func reset(restartEngine: Bool) {
        state.withLock { s in
            s.engine = nil
            s.forgetAll()
            ICloudFiles.remove(stateURL)
            replaceBooks(&s)
        }
        if restartEngine { _ = engine() }
    }

    // MARK: Upload

    private struct Plan {
        var saves: [CKRecord.ID]
        var deletes: [CKRecord.ID]
        var chunkCount: Int
        var needsZone: Bool
    }

    /// Under the lock: the new bundle's records (each on top of its last known server copy, so saving it updates that
    /// copy) and the leftover chunks to delete, or nil if this bundle is already up. The bundle already on its way has
    /// its unsaved records queued again and its failure counts cleared. A bundle equal to the last one uploaded still
    /// goes up if a different one is on its way, since that one would overwrite it.
    private func plan(_ bundle: Data, sha: Data, in s: inout Running) -> Plan? {
        if let out = s.outgoing, out.sha == sha {
            s.failures = [:]
            return Plan(saves: out.unsaved.keys.map(recordID), deletes: [], chunkCount: out.chunkCount,
                        needsZone: !s.books.ledger.zoneReady)
        }
        if s.outgoing == nil, s.books.ledger.uploadedSHA == sha { return nil }
        let generation = s.books.ledger.nextGeneration(now: Date())
        s.books.ledger.generation = generation
        let fresh = ICloudChunks.records(for: bundle, deviceID: deviceID, role: role, generation: generation,
                                         zoneID: zoneID)
        let chunkCount = fresh.count - 1
        let leftovers = s.books.ledger.leftoverChunkIndices(deviceID: deviceID, newCount: chunkCount,
                                                            inFlightCount: s.outgoing?.chunkCount ?? 0)
        var unsaved: [String: CKRecord] = [:]
        for item in fresh {
            let name = item.recordID.recordName
            unsaved[name] = Self.rebased(item, onto: s.books.ledger.systemFields[name])
        }
        s.outgoing = Outgoing(sha: sha, generation: generation, chunkCount: chunkCount, byteCount: bundle.count,
                              unsaved: unsaved, started: .now)
        s.failures = [:]
        persistLedger(s.books.ledger)
        return Plan(saves: fresh.map(\.recordID),
                    deletes: leftovers.map { recordID(ICloudChunks.chunkName(deviceID: deviceID, index: $0)) },
                    chunkCount: chunkCount, needsZone: !s.books.ledger.zoneReady)
    }

    /// The ID pending changes use for one of this zone's records.
    private func recordID(_ name: String) -> CKRecord.ID {
        CKRecord.ID(recordName: name, zoneID: zoneID)
    }

    private func handleSent(_ sent: CKSyncEngine.Event.SentRecordZoneChanges, engine: CKSyncEngine) {
        var needsZone = false
        var failureCodes: [Int] = []
        let finished: Outgoing? = state.withLock { s in
            for saved in sent.savedRecords where isMine(saved.recordID) {
                let name = saved.recordID.recordName
                let fields = Self.systemFields(of: saved)
                s.books.ledger.systemFields[name] = fields
                let generation = Self.generation(of: saved) ?? s.handedOut[name]
                if let out = s.outgoing, generation == out.generation {
                    s.outgoing?.unsaved[name] = nil
                    s.failures[name] = nil
                } else if let current = s.outgoing?.unsaved[name] {
                    // An older bundle's save of this name landed: the newer copy goes on top of its change tag.
                    s.outgoing?.unsaved[name] = Self.rebased(current, onto: fields)
                }
            }
            for failure in sent.failedRecordSaves where isMine(failure.record.recordID) {
                let name = failure.record.recordID.recordName
                let current = s.outgoing?.unsaved[name]
                switch failure.error.code {
                case .networkFailure, .networkUnavailable, .zoneBusy, .serviceUnavailable, .notAuthenticated,
                     .operationCancelled, .requestRateLimited:
                    continue  // CKSyncEngine keeps these pending and retries them itself.
                case .serverRecordChanged:
                    // The server's copy changed since the change tag sent (a save this process didn't hear back
                    // from, or one from before a relaunch): save these values on top of the server's copy.
                    if let server = failure.error.serverRecord {
                        s.books.ledger.systemFields[name] = Self.systemFields(of: server)
                        if let current {
                            Self.copyValues(from: current, onto: server)
                            s.outgoing?.unsaved[name] = server
                        }
                    }
                case .zoneNotFound:
                    needsZone = true
                    s.books.ledger.zoneReady = false
                    s.books.ledger.systemFields = [:]
                    if let current { s.outgoing?.unsaved[name] = Self.unsavedCopy(of: current) }
                case .unknownItem:
                    s.books.ledger.systemFields[name] = nil
                    if let current { s.outgoing?.unsaved[name] = Self.unsavedCopy(of: current) }
                case .batchRequestFailed:
                    continue  // Only another record of its batch failed: queued again, not counted.
                default:
                    failureCodes.append(failure.error.code.rawValue)
                }
                // CKSyncEngine dropped its pending change: `requeueDroppedSaves` queues it again, a limited number of
                // times for this bundle.
                if current != nil { s.failures[name, default: 0] += 1 }
            }
            for id in sent.deletedRecordIDs where isMine(id) {
                s.books.ledger.systemFields[id.recordName] = nil
            }
            for (id, error) in sent.failedRecordDeletes where isMine(id) {
                switch error.code {
                case .unknownItem, .zoneNotFound:
                    s.books.ledger.systemFields[id.recordName] = nil
                case .networkFailure, .networkUnavailable, .zoneBusy, .serviceUnavailable, .notAuthenticated,
                     .operationCancelled, .requestRateLimited, .batchRequestFailed:
                    break
                default:
                    failureCodes.append(error.code.rawValue)
                }
            }
            var done: Outgoing?
            if let out = s.outgoing, out.unsaved.isEmpty {
                s.books.ledger.uploadedSHA = out.sha
                s.books.ledger.uploadedChunkCount = out.chunkCount
                s.outgoing = nil
                s.failures = [:]
                done = out
            }
            persistLedger(s.books.ledger)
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

    /// Queues again every record of the bundle being uploaded that isn't confirmed saved and is no longer pending
    /// (`ICloudSending.savesToRequeue`). Runs after each batch result and at the end of each send. Idempotent.
    private func requeueDroppedSaves(_ engine: CKSyncEngine) {
        let pendingSaves = Set(engine.state.pendingRecordZoneChanges.compactMap { change -> String? in
            guard case .saveRecord(let id) = change, id.zoneID.zoneName == ICloudChunks.zoneName else { return nil }
            return id.recordName
        })
        let names: Set<String> = state.withLock { s in
            guard s.engine === engine, let out = s.outgoing else { return [] }
            return ICloudSending.savesToRequeue(unsaved: Set(out.unsaved.keys), pendingSaves: pendingSaves,
                                                failures: s.failures)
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

    // MARK: Fetch and delivery

    private func handleFetched(_ changes: CKSyncEngine.Event.FetchedRecordZoneChanges) {
        let receivedCount: Int = state.withLock { s in
            var received = 0
            var inboxChanged = false
            var ledgerChanged = false
            for modification in changes.modifications {
                let item = modification.record
                guard item.recordID.zoneID.zoneName == ICloudChunks.zoneName else { continue }
                let name = item.recordID.recordName
                if isMine(item.recordID) {
                    // This device's own record: never delivered, but its change tag keeps the next save from colliding.
                    s.books.ledger.systemFields[name] = Self.systemFields(of: item)
                    ledgerChanged = true
                    continue
                }
                inboxChanged = true
                if let piece = ICloudChunks.piece(from: item) {
                    s.books.inbox.receive(piece, ownDeviceID: deviceID)
                    received += 1
                } else {
                    s.books.inbox.pieces[name] = nil
                }
            }
            for deletion in changes.deletions where deletion.recordID.zoneID.zoneName == ICloudChunks.zoneName {
                if isMine(deletion.recordID) {
                    s.books.ledger.systemFields[deletion.recordID.recordName] = nil
                    ledgerChanged = true
                } else {
                    s.books.inbox.remove(recordName: deletion.recordID.recordName)
                    inboxChanged = true
                }
            }
            if ledgerChanged { persistLedger(s.books.ledger) }
            if inboxChanged { persistInbox(&s) }
            return received
        }
        if receivedCount > 0 { log.info("icloud fetched \(receivedCount) records from the other device") }
        scheduleDelivery()
    }

    /// The running engine finished a fetch, so it has checked the iCloud account: whole bundles may go to the app.
    private func openDeliveries(after engine: CKSyncEngine) {
        state.withLock { s in
            guard s.engine === engine else { return }
            s.books.fetchFinished()
        }
        scheduleDelivery()
    }

    /// The sync zone was deleted, purged from iCloud settings, or reset along with the person's encrypted data. Nothing
    /// kept for it is valid any more; the next upload creates the zone again and sends the bundle afresh.
    private func handleZoneDeletions(_ zones: [CKRecordZone.ID]) {
        guard zones.contains(where: { $0.zoneName == ICloudChunks.zoneName }) else { return }
        state.withLock { s in
            s.forgetAll()
            replaceBooks(&s)
        }
        log.notice("icloud sync zone was deleted; the next upload recreates it")
    }

    private func handleAccountChange(_ change: AccountChange) {
        switch change {
        case .signIn:
            // Upload afresh on the next cycle, into a zone that may not exist yet in this account.
            state.withLock { s in
                s.books.ledger.zoneReady = false
                s.books.ledger.uploadedSHA = nil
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

    /// Starts handing whole bundles to `onRemoteBundle` unless that's already running or the delivery gate is still
    /// closed. Deliveries run one at a time on their own task, outside any CKSyncEngine callback. A generation handed
    /// over isn't handed over again in this run; it's marked delivered (and its pieces dropped) only when the app
    /// acknowledges it, so a quit before the app merged it delivers it again after relaunch.
    private func scheduleDelivery() {
        let start = state.withLock { s in
            guard !s.delivering, s.books.deliveryOpen else { return false }
            s.delivering = true
            return true
        }
        guard start else { return }
        Task { await self.drainDeliveries() }
    }

    private func drainDeliveries() async {
        while true {
            let next: (delivery: ICloudDelivery, epoch: Int)? = state.withLock { s in
                if let ready = s.books.nextDelivery(ownDeviceID: deviceID) { return (ready, s.epoch) }
                s.delivering = false
                return nil
            }
            guard let next else { return }
            let started = ContinuousClock.now
            let handover = Handover(deviceID: next.delivery.deviceID, generation: next.delivery.generation,
                                    epoch: next.epoch)
            await onRemoteBundle(next.delivery.data, handover)
            let elapsedMs = Int((ContinuousClock.now - started) / .milliseconds(1))
            state.withLock { s in
                // Local state was wiped meanwhile (account change, records removed): don't mark the new books.
                guard s.epoch == next.epoch else { return }
                s.books.handedOver(deviceID: next.delivery.deviceID, generation: next.delivery.generation)
            }
            let byteCount = next.delivery.data.count
            log.info("icloud bundle handed over: \(byteCount) bytes, handled in \(elapsedMs) ms")
        }
    }

    // MARK: Helpers

    private func isMine(_ id: CKRecord.ID) -> Bool {
        id.zoneID.zoneName == ICloudChunks.zoneName && ICloudChunks.owner(ofRecordName: id.recordName) == deviceID
    }

    private func persistLedger(_ ledger: ICloudUploadLedger) {
        do {
            try ICloudFiles.save(ledger, to: ledgerURL)
        } catch {
            log.error("icloud upload ledger not saved, code \((error as NSError).code)")
        }
    }

    /// Writes the emptied books after a wipe; the old files are deleted first (`ICloudFiles.replaceBooks`).
    private func replaceBooks(_ s: inout Running) {
        let failed = ICloudFiles.replaceBooks(with: s.books, ledgerURL: ledgerURL, inboxURL: inboxURL)
        s.books.inboxWritten(failed.inboxError == nil)
        if let code = failed.ledgerError { log.error("icloud upload ledger not saved, code \(code)") }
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
        @unknown default: (4, 0)
        }
    }

    /// The generation in a record's encrypted values.
    private static func generation(of item: CKRecord) -> Int? {
        item.encryptedValues[ICloudChunks.Field.generation]
    }

    /// `fresh`'s values on top of the last known server copy of the record (its ID and change tag only), or `fresh`
    /// itself when there's none.
    private static func rebased(_ fresh: CKRecord, onto systemFields: Data?) -> CKRecord {
        guard let systemFields, let base = record(fromSystemFields: systemFields),
              base.recordID.recordName == fresh.recordID.recordName, base.recordType == fresh.recordType else {
            return fresh
        }
        copyValues(from: fresh, onto: base)
        return base
    }

    /// A copy with no server metadata, for when the server's copy is gone.
    private static func unsavedCopy(of item: CKRecord) -> CKRecord {
        let copy = CKRecord(recordType: item.recordType, recordID: item.recordID)
        copyValues(from: item, onto: copy)
        return copy
    }

    /// Copies every encrypted value. These records have no other fields.
    private static func copyValues(from source: CKRecord, onto target: CKRecord) {
        for key in source.encryptedValues.allKeys() {
            let value: (any CKRecordValueProtocol)? = source.encryptedValues[key]
            target.encryptedValues[key] = value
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
