import CloudKit
import Foundation
import Testing
@testable import MoneyCore

/// The v2 transport's bookkeeping (Task 16): the ledger, the books, the files and the sending rules, in memory and in
/// temporary files. No CloudKit servers. The records and the inbox themselves are `DeviceSyncICloudV2Tests`'.
@Suite struct DeviceSyncICloudTests {
    static let group = String(repeating: "a", count: 32)
    static let other = String(repeating: "b", count: 32)
    static let me = String(repeating: "1", count: 32)
    static let them = String(repeating: "2", count: 32)

    func tempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("icloud-v2-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    // MARK: The ledger

    @Test func generationsOnlyGrow() {
        let t = Date(timeIntervalSince1970: 1_800_000_000)
        var ledger = ICloudUploadLedger()
        let first = ledger.nextGeneration(now: t)
        #expect(first == 1_800_000_000_000)
        ledger.generation = first
        // A clock set back never gives a smaller one.
        #expect(ledger.nextGeneration(now: t - 3600) == first + 1)
        #expect(ledger.nextGeneration(now: t + 1) == 1_800_000_001_000)
    }

    @Test func ownBundleNamesAreOnlyThisDevicesManifestsAndChunks() {
        var ledger = ICloudUploadLedger()
        ledger.ownDevices = [Self.me]
        ledger.serverNames = [ICloudRecords2.manifestName(group: Self.group, device: Self.me),
                              ICloudRecords2.chunkName(group: Self.group, device: Self.me, index: 0),
                              ICloudRecords2.manifestName(group: Self.group, device: Self.them),
                              ICloudRecords2.epochPrefix + Self.group, ICloudRecords2.recoveryPrefix + Self.group,
                              "manifest-\(Self.me)", "chunk-\(Self.me)-0"]
        ledger.systemFields[ICloudRecords2.chunkName(group: Self.other, device: Self.me, index: 3)] = Data([1])
        #expect(ledger.ownBundleNames() == [ICloudRecords2.manifestName(group: Self.group, device: Self.me),
                                            ICloudRecords2.chunkName(group: Self.group, device: Self.me, index: 0),
                                            ICloudRecords2.chunkName(group: Self.other, device: Self.me, index: 3)])
    }

    @Test func ledgerRoundTripsAndAV1LedgerStartsOver() throws {
        let url = try tempDir().appendingPathComponent("ledger.bin")
        var ledger = ICloudUploadLedger(generation: 77)
        ledger.zoneReady = true
        ledger.ownDevices = [Self.me]
        ledger.serverNames = [ICloudRecords2.epochPrefix + Self.group]
        ledger.systemFields = ["x": Data([1, 2])]
        try ICloudFiles.save(ledger, to: url)
        #expect(ICloudFiles.read(ICloudUploadLedger.self, from: url).value == ledger)

        // The v1 ledger (no version): it doesn't decode, so the transport starts over with a full fetch, keeping only
        // its generation, which is read from the file as it is.
        struct V1Ledger: Encodable { var generation = 41; var uploadedSHA = Data([1]); var zoneReady = true }
        try ICloudFiles.save(V1Ledger(), to: url)
        let read = ICloudFiles.read(ICloudUploadLedger.self, from: url)
        #expect(read.isCorrupt)
        #expect(ICloudUploadLedger.generation(inUndecodable: try Data(contentsOf: url)) == 41)
        let started = ICloudBooks.startup(ledger: read, inbox: .loaded(ICloudInbox2()), engineState: ICloudFileRead<Int>.loaded(3),
                                          keptGeneration: 41)
        guard case .start(let books, let engine, let startedOver) = started else {
            Issue.record("a v1 ledger stopped the start")
            return
        }
        #expect(startedOver && engine == nil && books.ledger.generation == 41 && books.ledger.serverNames.isEmpty)
    }

    @Test func sendOrderPutsChunksFirstThenDeletionsThenTheManifestThenSingleRecords() {
        let names = [ICloudRecords2.manifestName(group: Self.group, device: Self.me),
                     ICloudRecords2.epochPrefix + Self.group,
                     ICloudRecords2.chunkName(group: Self.group, device: Self.me, index: 2),
                     ICloudRecords2.chunkName(group: Self.group, device: Self.me, index: 0)]
        let sorted = names.sorted { ICloudChunks.sendOrder($0, isSave: true) < ICloudChunks.sendOrder($1, isSave: true) }
        #expect(sorted == [names[3], names[2], names[0], names[1]])
        #expect(ICloudChunks.sendOrder(names[2], isSave: false) < ICloudChunks.sendOrder(names[0], isSave: true))
    }

    @Test func legacyNamesNameTheirEngine() {
        #expect(ICloudChunks.legacyOwner(ofRecordName: "manifest-phone-1") == "phone-1")
        #expect(ICloudChunks.legacyOwner(ofRecordName: "chunk-phone-1-12") == "phone-1")
        #expect(ICloudChunks.legacyOwner(ofRecordName: "chunk-phone-1-x") == nil)
        #expect(ICloudChunks.legacyOwner(ofRecordName: "manifest-") == nil)
        #expect(ICloudChunks.legacyOwner(ofRecordName: ICloudRecords2.manifestName(group: Self.group, device: Self.me)) == nil)
    }

    // MARK: Files and starting

    @Test func fileReadsTellMissingFromUnreadable() throws {
        let missing = ICloudFiles.classify(ICloudInbox2.self) { throw CocoaError(.fileReadNoSuchFile) }
        #expect(missing.kind == "missing")
        let locked = ICloudFiles.classify(ICloudInbox2.self) { throw CocoaError(.fileReadNoPermission) }
        #expect(locked.isUnavailable)
        let garbage = ICloudFiles.classify(ICloudInbox2.self) { Data("nope".utf8) }
        #expect(garbage.isCorrupt)
    }

    @Test func unavailableFilesStartNothing() {
        let locked = ICloudFileRead<ICloudUploadLedger>.unavailable(code: 257)
        #expect({ if case .wait = ICloudBooks.startup(ledger: locked, inbox: .missing, engineState: ICloudFileRead<Int>.missing) { true } else { false } }())
        #expect({ if case .wait = ICloudBooks.startup(ledger: .missing, inbox: .unavailable(code: 1), engineState: ICloudFileRead<Int>.loaded(1)) { true } else { false } }())
        #expect({ if case .wait = ICloudBooks.startup(ledger: .missing, inbox: .missing, engineState: ICloudFileRead<Int>.unavailable(code: 1)) { true } else { false } }())
    }

    @Test func corruptFilesStartOverKeepingTheGenerationAndTheMarks() throws {
        let w = try DeviceSyncICloudV2Tests.world()
        let header = BundleHeader(groupID: w.group.groupID, epoch: 2, deviceID: w.b.id, role: .mac, generation: 9,
                                  salt: Data(repeating: 1, count: 32), chunkCount: 1)
        var inbox = ICloudInbox2()
        inbox.accept(header)
        inbox.receive(.epoch(group: Self.group, payload: Data([1])))
        var ledger = ICloudUploadLedger(generation: 50)
        ledger.serverNames = ["e2-" + Self.group]
        let started = ICloudBooks.startup(ledger: .loaded(ledger), inbox: .loaded(inbox),
                                          engineState: ICloudFileRead<Int>.corrupt(code: 1))
        guard case .start(let books, let engine, let startedOver) = started else {
            Issue.record("a damaged engine state stopped the start")
            return
        }
        #expect(startedOver && engine == nil)
        #expect(books.ledger.generation == 50 && books.ledger.serverNames.isEmpty)
        #expect(books.inbox.pieces.isEmpty && books.inbox.mark(for: header) == header.mark)
    }

    @Test func aMissingLedgerOrInboxNextToAnEngineStateFetchesInFull() {
        func engine(_ s: ICloudStartup<Int>) -> Int?? {
            if case .start(_, let e, let over) = s, !over { return .some(e) }
            return nil
        }
        #expect(engine(ICloudBooks.startup(ledger: .loaded(ICloudUploadLedger()), inbox: .loaded(ICloudInbox2()),
                                           engineState: .loaded(7))) == .some(7))
        #expect(engine(ICloudBooks.startup(ledger: .missing, inbox: .loaded(ICloudInbox2()), engineState: .loaded(7)))
                == .some(nil))
        #expect(engine(ICloudBooks.startup(ledger: .loaded(ICloudUploadLedger()), inbox: .missing, engineState: .loaded(7)))
                == .some(nil))
    }

    @Test func wipedBooksLeaveNoOldFileBehind() throws {
        let dir = try tempDir()
        let ledgerURL = dir.appendingPathComponent("l.bin"), inboxURL = dir.appendingPathComponent("i.bin")
        var old = ICloudBooks()
        old.ledger.serverNames = ["e2-" + Self.group]
        old.inbox.receive(.epoch(group: Self.group, payload: Data([9])))
        try ICloudFiles.save(old.ledger, to: ledgerURL)
        try ICloudFiles.save(old.inbox, to: inboxURL)
        struct Refused: Error {}
        let failed = ICloudFiles.replaceBooks(with: ICloudBooks(), ledgerURL: ledgerURL, inboxURL: inboxURL) { _, _ in
            throw Refused()
        }
        #expect(failed.ledgerError != nil && failed.inboxError != nil)
        // The writes failed, and still no old file is left to load.
        #expect(!FileManager.default.fileExists(atPath: ledgerURL.path))
        #expect(!FileManager.default.fileExists(atPath: inboxURL.path))
    }

    @Test func engineStateWaitsForTheInbox() {
        var books = ICloudBooks()
        #expect(books.engineStateMaySave)
        books.inboxWritten(false)
        #expect(!books.engineStateMaySave)
        books.inboxWritten(true)
        #expect(books.engineStateMaySave)
    }

    // MARK: Fetches

    @Test func aFullFetchForgetsWhatItDidNotSee() {
        let kept = ICloudRecords2.epochPrefix + Self.group
        let deleted = ICloudRecords2.epochPrefix + Self.other
        var books = ICloudBooks()
        books.ledger.serverNames = [kept, deleted]
        books.ledger.systemFields[deleted] = Data([1])
        books.inbox.receive(.epoch(group: Self.group, payload: Data([1])))
        books.inbox.receive(.epoch(group: Self.other, payload: Data([2])))
        books.engineStarted(fresh: true)
        #expect(!books.deliveryOpen)
        books.saw(kept)
        books.fetchFinished()
        #expect(books.deliveryOpen)
        #expect(books.ledger.serverNames == [kept] && books.ledger.systemFields[deleted] == nil)
        #expect(Set(books.inbox.pieces.keys) == [kept])
        let firstTake = books.takeFullFetch()
        let secondTake = books.takeFullFetch()
        #expect(firstTake && !secondTake)
    }

    /// Task 16's pre-review fix: a group's epoch record counts as heard only when a fetch, a confirmed save or a look-up
    /// reported it (there, or deleted) since the last fetch began or the last upload, and never after a launch. A fetch
    /// that doesn't mention it (CKSyncEngine's own refetch after an expired token reports no deletions) leaves it
    /// unheard, so the next write looks it up.
    @Test func anEpochRecordIsHeardOnlySinceTheLastFetchBeganOrUpload() {
        let epoch = ICloudRecords2.epochPrefix + Self.group
        var books = ICloudBooks()
        books.ledger.serverNames = [epoch]
        #expect(books.epochHeard.isEmpty, "a launch starts with nothing heard")
        books.saw(ICloudRecords2.manifestName(group: Self.group, device: Self.group))
        #expect(books.epochHeard.isEmpty, "a bundle record isn't the epoch record")
        books.saw(epoch)
        #expect(books.epochHeard == [Self.group: true])
        books.fetchStarting()
        #expect(books.epochHeard.isEmpty, "a new fetch hears it again or not at all")
        #expect(books.ledger.serverNames.contains(epoch), "not heard isn't gone")
        books.saw(epoch)
        books.uploading()
        #expect(books.epochHeard.isEmpty, "an upload asks again before the next write")
        books.gone(ICloudRecords2.epochPrefix + Self.other)
        #expect(books.epochHeard == [Self.other: false], "a deletion is heard too, as deleted")
        books.forgetAll()
        #expect(books.epochHeard.isEmpty)
    }

    /// Task 16, fix round 1 (I1): whether the zone holds a group's epoch record is unknown until a fetch finished since
    /// the engine started, and again after a sign-out or a reset forgot everything (`forgetAll`), until the next fetch
    /// finished: a record the books don't hold then isn't absent. A deleted zone opens delivery on purpose (as
    /// `handleZoneDeletions` does): its records are known to be gone.
    @Test func epochPresenceIsUnknownUntilAFetchFinished() {
        let epoch = ICloudRecords2.epochPrefix + Self.group
        var books = ICloudBooks()
        books.ledger.serverNames = [epoch]
        #expect(books.epochPresence(ofGroup: Self.group) == .unknown, "loaded from disk, before any fetch finished")
        #expect(books.epochPresence(ofGroup: Self.other) == .unknown)
        books.engineStarted(fresh: false)
        books.fetchFinished()
        #expect(books.epochPresence(ofGroup: Self.group) == .there)
        #expect(books.epochPresence(ofGroup: Self.other) == .absent)

        // A sign-out (or an account switch, or a reset) forgets everything: unknown, not absent, until a fetch finishes.
        books.forgetAll()
        #expect(books.epochPresence(ofGroup: Self.group) == .unknown)
        #expect(books.epochPresence(ofGroup: Self.other) == .unknown)
        // The full refetch after it: still unknown while it runs, though it saw the record already.
        books.engineStarted(fresh: true)
        books.saw(epoch)
        #expect(books.epochPresence(ofGroup: Self.group) == .unknown)
        books.fetchFinished()
        #expect(books.epochPresence(ofGroup: Self.group) == .there)
        // A full refetch that finished without it: confirmed absent.
        books.engineStarted(fresh: true)
        books.fetchFinished()
        #expect(books.epochPresence(ofGroup: Self.group) == .absent)

        // A deleted zone, as `handleZoneDeletions` keeps delivery open: confirmed absent at once.
        books.saw(epoch)
        let open = books.deliveryOpen
        books.forgetAll()
        if open { books.fetchFinished() }
        #expect(books.epochPresence(ofGroup: Self.group) == .absent)
    }

    @Test func anIncrementalFetchKeepsWhatItDidNotSeeAndATombstoneDrops() {
        let epoch = ICloudRecords2.epochPrefix + Self.group
        var books = ICloudBooks()
        books.ledger.serverNames = [epoch]
        books.inbox.receive(.epoch(group: Self.group, payload: Data([1])))
        books.engineStarted(fresh: false)
        books.fetchFinished()
        let full = books.takeFullFetch()
        #expect(books.ledger.serverNames == [epoch] && !full)
        books.gone(epoch)
        #expect(books.ledger.serverNames.isEmpty && books.inbox.pieces.isEmpty)
    }

    // MARK: Sending

    @Test func manifestWaitsForEveryChunkOfItsBundle() {
        let c0 = ICloudRecords2.chunkName(group: Self.group, device: Self.me, index: 0)
        let c1 = ICloudRecords2.chunkName(group: Self.group, device: Self.me, index: 1)
        let m = ICloudRecords2.manifestName(group: Self.group, device: Self.me)
        #expect(ICloudSending.manifestMayGo(unsavedChunks: [c0, c1], batch: [c0, c1, m]))
        #expect(!ICloudSending.manifestMayGo(unsavedChunks: [c0, c1], batch: [c0, m]))
        #expect(ICloudSending.manifestMayGo(unsavedChunks: [], batch: [m]))
    }

    @Test func droppedSavesAreQueuedAgainAFewTimes() {
        let names: Set<String> = ["a", "b", "c"]
        let again = ICloudSending.savesToRequeue(unsaved: names, pendingSaves: ["a"],
                                                 failures: ["b": ICloudSending.maxFailures, "c": 1])
        #expect(again == ["c"])
    }

    /// Final review, I1: a delete that failed for good (CKSyncEngine drops its pending change) is never confirmed by
    /// "no longer pending". The send's failure is kept for the names it was asked for, until they're asked again; a
    /// record already gone is confirmed; one CKSyncEngine retries stays pending, so it isn't confirmed either.
    @Test func aDeleteThatFailedForGoodIsNeverConfirmed() {
        let seal = ICloudRecords2.recoveryPrefix + Self.group
        let banks = ICloudRecords2.recoveryBanksPrefix + Self.group
        var failed = ICloudFailedDeletes()
        failed.asking([seal, banks])
        #expect(failed.failed(seal, code: .permissionFailure) == .failed)
        #expect(failed.failed(banks, code: .unknownItem) == .gone)
        // Nothing is pending any more, yet the seal's delete failed: not confirmed. The banks' record is gone: confirmed.
        #expect(!failed.confirms([seal, banks], pendingLeft: 0))
        #expect(!failed.confirms([seal], pendingLeft: 0))
        #expect(failed.confirms([banks], pendingLeft: 0))
        // Still pending is never confirmed.
        #expect(!failed.confirms([banks], pendingLeft: 1))

        // Asked again, the old failure no longer counts; a delete that then goes through is confirmed.
        failed.asking([seal])
        #expect(failed.confirms([seal], pendingLeft: 0))
        _ = failed.failed(seal, code: .serverRejectedRequest)
        failed.deleted(seal)
        #expect(failed.confirms([seal], pendingLeft: 0))

        // The codes CKSyncEngine keeps pending and retries are neither gone nor failed.
        for code in [CKError.Code.networkFailure, .networkUnavailable, .zoneBusy, .serviceUnavailable, .notAuthenticated,
                     .operationCancelled, .requestRateLimited, .batchRequestFailed] {
            var f = ICloudFailedDeletes()
            #expect(f.failed(seal, code: code) == .retried)
            #expect(f.confirms([seal], pendingLeft: 0))
        }
        // Gone: not there, or its zone isn't.
        var g = ICloudFailedDeletes()
        #expect(g.failed(seal, code: .zoneNotFound) == .gone)
        // Any other code is a failure for good.
        for code in [CKError.Code.permissionFailure, .serverRejectedRequest, .quotaExceeded, .internalError, .badDatabase] {
            var f = ICloudFailedDeletes()
            #expect(f.failed(seal, code: code) == .failed)
            #expect(!f.confirms([seal], pendingLeft: 0))
        }
    }

    @Test func rebasedMovesTheSealedPayloadOntoTheServerCopy() throws {
        let zone = ICloudChunks.zoneID()
        let groupID = Data(repeating: 0xaa, count: 16)
        let fresh = ICloudRecords2.record(epoch: Data([1, 2, 3]), groupID: groupID, zoneID: zone)
        let base = CKRecord(recordType: fresh.recordType, recordID: fresh.recordID)
        let moved = ICloudRecords2.rebased(fresh, onto: base)
        #expect(moved === base && ICloudRecords2.payload(of: moved) == Data([1, 2, 3]))
        #expect(moved.allKeys() == ["payload"])

        // No server copy, or one of another record: a copy with no server metadata, never the other record.
        let copy = ICloudRecords2.rebased(fresh, onto: nil)
        #expect(copy !== fresh && copy.recordID == fresh.recordID && ICloudRecords2.payload(of: copy) == Data([1, 2, 3]))
        let stranger = ICloudRecords2.record(recovery: Data([9]), groupID: groupID, zoneID: zone)
        let notMoved = ICloudRecords2.rebased(fresh, onto: stranger)
        #expect(notMoved !== stranger && notMoved.recordType == fresh.recordType)
        #expect(ICloudRecords2.payload(of: stranger) == Data([9]))
    }
}
