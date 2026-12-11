import Foundation
import MoneyCore
import Network
import Observation
import os
#if os(iOS)
import UIKit
#else
import AppKit
#endif

private let log = Logger(subsystem: "com.example.money", category: "devicesync")

/// Connects MoneyCore's sync engine and its two transports to the app. The iPhone owns the banks; the Mac gets them
/// from it, through iCloud (CloudKit, encrypted fields) or Nearby (the local network, keyed by a QR code).
///
/// One cycle at a time (`cycles`, through `gate`): settle an apply that was cut short, export, collect the extras,
/// observe the stamps, send; then merge what arrived and apply it (`DeviceSyncApply`, in MoneyCore). Requests that
/// arrive while one runs fold into one follow-up (`DeviceSyncCycleQueue`). Nothing runs in a demo or with sync off.
/// While an iPhone is locked, cycles run with the place lists and statement formats locked (their files can't be
/// opened then): nothing in them is read, sent or taken, and a first sync waits for the unlock.
///
/// Split by concern: `+Merge` (merging and deliveries), `+ICloud`, `+Nearby`, `+Settings` (what Settings calls) and
/// `+State` (sync's records).
@MainActor @Observable
final class DeviceSyncController {
    nonisolated static let modeKey = "deviceSync.mode"
    static let firstSyncMessageKey = "deviceSync.firstSyncMessage"
    /// Set while an Undo first sync is under way (the first sync's date, for its 7 days): it can be tried again with
    /// sync off until it finishes.
    static let undoStartedKey = "deviceSync.undoStartedFor"
    /// How long the first sync's undo copy has been kept (`DeviceSyncUndoClock`), so changing the clock doesn't move it.
    static let undoClockKey = "deviceSync.undoClock"
    static let serviceType = "_finsync._tcp"
    static let nearbyTimeout: Duration = .seconds(20)

    enum ControllerError: LocalizedError {
        case demo, wrongDevice, notReady
        /// Starting over for a new device couldn't begin (sync was busy): nothing changed.
        case busy
        /// Starting over for a new device turned sync off but couldn't turn it back on.
        case turnedOff
        var errorDescription: String? {
            switch self {
            case .demo: "End the demo to set up sync."
            case .wrongDevice: Device.isMac ? "Scan the code on your iPhone." : "Pair from Finances on your Mac."
            case .notReady: "Sync isn't ready yet. Unlock your \(Device.model) and try again."
            case .busy: "Sync is busy. Try pairing again in a moment."
            case .turnedOff: "Sync turned off. Try pairing again."
            }
        }
    }

    // MARK: State for Settings (views read it; it changes only through `setMode`, `turnOff` and the other actions,
    // and the writers below)

    private(set) var mode: DeviceSyncMode = DeviceSyncController.savedMode()
    var isOn: Bool { mode != .off }
    /// When a merge with the other device was last saved. Only a merge counts, never a send or a fetch.
    private(set) var lastSyncedAt: Date?
    /// "iPhone" or "Mac" once this device is bound to the other one. Never a device's own name.
    private(set) var peerName: String?
    /// This device has synced with (or is bound to) the other one: on the Mac, a new pairing code then warns that a
    /// different iPhone would start sync over.
    private(set) var hasSyncedBefore = false
    /// Why sync isn't working, in words for the person. Nil when it is.
    private(set) var problem: String?
    /// What the first sync did, until the person dismisses it.
    private(set) var firstSyncMessage: String? = AppProfile.defaults.string(forKey: DeviceSyncController.firstSyncMessageKey)
    /// The first sync's undo copy is still kept (for 7 days), or an undo that didn't finish can be tried again.
    private(set) var canUndoFirstSync = false
    /// Nearby: a pairing is saved on this device.
    private(set) var isPaired = false
    private(set) var isSyncing = false
    /// Items the other device owns: the iPhone's banks and imports on the Mac, the Mac's imports on the iPhone.
    private(set) var receivedItemIDs: Set<String> = []
    /// iCloud can be chosen: signed in to iCloud on this device. Nil until `checkICloud()` has looked. Always false in
    /// the sync test profile, which never reaches iCloud.
    private(set) var iCloudAvailable: Bool?

    // MARK: Inner state

    struct Inbound {
        let bundle: DeviceSyncBundle
        /// The delivery waiting for its merge (iCloud, bound; the Mac's Nearby session), resumed once it's merged.
        var waiter: CheckedContinuation<Void, Never>?
        /// iCloud: acknowledged once the bundle is done with (`ICloudTransport.acknowledge`); until then a relaunch
        /// delivers it again.
        var handover: ICloudTransport.Handover? = nil
    }

    @ObservationIgnored weak var app: AppModel?
    @ObservationIgnored var started = false
    @ObservationIgnored var paused = false
    /// True while a merge is written and the app reloads: its own `noteLocalChange` calls are ignored.
    @ObservationIgnored var applying = false
    @ObservationIgnored var iCloudSignedOut = false
    /// A bundle came through iCloud from a device of the other kind that this one isn't bound to.
    @ObservationIgnored var strayDeviceSeen = false
    /// The place lists can't be read here (damaged until sync lets go of them, or a file that can't be opened).
    @ObservationIgnored var listsUnreadable = false
    /// The statement-format library can't be read here (damaged, or set aside until sync lets go of its layouts).
    @ObservationIgnored var layoutsUnreadable = false
    /// Items a merge cut short at launch brought, while its journal waits to be settled.
    @ObservationIgnored var cutShortReceived: Set<String> = []
    @ObservationIgnored var state: DeviceSyncState?
    @ObservationIgnored var stateDamaged = false
    /// This cycle: a build committed or a merge went through (the files could be read).
    @ObservationIgnored var filesReadThisCycle = false
    /// This cycle: something couldn't be read until an unlock.
    @ObservationIgnored var filesUnreadableThisCycle = false
    /// Beside the store: the real profile's, or the sync test profile's (`AppProfile`).
    @ObservationIgnored lazy var files: DeviceSyncFiles? = try? AppProfile.deviceSyncFiles()
    @ObservationIgnored let pairings: any PairingStore = AppProfile.pairingStore()
    @ObservationIgnored var transport: ICloudTransport?
    @ObservationIgnored var listener: NearbyListener?
    @ObservationIgnored var listenerPairing: NearbyPairing?
    /// Whether the listener is running or stale, its failures and when it last started (`DeviceSyncListenerPolicy`).
    @ObservationIgnored var listenerPolicy = DeviceSyncListenerPolicy()
    @ObservationIgnored var listenerRetry: Task<Void, Never>?
    /// A network change within a minute of the last start waits for the minute to be up.
    @ObservationIgnored var pathRestart: Task<Void, Never>?
    @ObservationIgnored var pathMonitor: NWPathMonitor?
    @ObservationIgnored var nearbyTimeout = DeviceSyncController.nearbyTimeout
    @ObservationIgnored let gate = DeviceSyncSerialGate()
    @ObservationIgnored var peerView = DeviceSyncPeerView()
    @ObservationIgnored var peerGate = NearbyPeerGate()
    @ObservationIgnored var inbox: [Inbound] = []
    /// Bundles merged while the phone was locked, to merge again once it's unlocked (`holdForUnlock`).
    @ObservationIgnored var heldForUnlock: [Inbound] = []
    /// The cycles, one at a time through `gate`: what's asked for, their numbers (so Sync now waits for its own and a
    /// background deadline stops just its own), and the backoff of failed exchanges.
    @ObservationIgnored lazy var cycles = DeviceSyncCycleQueue(gate: gate,
                                                               canRun: { [weak self] in self?.canRun ?? false },
                                                               cycle: { [weak self] work in await self?.cycle(work) })
    @ObservationIgnored var debounce: Task<Void, Never>?
    @ObservationIgnored var coalesce: Task<Void, Never>?
    @ObservationIgnored var saveChain: Task<Void, Error>?
    @ObservationIgnored var observers: [NSObjectProtocol] = []
    /// The three shared settings as last seen, so a change to one of them (and nothing else) is sent.
    @ObservationIgnored var settingsSeen: [String] = DeviceSyncExtras.sharedSettingsSnapshot()
    /// State changes made outside a cycle (a removal, a new pairing) while one ran, reapplied when it commits.
    @ObservationIgnored var outside: [(seq: Int, change: (inout DeviceSyncState) -> Void)] = []
    @ObservationIgnored var outsideSeq = 0

    var role: DeviceRole { Device.isMac ? .mac : .phone }
    var otherDevice: String { Device.isMac ? "iPhone" : "Mac" }

    nonisolated static func savedMode() -> DeviceSyncMode {
        AppProfile.defaults.string(forKey: modeKey).flatMap(DeviceSyncMode.init(rawValue:)) ?? .off
    }

    // MARK: Lifecycle

    /// Called once the store is open. Safe to call again. In a demo nothing is read or started until it ends. A launch in
    /// the background (a bank refresh) doesn't reach the other device here: `backgroundCycle` does, within its time.
    func start(app: AppModel, inBackground: Bool = false) {
        guard !started else { return }
        started = true
        self.app = app
        installObservers()
        // A place list the person saves or forgets is sent like any other change.
        let matcher = app.syncedMerchantMatcher
        let listsChanged: @Sendable () -> Void = { [weak self] in
            Task { @MainActor in self?.noteLocalChange() }
        }
        Task { await matcher.setOnListsChanged(listsChanged) }
        // With sync off nothing below runs, but an undo that didn't finish can still be tried again.
        refreshUndo()
        if app.isDemo { paused = true; return }
        activate(reach: !inBackground)
    }

    /// At launch, before anything recomputes: an apply the app stopped in the middle of is settled first, so the items
    /// it brought count as received (and keep their categories) from the first recompute on.
    func settleAtLaunch(app: AppModel) async {
        guard !started, isOn, !app.isDemo, let files, FileManager.default.fileExists(atPath: files.journal.path) else { return }
        self.app = app
        if canRun, await gate.enter() {
            let settled = await settle()
            gate.leave()
            if settled { return }
        }
        // It can't be settled yet (a locked iPhone): the items that merge brought count as received meanwhile, for as
        // long as its journal is there (`publish` keeps them).
        if let journal = try? DeviceSyncJournal.read(from: files.journal) {
            cutShortReceived = journal.after.receivedItemIDs
            receivedItemIDs.formUnion(cutShortReceived)
        }
    }

    /// The demo starts: whatever cycle runs finishes, then nothing more until `resume()`. The listener stops; a
    /// delivery that arrives meanwhile waits, untouched, for the demo to end.
    func pause() async {
        guard !paused else { return }
        paused = true
        debounce?.cancel()
        cycles.cancelRetry()
        listenerRetry?.cancel()
        guard await gate.enter() else { return }
        stopListener()
        gate.leave()
    }

    /// The demo ended.
    func resume() {
        guard paused, started, let app, !app.isDemo else { return }
        paused = false
        activate()
    }

    func activate(reach: Bool = true) {
        guard isOn, let app, !app.isDemo else { return }
        loadState()
        isPaired = mode == .nearby && pairings.load() != nil
        registerForPushIfNeeded()
        if reach { request { $0.exchange = true } }
    }

    private func installObservers() {
        let center = NotificationCenter.default
        #if os(iOS)
        let active = UIApplication.didBecomeActiveNotification
        observers.append(center.addObserver(forName: UIApplication.protectedDataDidBecomeAvailableNotification,
                                            object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.unlocked() }
        })
        #else
        let active = NSApplication.didBecomeActiveNotification
        installListenerObservers()
        #endif
        observers.append(center.addObserver(forName: active, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.becameActive() }
        })
        observers.append(center.addObserver(forName: UserDefaults.didChangeNotification, object: AppProfile.defaults,
                                            queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.defaultsChanged() }
        })
    }

    private func becameActive() {
        guard isOn, !paused, let app, !app.isDemo else { return }
        cycles.resetRetries()
        request { $0.exchange = true }
    }

    /// iPhone: the phone was unlocked, so the extras' files can be read again. What waited (a delivery, a change, a
    /// failed exchange) goes now: fetch or reach the Mac, then merge.
    private func unlocked() {
        guard isOn, !paused, let app, !app.isDemo else { return }
        cycles.resetRetries()
        request { $0.exchange = true; $0.merge = true }
    }

    /// One of the three shared settings changed here (any other default is ignored).
    private func defaultsChanged() {
        let now = DeviceSyncExtras.sharedSettingsSnapshot()
        guard now != settingsSeen else { return }
        settingsSeen = now
        noteLocalChange()
    }

    // MARK: Triggers

    /// Something changed here: three seconds later (or after the last of a burst), send it if the other device lacks
    /// it. Ignored while a merge is applied, so the merge's own reload doesn't send anything back.
    func noteLocalChange() {
        guard isOn, !paused, !applying, let app, !app.isDemo else { return }
        debounce?.cancel()
        debounce = Task { [weak self] in
            try? await Task.sleep(for: .seconds(3))
            guard !Task.isCancelled else { return }
            self?.request { $0.send = true }
        }
    }

    /// Sync now (Accounts' Sync, ⌘R, the Mac's scheduled activity). On the Mac with Nearby, makes sure the listener
    /// is running: the iPhone is the one that connects. Returns once the cycle that does it is done.
    func syncNow() async {
        guard isOn, !paused, let app, !app.isDemo else { return }
        cycles.resetRetries()
        await cycles.requestAndWait { $0.exchange = true; $0.userStarted = true }
    }

    /// iPhone, after a background bank refresh: one cycle in the time left (iCloud: upload and fetch; Nearby: an
    /// exchange with a short timeout). Returns by the deadline, or at once when the background task expires; either way
    /// that cycle stops if it still runs (an exchange it cuts short isn't a failure). Other cycles, and what was asked
    /// for meanwhile, still run (`DeviceSyncCycleQueue.requestInBackground`). Never throws, so the refresh's result
    /// stands.
    func backgroundCycle(deadline: Date) async {
        guard isOn, !paused, let app, !app.isDemo else { return }
        guard let timeout = DeviceSyncCycleQueue.backgroundExchangeTimeout(deadline: deadline, now: Date()) else { return }
        nearbyTimeout = .seconds(timeout)
        defer { nearbyTimeout = Self.nearbyTimeout }
        await cycles.requestInBackground(deadline: deadline)
    }

    /// Asks for a cycle (`DeviceSyncCycleQueue.request`).
    func request(_ add: (inout DeviceSyncWork) -> Void) {
        cycles.request(add)
    }

    var canRun: Bool {
        guard let app, app.phase == .ready, !app.isDemo, !paused, !stateDamaged,
              DeviceSyncPolicy.mayExchange(isDemo: app.isDemo, mode: mode) else { return false }
        if mode == .iCloud && iCloudSignedOut { return false }
        // A locked iPhone runs too: the place lists and statement formats are locked folders then
        // (`DeviceSyncExtras.collect`). Sync's own files open once it's been unlocked since it started.
        return true
    }

    // MARK: One cycle

    private func cycle(_ work: DeviceSyncWork) async {
        guard canRun, loadState() != nil else { return }
        isSyncing = true
        filesReadThisCycle = false
        filesUnreadableThisCycle = false
        defer {
            isSyncing = false
            // "Unlock your iPhone" goes once a whole cycle read the files (a commit or a merge) and none failed to,
            // so it doesn't flicker while a merge keeps failing.
            if filesReadThisCycle, !filesUnreadableThisCycle, problem == Self.filesUnavailableMessage { clearProblem() }
        }
        // An apply cut short (the app quit mid-merge) is settled before anything reads the stamps.
        guard await settle() else { return }
        // Unlocked now: what was merged while locked is merged again, so the folders it couldn't take come in.
        if !heldForUnlock.isEmpty, !DeviceSyncExtras.filesLocked {
            inbox.insert(contentsOf: heldForUnlock, at: 0)
            heldForUnlock = []
        }
        if work.anyExchange || work.send {
            switch (mode, role) {
            case (.iCloud, _): await sendThroughICloud(work)
            case (.nearby, .phone): await exchangeWithMac(work)
            case (.nearby, .mac): if work.anyExchange { await ensureListener() }
            default: break
            }
        }
        if !inbox.isEmpty, !Task.isCancelled { await mergeArrived() }
    }

    /// Exports, collects the extras, claims new imports and observes the stamps (settling a cut-short apply first),
    /// then makes and encodes the bundle; the state is committed. The heavy part runs off the main actor.
    func build(_ snapshot: DeviceSyncState, seq: Int) async -> DeviceSyncPrepared? {
        do {
            let prepared = try await DeviceSyncApply.prepare(snapshot, io: io(since: seq), now: Date())
            commit(prepared.state, since: seq)
            filesReadThisCycle = true
            if ImportLibrary.file?.isSetAside == true || listsUnreadable, let saving = saveChain {
                // Once that state is on disk, without holding up the bundle.
                Task { [weak self] in
                    guard (try? await saving.value) != nil else { return }
                    self?.endLayoutsSetAside(after: prepared.state)
                    await self?.endListsDamage(after: prepared.state)
                }
            }
            return prepared
        } catch {
            failed(error, in: .build)
            return nil
        }
    }

    /// The step a cycle failed in, for the log.
    enum Phase: String {
        case build, merge, upload, fetch, listener, undo
    }

    /// Logs an error with its step and code only. A damaged journal stops sync like a damaged state does.
    func failed(_ error: Error, in phase: Phase) {
        let code = Self.code(error)
        if error is DeviceSyncJournal.Damaged {
            stateDamaged = true
            setProblem(Self.damagedMessage)
            log.error("sync journal damaged")
            return
        }
        // Files that can't be read until an unlock: the one failure the person can do something about here.
        if error as? DeviceSyncError == .filesUnavailable {
            filesUnreadableThisCycle = true
            if problem == nil { setProblem(Self.filesUnavailableMessage) }
        }
        log.error("sync step failed, phase \(phase.rawValue, privacy: .public), code \(code, privacy: .public)")
    }

    static var damagedMessage: String { "Sync's records on this \(Device.model) are damaged. Turn sync off and on again." }
    static var filesUnavailableMessage: String { sentence(for: DeviceSyncError.filesUnavailable, during: .syncing) }

    // MARK: Writers of the state Settings shows

    /// For DeviceSync's own use; views call setMode/turnOff/pair/unpair/syncNow/undoFirstSync.
    func setProblem(_ text: String?) {
        problem = text
    }

    /// For DeviceSync's own use; views call setMode/turnOff/pair/unpair/syncNow/undoFirstSync.
    func setPaired(_ paired: Bool) {
        isPaired = paired
    }

    /// For DeviceSync's own use; views call setMode/turnOff/pair/unpair/syncNow/undoFirstSync.
    func saveMode(_ m: DeviceSyncMode) {
        mode = m
        AppProfile.defaults.set(m.rawValue, forKey: Self.modeKey)
    }

    /// Just before a merge reaches the store: the items it brings count as received from here on, so a recompute
    /// that runs meanwhile leaves their categories alone.
    /// For DeviceSync's own use; views call setMode/turnOff/pair/unpair/syncNow/undoFirstSync.
    func countAsReceived(_ ids: Set<String>) {
        guard isOn else { return }
        receivedItemIDs.formUnion(ids)
    }

    /// For DeviceSync's own use; views call setMode/turnOff/pair/unpair/syncNow/undoFirstSync.
    func publish() {
        lastSyncedAt = state?.lastSyncAt
        peerName = state?.peerDeviceID == nil ? nil : otherDevice
        hasSyncedBefore = state.map(DeviceSyncPolicy.hasPeerHistory) ?? false
        var received = isOn ? (state?.receivedItemIDs ?? []) : []
        if !cutShortReceived.isEmpty {
            // A merge cut short that couldn't be settled yet: its items still count while its journal is there.
            if isOn, let files, FileManager.default.fileExists(atPath: files.journal.path) {
                received.formUnion(cutShortReceived)
            } else {
                cutShortReceived = []
            }
        }
        receivedItemIDs = received
        refreshUndo()
    }

    /// Undo is offered for 7 days after the first sync while the copy is kept, and, with sync off, while an undo that
    /// didn't finish can be tried again. The 7 days are counted by `undoClock`, not the clock's date.
    func refreshUndo() {
        guard let files else { canUndoFirstSync = false; return }
        let exists = FileManager.default.fileExists(atPath: files.undo.path)
        let undoStarted = AppProfile.defaults.object(forKey: Self.undoStartedKey) as? Date
        let since = undoStarted ?? (isOn ? state?.firstSyncAt : nil)
        let clock = exists ? since.map(undoClock) : nil
        if let clock, !clock.isExpired {
            canUndoFirstSync = true
            return
        }
        canUndoFirstSync = false
        // Past the 7 days: the copy goes. (Before the first sync finished, a copy may be waiting for it: kept.)
        guard exists, let goneSince = undoStarted ?? state?.firstSyncAt else { return }
        if (clock?.since == goneSince ? clock : undoClock(since: goneSince))?.isExpired == true {
            DeviceSyncUndo.delete(at: files.undo)
            AppProfile.defaults.removeObject(forKey: Self.undoStartedKey)
            AppProfile.defaults.removeObject(forKey: Self.undoClockKey)
        }
    }

    /// How long the copy for the first sync at `since` has been kept, counted on from the clock saved for it (a new one
    /// for another first sync), and saved again.
    func undoClock(since: Date) -> DeviceSyncUndoClock {
        let d = AppProfile.defaults
        let saved = d.data(forKey: Self.undoClockKey).flatMap { try? JSONDecoder().decode(DeviceSyncUndoClock.self, from: $0) }
        let clock = DeviceSyncUndoClock.current(saved, since: since, now: Date(), uptime: DeviceSyncUndoClock.systemUptime(),
                                                boot: DeviceSyncUndoClock.systemBoot())
        if clock != saved, let data = try? JSONEncoder().encode(clock) { d.set(data, forKey: Self.undoClockKey) }
        return clock
    }

    /// Sync has been set up on this device at some point (it's on, or its records are kept while off): Delete all data
    /// then says what the other device does with this one's data.
    var syncWasSetUp: Bool {
        isOn || files.map { FileManager.default.fileExists(atPath: $0.state.path) } ?? false
    }

    /// Looks whether iCloud can be chosen here (`iCloudAvailable`): Settings calls it as it shows, and choosing iCloud
    /// does too. The sync test profile never reaches iCloud: its data would land beside the person's real devices'.
    func checkICloud() async {
        guard !AppProfile.isSyncTest else { iCloudAvailable = false; return }
        iCloudAvailable = await ICloudTransport.accountStatus() == .available
    }

    /// For DeviceSync's own use; views call setMode/turnOff/pair/unpair/syncNow/undoFirstSync.
    func setFirstSyncMessage(_ message: String?) {
        firstSyncMessage = message
        if let message {
            AppProfile.defaults.set(message, forKey: Self.firstSyncMessageKey)
        } else {
            AppProfile.defaults.removeObject(forKey: Self.firstSyncMessageKey)
        }
    }

    nonisolated static func code(_ error: Error) -> Int { (error as NSError).code }
}
