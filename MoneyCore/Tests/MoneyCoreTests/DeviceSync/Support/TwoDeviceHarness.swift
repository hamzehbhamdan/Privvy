import CryptoKit
import Foundation
import Synchronization
import Testing
@testable import MoneyCore

// The two-device simulation: devices, the shared transport, and what the invariants read. Each device runs the app's
// own `DeviceSyncCoordinator`; the harness mirrors the controller's other steps in `SimWorld` (TwoDeviceWorld.swift).
// Every build and merge goes through the real `DeviceSyncApply`, `DeviceSyncCodec` and `DeviceSyncExtrasCodec` over a
// real in-memory store.

/// Something the simulation found wrong. The description names the seed, the step and the operations so far.
struct SimViolation: Error, CustomStringConvertible {
    var description: String
}

/// A value that must never leave the iPhone's store: every Plaid cursor the simulated iPhone writes contains it. And one
/// that must never leave its Keychain: every Plaid access token it holds (`linkBank` plants one in its vault).
enum SimSecrets {
    static let cursorMarker = "cursor-secret"
    static func cursor(_ n: Int) -> String { "\(cursorMarker)-\(n)" }
    static let tokenMarker = "access-sandbox-sim-token"
    static func token(_ n: Int) -> String { "\(tokenMarker)-\(n)" }

    static func containsToken(_ data: Data) -> Bool {
        data.range(of: Data(tokenMarker.utf8)) != nil
    }

    static func contains(_ data: Data) -> Bool {
        data.range(of: Data(cursorMarker.utf8)) != nil
    }

    /// A bundle's JSON, unpacked from the bytes the codec made.
    static func bundleJSON(_ data: Data) -> Data {
        let body = Data(data.dropFirst(DeviceSyncCodec.magic.count + 1))
        return ((try? (body as NSData).decompressed(using: .lzfse)) as Data?) ?? Data()
    }

    static func json<T: Encodable>(_ value: T) -> Data {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .secondsSince1970
        return (try? e.encode(value)) ?? Data()
    }
}

/// The true time of a world and each device's skew from it, read by the devices' coordinators as their clocks.
final class SimTime: Sendable {
    private let held = Mutex<(clock: Date, skews: [String: TimeInterval])>((Date(timeIntervalSince1970: 1_800_000_000), [:]))

    var clock: Date {
        get { held.withLock { $0.clock } }
        set { held.withLock { $0.clock = newValue } }
    }

    var skews: [String: TimeInterval] {
        get { held.withLock { $0.skews } }
        set { held.withLock { $0.skews = newValue } }
    }

    /// The clock of the device labeled `label`.
    func now(_ label: String) -> Date {
        held.withLock { $0.clock.addingTimeInterval($0.skews[label] ?? 0) }
    }
}

/// How many identities and signers a device made: each new one is the next of `SimKeys`, by the device's label.
final class SimKeyCount: Sendable {
    private let held = Mutex<(identities: Int, signers: Int)>((0, 0))

    var identities: Int {
        get { held.withLock { $0.identities } }
        set { held.withLock { $0.identities = newValue } }
    }

    var signers: Int {
        get { held.withLock { $0.signers } }
        set { held.withLock { $0.signers = newValue } }
    }

    func nextIdentity() -> Int { held.withLock { $0.identities += 1; return $0.identities } }
    func nextSigner() -> Int { held.withLock { $0.signers += 1; return $0.signers } }
}

/// The world's random source, shared with what its devices run for it (a merge's tries), so every draw comes from
/// one sequence, in the order made.
final class SimRandom: Sendable {
    private let g: Mutex<SplitMix64>

    init(seed: UInt64) { g = Mutex(SplitMix64(seed: seed)) }

    private init(_ g: SplitMix64) { self.g = Mutex(g) }

    /// Another source that goes on from here on its own (a forked world's).
    func copy() -> SimRandom { SimRandom(g.withLock { $0 }) }

    func next() -> UInt64 { g.withLock { $0.next() } }
    func int(_ range: ClosedRange<Int>) -> Int { g.withLock { $0.int(range) } }
    func chance(_ probability: Double) -> Bool { g.withLock { $0.chance(probability) } }
    func pick<T>(_ options: [T]) -> T { options[int(0...(options.count - 1))] }
}

/// A Nearby exchange that didn't go through (unreachable, dropped, or refused), as a connection failure would.
struct SimDropped: Error {}

/// The store and the state as the last try of a merge found them, for the world's checks.
final class SimMergeStart: Sendable {
    private let held = Mutex<(BackupPayload, DeviceSyncState)?>(nil)

    var value: (BackupPayload, DeviceSyncState)? { held.withLock { $0 } }

    func set(before: BackupPayload, state: DeviceSyncState?) {
        held.withLock { $0 = state.map { (before, $0) } }
    }
}

/// What a device heard: a state save the coordinator asked of its storage, a screen hook, a listener restart (asked
/// by the coordinator, or by the harness's own steps).
enum SimHeard: Equatable {
    case stateSaved, stateWasLoaded, stateFileWasFoundDamaged, groupWasChanged, stateWasChanged, listenerRestarted
    case listenerStopped, syncWasTurnedOn, leftICloud, syncIsTurningOff, syncWasTurnedOff, joinsStopped
    case recoverySeals(saved: Bool), closePublished, closeDelivered
    case failed(DeviceSyncCoordinator.Phase)
    case undoCopyGone, undoNotFinished(savesKeptLanding: Bool), undoWasChanged
    case addRefused(SyncGroupRules.AddRefusal), strayDeviceForgotten, strayBundleIgnored
}

/// A bundle queued for the merge, and its header if it was opened from iCloud.
typealias SimArrival = (bundle: DeviceSyncBundle, header: BundleHeader?)

/// A device's last store export and the edit armed for its next store write, read and written from any thread.
final class SimStoreAccess: Sendable {
    typealias Edit = @Sendable (StoreActor) async throws -> Void

    private let held = Mutex<(lastExport: (BackupPayload, UInt64)?, edit: Edit?)>((nil, nil))

    var lastExport: (BackupPayload, UInt64)? {
        get { held.withLock { $0.lastExport } }
        set { held.withLock { $0.lastExport = newValue } }
    }

    var editBeforeWrite: Edit? {
        get { held.withLock { $0.edit } }
        set { held.withLock { $0.edit = newValue } }
    }

    /// The edit armed for the next write, disarmed as it's taken.
    func takeEdit() -> Edit? {
        held.withLock { h in
            let edit = h.edit
            h.edit = nil
            return edit
        }
    }
}

/// One device as the app runs it for sync: its store (in memory), its extras, sync's files (state, undo copy, journal),
/// its Keychain (the keyring, and on an iPhone its banks' tokens), its coordinator (with the mode), and what the
/// controller keeps in memory (the code it shows, inbox, peer view, the Nearby gate and listener). The coordinator's
/// host, storage, screen and transports: it reads and writes this device's files and keyring.
@MainActor
final class SimDevice: DeviceSyncHost, DeviceSyncStorage, DeviceSyncScreen, DeviceSyncTransports, DeviceSyncCycleHost {
    let label: String
    let role: DeviceRole
    /// The engine ID (`DeviceSyncState.deviceID`): a group member's `engineID`.
    let deviceID: String
    let store: StoreActor
    /// The keyring, as the Keychain keeps it: this device's identity and, once joined, the group.
    nonisolated let keyring: MemorySyncKeyringStore
    /// The banks' access tokens, as the iPhone's Keychain keeps them.
    nonisolated let vault: InMemoryVault

    private(set) var extras: [String: Data] = [:]
    /// The state file. Nil until sync was set up on this device.
    private(set) var saved: DeviceSyncState?
    private(set) var undo: UndoCopy?
    private(set) var journal: DeviceSyncJournal?

    /// The coordinator's mode (which the app keeps for the next launch).
    var mode: DeviceSyncMode { core.mode }
    /// The coordinator's Nearby peer gate.
    var gate: NearbyPeerGate {
        get { core.peerGate }
        set { core.peerGate = newValue }
    }
    /// The coordinator's peer view.
    var peerView: DeviceSyncPeerView {
        get { core.peerView }
        set { core.peerView = newValue }
    }
    /// What arrived for the merge, as the controller queues it: one opened from iCloud with its header.
    var queued: [SimArrival] = []
    var inbox: [DeviceSyncBundle] { queued.map(\.bundle) }
    /// Bundles merged while the phone was locked, as the controller holds them.
    var heldForUnlock: [SimArrival] = []
    /// The folders a merge finds locked (an iPhone before its first unlock): none unless a test sets them.
    var lockedFolders: Set<String> = []
    /// A backup this device exported earlier, for "restore from backup".
    var backup: BackupPayload?

    /// Counted from the states saved and the bundles sent: sessions sent (`wentOut`), first syncs, and epochs (any start
    /// of the records on this device: a new session, a follow of the other device's, or a new first sync).
    private(set) var sessionChanges = 0
    private(set) var firstSyncs = 0
    private(set) var epochs = 0
    private(set) var undoSaves = 0

    // MARK: The group

    /// Whether this device can hold the bank links: then it may lead (be the main of) a group it isn't in yet. The
    /// iPhone, unless a run swaps it (`swapLeads`). The coordinator's.
    var canHoldBankLinks: Bool {
        get { core.canHoldBankLinks }
        set { core.canHoldBankLinks = newValue }
    }
    /// The code this device shows, from the moment it's made until it's spent or runs out (memory only).
    private(set) var offer: JoinOffer?
    /// That code as the screen shows it, for a scanner (a second scan finds it spent).
    private(set) var shownCode: JoinCode?
    /// This device's iCloud transport, over the world's zone.
    let iCloud: SimICloud
    /// The keys the Nearby listener answers to, from the group as it was when the listener (re)started.
    private(set) var listenerKeys: NearbySessionKeys?
    /// The hello the listener answers with, as the coordinator's `listen` made it.
    private(set) var listenerHello: NearbySessionHello?
    /// The last thing that went wrong while syncing, as the problem line says it.
    var problem: DeviceSyncError?
    /// How many identities and signers this device made (each a new one from `SimKeys`).
    nonisolated let keyCount: SimKeyCount
    /// The world's time: the undo copy's clock counts on it, as the app's counts on the system's running time.
    nonisolated let time: SimTime
    var identities: Int { keyCount.identities }
    var signers: Int { keyCount.signers }
    /// Sync's steps on this device, as the app runs them (`DeviceSyncCoordinator`). A relaunch makes a new one.
    private(set) var core: DeviceSyncCoordinator
    /// The world this device is in: the controller's steps the harness still mirrors run there (its iCloud, Nearby and
    /// recovery steps), called from the coordinator's hooks. Nil for a device on its own.
    weak var world: SimWorld?
    /// The seed of the world this device is in, for a failure the device itself finds.
    let seed: UInt64?
    /// Each of sync's files counts its writes, so the secrets check reads only what changed.
    private(set) var versions: [SimFile: Int] = [:]
    /// What this device's storage, screen and transports were told, in order: by the coordinator, and the listener
    /// restarts the harness's own steps make. Tests clear it.
    var heard: [SimHeard] = []

    /// The store's last export, and an edit that lands just before its next write. The store is read and written off
    /// the main actor (`nonisolated`): called from it, the model actor's work runs on the main thread, so every world's
    /// store work would wait for one thread.
    nonisolated let storeAccess = SimStoreAccess()

    /// A device of the world whose time is `time`. Its coordinator reads that time (with this device's skew), makes
    /// identities and signers from `SimKeys`, gives a fresh state this device's engine ID and lists it by its label.
    init(label: String, role: DeviceRole, deviceID: String, time: SimTime, seed: UInt64? = nil,
         keyring: MemorySyncKeyringStore = MemorySyncKeyringStore(), vault: InMemoryVault = InMemoryVault()) throws {
        self.label = label
        self.seed = seed
        self.role = role
        self.deviceID = deviceID
        self.store = StoreActor(modelContainer: try MoneyContainer.make(inMemory: true))
        self.keyring = keyring
        self.vault = vault
        let keyCount = SimKeyCount()
        self.keyCount = keyCount
        self.time = time
        let environment = DeviceSyncEnvironment(
            now: { time.now(label) },
            newEngineID: { deviceID },
            makeIdentity: { SimKeys.identity("\(label)#\(keyCount.nextIdentity())") },
            makeSigner: { SimKeys.signer("\(label)#\(keyCount.nextSigner())") },
            deviceName: label, iCloudAccount: { SimWorld.account }, iCloudReachable: { true })
        core = DeviceSyncCoordinator(role: role, canHoldBankLinks: role == .phone, keyrings: keyring,
                                     environment: environment)
        iCloud = SimICloud(label: label, now: { time.now(label) })
        wire(core)
    }

    private func wire(_ c: DeviceSyncCoordinator) {
        c.host = self
        c.storage = self
        c.screen = self
        c.transports = self
        c.cycleHost = self
    }

    // MARK: The coordinator's host, storage, screen and transports

    /// A demo never syncs. False unless a test says otherwise.
    var isDemo = false
    /// No bank syncs from a device restored in the simulation, unless a test says one does.
    var hasBanksLinkedHere = false

    /// The store's export (`exportWithMark`), and its checked write, an edit armed for it landing first.
    var storeIO: DeviceSyncStoreIO {
        DeviceSyncStoreIO(export: { try await self.exportWithMark() }, write: { try await self.writeStore($0, $1) })
    }

    func deleteReceivedItem(id: String) async throws { try await store.deleteItem(id: id) }

    /// The simulation keeps nothing worked out from the store. Each reload notes how many bundles were waiting then.
    func reloadAfterSync() async { inboxAtReload.append(inbox.count) }

    /// How many arrived bundles were waiting at each reload after sync, in order.
    private(set) var inboxAtReload: [Int] = []

    func readStateFile() -> DeviceSyncStateRead? { saved.map { .loaded($0) } ?? .missing }

    func saveStateFile(_ state: DeviceSyncState) -> Task<Void, Error> {
        heard.append(.stateSaved)
        if failNextStateSave {
            failNextStateSave = false
            return Task { throw DeviceSyncError.filesUnavailable }
        }
        writeStateFile(state)
        return Task {}
    }

    /// The next save of the state file fails, writing nothing (as the app quitting before it would leave it). Tests
    /// set it.
    var failNextStateSave = false

    func deleteJournalFile() throws { setJournal(nil) }

    func journalFileExists() -> Bool { journal != nil }

    func readJournalFile() -> DeviceSyncJournal? { journal }

    /// The mode survives a relaunch in the coordinator's memory, which `relaunch` keeps.
    /// The mode as the app keeps it for the next launch: a relaunch reads it back.
    private(set) var keptMode: DeviceSyncMode = .off

    func keepModeForNextLaunch(_ mode: DeviceSyncMode) { keptMode = mode }

    /// Each time the undo copy was deleted, and whether the time it was kept went too.
    private(set) var undoCopyDeletes: [Bool] = []
    /// The first sync an undo under way counts from, and the undo copy's clock, kept as the app keeps them beside the
    /// copy: a relaunch keeps them.
    private(set) var undoStartedFor: Date?
    private(set) var undoClockKept: DeviceSyncUndoClock?

    func deleteUndoCopy(clockToo: Bool) {
        undoCopyDeletes.append(clockToo)
        undoStartedFor = nil
        if clockToo { undoClockKept = nil }
        setUndo(nil)
    }

    func undoCopyExists() -> Bool { undo != nil }

    func loadUndoCopy() async -> UndoCopy? { undo }

    /// A save of the undo copy fails while this is set.
    var failUndoSaves = false

    func saveUndoCopy(_ copy: UndoCopy) async throws {
        if failUndoSaves { throw DeviceSyncError.filesUnavailable }
        setUndo(copy)
    }

    func undoStarted() -> Date? { undoStartedFor }

    func keepUndoStarted(_ since: Date?) { undoStartedFor = since }

    /// Counted on the world's time, which never goes back, from this device's own clock at the start.
    func undoClock(since: Date) -> DeviceSyncUndoClock {
        let clock = DeviceSyncUndoClock.current(undoClockKept, since: since, now: core.environment.now(),
                                                uptime: time.clock.timeIntervalSince1970, boot: "sim")
        undoClockKept = clock
        return clock
    }

    /// The undo's side data, written as a merge writes it.
    func putBackExtras(_ extras: SyncExtras) async throws { writeExtras(extras) }

    func stateWasLoaded() { heard.append(.stateWasLoaded) }

    func stateFileWasFoundDamaged() { heard.append(.stateFileWasFoundDamaged) }

    /// The group's sync key joins the secrets the world's check looks for.
    func groupWasChanged() {
        heard.append(.groupWasChanged)
        guard let g = core.keyring?.group else { return }
        world?.secrets.add(g.syncKey.withUnsafeBytes { Data($0) }, kind: "a sync key")
        world?.note("\(label)'s group: epoch \(g.epoch)\(core.state?.groupNotice.map { ", \($0)" } ?? "")")
    }

    func stateWasChanged() { heard.append(.stateWasChanged) }

    /// Undo first sync found no copy to put back, or one past its 7 days: the world stops the run.
    func undoCopyIsGone() {
        heard.append(.undoCopyGone)
        failures.append("undo: the copy is gone")
    }

    /// Undo first sync didn't finish: the world stops the run.
    func undoDidNotFinish(savesKeptLanding: Bool) {
        heard.append(.undoNotFinished(savesKeptLanding: savesKeptLanding))
        failures.append("undo: not finished\(savesKeptLanding ? ", saves kept landing" : "")")
    }

    func undoWasChanged() { heard.append(.undoWasChanged) }

    func addWasRefused(_ refusal: SyncGroupRules.AddRefusal, joining m: SyncMember) { heard.append(.addRefused(refusal)) }

    func strayDeviceIsForgotten() { heard.append(.strayDeviceForgotten) }

    /// Counted by the world, as the controller's problem line says another device is syncing.
    func strayBundleIgnored() {
        heard.append(.strayBundleIgnored)
        world?.strays += 1
        world?.note("\(label) ignores a stray bundle")
    }

    /// The problem line says to update, as the controller's does.
    func bundleNeedsNewerVersion(_ error: Error) { problem = error as? DeviceSyncError }

    func newerFormatGone() { problem = nil }

    func joinWentThrough() { problem = nil }

    /// Kept for the world's checks of a merge (`SimWorld.merging`); the simulation keeps no merge backoff.
    func mergeEnded(_ outcome: DeviceSyncCoordinator.MergeOutcome) async { mergeOutcome = outcome }
    var mergeOutcome: DeviceSyncCoordinator.MergeOutcome?

    /// The simulation's cycles keep no backoffs and are never Sync now: the world reads how the exchange ended.
    func exchangeFailed(_ error: Error, userStarted: Bool) { exchanged = .failure(error) }
    /// How the iPhone's last Nearby exchange ended (`exchangeWentThrough`, `exchangeFailed`); nil if none was tried.
    var exchanged: Result<Void, Error>?

    /// The simulation's zone holds no copy of another group to offer.
    func offerOldCopies() {}

    /// The person's "Add?" on the main, as the controller asks it: refused without asking when the coordinator's
    /// `checkAdd` says so, and otherwise the person says Add.
    func confirmAdd(_ m: SyncMember) -> Bool {
        switch core.checkAdd(m) {
        case .ask: return true
        case .refused(let refusal):
            addWasRefused(refusal, joining: m)
            return false
        case .noGroup: return false
        }
    }

    /// Turning on, and Off once it's done, clear the problem line, as the controller's do: a test that wants one set
    /// sets it after.
    func syncWasTurnedOn() {
        heard.append(.syncWasTurnedOn)
        problem = nil
    }

    func syncIsTurningOff() { heard.append(.syncIsTurningOff) }

    func syncWasTurnedOff() {
        heard.append(.syncWasTurnedOff)
        problem = nil
    }

    /// What failed in a step a hook ran (hooks can't throw), or a step the coordinator logs and goes on from, since the
    /// world last looked: the world stops the run.
    private(set) var failures: [String] = []

    func failed(_ error: Error, in phase: DeviceSyncCoordinator.Phase) {
        heard.append(.failed(phase))
        failures.append("\(phase.rawValue): \(error)")
    }

    /// A step a hook ran through the world failed.
    func recordFailure(_ what: String) {
        failures.append(what)
    }

    func takeFailures() -> [String] {
        defer { failures = [] }
        return failures
    }

    nonisolated func bootstrap() async throws { try await store.bootstrap() }

    // MARK: Sync's files

    /// The state is written as the app writes it: into the coordinator's memory, then to the file. Every write of the
    /// harness's own steps goes through here, so the coordinator always holds what was last written.
    func saveState(_ s: DeviceSyncState) {
        core.state = s
        writeStateFile(s)
    }

    /// The state file alone, as the app's storage writes it: the coordinator's memory is the coordinator's to set.
    func writeStateFile(_ s: DeviceSyncState) {
        if let prev = saved {
            if prev.sessionID != s.sessionID { epochs += 1 }
            if let a = prev.peerSessionID, let b = s.peerSessionID, a != b { epochs += 1 }
            if prev.firstSyncAt != s.firstSyncAt { epochs += 1 }
        }
        saved = s
        versions[.state, default: 0] += 1
    }

    /// A merge saved as a first sync (`DeviceSyncMerged.isFirstSync`).
    func firstSyncMerged() {
        firstSyncs += 1
        epochs += 1
    }

    /// A bundle went out with this device's records in `session`: a session other than the last one sent is a start
    /// over the other device sees. (A reset that's followed by another before anything is sent counts once.)
    func wentOut(session: String?) {
        if session != lastSentSession, lastSentSession != nil { sessionChanges += 1 }
        lastSentSession = session
    }

    private var lastSentSession: String?

    /// A bundle was made: it went out with this device's records (`wentOut`), and the world checks it and keeps it,
    /// for duplicate and stale deliveries. A check that fails stops the run.
    func bundleWasBuilt(_ prepared: DeviceSyncPrepared) {
        wentOut(session: prepared.state.sessionID)
        guard let world else { return }
        do {
            try world.checkBundle(prepared.data, from: self)
        } catch {
            failures.append("\(error)")
        }
        world.built[deviceID, default: []].append(prepared.data)
    }

    /// The coordinator's `loadState`: a missing state file gets a fresh state with this device's engine ID. One the
    /// coordinator can't load (another role's) is a failure, recorded with the seed; the run goes on from a fresh
    /// state that isn't saved.
    func loadState() -> DeviceSyncState {
        if let s = core.loadState() { return s }
        Issue.record(Comment(rawValue: "seed \(seed.map { String($0) } ?? "none"): \(label) can't load its state"))
        return DeviceSyncState(deviceID: deviceID, role: role)
    }

    func setUndo(_ c: UndoCopy?) {
        if c != nil { undoSaves += 1 }
        undo = c
        versions[.undo, default: 0] += 1
    }

    func setJournal(_ j: DeviceSyncJournal?) {
        journal = j
        versions[.journal, default: 0] += 1
    }

    func setExtras(_ e: [String: Data]) { extras = e }

    func editExtras(_ change: (inout DeviceSyncExtrasCodec.Values) -> Void) {
        var v = DeviceSyncExtrasCodec.decode(extras)
        change(&v)
        extras = DeviceSyncExtrasCodec.encode(v)
    }

    /// The app's extras apply then collect: through its own stores, so what's kept is what the codec reads back.
    func writeExtras(_ written: SyncExtras) {
        extras = DeviceSyncExtrasCodec.encode(DeviceSyncExtrasCodec.decode(written.values))
    }

    func landEditBeforeNextWrite(_ edit: @escaping @Sendable (StoreActor) async throws -> Void) {
        storeAccess.editBeforeWrite = edit
    }

    /// The edit was meant for one merge's write; a merge that wrote nothing leaves it unused.
    func disarmEdit() { storeAccess.editBeforeWrite = nil }

    nonisolated func writeStore(_ p: BackupPayload, _ mark: UInt64) async throws -> Bool {
        if let edit = storeAccess.takeEdit() { try await edit(store) }
        let written = try await store.applySyncedPayload(p, ifUnchangedSince: mark)
        // An edit landed since the export: nothing was written, and the merge is worked out again. (Redone because the
        // extras changed, it doesn't come here: an edit armed stays armed for the next write.)
        if !written { await noteDuringMerge("\(label) merge redone: an edit landed") }
        return written
    }

    /// The app quits and opens again: a new coordinator, with the mode kept for the next launch (all of the old one's
    /// memory goes, its gate, peer view and Nearby gate included), and the controller memory the harness models goes
    /// too (the problem line, the code shown, the inbox, the bundles held for an unlock), and so does the iCloud
    /// transport's (`SimICloud.relaunch`). Files and the Keychain stay, the files read back through their codecs.
    /// Then the app's launch: an apply cut short is settled first (`settleAtLaunch`), Settings' undo offer is worked
    /// out (`undoOffered`), and with sync on the state, the keyring, the listener and a group made at launch follow
    /// (`activate`); with sync off the keyring is read as the app becomes active.
    func relaunch() async throws {
        let fresh = DeviceSyncCoordinator(role: role, canHoldBankLinks: core.canHoldBankLinks, keyrings: keyring,
                                          environment: core.environment, mode: keptMode)
        wire(fresh)
        core = fresh
        problem = nil
        queued = []
        heldForUnlock = []
        offer = nil
        shownCode = nil
        try iCloud.relaunch()
        let d = JSONDecoder()
        d.dateDecodingStrategy = .secondsSince1970
        if let s = saved { saved = try d.decode(DeviceSyncState.self, from: SimSecrets.json(s)) }
        if let u = undo { undo = try d.decode(UndoCopy.self, from: SimSecrets.json(u)) }
        if let j = journal { journal = try d.decode(DeviceSyncJournal.self, from: SimSecrets.json(j)) }
        for f in SimFile.allCases { versions[f, default: 0] += 1 }
        _ = await core.settleAtLaunch()
        _ = core.undoOffered()
        guard !core.activate() else { return }
        core.reloadKeyring()
        restartListener()
    }

    /// One of sync's files as JSON (nil when there's none), and how many times it was written.
    func file(_ f: SimFile) -> Data? {
        switch f {
        case .state: saved.map(SimSecrets.json)
        case .undo: undo.map(SimSecrets.json)
        case .journal: journal.map(SimSecrets.json)
        }
    }

    func version(_ f: SimFile) -> Int { versions[f] ?? 0 }

    /// The controller's reads and writes for `DeviceSyncApply`, over this device's store and files.
    nonisolated var io: DeviceSyncIO {
        DeviceSyncIO(
            exportStore: { try await self.exportWithMark() },
            writeStore: { try await self.writeStore($0, $1) },
            readExtras: { SyncExtras(await self.extras, lockedFolders: await self.lockedFolders) },
            writeExtras: { await self.writeExtras($0) },
            saveState: { await self.saveState($0) },
            undoExists: { await self.undo != nil },
            loadUndo: { await self.undo },
            saveUndo: { await self.setUndo($0) },
            deleteUndo: { await self.setUndo(nil) },
            readJournal: { await self.journal },
            saveJournal: { await self.setJournal($0) },
            deleteJournal: { await self.setJournal(nil) })
    }

    /// The store holds `p` and nothing else (a copy's store, made from the original's export).
    nonisolated func fillStore(with p: BackupPayload) async throws { try await store.applySyncedPayload(p) }

    nonisolated func sealedBankLogins(groupID: Data, epoch: UInt32, recoveryPublicKey: Data,
                                      macKey: SymmetricKey) async throws -> Data {
        let logins = try RecoveryBankLogins.current(vault: vault, items: try await export().items)
        return try RecoveryBankLogins.seal(logins, groupID: groupID, epoch: epoch, to: recoveryPublicKey, macKey: macKey)
    }

    nonisolated func applyRestore(banksPayload: Data?, groupID: Data, key: RecoveryKey,
                                  progress: (@Sendable (Double) -> Void)?,
                                  plan: @escaping @Sendable (Set<String>) -> RestorePlan) async throws -> RestorePlan {
        try await RecoveryRestore.apply(banksPayload: banksPayload, groupID: groupID, key: key, vault: vault, store: store,
                                        progress: progress, plan: plan)
    }

    nonisolated func export() async throws -> BackupPayload {
        try await exportWithMark().0
    }

    /// The store's export, read again only after a save (every write bumps the store's save counter, as the merge's
    /// "unchanged since" check relies on).
    nonisolated func exportWithMark() async throws -> (BackupPayload, UInt64) {
        if let cached = storeAccess.lastExport, cached.1 == StoreSaveCounter.value(store.saveCounterKey) { return cached }
        let fresh = try await store.exportForSync(now: SyncStamp.baselineDate)
        storeAccess.lastExport = fresh
        return fresh
    }

    /// Everything a copy of this device needs (for running the same history in another order). A code shown is
    /// shown again on the copy, with a secret of its own (an offer can't be copied).
    func copy(label: String, time: SimTime, now: Date, uptime: Duration) async throws -> SimDevice {
        let twin = try SimDevice(label: label, role: role, deviceID: deviceID, time: time, seed: seed,
                                 keyring: MemorySyncKeyringStore(try keyring.load()), vault: vault)
        try await twin.fillStore(with: try await export())
        await twin.restore(extras: extras, saved: saved, undo: undo, journal: journal, mode: mode, gate: gate,
                           peerView: peerView, queued: queued, heldForUnlock: heldForUnlock, backup: backup)
        await twin.restoreGroup(canHoldBankLinks: canHoldBankLinks, iCloud: iCloud, listenerKeys: listenerKeys,
                                problem: problem, identities: identities, signers: signers)
        await twin.restoreMemory(of: core)
        await twin.restoreUndoNotes(started: undoStartedFor, clock: undoClockKept)
        if let offer, offer.code != nil, let id = try keyring.load()?.identity.deviceID {
            await twin.show(JoinOffer(deviceID: id, now: now, uptime: uptime))
        }
        return twin
    }

    private func restore(extras: [String: Data], saved: DeviceSyncState?, undo: UndoCopy?, journal: DeviceSyncJournal?,
                         mode: DeviceSyncMode, gate: NearbyPeerGate, peerView: DeviceSyncPeerView,
                         queued: [SimArrival], heldForUnlock: [SimArrival], backup: BackupPayload?) {
        self.extras = extras
        self.saved = saved
        self.undo = undo
        self.journal = journal
        core.mode = mode
        keptMode = mode
        self.gate = gate
        self.peerView = peerView
        self.queued = queued
        self.heldForUnlock = heldForUnlock
        self.backup = backup
    }

    private func restoreUndoNotes(started: Date?, clock: DeviceSyncUndoClock?) {
        undoStartedFor = started
        undoClockKept = clock
    }

    /// The coordinator's memory, as the original's holds it now (its keyring is the same as the copied one).
    private func restoreMemory(of original: DeviceSyncCoordinator) {
        core.state = original.state
        core.stateDamaged = original.stateDamaged
        core.outside = original.outside
        core.outsideSeq = original.outsideSeq
        core.keyringRead = original.keyringRead
        core.iCloudRun = original.iCloudRun
    }

    private func restoreGroup(canHoldBankLinks: Bool, iCloud: SimICloud, listenerKeys: NearbySessionKeys?,
                              problem: DeviceSyncError?, identities: Int, signers: Int) {
        self.canHoldBankLinks = canHoldBankLinks
        self.iCloud.restore(from: iCloud)
        self.listenerKeys = listenerKeys
        self.problem = problem
        keyCount.identities = identities
        keyCount.signers = signers
    }

    // MARK: Controller memory

    /// The coordinator's `saveMode`.
    func setMode(_ m: DeviceSyncMode) { core.saveMode(m) }
    func setWorld(_ w: SimWorld) {
        world = w
        iCloud.world = w
    }
    func enqueue(_ b: DeviceSyncBundle) { queued.append((b, nil)) }
    func dropInbox(except senders: Set<String>) {
        queued = queued.filter { senders.contains($0.bundle.deviceID) }
        heldForUnlock = heldForUnlock.filter { senders.contains($0.bundle.deviceID) }
    }

    // MARK: The coordinator's cycle host

    /// The simulated app is set up, not paused and signed in to iCloud, unless a test says otherwise.
    var appMayRunCycle = true

    var arrivedBundles: [DeviceSyncBundle] { inbox }

    func finishInbox(upTo n: Int) {
        for case let h? in queued.prefix(n).map(\.header) {
            iCloud.accept(h)
            iCloud.consume(h)
        }
        queued.removeFirst(min(n, queued.count))
    }

    func holdsICloudBundle(_ header: BundleHeader) -> Bool { (queued + heldForUnlock).contains { $0.header == header } }

    func queueBundle(_ bundle: DeviceSyncBundle, header: BundleHeader?) { queued.append((bundle, header)) }

    /// As the controller's: the bundles merged while locked are kept, to merge again after the unlock. The simulation's
    /// runs have no locked folders (only a test sets `lockedFolders`), so none is held there.
    func holdForUnlock(upTo n: Int) {
        heldForUnlock.append(contentsOf: queued.prefix(n))
        queued.removeFirst(min(n, queued.count))
    }

    /// As the controller's, with no folder locked standing for the unlock.
    func requeueHeldForUnlock() {
        guard !heldForUnlock.isEmpty, lockedFolders.isEmpty else { return }
        queued.insert(contentsOf: heldForUnlock, at: 0)
        heldForUnlock = []
    }

    /// While the world runs a merge (`mergeAttempt` set), each try starts with the world's step.
    func mergeWillTry() async throws { try await mergeAttempt?() }

    /// This device's reads and writes, the state saved through the coordinator's `commitNow`.
    func io(since seq: Int) -> DeviceSyncIO {
        var io: DeviceSyncIO = self.io
        io.saveState = { @MainActor [weak self] s in
            guard let self else { throw CancellationError() }
            try await self.core.commitNow(s, since: seq)
        }
        return io
    }

    /// The simulation asks for no cycle: its world runs each one.
    func stopAskingForCycles() {}

    /// The simulation's cycles keep no backoffs.
    func cyclesStartAfresh() {}

    /// The simulation's cycles are never Sync now, so nothing is worded, and its one account is known.
    func fetchedFromICloud(_ error: Error?, userStarted: Bool) async {}

    /// Not saved, the simulation's next cycle tries again: its cycles keep no backoffs.
    func recoverySeals(saved: Bool) { heard.append(.recoverySeals(saved: saved)) }

    /// An exchange went through: the problem line clears, as the controller's does.
    func exchangeWentThrough() {
        problem = nil
        exchanged = .success(())
    }

    /// What the world does at the start of each attempt of a merge it runs; nil outside one.
    private(set) var mergeAttempt: (@Sendable () async throws -> Void)?
    /// What happened during a merge the world ran, for its log, in order.
    private var mergeNotes: [String] = []

    func setMergeAttempt(_ attempt: (@Sendable () async throws -> Void)?) { mergeAttempt = attempt }
    func noteDuringMerge(_ line: String) { mergeNotes.append(line) }

    func takeMergeNotes() -> [String] {
        defer { mergeNotes = [] }
        return mergeNotes
    }
    func setBackup(_ b: BackupPayload?) { backup = b }

    // MARK: The group's memory and files

    /// The coordinator's `createGroupIfLeading`.
    func createGroupIfLeading() throws { try core.createGroupIfLeading() }

    /// The coordinator's `createGroupAtLaunch`.
    func createGroupAtLaunch() throws { try core.createGroupAtLaunch() }

    /// The coordinator's `resetState`.
    func resetState() { core.resetState() }

    /// The coordinator's `rekey(recovery:)`.
    func rekey(recovery: DeviceSyncCoordinator.RecoveryChange) throws { try core.rekey(recovery: recovery) }

    /// The coordinator's `keyringMakingIdentity`.
    func keyringMakingIdentity() throws -> SyncKeyring { try core.keyringMakingIdentity() }

    /// The coordinator's `saveKeyring`: the keyring in one write, then the listener moves to the group's keys of now.
    func saveKeyring(_ k: SyncKeyring) throws { try core.saveKeyring(k) }

    /// The keyring goes, and the coordinator's memory says there's none (as Off's group step does).
    func deleteKeyring() throws {
        try keyring.delete()
        core.keyringRead = .success(nil)
    }

    /// Whether this device may lead (the coordinator's `mayLead`, from the keyring as last read): the main of its
    /// group, or no group and it can hold the bank links.
    func mayLead() -> Bool { core.mayLead(core.keyring) }

    func setCanHoldBankLinks(_ v: Bool) { canHoldBankLinks = v }
    func setProblem(_ e: DeviceSyncError?) { problem = e }
    func show(_ o: JoinOffer?) {
        offer = o
        shownCode = o?.code
    }

    /// The listener answers to the group's keys of now (the coordinator's `listenable`): none while off, without a
    /// group, or once the group said this device was removed or sync was turned off. The app's stops one on other keys
    /// and asks for a cycle, whose `listen` starts it; here it's started at once, as that cycle would only while one may
    /// run with the state loaded. The hello it answers with is the one `listen` last gave, if any.
    func restartListener() {
        heard.append(.listenerRestarted)
        let keys = core.canRun && core.state != nil ? core.listenable.map { NearbySessionKeys(group: $0.1) } : nil
        if keys == nil || keys?.psk != listenerKeys?.psk { listenerHello = nil }
        listenerKeys = keys
    }

    func stopListener() {
        heard.append(.listenerStopped)
        listenerKeys = nil
        listenerHello = nil
    }

    /// The Mac's cycle wants its listener (the coordinator's `listen`): on the group's keys, answering with its hello,
    /// or none.
    func listen(_ wanted: (group: SyncGroup, me: NearbySessionHello)?) async {
        listenerKeys = wanted.map { NearbySessionKeys(group: $0.group) }
        listenerHello = wanted?.me
    }

    /// This device's transport, with iCloud chosen or `evenIfOff`, as the app makes one.
    func iCloud(evenIfOff: Bool) -> (any DeviceSyncICloud)? { mode == .iCloud || evenIfOff ? iCloud : nil }

    /// The one account the world's devices share is always signed in.
    func iCloudForRestore() async throws -> any DeviceSyncICloud { iCloud }

    /// The transport runs from the start, unless a test stopped it (an account change replaces it in the app).
    var iCloudRunning: (any DeviceSyncICloud)? { iCloudStopped ? nil : iCloud }
    var iCloudStopped = false

    func stopICloud(_ t: any DeviceSyncICloud) {}

    /// The world's `leaveICloud` (the controller's, mirrored there).
    func leaveICloud() async {
        heard.append(.leftICloud)
        await world?.leaveICloud(self)
    }

    /// The world's `publishClose` (the iCloud transport's publish, after the coordinator's `groupStillInICloud`).
    func publishClose(_ record: EpochRecord, groupID: Data) async {
        heard.append(.closePublished)
        await world?.publishClose(record, groupID: groupID, from: self)
    }

    /// The world's `deliverClosing`: the simulation's Nearby reaches the other device whichever one sends, while both
    /// are on Nearby on the same keys.
    func deliverClose(_ record: EpochRecord, group: SyncGroup, hello: NearbySessionHello) async {
        heard.append(.closeDelivered)
        do {
            try await world?.deliverClosing(record, from: self)
        } catch {
            failures.append("delivering the close: \(error)")
        }
    }

    /// The code shown goes (the simulation has no spent codes' listeners, nor a join line).
    func stopJoins() {
        heard.append(.joinsStopped)
        show(nil)
    }

    /// The iPhone reaches the Mac's listener through the world (`SimWorld.listenerSession`); without one, nothing.
    func exchange(keys: NearbySessionKeys, hello: NearbySessionHello, outgoing: Data) async throws
        -> (NearbySessionHello, Data) {
        guard let world else { throw SimDropped() }
        return try await world.listenerSession(self, keys: keys, hello: hello, outgoing: outgoing)
    }

    /// The coordinator's `saveNotice`: the notice is saved in the state, and sync stops (the listener goes).
    func saveNotice(_ n: GroupNotice) { core.saveNotice(n) }
}

/// Sync's files on a device, as the secrets check reads them.
enum SimFile: CaseIterable, Sendable {
    case state, undo, journal
}

/// Identities and main signers for the simulation, made once per name for the whole test process: a device that
/// starts over gets the next one (a new identity), and no run generates post-quantum keys on every step.
enum SimKeys {
    private static let identities = Mutex<[String: DeviceIdentity]>([:])
    private static let signers = Mutex<[String: MainSigner]>([:])

    static func identity(_ name: String) -> DeviceIdentity {
        identities.withLock { held in
            if let i = held[name] { return i }
            // A failure here is the system's random generator failing: nothing a test can go on from.
            let made = try! DeviceIdentity.make()
            held[name] = made
            return made
        }
    }

    static func signer(_ name: String) -> MainSigner {
        signers.withLock { held in
            if let s = held[name] { return s }
            let made = try! MainSigner.make()
            held[name] = made
            return made
        }
    }
}

/// Every secret the simulation made (sync keys, join secrets, recovery seeds), and a fast search for any of them in
/// a file or payload: as raw bytes, base64 (standard, standard inside a JSON string, and URL-safe, up to its last 4
/// characters, which depend on what follows) and hex (lower and upper case). Every form is at least 32 bytes, so the
/// search looks at every 25th
/// position only, each against all 8-byte windows of all forms (any occurrence covers one such position).
struct SimSecretBook: Sendable {
    private static let window = 8
    private static let stride = 32 - window + 1

    private(set) var count = 0
    private var kinds: [String] = []
    private(set) var values: [(kind: String, value: Data)] = []
    private var forms: [(secret: Int, bytes: [UInt8])] = []
    private var windows: [UInt64: [(form: Int, offset: Int)]] = [:]
    private var filter = [UInt64](repeating: 0, count: 1 << 14)
    private var seen: Set<Data> = []

    mutating func add(_ secret: Data, kind: String) {
        precondition(secret.count >= 32, "A secret shorter than the search's stride")
        guard seen.insert(secret).inserted else { return }
        let index = count
        count += 1
        kinds.append(kind)
        values.append((kind, secret))
        let b64 = secret.base64EncodedString()
        let url = b64.replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
        let hex = secret.map { String(format: "%02x", $0) }.joined()
        // Base64 in a JSON string: JSONEncoder writes each "/" as "\/".
        let inJSON = String(b64.dropLast(4)).replacingOccurrences(of: "/", with: "\\/")
        var all = [Array(secret), Array(b64.utf8.dropLast(4)), Array(url.utf8.dropLast(4)), Array(hex.utf8),
                   Array(hex.uppercased().utf8)]
        if inJSON.utf8.count != b64.utf8.count - 4 { all.append(Array(inJSON.utf8)) }
        for bytes in all {
            let f = forms.count
            forms.append((index, bytes))
            for o in 0...(bytes.count - Self.window) {
                let w = bytes.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: o, as: UInt64.self) }
                windows[w, default: []].append((f, o))
                let h = Self.slot(w)
                filter[h >> 6] |= 1 << UInt64(h & 63)
            }
        }
    }

    /// The kind of the first secret found in `data`, among those added from number `first` on.
    func find(in data: Data, from first: Int = 0) -> String? {
        guard first < count, data.count >= Self.window else { return nil }
        return data.withUnsafeBytes { raw -> String? in
            guard let base = raw.baseAddress else { return nil }
            return filter.withUnsafeBufferPointer { f -> String? in
                var i = 0
                let last = raw.count - Self.window
                while i <= last {
                    let w = (base + i).loadUnaligned(as: UInt64.self)
                    let h = Self.slot(w)
                    if f[h >> 6] & (1 << UInt64(h & 63)) != 0, let hits = windows[w] {
                        for (form, offset) in hits where forms[form].secret >= first {
                            let start = i - offset, bytes = forms[form].bytes
                            guard start >= 0, start + bytes.count <= raw.count else { continue }
                            if memcmp(base + start, bytes, bytes.count) == 0 { return kinds[forms[form].secret] }
                        }
                    }
                    i += Self.stride
                }
                return nil
            }
        }
    }

    private static func slot(_ w: UInt64) -> Int { Int(truncatingIfNeeded: (w &* 0x9E37_79B9_7F4A_7C15) >> 44) }
}

/// The iCloud zone, as format 2 keeps it: every record by name (each device's sealed bundle as a manifest and its
/// chunks, each group's epoch record, the recovery seals), what was deleted, and a change counter the devices fetch
/// from. Uploads not on the server yet wait in `pending` (CloudKit retries them).
struct SimCloud: Sendable {
    struct Entry: Sendable {
        var piece: ICloudPiece2
        var seq: Int
    }

    private(set) var records: [String: Entry] = [:]
    private(set) var tombstones: [String: Int] = [:]
    private(set) var seq = 0
    /// Bundles uploaded late: they land on the next flush.
    var pending: [SealedBundle] = []
    /// iCloud can't be reached for deletes now (offline, a server error): every delete a device owes stays owed
    /// (Task 16, fix round 1).
    var failingDeletes = false

    var names: [String] { records.keys.sorted() }
    /// The format 2 records.
    var pieces: [ICloudPiece2] {
        names.compactMap { records[$0]?.piece }.filter { if case .legacy = $0 { false } else { true } }
    }

    /// The v1 records (format 1, by an older version of Finances), by their owners' engine IDs: a test puts them
    /// there. Only their names are ever read, to delete them.
    var v1: Set<String> {
        get { Set(names.compactMap(ICloudChunks.legacyOwner)) }
        set {
            for n in names {
                if let owner = ICloudChunks.legacyOwner(ofRecordName: n), !newValue.contains(owner) { delete(n) }
            }
            for e in newValue.subtracting(v1).sorted() {
                put(.legacy(recordName: ICloudChunks.legacyManifestPrefix + e))
            }
        }
    }

    // MARK: Writes

    mutating func upload(_ sealed: SealedBundle, delayed: Bool) {
        if delayed { pending.append(sealed) } else { land(sealed) }
    }

    /// A bundle reaches the server: its manifest and chunks, and the leftover chunks of a longer earlier bundle of
    /// the same device go (as the transport does). An older generation never replaces a newer one.
    mutating func land(_ sealed: SealedBundle) {
        let h = sealed.header
        let group = ICloudRecords2.hex(h.groupID), device = h.deviceID.hex
        let name = ICloudRecords2.manifestName(group: group, device: device)
        if case .manifest(_, _, let held)? = records[name]?.piece, let old = try? BundleSeal.header(ofManifest: held),
           old.generation >= h.generation { return }
        put(.manifest(group: group, device: device, payload: sealed.manifest))
        for (i, chunk) in sealed.chunks.enumerated() {
            put(.chunk(group: group, device: device, index: UInt32(i), payload: chunk))
        }
        let prefix = "\(ICloudRecords2.chunkPrefix)\(group)-\(device)-"
        for n in names where n.hasPrefix(prefix) {
            if let i = UInt32(n.dropFirst(prefix.count)), i >= h.chunkCount { delete(n) }
        }
    }

    /// The main's epoch record for `group`. The same record again changes nothing.
    mutating func publish(epoch payload: Data, group: Data) {
        let piece = ICloudPiece2.epoch(group: ICloudRecords2.hex(group), payload: payload)
        if records[piece.recordName]?.piece == piece { return }
        put(piece)
    }

    mutating func put(_ piece: ICloudPiece2) {
        seq += 1
        records[piece.recordName] = Entry(piece: piece, seq: seq)
        tombstones[piece.recordName] = nil
    }

    mutating func delete(_ name: String) {
        guard records[name] != nil else { return }
        seq += 1
        records[name] = nil
        tombstones[name] = seq
    }

    mutating func flush(reversed: Bool) {
        let all = reversed ? pending.reversed() : pending
        pending = []
        for b in all { land(b) }
    }

    /// A device's bundles (by its group device ID, in hex), in every group, landed or not: how many records went.
    @discardableResult
    mutating func removeBundles(of d: String) -> Int {
        var count = 0
        for n in names {
            switch records[n]?.piece {
            case .manifest(_, d, _)?, .chunk(_, d, _, _)?:
                delete(n)
                count += 1
            default: break
            }
        }
        pending.removeAll { $0.header.deviceID.hex == d }
        return count
    }

    /// "Delete old copy": every record of the group, by its ID.
    mutating func removeGroup(_ group: Data) {
        for n in ICloudRecords2.recordNames(ofGroup: ICloudRecords2.hex(group), among: names) { delete(n) }
    }

    // MARK: Reads

    /// What changed after `token`, in order, and the token to fetch from next. A fetch from the start (token 0) gets
    /// the records there are and no deletions, as CloudKit's does.
    func changes(since token: Int) -> (pieces: [ICloudPiece2], deleted: [String], token: Int) {
        let pieces = records.values.filter { $0.seq > token }.sorted { $0.seq < $1.seq }.map(\.piece)
        let deleted = token == 0 ? [] : tombstones.filter { $0.value > token }.sorted { $0.value < $1.value }.map(\.key)
        return (pieces, deleted, seq)
    }

    func epochRecord(of group: Data) -> Data? {
        guard case .epoch(_, let payload)? = records["\(ICloudRecords2.epochPrefix)\(ICloudRecords2.hex(group))"]?.piece
        else { return nil }
        return payload
    }

    func epoch(of group: Data) -> UInt32? { epochRecord(of: group).flatMap { try? EpochRecord(decoding: $0).epoch } }

    func recovery(of group: Data) -> Data? {
        guard case .recovery(_, let payload)? = records["\(ICloudRecords2.recoveryPrefix)\(ICloudRecords2.hex(group))"]?.piece
        else { return nil }
        return payload
    }

    func recoveryBanks(of group: Data) -> Data? {
        guard case .recoveryBanks(_, let payload)? =
                records["\(ICloudRecords2.recoveryBanksPrefix)\(ICloudRecords2.hex(group))"]?.piece
        else { return nil }
        return payload
    }

    /// The whole bundles of a group on the server, each with its chunks.
    func bundles(of group: Data) -> [(header: BundleHeader, manifest: Data, chunks: [UInt32: Data])] {
        let g = ICloudRecords2.hex(group)
        return names.compactMap { n -> (header: BundleHeader, manifest: Data, chunks: [UInt32: Data])? in
            guard case .manifest(g, let d, let payload)? = records[n]?.piece,
                  let h = try? BundleSeal.header(ofManifest: payload) else { return nil }
            var chunks: [UInt32: Data] = [:]
            for i in 0..<h.chunkCount {
                guard case .chunk(_, _, _, let c)? = records[ICloudRecords2.chunkName(group: g, device: d, index: i)]?.piece
                else { return nil }
                chunks[i] = c
            }
            return (h, payload, chunks)
        }
    }

    /// Every payload held or waiting, for the secrets check: the records changed after `seq` (all of them from 0).
    func payloads(after seq: Int) -> [Data] {
        var out: [Data] = []
        for e in records.values where e.seq > seq {
            switch e.piece {
            case .manifest(_, _, let d), .chunk(_, _, _, let d), .epoch(_, let d), .recovery(_, let d),
                 .recoveryBanks(_, let d): out.append(d)
            case .legacy: break
            }
        }
        return out
    }

    var pendingPayloads: [Data] {
        pending.flatMap { [$0.manifest] + $0.chunks }
    }

    /// A newer format's manifest from `device`: its version byte (after the 4-byte magic) set to `version`.
    mutating func bumpVersion(ofManifestFrom device: SyncDeviceID, group: Data, to version: UInt8) {
        let name = ICloudRecords2.manifestName(group: ICloudRecords2.hex(group), device: device.hex)
        guard case .manifest(let g, let d, var payload)? = records[name]?.piece else { return }
        payload[payload.startIndex + 4] = version
        put(.manifest(group: g, device: d, payload: payload))
    }
}

/// A counting semaphore for the seeded runs.
actor SimSlots {
    static let shared = SimSlots(limit: ProcessInfo.processInfo.environment["DEVICESYNC_PARALLEL"].flatMap(Int.init) ?? 4)

    let limit: Int
    private var running = 0
    private var waiting: [CheckedContinuation<Void, Never>] = []

    init(limit: Int) { self.limit = max(1, limit) }

    func enter() async {
        if running < limit { running += 1; return }
        await withCheckedContinuation { waiting.append($0) }
    }

    func leave() {
        if waiting.isEmpty { running -= 1 } else { waiting.removeFirst().resume() }
    }

    /// Every slot, for a run that's timed: no other world runs meanwhile. Several tests may time themselves this way:
    /// they take turns (two taking slots one by one at once would each hold some and wait for the rest, forever).
    func enterAll() async {
        await lockAll()
        for _ in 0..<limit { await enter() }
    }

    func leaveAll() {
        for _ in 0..<limit { leave() }
        unlockAll()
    }

    private var allHeld = false
    private var allWaiting: [CheckedContinuation<Void, Never>] = []

    private func lockAll() async {
        if !allHeld { allHeld = true; return }
        await withCheckedContinuation { allWaiting.append($0) }
    }

    private func unlockAll() {
        if allWaiting.isEmpty { allHeld = false } else { allWaiting.removeFirst().resume() }
    }
}
