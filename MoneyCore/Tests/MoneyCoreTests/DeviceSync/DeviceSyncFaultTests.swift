import Foundation
import Testing
@testable import MoneyCore

/// Crash, fault and corruption injection (Task 10b). The apply sequence is cut short or made to fail before and after
/// each of its steps (`FaultyIO`), and sync's files are damaged in each way; every time sync must end on the complete
/// "before" or the complete "after", never a mix, and the next sync must reach what a run with no fault reaches.
@Suite struct DeviceSyncFaultTests {
    static let fx = DeviceSyncApplyTests()

    /// How a merge starts, and what it is.
    enum Scenario: String, CaseIterable, Sendable, CustomStringConvertible {
        /// The Mac's first sync: the iPhone's data and the Mac's differ, so the store is written.
        case firstSyncChanges
        /// The Mac's first sync with an iPhone whose data it already holds: only the state is saved (and the copy).
        case firstSyncChangesNothing
        /// A Mac that synced with one iPhone binds another: the records start over, an undo copy replaces the old one.
        case rebindChanges
        case rebindChangesNothing

        var description: String { rawValue }
        var isRebind: Bool { self == .rebindChanges || self == .rebindChangesNothing }
        var changesStore: Bool { self == .firstSyncChanges || self == .rebindChanges }
    }

    /// A Mac with fake storage, the bundle it's about to merge, and what the world looked like beforehand.
    struct Setup {
        var mac: FakeDevice
        var bundle: DeviceSyncBundle
        var now: Date
        /// The iPhone the Mac synced with before (rebinds), and a bundle it sends later.
        var firstPhone: DeviceSyncState
        /// The undo copy the Mac held before this merge (rebinds), by digest.
        var earlierUndo: String?
        var storeBefore: String
        /// The Mac's sync session before this merge.
        var session: String?
    }

    static func digest(_ p: BackupPayload) -> String { DeviceSyncMerge.digest(p) ?? "no digest" }
    static func digest(_ c: UndoCopy?) -> String? { c.map { digest($0.payload) } }

    static func setup(_ s: Scenario) async throws -> Setup {
        let fx = fx
        let macExtras = ["dismissed/rule-x": Data("true".utf8)]
        var macState = DeviceSyncState(deviceID: "mac-1", role: .mac)
        let phoneExtras = [DeviceSyncApplyTests.monthsBack: Data("6".utf8), "dismissed/rule-y": Data("true".utf8)]
        var phone1 = DeviceSyncState(deviceID: "phone-1", role: .phone)
        switch s {
        case .firstSyncChanges:
            DeviceSyncApply.observe(&macState, payload: fx.macPayload(), extras: macExtras, now: DeviceSyncApplyTests.t0)
            let mac = FakeDevice(store: fx.macPayload(), extras: macExtras, state: macState)
            let bundle = fx.phoneBundle(fx.phonePayload(note: "phone note"), state: &phone1, extras: phoneExtras,
                                        now: DeviceSyncApplyTests.t0)
            return Setup(mac: mac, bundle: bundle, now: fx.t1, firstPhone: phone1, earlierUndo: nil,
                         storeBefore: digest(fx.macPayload()), session: macState.sessionID)
        case .firstSyncChangesNothing:
            let same = fx.phonePayload(note: "phone note")
            let mac = FakeDevice(store: same, extras: [:], state: macState)
            let bundle = fx.phoneBundle(same, state: &phone1, extras: [:], now: DeviceSyncApplyTests.t0)
            return Setup(mac: mac, bundle: bundle, now: fx.t1, firstPhone: phone1, earlierUndo: nil, storeBefore: digest(same),
                         session: macState.sessionID)
        case .rebindChanges, .rebindChangesNothing:
            DeviceSyncApply.observe(&macState, payload: fx.macPayload(), extras: macExtras, now: DeviceSyncApplyTests.t0)
            let mac = FakeDevice(store: fx.macPayload(), extras: macExtras, state: macState)
            let first = fx.phoneBundle(fx.phonePayload(note: "phone note"), state: &phone1, extras: phoneExtras,
                                       now: DeviceSyncApplyTests.t0)
            // The first sync, with the first iPhone, runs through.
            _ = try await DeviceSyncApply.mergeAndApply(first, state: await mac.savedState, io: mac.io, now: fx.t1)
            let firstUndo = digest(await mac.undo)
            var other = fx.phonePayload(note: "other phone")
            if s == .rebindChangesNothing {
                // The second iPhone holds exactly what the Mac holds of the iPhone's data.
                other = await mac.store
                other.items.removeAll { $0.id == "import:mac-1" }
                other.accounts.removeAll { $0.itemID == "import:mac-1" }
                other.transactions.removeAll { $0.accountID == "imported:mac-1" }
            }
            var phone2 = DeviceSyncState(deviceID: "phone-2", role: .phone)
            let bundle = fx.phoneBundle(other, state: &phone2, extras: [:], now: fx.t3)
            return Setup(mac: mac, bundle: bundle, now: fx.t4, firstPhone: phone1, earlierUndo: firstUndo,
                         storeBefore: digest(await mac.store), session: await mac.savedState.sessionID)
        }
    }

    /// What a device holds, as far as the invariants look: no session IDs (random per run).
    struct Snap: Equatable {
        var store: String
        var extras: [String: Data]
        var lastSyncAt: Date?
        var firstSyncAt: Date?
        var peer: String?
        var received: Set<String>
        var stamps: [String: SyncStamp]
        var journal: Bool
        var undo: String?

        init(_ mac: FakeDevice) async {
            let state = await mac.savedState
            store = DeviceSyncFaultTests.digest(await mac.store)
            extras = await mac.extras
            lastSyncAt = state.lastSyncAt
            firstSyncAt = state.firstSyncAt
            peer = state.peerDeviceID
            received = state.receivedItemIDs
            stamps = state.stamps.stamps
            journal = await mac.journal != nil
            undo = DeviceSyncFaultTests.digest(await mac.undo)
        }
    }

    /// The merge with nothing going wrong, run again as the next cycles would.
    static func settledWithoutFaults(_ w: Setup, merges: Int) async throws -> Snap {
        for _ in 0..<merges {
            _ = try await DeviceSyncApply.mergeAndApply(w.bundle, state: await w.mac.savedState, io: w.mac.io, now: w.now)
        }
        return await Snap(w.mac)
    }

    /// After the app was cut short or a step failed and a relaunch's `recover` ran: sync holds the whole "before" or
    /// the whole "after".
    static func checkWholeBeforeOrAfter(_ s: Scenario, _ w: Setup, before: Snap, after: Snap, recovered: DeviceSyncState,
                                        _ label: Comment) async {
        let now = await Snap(w.mac)
        #expect(!now.journal, label)
        #expect(fx.macEditStamps(recovered) == [], label)
        if recovered.lastSyncAt == w.now {
            // After: the store, the extras and the state all hold the merge.
            #expect(now.store == after.store, label)
            #expect(now.extras == after.extras, label)
            #expect(now.peer == after.peer, label)
            #expect(now.firstSyncAt == after.firstSyncAt, label)
            #expect(now.received == after.received, label)
            #expect(now.stamps == after.stamps, label)
            // The undo copy is the data from before this merge.
            #expect(now.undo == after.undo, label)
        } else {
            // Before: none of it reached the store or the extras, and the state doesn't name the new device.
            #expect(now.store == before.store, label)
            #expect(now.extras == before.extras, label)
            #expect(now.peer != w.bundle.deviceID, label)
            // The state is exactly as before, or (a rebind cut short once its journal was written) the one the
            // start-over saves, as `admit` does before a Nearby rebind: a new session with no peer and no first sync,
            // the old records forgotten. Nothing is lost by it: the store and extras are as before, the Mac's own
            // stamps and removals are kept, and the next merge is the fresh first sync the rebind would have been.
            let unchanged = now.lastSyncAt == before.lastSyncAt && now.firstSyncAt == before.firstSyncAt
                && now.peer == before.peer && now.received == before.received && now.stamps == before.stamps
            let startedOver = s.isRebind && recovered.sessionID != w.session && now.firstSyncAt == nil && now.peer == nil
                && now.lastSyncAt == nil
            #expect(unchanged || startedOver, label)
            // The undo copy: the one from before (a rebind), or at most a copy of this very data (a first sync).
            if s.isRebind {
                #expect(now.undo == w.earlierUndo, label)
            } else {
                #expect(now.undo == nil || now.undo == w.storeBefore, label)
            }
        }
        if let undo = await w.mac.undo { #expect(undo.state.firstSyncAt == nil, label) }
    }

    // MARK: Crash at every step

    /// The app is killed just before or just after each step of an apply. On the next launch `recover` settles it: the
    /// store, extras and state are the complete "before" or the complete "after" (also for a rebind's undo copy, the
    /// copy from before the earlier first sync), and the cycles after it reach what a run without the crash reaches.
    @Test(arguments: Scenario.allCases, FaultPoint.all)
    func crashAtEveryApplyStepRecoversToBeforeOrAfter(_ s: Scenario, _ point: FaultPoint) async throws {
        let label = Comment(rawValue: "\(s), crash \(point)")
        let ref = try await Self.setup(s)
        let result = try await DeviceSyncApply.mergeAndApply(ref.bundle, state: await ref.mac.savedState, io: ref.mac.io,
                                                             now: ref.now)
        guard case .merged(let refMerge) = result else {
            Issue.record(label)
            return
        }
        #expect(refMerge.changed == s.changesStore, label)
        let after = await Snap(ref.mac)

        let w = try await Self.setup(s)
        let before = await Snap(w.mac)
        let faulty = FaultyIO(w.mac.io)
        await faulty.arm(point)
        var crashed = false
        do {
            _ = try await DeviceSyncApply.mergeAndApply(w.bundle, state: await w.mac.savedState, io: faulty.io, now: w.now)
        } catch is FaultyIOCrash {
            crashed = true
        }
        let fired = await faulty.fired
        #expect(crashed == fired, label)
        if s == .firstSyncChanges { #expect(fired, label) }

        // The next launch.
        await faulty.relaunch()
        let recovered = try await DeviceSyncApply.recover(await w.mac.savedState, io: faulty.io)
        await Self.checkWholeBeforeOrAfter(s, w, before: before, after: after, recovered: recovered, label)

        // The cycles after it: the same data and records as without the crash.
        let converged = try await Self.settledWithoutFaults(w, merges: 2)
        let expected = try await Self.settledWithoutFaults(ref, merges: 2)
        #expect(converged == expected, label)
        #expect(Self.fx.macEditStamps(await w.mac.savedState) == [], label)
    }

    /// The window Task 9's re-review found (m1): the earlier undo copy is replaced before a journal exists. Killed
    /// there, with the iPhone the Mac remembers syncing again after the relaunch, "Undo first sync" must still offer the
    /// copy from before the first sync, never one made after it.
    @Test(arguments: [Scenario.rebindChanges, .rebindChangesNothing], FaultPoint.all)
    func rebindKilledAnywhereNeverLeavesACopyFromAfterTheFirstSync(_ s: Scenario, _ point: FaultPoint) async throws {
        let label = Comment(rawValue: "\(s), crash \(point)")
        let w = try await Self.setup(s)
        let faulty = FaultyIO(w.mac.io)
        await faulty.arm(point)
        do {
            _ = try await DeviceSyncApply.mergeAndApply(w.bundle, state: await w.mac.savedState, io: faulty.io, now: w.now)
        } catch is FaultyIOCrash {}
        await faulty.relaunch()
        let recovered = try await DeviceSyncApply.recover(await w.mac.savedState, io: faulty.io)
        guard recovered.lastSyncAt != w.now else { return }

        // The rebind didn't happen: the copy is the one from before the earlier first sync.
        #expect(Self.digest(await w.mac.undo) == w.earlierUndo, label)
        // The iPhone it synced with before comes back, and the copy is still that one.
        guard recovered.firstSyncAt != nil else { return }
        var phone1 = w.firstPhone
        let again = Self.fx.phoneBundle(Self.fx.phonePayload(note: "phone newer"), state: &phone1, extras: [:],
                                        now: Self.fx.t3)
        _ = try await DeviceSyncApply.mergeAndApply(again, state: await w.mac.savedState, io: w.mac.io, now: Self.fx.t4)
        #expect(await w.mac.savedState.peerDeviceID == "phone-1", label)
        #expect(Self.digest(await w.mac.undo) == w.earlierUndo, label)
    }

    // MARK: A failed write

    /// A write that throws (a full disk) while the app carries on: the error reaches the person as a sentence, what was
    /// saved before is still there, and the retry succeeds. Before the store write nothing reached the store, so
    /// everything is as it was; after it the journal finishes the merge on the next cycle.
    @Test(arguments: Scenario.allCases, ApplyStep.allCases)
    func writeFailureLeavesPreviousStateAndRetries(_ s: Scenario, _ step: ApplyStep) async throws {
        let label = Comment(rawValue: "\(s), \(step) throws")
        let ref = try await Self.setup(s)
        _ = try await DeviceSyncApply.mergeAndApply(ref.bundle, state: await ref.mac.savedState, io: ref.mac.io, now: ref.now)
        let after = await Snap(ref.mac)

        let w = try await Self.setup(s)
        let before = await Snap(w.mac)
        let faulty = FaultyIO(w.mac.io)
        await faulty.arm(FaultPoint(step: step, side: .before), .fail)
        var failure: Error?
        do {
            _ = try await DeviceSyncApply.mergeAndApply(w.bundle, state: await w.mac.savedState, io: faulty.io, now: w.now)
        } catch {
            failure = error
        }
        let fired = await faulty.fired
        #expect((failure != nil) == fired, label)
        if let failure {
            // A problem for the person to read, without jargon or codes.
            let sentence = DeviceSyncWording.problem(for: failure, during: .syncing, thisDevice: "Mac", otherDevice: "iPhone")
            #expect(sentence == DeviceSyncWording.fallback, label)
        }
        if fired, [.saveUndo, .saveJournal, .writeStore].contains(step) {
            // Nothing of the merge was kept: the store, the extras, the state and the copy are as they were.
            let now = await Snap(w.mac)
            #expect(now.store == before.store && now.extras == before.extras, label)
            #expect(now.lastSyncAt == before.lastSyncAt && now.stamps == before.stamps && now.peer == before.peer, label)
            #expect(!now.journal, label)
            #expect(now.undo == before.undo, label)
        }
        // Whatever was left half done is settled on the next cycle, and the retry succeeds.
        await faulty.relaunch()
        let recovered = try await DeviceSyncApply.recover(await w.mac.savedState, io: faulty.io)
        await Self.checkWholeBeforeOrAfter(s, w, before: before, after: after, recovered: recovered, label)
        let converged = try await Self.settledWithoutFaults(w, merges: 2)
        let expected = try await Self.settledWithoutFaults(ref, merges: 2)
        #expect(converged == expected, label)
    }

    // MARK: Locked device

    /// An iPhone not unlocked since it started can't read the store, the extras or the journal. The cycle waits with
    /// "unlock" (`filesUnavailable`) and writes nothing: nothing is stamped deleted, nothing is sent as removed, and
    /// once it's unlocked the state is as it was.
    @Test func filesUnavailableNeverStampsDeletions() async throws {
        let fx = Self.fx
        // A Mac that has synced: values in the store and the extras, all stamped.
        let w = try await Self.setup(.firstSyncChanges)
        _ = try await DeviceSyncApply.mergeAndApply(w.bundle, state: await w.mac.savedState, io: w.mac.io, now: w.now)
        let synced = await Snap(w.mac)
        #expect(synced.extras.count == 3)
        let stampsBefore = await w.mac.savedState.stamps
        let storeWrites = await w.mac.storeWrites

        let faulty = FaultyIO(w.mac.io)
        await faulty.lock(true)
        // Every entry point of a cycle waits.
        for attempt in 0..<3 {
            do {
                switch attempt {
                case 0: _ = try await DeviceSyncApply.prepare(await w.mac.savedState, io: faulty.io, now: fx.t3)
                case 1: _ = try await DeviceSyncApply.mergeAndApply(w.bundle, state: await w.mac.savedState, io: faulty.io, now: fx.t3)
                default: _ = try await DeviceSyncApply.recover(await w.mac.savedState, io: faulty.io)
                }
                Issue.record("attempt \(attempt) went on with its files locked")
            } catch let e as DeviceSyncError {
                #expect(e == .filesUnavailable)
                #expect(DeviceSyncWording.problem(for: e, during: .syncing, thisDevice: "iPhone", otherDevice: "Mac")
                    == "Unlock your iPhone, then try again.")
            }
        }
        #expect(await Snap(w.mac) == synced)
        #expect(await w.mac.storeWrites == storeWrites)
        #expect(!(await w.mac.savedState.stamps.stamps.values.contains { $0.deleted }))

        // Unlocked: the state is as it was, and the cycle sends nothing as deleted.
        await faulty.lock(false)
        let prepared = try await DeviceSyncApply.prepare(await w.mac.savedState, io: faulty.io, now: fx.t3)
        #expect(!prepared.state.stamps.stamps.values.contains { $0.deleted })
        #expect(prepared.state.stamps.stamps == stampsBefore.stamps)
        #expect(prepared.bundle.edits.allSatisfy { $0.stamp.deleted == false })
        #expect(prepared.bundle.removals.isEmpty)
        #expect(await Snap(w.mac) == synced)
    }

    /// The same, with an apply that was cut short: its journal can't be read while locked, so it isn't settled, and
    /// isn't lost; unlocked, the next cycle settles it.
    @Test(arguments: [ApplyStep.saveState, .writeExtras, .deleteJournal])
    func lockedDeviceKeepsAnUnsettledApplyUntilItUnlocks(_ step: ApplyStep) async throws {
        let s = Scenario.firstSyncChanges
        let ref = try await Self.setup(s)
        _ = try await DeviceSyncApply.mergeAndApply(ref.bundle, state: await ref.mac.savedState, io: ref.mac.io, now: ref.now)
        let after = await Snap(ref.mac)

        let w = try await Self.setup(s)
        let before = await Snap(w.mac)
        let faulty = FaultyIO(w.mac.io)
        await faulty.arm(FaultPoint(step: step, side: .before))
        do {
            _ = try await DeviceSyncApply.mergeAndApply(w.bundle, state: await w.mac.savedState, io: faulty.io, now: w.now)
        } catch is FaultyIOCrash {}
        await faulty.relaunch()
        await faulty.lock(true)
        let cut = await Snap(w.mac)
        do {
            _ = try await DeviceSyncApply.prepare(await w.mac.savedState, io: faulty.io, now: Self.fx.t4)
            Issue.record("a locked device prepared a bundle")
        } catch let e as DeviceSyncError {
            #expect(e == .filesUnavailable)
        }
        #expect(await Snap(w.mac) == cut)
        #expect(cut.journal)

        await faulty.lock(false)
        let recovered = try await DeviceSyncApply.recover(await w.mac.savedState, io: faulty.io)
        await Self.checkWholeBeforeOrAfter(s, w, before: before, after: after, recovered: recovered,
                                           Comment(rawValue: "locked, then unlocked after a crash before \(step)"))
    }
}

extension DeviceSyncFaultTests {
    /// The undo copy goes through its real file (save and load) and the merge's state stays in memory as the controller
    /// keeps it, with times that don't survive being saved exactly (a real `Date()` has sub-second digits). The next
    /// cycle's `recover` must leave a saved rebind's copy alone, however its time rounds.
    @Test(arguments: [Scenario.rebindChanges, .rebindChangesNothing], 0..<24)
    func aSavedRebindsUndoCopySurvivesTheNextCycleThroughRealFiles(_ s: Scenario, _ n: Int) async throws {
        let dir = try Self.scratch()
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("undo.bin")
        let label = Comment(rawValue: "\(s), now offset \(n)")
        var w = try await Self.setup(s)
        // The first sync's copy is on disk; from here the copy is read and written there, and the state is encoded too.
        try DeviceSyncUndo.save(try #require(await w.mac.undo, label), to: url)
        var io = w.mac.io
        io.undoExists = { FileManager.default.fileExists(atPath: url.path) }
        io.loadUndo = { DeviceSyncUndo.load(from: url) }
        io.saveUndo = { try DeviceSyncUndo.save($0, to: url) }
        io.deleteUndo = { DeviceSyncUndo.delete(at: url) }
        w.now = w.now.addingTimeInterval(0.0371 * Double(n) + 0.0000001)

        guard case .merged(let merged) = try await DeviceSyncApply.mergeAndApply(w.bundle, state: await w.mac.savedState,
                                                                                 io: io, now: w.now) else {
            Issue.record(label)
            return
        }
        let written = try #require(DeviceSyncUndo.load(from: url), label)
        #expect(Self.digest(written) != w.earlierUndo, label)
        // The next cycle, with the state as the controller holds it (as returned), and as read back from its file.
        _ = try await DeviceSyncApply.recover(merged.state, io: io)
        #expect(Self.digest(DeviceSyncUndo.load(from: url)) == Self.digest(written), "kept, in memory. \(label.rawValue)")
        let e = JSONEncoder(), d = JSONDecoder()
        e.dateEncodingStrategy = .secondsSince1970
        d.dateDecodingStrategy = .secondsSince1970
        let reread = try d.decode(DeviceSyncState.self, from: e.encode(merged.state))
        _ = try await DeviceSyncApply.recover(reread, io: io)
        #expect(Self.digest(DeviceSyncUndo.load(from: url)) == Self.digest(written), "kept, from file. \(label.rawValue)")
    }
}
