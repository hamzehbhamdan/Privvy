import Foundation
import Testing
@testable import MoneyCore

/// An iPhone and a Mac (with a second of each to switch to), one transport between them, and the person using them.
/// Each device runs the app's own `DeviceSyncCoordinator`; the harness mirrors the controller's other steps here
/// (Money/Features/DeviceSync/DeviceSyncController*.swift). The work itself is the real `DeviceSyncApply` over
/// each device's in-memory store. Deterministic for a seed.
///
/// Sendable without a check: a world runs one step at a time. Its devices' coordinators call back into it (the
/// controller's steps mirrored here) only while the world's own step awaits them, never beside it. Nothing may run
/// world code concurrently (no task group over a world; the join's two legs don't reach it), since the compiler
/// won't catch it.
final class SimWorld: @unchecked Sendable {
    /// How often things go wrong while operations run. Quiescence runs without faults.
    struct Faults {
        /// A Nearby exchange fails part way (before the hello, after the Mac's reply was built).
        var dropExchange = 0.08
        /// One side never merges what it got (the app quit before the merge).
        var loseDelivery = 0.08
        /// An iCloud upload reaches the server later (CloudKit retries it), possibly after a newer one.
        var delayUpload = 0.3
        /// An edit lands while a merge is worked out (the store write is refused and the merge redone).
        var editDuringMerge = 0.05

        static let none = Faults(dropExchange: 0, loseDelivery: 0, delayUpload: 0, editDuringMerge: 0)
    }

    let seed: UInt64
    let rng: SimRandom
    var faults: Faults
    /// The true time, and each device's skew from it (each device's coordinator reads its own clock from here).
    let time: SimTime
    var clock: Date {
        get { time.clock }
        set { time.clock = newValue }
    }
    var skews: [String: TimeInterval] {
        get { time.skews }
        set { time.skews = newValue }
    }
    /// The iPhones (a restore with the recovery key adds one) and the Macs.
    var phones: [SimDevice]
    let macs: [SimDevice]
    var phone: SimDevice
    var mac: SimDevice
    var cloud = SimCloud()
    var log: [String] = []
    var step = 0
    var seq = 0
    /// Every sync key, join secret and recovery seed made so far, and what the secrets check has read: each device's
    /// files by version, and iCloud's records by change number.
    var secrets = SimSecretBook()
    var scanned: [String: (version: Int, secrets: Int)] = [:]
    var cloudScanned = (seq: 0, secrets: 0)
    /// Epoch records, bundles and hellos that didn't check out: counted, never applied.
    var forged = 0

    /// The newest stamp seen for each synced key since the records last started over on either device.
    var oracle: [String: SyncStamp] = [:]
    private var epochMarks: [String: Int] = [:]
    /// First syncs and session changes of each device when the person last did something that starts sync over.
    private var eventMarks: [String: (firstSyncs: Int, sessions: Int)] = [:]
    /// Every bundle each device built, encoded, by device ID: for duplicate and stale deliveries.
    var built: [String: [Data]] = [:]
    /// The last bundle each device merged, by label: for applying it twice.
    var lastMerged: [String: DeviceSyncBundle] = [:]
    /// Stray bundles seen (another device of the same kind syncing through iCloud).
    var strays = 0
    var roundTripsToSettle = 0
    /// The merges of the current step, in order.
    var mergesThisStep: [DeviceSyncMerged] = []
    /// The order things happen in once faults stop: which side merges first after a Nearby exchange (nil: either),
    /// and on iCloud whether the Mac's cycle comes first.
    var macMergesFirst: Bool?
    var iCloudMacFirst = false
    /// A screen to add, rename and delete custom categories, which the app doesn't have (its categories come from the
    /// starting list and from backups). Only for pinning F7: see `firstSyncFoldDependsOnOrderWhenCategoriesCanBeRenamed`.
    var categoryEditor = false
    /// Runs in every round of quiescence, after the round trip (a test of quiescence itself).
    var duringQuiescence: (() async throws -> Void)?
    /// The Mac a Nearby exchange under way aims at, and what runs while its admission waits (`nearbyExchange`).
    var reaching: (mac: SimDevice, duringWait: (() async throws -> Void)?)?

    init(seed: UInt64, faults: Faults = Faults()) async throws {
        self.seed = seed
        self.rng = SimRandom(seed: seed)
        self.faults = faults
        let time = SimTime()
        self.time = time
        phones = try await [SimDevice(label: "iPhone A", role: .phone, deviceID: "sim-iphone-a", time: time, seed: seed),
                            SimDevice(label: "iPhone B", role: .phone, deviceID: "sim-iphone-b", time: time, seed: seed)]
        macs = try await [SimDevice(label: "Mac A", role: .mac, deviceID: "sim-mac-a", time: time, seed: seed),
                          SimDevice(label: "Mac B", role: .mac, deviceID: "sim-mac-b", time: time, seed: seed)]
        phone = phones[0]
        mac = macs[0]
        for d in phones + macs {
            try await d.bootstrap()
            await d.setWorld(self)
        }
        await markEvent()
    }

    /// The same world at this moment, with every device copied: to run what's left in another order.
    init(forkOf w: SimWorld) async throws {
        seed = w.seed
        rng = w.rng.copy()
        faults = w.faults
        let time = SimTime()
        time.clock = w.clock
        time.skews = w.skews
        self.time = time
        var copies: [String: SimDevice] = [:]
        for d in w.phones + w.macs {
            copies[d.label] = try await d.copy(label: d.label, time: time, now: w.now(d), uptime: w.uptime)
        }
        phones = w.phones.map { copies[$0.label]! }
        macs = w.macs.map { copies[$0.label]! }
        phone = copies[w.phone.label]!
        mac = copies[w.mac.label]!
        cloud = w.cloud
        log = w.log
        step = w.step
        seq = w.seq
        secrets = w.secrets
        forged = w.forged
        oracle = w.oracle
        epochMarks = w.epochMarks
        eventMarks = w.eventMarks
        built = w.built
        lastMerged = w.lastMerged
        macMergesFirst = w.macMergesFirst
        // A code the original showed is shown again on the copy, with its own secret.
        for d in phones + macs {
            if let code = await d.shownCode { secrets.add(code.secret.withUnsafeBytes { Data($0) }, kind: "a join secret") }
        }
        iCloudMacFirst = w.iCloudMacFirst
        categoryEditor = w.categoryEditor
        for d in phones + macs { await d.setWorld(self) }
    }

    // MARK: Time and the log

    func now(_ d: SimDevice) -> Date { time.now(d.label) }

    func advance(_ seconds: TimeInterval) { clock = clock.addingTimeInterval(seconds) }

    /// The monotonic clock a code's lifetime runs on: the true time since the run began, never skewed.
    var uptime: Duration { .milliseconds(Int64((clock.timeIntervalSince1970 - 1_800_000_000) * 1000)) }

    func note(_ line: String) {
        log.append("\(step): \(line)")
    }

    func fail(_ what: String) -> SimViolation {
        // `DEVICESYNC_LOG=n` prints the last n operations instead of 60 (to replay a failure).
        let lines = ProcessInfo.processInfo.environment["DEVICESYNC_LOG"].flatMap(Int.init) ?? 60
        let tail = log.suffix(lines).joined(separator: "\n")
        return SimViolation(description: "seed \(seed), step \(step): \(what)\nlast operations:\n\(tail)")
    }

    func other(_ d: SimDevice) -> SimDevice { d.role == .phone ? mac : phone }

    // MARK: Events (the person starts sync over)

    /// The person did something that may start sync over (turning it off, unpairing, undoing, deleting all data, a
    /// new code, pairing another device): from here, each device may start over at most once.
    func markEvent() async {
        for d in phones + macs { eventMarks[d.label] = (await d.firstSyncs, await d.sessionChanges) }
    }

    func checkStartOvers() async throws {
        for d in [phone, mac] {
            guard let mark = eventMarks[d.label] else { continue }
            let firsts = await d.firstSyncs - mark.firstSyncs, sessions = await d.sessionChanges - mark.sessions
            if firsts > 1 || sessions > 1 {
                throw fail("\(d.label) started over more than once for one reset: \(firsts) first syncs, \(sessions) new sessions")
            }
        }
    }

    // MARK: The controller: modes and pairing

    /// `setMode`, on or to the other transport: the coordinator's `turnOn` (leaving iCloud, its recovery key off first;
    /// the state loaded; turning on from off, an undo copy left over deleted and a group started by a device that may
    /// lead). A group started on the way adds its sync key to the secrets. Turning iCloud on, the main publishes its
    /// epoch record through `republish`'s check (`publishOnTurningOn`), as the cycle that follows does: never blindly.
    /// Staying on iCloud because the recovery key couldn't be turned off stops the run: in the simulation that rekey
    /// fails only on a broken step.
    func turnOn(_ d: SimDevice, _ m: DeviceSyncMode) async throws {
        let current = await d.mode
        guard m != current else { return }
        if m == .off { try await turnOff(d, removeSyncedBanks: false); return }
        note("\(d.label) sync on, \(m.rawValue)")
        let before = group(d)?.groupID
        switch await d.core.turnOn(m) {
        case .stayed:
            let failures = await d.takeFailures()
            throw fail("\(d.label) stayed on iCloud: its recovery key couldn't be turned off: \(failures)")
        case .notReady:
            Issue.record(Comment(rawValue: "seed \(seed): \(d.label) can't load its state to turn sync on"))
            return
        case .on(let groupError):
            if let groupError { throw groupError }
        }
        noteGroupStarted(d, since: before)
        if m == .iCloud { try await publishOnTurningOn(d) }
    }

    /// The app quits and launches again on `d` (`SimDevice.relaunch`): a group its launch starts is noted, and a step
    /// of the launch that failed stops the run.
    func relaunch(_ d: SimDevice) async throws {
        note("\(d.label) relaunches")
        let before = group(d)?.groupID
        try await d.relaunch()
        let failures = await d.takeFailures()
        if !failures.isEmpty { throw fail("\(d.label) relaunched with steps that failed: \(failures)") }
        noteGroupStarted(d, since: before)
    }

    /// The controller's `turnRecoveryOffToLeaveICloud`: on the main with the recovery key on, its
    /// `turnOffRecoveryHoldingGate` (a rekey without the key, its seals owed, the epoch published). False if the rekey
    /// couldn't be made.
    func turnRecoveryOffToLeaveICloud(_ d: SimDevice) async -> Bool {
        guard let k = try? d.keyring.load(), let g = k.group, k.signer != nil, g.mainID == k.identity.deviceID,
              g.recoveryKey != nil else { return true }
        do {
            try await rekey(d, recovery: .off, publish: true)
        } catch {
            await d.recordFailure("turning the recovery key off to leave iCloud: \(error)")
            return false
        }
        return true
    }

    /// Off: the coordinator's `turnOff` (its group step first, `leaveGroup`: on the main it closes, on a member it's
    /// Leave, and the keyring goes either way; then `leaveICloud`; then everything else starts over). The main's memory
    /// of the epoch record it published goes with the group. Without `publishClose` (the app's Off for a switched
    /// iCloud account), the close isn't put into iCloud.
    func turnOff(_ d: SimDevice, removeSyncedBanks: Bool, keepUndo: Bool = false,
                 publishClose: Bool = true) async throws {
        note("\(d.label) sync off\(removeSyncedBanks ? ", removing the other device's data" : "")")
        await d.core.turnOff(removeSyncedBanks: removeSyncedBanks, keepUndo: keepUndo, publishClose: publishClose)
        await d.setEpochPublishedIn(nil)
        let failures = await d.takeFailures()
        if !failures.isEmpty { throw fail("\(d.label) turned sync off with steps that failed: \(failures)") }
    }

    /// The coordinator's `resetState`: the journal goes, and the state starts over (if there is one).
    func resetState(_ d: SimDevice) async {
        await d.resetState()
    }

    /// `leaveICloud`: this device's records come down (its sealed bundles in every group, under each group device ID
    /// it uploaded as, as the transport's ledger knows them). The inbox forgets its pieces and change token, so coming
    /// back fetches everything again; the marks stay, so nothing older than what was taken is taken again. A main's
    /// epoch record and recovery seals stay (the group goes on), and so does its memory of publishing that record:
    /// back on iCloud, the full fetch finds it there, older (and republishes), or gone with the group (and stops).
    func leaveICloud(_ d: SimDevice) async {
        for id in await d.uploadedAs { cloud.removeBundles(of: id) }
        await d.forgetPieces()
        await d.setUploadedIn(nil)
    }

    /// Mac, "Add a device": the coordinator's `prepareJoin`, then a new code (a `JoinOffer` from this device's
    /// identity), shown until it's spent or runs out. It lets nothing go: the join does that (`SyncGroupRules.afterJoin`).
    func newCode(_ m: SimDevice) async {
        note("\(m.label) shows a new code")
        let k: SyncKeyring
        do {
            guard let ready = try await prepareJoin(m) else { return }
            k = ready
        } catch {
            Issue.record(error)
            return
        }
        let offer = JoinOffer(deviceID: k.identity.deviceID, now: now(m), uptime: uptime)
        if let code = offer.code { secrets.add(code.secret.withUnsafeBytes { Data($0) }, kind: "a join secret") }
        await m.show(offer)
    }

    /// iPhone, scanning the Mac's code: the join (`JoinDriver` over a pair of `MemoryJoinChannel`s, the Mac showing
    /// the code), then `SyncGroupRules.afterJoin` on each side. False when there was nothing to scan or the join
    /// failed (its error is the scanner's problem line).
    @discardableResult
    func scan(_ p: SimDevice, _ m: SimDevice) async throws -> Bool {
        guard let offer = await m.offer, let code = await m.shownCode else { return false }
        note("\(p.label) scans \(m.label)'s code")
        if await p.mode == .off { try await turnOn(p, await m.mode == .off ? .nearby : m.mode) }
        return try await join(scanner: p, shower: m, offer: offer, code: code)
    }

    /// Undo first sync, as Settings offers it: the coordinator's `undoOffered`, then its `undoFirstSync` (the copy
    /// saved with the state it starts from, Off with the copy kept, the copy put back with the store's checked write,
    /// then the side data, and the copy gone). One that doesn't finish stops the run.
    func undoFirstSync(_ d: SimDevice) async throws {
        guard await d.core.undoOffered() else { return }
        note("\(d.label) undoes the first sync")
        await d.core.undoFirstSync()
        await d.setEpochPublishedIn(nil)
        let failures = await d.takeFailures()
        if !failures.isEmpty { throw fail("\(d.label) undid its first sync with steps that failed: \(failures)") }
    }

    /// The coordinator's `recordRemoval`: on, any removal; off, only of what this device owns, and only if sync was
    /// ever set up.
    func recordRemoval(_ d: SimDevice, _ itemID: String) async {
        await d.core.recordRemoval(itemID: itemID)
    }

    /// `AppModel.deleteAllData` as far as sync and the store go: sync off, the store emptied and seeded, the dismissed
    /// suggestions and place lists gone; then the controller's `deletedAllData`: the records keep only the device's
    /// owner removals of what it held (`DeviceSyncState.afterDeletingAllData`).
    func deleteAllData(_ d: SimDevice) async throws {
        note("\(d.label) deletes all data")
        let mode = await d.mode
        let banksAreThePhones = d.role == .mac && !DeviceSyncPolicy.macMayUsePlaid(mode: mode)
        try await turnOff(d, removeSyncedBanks: false)
        // As the app (`AppModel.deleteAllData`), through the same code: each bank removed at Plaid first, which
        // deletes it from the store too, then the rest.
        let banks = banksAreThePhones ? [] : try await d.export().items.filter { !$0.isImported }
        let store = d.store
        let outcome = try await DeviceSyncDeleteAll.run(store: store, banks: banks) { try await store.deleteItem(id: $0) }
        guard outcome.deletedEverything else { throw fail("\(d.label) couldn't delete all data") }
        try await d.store.bootstrap()
        await d.editExtras { $0.dismissed = []; $0.placeLists = [:] }
        await d.core.deletedAllData(outcome)
    }

    /// `AppModel.importBackup`: the store becomes the backup (Plaid items need a relink); sync's records stay, plus the
    /// owner's removals of what it no longer holds.
    func restoreBackup(_ d: SimDevice) async throws {
        guard let b = await d.backup else { return }
        note("\(d.label) restores a backup")
        let before = try await d.export().items
        try await d.store.importPayload(b)
        // The coordinator's `restoredBackup`: what this device owned and no longer holds gets its owner's removal.
        let after = try await d.export().items
        await d.core.restoredBackup(before: before, after: after)
    }

    // MARK: The controller: cycles

    /// The coordinator's `buildBundle` (a snapshot, then `build`: settle, observe, make the bundle; the state is
    /// committed), and the checks on what went out (`SimDevice.bundleWasBuilt`). A bundle that couldn't be made, or
    /// failed a check, stops the run.
    func build(_ d: SimDevice) async throws -> DeviceSyncPrepared {
        let prepared = await d.core.buildBundle()
        let failures = await d.takeFailures()
        guard failures.isEmpty, let prepared else { throw fail("\(d.label)'s bundle wasn't made: \(failures)") }
        return prepared
    }

    /// A bundle arrives on the transport `d` is on: over iCloud `queueFromICloud`, otherwise Nearby's. True if it was
    /// queued for the merge.
    @discardableResult
    func deliver(_ b: DeviceSyncBundle, to d: SimDevice) async -> Bool {
        if await d.mode == .iCloud {
            return await queueFromICloud(b, to: d)
        } else {
            return await deliverNearby(b, to: d)
        }
    }

    /// A bundle over Nearby goes to the merge if the coordinator takes it (`takesNearbyBundle`).
    @discardableResult
    func deliverNearby(_ b: DeviceSyncBundle, to d: SimDevice) async -> Bool {
        guard await d.core.takesNearbyBundle(b) else { return false }
        await d.enqueue(b)
        return true
    }

    /// The coordinator's `mergeArrived`, then what the controller does with a merge: the bundles taken are let go (or
    /// held for the unlock). Each try starts with an edit that may land before its store write (`editDuringMerge`)
    /// and a look at the store and the state as they were, for the checks. A merge that fails stops the run.
    @discardableResult
    func mergeArrived(_ d: SimDevice) async throws -> DeviceSyncMerged? {
        let rng = self.rng, chance = faults.editDuringMerge
        let start = SimMergeStart()
        await d.setMergeAttempt {
            if rng.chance(chance) { await SimWorld.armEditDuringMerge(d, rng: rng) }
            start.set(before: try await d.export(), state: await d.core.state)
        }
        let outcome = await d.core.mergeArrived()
        await d.setMergeAttempt(nil)
        // An edit is meant for a try's write: one armed before a merge that never tried stays for the next write.
        if start.value != nil { await d.disarmEdit() }
        for line in await d.takeMergeNotes() { note(line) }
        switch outcome {
        case .nothing, .putOff:
            return nil
        case .failed(let error):
            throw error
        case .merged(let merged, let remote, _):
            if merged.isFirstSync { await d.firstSyncMerged() }
            lastMerged[d.label] = remote
            mergesThisStep.append(merged)
            note("\(d.label) merged \(remote.deviceID) (\(merged.changed ? "changed" : "no change")\(merged.isFirstSync ? ", first sync" : ""))")
            guard let (before, snapshot) = start.value else { throw fail("\(d.label) merged without starting a try") }
            try await checkMerge(on: d, remote: remote, before: before, state: snapshot)
            return merged
        }
    }

    /// An edit armed to land just before the merge's next store write (on the first transaction by ID).
    static func armEditDuringMerge(_ d: SimDevice, rng: SimRandom) async {
        guard let t = try? await d.export().transactions.sorted(by: { $0.id < $1.id }).first else { return }
        let text = "Test note \(rng.int(0...9))"
        await d.noteDuringMerge("\(d.label) edits \(t.id) while a merge is worked out")
        await d.landEditBeforeNextWrite { store in try await store.setTransactionNote(id: t.id, note: text) }
    }

    // MARK: Nearby

    /// The Mac's coordinator lets the iPhone in (`admitPhone`). With `duringWait`, a cycle holds the Mac's gate
    /// meanwhile: an admission that must wait its turn behind it (one that decides a binding) runs `duringWait` while
    /// it waits; then the cycle ends and the admission goes on, deciding again from the records as they are then.
    /// `duringWait` stands for that cycle: it must not take the Mac's gate itself. A binding that couldn't be decided
    /// (its records not saved) stops the run.
    func admitPhone(_ m: SimDevice, hello: NearbySessionHello,
                    duringWait: (() async throws -> Void)? = nil) async throws -> Bool {
        let admitted = if let duringWait {
            try await admitPhone(m, hello: hello, behindACycle: duringWait)
        } else {
            await m.core.admitPhone(hello)
        }
        let failures = await m.takeFailures()
        if !failures.isEmpty { throw fail("\(m.label) couldn't decide \(hello.engineID)'s binding: \(failures)") }
        return admitted
    }

    private func admitPhone(_ m: SimDevice, hello: NearbySessionHello,
                            behindACycle duringWait: () async throws -> Void) async throws -> Bool {
        guard await m.core.gate.enter() else { return false }
        let finished = SimFlag()
        let admission = Task { @MainActor in
            let admitted = await m.core.admitPhone(hello)
            finished.set()
            return admitted
        }
        // Until it either finished without the gate or queued at it.
        while !(await MainActor.run { finished.value || m.core.gate.waitingCount > 0 }) { await Task.yield() }
        do {
            if await m.core.gate.waitingCount > 0 { try await duringWait() }
        } catch {
            await m.core.gate.leave()
            _ = await admission.value
            throw error
        }
        await m.core.gate.leave()
        return await admission.value
    }

    /// The iPhone's Nearby cycle (its coordinator's `exchangeWithMac`, `anyExchange`) reaching `m`'s listener
    /// (`listenerSession`), then both merges (in either order). False when nothing was exchanged or the exchange didn't
    /// go through.
    @discardableResult
    func nearbyExchange(_ p: SimDevice, _ m: SimDevice, duringWait: (() async throws -> Void)? = nil) async throws -> Bool {
        guard await p.mode == .nearby else { return false }
        reaching = (m, duringWait)
        let outcome = await p.core.exchangeWithMac(anyExchange: true)
        reaching = nil
        let failures = await p.takeFailures()
        if !failures.isEmpty { throw fail("\(p.label)'s bundle wasn't made: \(failures)") }
        let reply: DeviceSyncBundle?
        switch outcome {
        case nil: return false
        case .failure(let error)?:
            if error is SimDropped { return false }
            throw error
        case .success(let b)?: reply = b
        }
        let phoneMerges = !rng.chance(faults.loseDelivery / 2)
        let macMerges = !rng.chance(faults.loseDelivery / 2)
        // The controller queues the Mac's bundle for the merge.
        if let reply { await p.enqueue(reply) }
        let macFirst = macMergesFirst ?? rng.chance(0.5)
        if macFirst, macMerges { try await mergeArrived(m) }
        if phoneMerges { try await mergeArrived(p) } else { await p.dropInbox(); note("\(p.label) quit before merging") }
        if !macFirst, macMerges { try await mergeArrived(m) }
        if !macMerges { await m.dropInbox(); note("\(m.label) quit before merging") }
        return true
    }

    /// The Mac's listener as the iPhone's exchange reaches it (`DeviceSyncTransports.exchange`, the iPhone's
    /// `NearbyClient.exchange` to the Mac's `NearbyListener`), on the Mac `nearbyExchange` aims at. TLS goes through
    /// only on the keys it listens on (the same PSK and service name). Inside, `NearbyInner` over a random exporter
    /// carries the hellos (each must be its member's, as the other's roster lists it) and the bundles. The Mac's
    /// coordinator lets the iPhone in (`admitPhone`), makes its reply (`macOutgoing`) and takes the iPhone's bundle
    /// (`receiveFromPhone`), which the controller queues for the merge. It may drop before the hello or after the reply
    /// was made. Not gone through: `SimDropped`, as a connection failure.
    func listenerSession(_ p: SimDevice, keys: NearbySessionKeys, hello: NearbySessionHello,
                         outgoing: Data) async throws -> (NearbySessionHello, Data) {
        guard let (m, duringWait) = reaching, await listens(m, on: keys) else {
            note("\(p.label) couldn't reach \(reaching?.mac.label ?? "a Mac")")
            throw SimDropped()
        }
        var c = try await innerChannels(p, m, keys: keys)
        if rng.chance(faults.dropExchange / 2) { note("exchange dropped before the hello"); throw SimDropped() }
        guard let (heard, answer) = try await swapHellos(hello, m, &c, keys: keys) else {
            note("\(m.label) refused \(p.label)'s hello")
            throw SimDropped()
        }
        guard try await admitPhone(m, hello: heard, duringWait: duringWait) else {
            note("\(m.label) refused \(p.label)")
            throw SimDropped()
        }
        let reply = await m.core.macOutgoing()
        let failures = await m.takeFailures()
        if !failures.isEmpty { throw fail("\(m.label)'s reply wasn't made: \(failures)") }
        if rng.chance(faults.dropExchange / 2) { note("exchange dropped after the reply was made"); throw SimDropped() }
        note("\(p.label) and \(m.label) swapped bundles")
        let replyData = try c.phone.open(c.mac.seal(kind: NearbyInner.Kind.bundle, reply)).body
        let mineData = try c.mac.open(c.phone.seal(kind: NearbyInner.Kind.bundle, outgoing)).body
        if let b = await m.core.receiveFromPhone(heard, mineData) { await m.enqueue(b) }
        return (answer, replyData)
    }

    // MARK: iCloud

    /// One iCloud cycle, in this order:
    /// 1. the fetch's epoch records first, through `SyncGroup.accept` (`fetchEpochs`); a device the group closed or
    ///    removed saves the notice and stops;
    /// 2. the main republishes its newest epoch record if iCloud's is older or missing (`republish`);
    /// 3. `sendThroughICloud`: the bundle, sealed for the current epoch, if the other device lacks something or the
    ///    epoch moved (`upload`);
    /// 4. the fetch's bundles, each opened after the mark held for its sender, its engine ID checked against the
    ///    member's, then `queueFromICloud` and the merge (`fetchBundles`).
    /// Every fetch deletes the v1 records in the zone first (`deleteV1Records`). A device that isn't in a group or
    /// waits to be added does nothing.
    func iCloudCycle(_ d: SimDevice, fetch: Bool = true) async throws {
        guard await d.mode == .iCloud else { return }
        await settleOwed(d)
        guard await d.saved?.groupNotice == nil, group(d) != nil else { return }
        if fetch { deleteV1Records(d) }
        if fetch, !(try await fetchEpochs(d)) { return }
        try await republish(d)
        try await upload(d)
        guard fetch else { return }
        try await fetchBundles(d)
    }

    /// `queueFromICloud`: a member's opened bundle goes to the merge from the other kind of device, and once bound only
    /// from that device; one from another device than the bound one is a stray.
    @discardableResult
    func queueFromICloud(_ b: DeviceSyncBundle, to d: SimDevice) async -> Bool {
        guard await d.mode == .iCloud else { return false }
        if let s = await d.saved, DeviceSyncPolicy.isFromAnotherDevice(b, state: s) {
            strays += 1
            note("\(d.label) ignores a bundle from \(b.deviceID)")
            return false
        }
        guard b.role != d.role, b.deviceID != d.deviceID else { return false }
        if let peer = await d.saved?.peerDeviceID, b.deviceID != peer { return false }
        await d.enqueue(b)
        return true
    }

    func flushCloud() {
        let reversed = rng.chance(0.5)
        note("iCloud uploads land\(reversed ? ", out of order" : "")")
        cloud.flush(reversed: reversed)
    }

    // MARK: Scripted runs

    /// Both devices on `mode`, paired.
    func pairBoth(_ mode: DeviceSyncMode) async throws {
        try await turnOn(phone, mode)
        try await turnOn(mac, mode)
        try await pairUp()
    }

    /// One fault-free round trip on the transport both are on. Returns the merges, iPhone's first.
    @discardableResult
    func roundTrip() async throws -> [DeviceSyncMerged] {
        step += 1
        mergesThisStep = []
        if await phone.mode == .nearby {
            try await nearbyExchange(phone, mac)
        } else {
            try await iCloudCycle(phone)
            try await iCloudCycle(mac)
            try await iCloudCycle(phone)
        }
        try await afterStep()
        return mergesThisStep
    }

    // MARK: Replays

    /// One of `from`'s bundles made before the last one `to` merged from it, in the same session, delivered to `to`
    /// after it: a stale delivery. It must change nothing. (A bundle of an earlier session isn't replayed: neither
    /// transport hands one over after a newer session's, see the report.)
    func deliverStale(from: SimDevice, to: SimDevice) async throws {
        guard let last = lastMerged[to.label], last.deviceID == from.deviceID else { return }
        // Only while `to`'s records still hold that merge (a start-over since forgets it, and anything is new again).
        guard let s = await to.saved, s.peerBundleAt != nil, s.peerSessionID == last.sessionID else { return }
        let all = (built[from.deviceID] ?? []).compactMap { try? DeviceSyncCodec.decode($0) }
        let older = all.filter { $0.sessionID == last.sessionID && $0.createdAt < last.createdAt }
        guard !older.isEmpty else { return }
        let stale = rng.pick(older)
        note("\(to.label) gets a stale bundle from \(from.label) (made \(Int(stale.createdAt.timeIntervalSince1970)))")
        let before = try await to.export()
        await deliver(stale, to: to)
        let merged = try await mergeArrived(to)
        let after = try await to.export()
        if let merged, merged.changed || DeviceSyncMerge.digest(before) != DeviceSyncMerge.digest(after) {
            throw fail("\(to.label): a stale bundle changed the data")
        }
        lastMerged[to.label] = last
    }

    /// The bundle this device merged last, delivered again, twice: once as the realistic duplicate (after whatever
    /// this device did since), once more. Only while its transport still takes it: Nearby takes one only from a member
    /// of the group, joined (`takesNearbyBundle`), so after a removal or a close nothing arrives.
    ///
    /// The first may bring back one thing only: the sender's own items (and their rows) as the bundle has them, where
    /// this device dropped or changed them without the owner's removal (a backup restored here). Any bundle from their
    /// owner does that ("absence never deletes"; the owner's rows are the truth). Everything else stays as it was:
    /// every other table, and every synced value whose row was held before, the sender's rows included. The second
    /// changes nothing at all.
    ///
    /// The stamps after each are what the merge's own look at the store gives (this device's edits since, stamped),
    /// apart from the other device's stamps on fields of a row not held before the delivery: every merge takes those
    /// again and the next look forgets them, or they came back with their row.
    func applyTwice(_ d: SimDevice) async throws {
        guard let b = lastMerged[d.label], await d.inbox.isEmpty, await d.mode != .off else { return }
        guard let peer = await d.saved?.peerDeviceID, peer == b.deviceID else { return }
        note("\(d.label) gets its last bundle twice more")
        // An edit landing during these merges would change the data by itself.
        let kept = faults
        faults.editDuringMerge = 0
        defer { faults = kept }
        for (n, delivery) in ["again", "a third time"].enumerated() {
            let before = try await d.export()
            var expected = await d.loadState()
            DeviceSyncApply.observe(&expected, payload: before, extras: await d.extras, now: now(d))
            guard await deliver(b, to: d) else {
                guard n == 0 else { throw fail("\(d.label): the same bundle \(delivery) wasn't taken") }
                note("\(d.label) doesn't take it")
                return
            }
            guard let merged = try await mergeArrived(d) else { throw fail("\(d.label): the same bundle \(delivery) wasn't merged") }
            let after = try await d.export()
            let parents = EditKeys.parents(before), accounts = Set(before.accounts.map(\.id))
            let held = { (p: BackupPayload) in EditKeys.extract(p).filter { Self.parentHeld($0.key, parents: parents, accounts: accounts) } }
            let owners = n == 0 ? Set(b.owned.keys) : []
            let ownersAccounts = Set((before.accounts + after.accounts).filter { owners.contains($0.itemID) }.map(\.id))
            let a = comparable(before, dropping: owners, accounts: ownersAccounts)
            let z = comparable(after, dropping: owners, accounts: ownersAccounts)
            if (n > 0 && (merged.changed || DeviceSyncMerge.digest(before) != DeviceSyncMerge.digest(after)))
                || a != z || held(before) != held(after) {
                let what = Set(a.keys).union(z.keys).sorted().filter { a[$0] != z[$0] }.map { table in
                    "\(table): before only \(Array((a[table] ?? []).filter { !(z[table] ?? []).contains($0) }.prefix(2))), after only \(Array((z[table] ?? []).filter { !(a[table] ?? []).contains($0) }.prefix(2)))"
                }
                let hb = held(before), ha = held(after)
                let values = Set(hb.keys).union(ha.keys).filter { hb[$0] != ha[$0] }.sorted().prefix(5)
                throw fail("\(d.label): applying the same bundle \(delivery) changed the data. \(what.joined(separator: "; ")) values: \(Array(values))")
            }
            let stamps = await d.saved?.stamps.stamps ?? [:]
            let moved = Set(expected.stamps.stamps.keys).union(stamps.keys)
                .filter { expected.stamps.stamps[$0] != stamps[$0] && Self.parentHeld($0, parents: parents, accounts: accounts) }
            if !moved.isEmpty {
                throw fail("\(d.label): applying the same bundle \(delivery) moved stamps: \(moved.sorted().prefix(5))")
            }
        }
    }

    // MARK: Invariants after every step

    /// No bundle holds a secret.
    func checkBundle(_ data: Data, from d: SimDevice) throws {
        let json = SimSecrets.bundleJSON(data)
        if SimSecrets.contains(json) { throw fail("\(d.label)'s bundle holds a Plaid cursor") }
        if SimSecrets.containsToken(json) { throw fail("\(d.label)'s bundle holds a Plaid token") }
        if let kind = secrets.find(in: json) { throw fail("\(d.label)'s bundle holds \(kind)") }
    }

    /// No device's sync files hold a secret, and the Mac's store never holds the iPhone's.
    func checkSecrets() async throws {
        for d in [phone, mac] {
            if let s = await d.saved, SimSecrets.contains(SimSecrets.json(s)) { throw fail("\(d.label)'s state holds a secret") }
            if let j = await d.journal, SimSecrets.contains(SimSecrets.json(j)) { throw fail("\(d.label)'s journal holds a secret") }
        }
        for m in macs {
            let items = try await m.export().items
            if items.contains(where: { ($0.transactionsCursor ?? "").contains(SimSecrets.cursorMarker) }) {
                throw fail("\(m.label)'s store holds the iPhone's Plaid cursor")
            }
            if let u = await m.undo, SimSecrets.contains(SimSecrets.json(u)) { throw fail("\(m.label)'s undo copy holds a secret") }
        }
        try await checkGroupSecrets()
    }

    /// A merge on the Mac never takes a Plaid item as its own, never brings one the iPhone didn't send, and removes
    /// one only through the iPhone's removal. A merge on the iPhone never removes a bank.
    func checkMerge(on d: SimDevice, remote: DeviceSyncBundle, before: BackupPayload, state: DeviceSyncState) async throws {
        let after = try await d.export()
        let s = await d.loadState()
        let beforeBanks = Set(before.items.filter { !$0.isImported }.map(\.id))
        let afterBanks = Set(after.items.filter { !$0.isImported }.map(\.id))
        let gone = beforeBanks.subtracting(afterBanks)
        if d.role == .mac {
            if let owned = DeviceSyncBundle.owned(items: after.items, state: s).keys.first(where: { !$0.hasPrefix(Item.importPrefix) }) {
                throw fail("\(d.label) owns Plaid item \(owned) after a merge")
            }
            let sent = Set(remote.owned.keys)
            if let made = afterBanks.subtracting(beforeBanks).first(where: { !sent.contains($0) }) {
                throw fail("\(d.label)'s merge made Plaid item \(made) the iPhone didn't send")
            }
            let removals = Set(remote.removals.filter { $0.deviceID == remote.deviceID }.map(\.itemID))
                .union(state.removals.values.filter { $0.isByOwner && $0.deviceID != d.deviceID }.map(\.itemID))
            if let lost = gone.first(where: { !removals.contains($0) }) {
                throw fail("\(d.label) lost bank \(lost) without the iPhone's removal")
            }
        } else if let lost = gone.first {
            throw fail("\(d.label) lost its bank \(lost) in a merge")
        }
    }

    /// Records the newest stamps since the last start-over on either device (see `checkNoEditLost`).
    func updateOracle() async throws {
        var startedOver = false
        for d in [phone, mac] {
            let e = await d.epochs
            if epochMarks[d.label] != e { startedOver = true; epochMarks[d.label] = e }
        }
        if startedOver { oracle = [:] }
        for d in [phone, mac] {
            guard await d.mode != .off, let s = await d.saved else { continue }
            for (key, stamp) in s.stamps.stamps where !stamp.isBaseline && EditKeys.isSyncable(key) {
                if let held = oracle[key], !beats(stamp, held) { continue }
                oracle[key] = stamp
            }
        }
        // A field of a transaction or account that's gone from both devices went with it.
        let p = try await phone.export(), m = try await mac.export()
        let parents = EditKeys.parents(p).union(EditKeys.parents(m))
        let accounts = Set(p.accounts.map(\.id)).union(m.accounts.map(\.id))
        oracle = oracle.filter { key, _ in Self.parentHeld(key, parents: parents, accounts: accounts) }
    }

    static func parentHeld(_ key: String, parents: Set<String>, accounts: Set<String>) -> Bool {
        let parts = key.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        if (parts.first == "txn" || parts.first == "account"), parts.count >= 3 {
            return parents.contains(parts[0] + "/" + parts[1...(parts.count - 2)].joined(separator: "/"))
        }
        if parts.first == "snapshot", parts.count >= 3 {
            let account = parts[1...(parts.count - 2)].joined(separator: "/")
            return account.hasPrefix("manual:") || accounts.contains(account)
        }
        return true
    }

    /// The rule the brief states: the newer stamp wins; an exact tie goes to the iPhone.
    func beats(_ a: SyncStamp, _ b: SyncStamp) -> Bool {
        if a.editedAt != b.editedAt { return a.editedAt > b.editedAt }
        let aPhone = a.deviceID == phone.deviceID, bPhone = b.deviceID == phone.deviceID
        if aPhone != bPhone { return aPhone }
        if a.deviceID != b.deviceID { return a.deviceID > b.deviceID }
        return a.valueHash > b.valueHash && !(a.deleted && b.deleted)
    }

    /// Everything checked after each operation.
    func afterStep() async throws {
        try await checkSecrets()
        try await checkStartOvers()
        try await updateOracle()
    }
}
