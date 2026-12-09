import Foundation
@testable import MoneyCore

// The two-device simulation (Task 10a): devices, the shared transport, and what the invariants read. The controller's
// steps are mirrored in `SimWorld` (TwoDeviceWorld.swift); every build and merge goes through the real
// `DeviceSyncApply`, `DeviceSyncCodec` and `DeviceSyncExtrasCodec` over a real in-memory store.

/// Something the simulation found wrong. The description names the seed, the step and the operations so far.
struct SimViolation: Error, CustomStringConvertible {
    var description: String
}

/// A value that must never leave the iPhone's store: every Plaid cursor the simulated iPhone writes contains it.
enum SimSecrets {
    static let cursorMarker = "cursor-secret"
    static func cursor(_ n: Int) -> String { "\(cursorMarker)-\(n)" }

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

/// One device as the app runs it for sync: its store (in memory), its extras, sync's files (state, undo copy, journal)
/// and what the controller keeps in memory (mode, pairing, inbox, peer view, the Nearby gate).
actor SimDevice {
    let label: String
    let role: DeviceRole
    let deviceID: String
    let store: StoreActor

    private(set) var extras: [String: Data] = [:]
    /// The state file. Nil until sync was set up on this device.
    private(set) var saved: DeviceSyncState?
    private(set) var undo: UndoCopy?
    private(set) var journal: DeviceSyncJournal?

    var mode: DeviceSyncMode = .off
    /// iPhone: the Mac and code its Nearby pairing is for.
    var pairing: SimPairing?
    /// Mac: the code it shows (its pairing), if any.
    var code: SimPairing?
    var gate = NearbyPeerGate()
    var peerView = DeviceSyncPeerView()
    var inbox: [DeviceSyncBundle] = []
    /// This device's clock, ahead (+) or behind (-) the true time.
    var skew: TimeInterval = 0
    /// A backup this device exported earlier, for "restore from backup".
    var backup: BackupPayload?
    /// iCloud: the generation last handed to the app, by sending device (the transport's inbox books).
    var delivered: [String: Int] = [:]

    /// Counted from the states saved and the bundles sent: sessions sent (`wentOut`), first syncs, and epochs (any start
    /// of the records on this device: a new session, a follow of the other device's, or a new first sync).
    private(set) var sessionChanges = 0
    private(set) var firstSyncs = 0
    private(set) var epochs = 0
    private(set) var undoSaves = 0

    /// An edit that lands just before the next store write of a merge (so the write is refused and redone).
    private var editBeforeWrite: (@Sendable (StoreActor) async throws -> Void)?

    init(label: String, role: DeviceRole, deviceID: String) throws {
        self.label = label
        self.role = role
        self.deviceID = deviceID
        self.store = StoreActor(modelContainer: try MoneyContainer.make(inMemory: true))
    }

    func bootstrap() async throws { try await store.bootstrap() }

    // MARK: Sync's files

    func saveState(_ s: DeviceSyncState) {
        if let prev = saved {
            if prev.sessionID != s.sessionID { epochs += 1 }
            if let a = prev.peerSessionID, let b = s.peerSessionID, a != b { epochs += 1 }
            if prev.firstSyncAt != s.firstSyncAt { epochs += 1 }
        }
        saved = s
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

    /// The controller's `loadState`: a missing state file gets a fresh state with this device's ID.
    func loadState() -> DeviceSyncState {
        if let saved { return saved }
        let s = DeviceSyncState(deviceID: deviceID, role: role)
        saveState(s)
        return s
    }

    func setUndo(_ c: UndoCopy?) {
        if c != nil { undoSaves += 1 }
        undo = c
    }

    func setJournal(_ j: DeviceSyncJournal?) { journal = j }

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
        editBeforeWrite = edit
    }

    /// The edit was meant for one merge's write; a merge that wrote nothing leaves it unused.
    func disarmEdit() { editBeforeWrite = nil }

    func writeStore(_ p: BackupPayload, _ mark: UInt64) async throws -> Bool {
        if let edit = editBeforeWrite {
            editBeforeWrite = nil
            try await edit(store)
        }
        return try await store.applySyncedPayload(p, ifUnchangedSince: mark)
    }

    /// The app quits and opens again: memory goes, files stay (read back through their codecs).
    func relaunch() throws {
        peerView = DeviceSyncPeerView()
        inbox = []
        gate = NearbyPeerGate()
        let d = JSONDecoder()
        d.dateDecodingStrategy = .secondsSince1970
        if let s = saved { saved = try d.decode(DeviceSyncState.self, from: SimSecrets.json(s)) }
        if let u = undo { undo = try d.decode(UndoCopy.self, from: SimSecrets.json(u)) }
        if let j = journal { journal = try d.decode(DeviceSyncJournal.self, from: SimSecrets.json(j)) }
    }

    /// The controller's reads and writes for `DeviceSyncApply`, over this device's store and files.
    nonisolated var io: DeviceSyncIO {
        DeviceSyncIO(
            exportStore: { try await self.exportWithMark() },
            writeStore: { try await self.writeStore($0, $1) },
            readExtras: { SyncExtras(await self.extras) },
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

    func export() async throws -> BackupPayload {
        try await exportWithMark().0
    }

    /// The store's export, read again only after a save (every write bumps the store's save counter, as the merge's
    /// "unchanged since" check relies on).
    func exportWithMark() async throws -> (BackupPayload, UInt64) {
        if let cached = lastExport, cached.1 == StoreSaveCounter.value(store.saveCounterKey) { return cached }
        let fresh = try await store.exportForSync(now: SyncStamp.baselineDate)
        lastExport = fresh
        return fresh
    }

    private var lastExport: (BackupPayload, UInt64)?

    /// Everything a copy of this device needs (for running the same history in another order).
    func copy(label: String) async throws -> SimDevice {
        let twin = try SimDevice(label: label, role: role, deviceID: deviceID)
        try await twin.store.applySyncedPayload(try await export())
        await twin.restore(extras: extras, saved: saved, undo: undo, journal: journal, mode: mode, pairing: pairing,
                           code: code, gate: gate, peerView: peerView, inbox: inbox, skew: skew, backup: backup,
                           delivered: delivered)
        return twin
    }

    private func restore(extras: [String: Data], saved: DeviceSyncState?, undo: UndoCopy?, journal: DeviceSyncJournal?,
                         mode: DeviceSyncMode, pairing: SimPairing?, code: SimPairing?, gate: NearbyPeerGate,
                         peerView: DeviceSyncPeerView, inbox: [DeviceSyncBundle], skew: TimeInterval,
                         backup: BackupPayload?, delivered: [String: Int]) {
        self.extras = extras
        self.saved = saved
        self.undo = undo
        self.journal = journal
        self.mode = mode
        self.pairing = pairing
        self.code = code
        self.gate = gate
        self.peerView = peerView
        self.inbox = inbox
        self.skew = skew
        self.backup = backup
        self.delivered = delivered
    }

    // MARK: Controller memory

    func setMode(_ m: DeviceSyncMode) { mode = m }
    func setPairing(_ p: SimPairing?) { pairing = p }
    func setCode(_ c: SimPairing?) { code = c }
    func resetGate() { gate.reset() }
    func admission(_ phone: String, state: DeviceSyncState, now: Date) -> NearbyAdmission {
        gate.admission(phone, state: state, now: now)
    }
    func resetPeerView() { peerView = DeviceSyncPeerView() }
    func needsSend(_ b: DeviceSyncBundle) -> Bool { peerView.needsSend(b) }
    func sent(_ b: DeviceSyncBundle) { peerView.sent(b) }
    func received(_ b: DeviceSyncBundle) { peerView.received(b) }
    func enqueue(_ b: DeviceSyncBundle) { inbox.append(b) }
    func dropInbox() { inbox = [] }
    func finishInbox(upTo n: Int) { inbox.removeFirst(min(n, inbox.count)) }
    func setSkew(_ s: TimeInterval) { skew = s }
    func setBackup(_ b: BackupPayload?) { backup = b }
    func setDelivered(_ sender: String, _ generation: Int?) { delivered[sender] = generation }
    func forgetDeliveries() { delivered = [:] }
}

/// A Nearby pairing code: the Mac it's for, and which of its codes (a new code makes an older pairing useless).
struct SimPairing: Equatable, Sendable {
    var macDeviceID: String
    var codeNumber: Int
}

/// The iCloud zone: each device's latest bundle record, and uploads not on the server yet (CloudKit retries them).
struct SimCloud: Sendable {
    struct Record: Sendable {
        var sender: String
        var generation: Int
        var data: Data
    }

    var records: [String: Record] = [:]
    var pending: [Record] = []
    /// The generation each device gave out last. It only grows, even across a removal of its records.
    var generations: [String: Int] = [:]

    mutating func upload(_ data: Data, from sender: String, delayed: Bool) {
        let g = (generations[sender] ?? 0) + 1
        generations[sender] = g
        let r = Record(sender: sender, generation: g, data: data)
        if delayed { pending.append(r) } else { land(r) }
    }

    /// An upload reaches the server. An older generation never replaces a newer one.
    mutating func land(_ r: Record) {
        if let held = records[r.sender], held.generation >= r.generation { return }
        records[r.sender] = r
    }

    mutating func flush(reversed: Bool) {
        let all = reversed ? pending.reversed() : pending
        pending = []
        for r in all { land(r) }
    }

    mutating func remove(_ sender: String) {
        records[sender] = nil
        pending.removeAll { $0.sender == sender }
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
