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
/// One cycle at a time (`gate`): settle an apply that was cut short, export, collect the extras, observe the stamps,
/// send; then merge what arrived and apply it (`DeviceSyncApply`, in MoneyCore). Requests that arrive while one runs
/// fold into one follow-up. Nothing runs in a demo, with sync off, or (iPhone) while the phone is locked, since the
/// files the extras live in can't be read then.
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

    struct Work {
        /// Reach the other device even if nothing changed here (launch, activation, Sync now).
        var exchange = false
        var userStarted = false
        /// The same, for a background refresh: its deadline may cut the cycle short.
        var backgroundExchange = false
        /// Send if this device has something the other one lacks (a local change).
        var send = false
        /// Merge what arrived.
        var merge = false
        var isEmpty: Bool { !anyExchange && !send && !merge }
        var anyExchange: Bool { exchange || backgroundExchange }

        mutating func add(_ other: Work) {
            exchange = exchange || other.exchange
            userStarted = userStarted || other.userStarted
            backgroundExchange = backgroundExchange || other.backgroundExchange
            send = send || other.send
            merge = merge || other.merge
        }

        /// What still has to run after the background deadline cut a cycle short: all but the background's own reach.
        var afterDeadline: Work {
            var w = self
            w.backgroundExchange = false
            return w
        }
    }

    struct Inbound {
        let bundle: DeviceSyncBundle
        /// The delivery waiting for its merge: CloudKit marks a bundle delivered only once it returns.
        let waiter: CheckedContinuation<Void, Never>?
    }

    @ObservationIgnored weak var app: AppModel?
    @ObservationIgnored var started = false
    @ObservationIgnored var paused = false
    /// True while a merge is written and the app reloads: its own `noteLocalChange` calls are ignored.
    @ObservationIgnored var applying = false
    @ObservationIgnored var iCloudSignedOut = false
    /// A bundle came through iCloud from a device of the other kind that this one isn't bound to.
    @ObservationIgnored var strayDeviceSeen = false
    /// The place-list file is damaged here: the lists don't sync until the person reviews or forgets one.
    @ObservationIgnored var listsUnreadable = false
    /// Items a merge cut short at launch brought, while its journal waits to be settled.
    @ObservationIgnored var cutShortReceived: Set<String> = []
    /// A background cycle the deadline reached while it waited for the gate: it doesn't start.
    @ObservationIgnored var cutBeforeStart: Int?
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
    @ObservationIgnored var listenerRunning = false
    /// A wake or a network change since the listener started: it's started afresh on the next cycle.
    @ObservationIgnored var listenerStale = false
    @ObservationIgnored var listenerStartedAt: Date?
    @ObservationIgnored var listenerFailures = 0
    @ObservationIgnored var listenerRetry: Task<Void, Never>?
    /// A start is under way, and the listener reported a failure during it (counted once, when the start returns).
    @ObservationIgnored var listenerStarting = false
    @ObservationIgnored var failedWhileStarting = false
    /// A network change within a minute of the last start waits for the minute to be up.
    @ObservationIgnored var pathRestart: Task<Void, Never>?
    @ObservationIgnored var lastPath: String?
    @ObservationIgnored var pathMonitor: NWPathMonitor?
    @ObservationIgnored var nearbyTimeout = DeviceSyncController.nearbyTimeout
    @ObservationIgnored let gate = DeviceSyncSerialGate()
    @ObservationIgnored var peerView = DeviceSyncPeerView()
    @ObservationIgnored var peerGate = NearbyPeerGate()
    @ObservationIgnored var inbox: [Inbound] = []
    @ObservationIgnored var pending = Work()
    @ObservationIgnored var loop: Task<Void, Never>?
    /// Cycles numbered as they take their work, and the one running, so a caller can wait for its own cycle and a
    /// background deadline can stop just that one.
    @ObservationIgnored var cyclesTaken = 0
    @ObservationIgnored var cyclesDone = 0
    @ObservationIgnored var runningCycle: (number: Int, task: Task<Void, Never>)?
    @ObservationIgnored var cycleWaiters: [(number: Int, done: OneShot)] = []
    @ObservationIgnored var debounce: Task<Void, Never>?
    @ObservationIgnored var coalesce: Task<Void, Never>?
    @ObservationIgnored var retry: Task<Void, Never>?
    @ObservationIgnored var failures = 0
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
        retry?.cancel()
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
        failures = 0
        retry?.cancel()
        request { $0.exchange = true }
    }

    /// iPhone: the phone was unlocked, so the extras' files can be read again. What waited (a delivery, a change, a
    /// failed exchange) goes now: fetch or reach the Mac, then merge.
    private func unlocked() {
        guard isOn, !paused, let app, !app.isDemo else { return }
        failures = 0
        retry?.cancel()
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
        failures = 0
        retry?.cancel()
        let number = cyclesTaken + 1
        request { $0.exchange = true; $0.userStarted = true }
        await waitForCycle(number, until: .distantFuture)
    }

    /// iPhone, after a background bank refresh: one cycle in the time left (iCloud: upload and fetch; Nearby: an
    /// exchange with a short timeout). Returns by the deadline, or at once when the background task expires; either way
    /// that cycle stops if it still runs (an exchange it cuts short isn't a failure). Other cycles, and what was asked
    /// for meanwhile, still run. Never throws, so the refresh's result stands.
    func backgroundCycle(deadline: Date) async {
        guard isOn, !paused, let app, !app.isDemo else { return }
        let left = deadline.timeIntervalSinceNow - 1
        guard left >= 3 else { return }
        nearbyTimeout = .seconds(min(left - 1, 8))
        defer { nearbyTimeout = Self.nearbyTimeout }
        let number = cyclesTaken + 1
        request { $0.backgroundExchange = true }
        await waitForCycle(number, until: deadline.addingTimeInterval(-1))
        if cyclesTaken < number {
            // Its cycle never took its work: it's no longer wanted.
            pending.backgroundExchange = false
        } else if let running = runningCycle, running.number == number {
            running.task.cancel()
        } else if cyclesDone < number {
            // Taken, but still waiting for the gate: it won't start.
            cutBeforeStart = number
        }
    }

    /// Waits until cycle `number` is done (or none will run), until `end`, or until the caller is cancelled.
    private func waitForCycle(_ number: Int, until end: Date) async {
        guard cyclesDone < number, loop != nil else { return }
        let done = OneShot()
        cycleWaiters.append((number, done))
        await withTaskCancellationHandler {
            await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
                done.arm(c)
                guard end != .distantFuture else { return }
                Task { @MainActor in
                    try? await Task.sleep(for: .seconds(max(end.timeIntervalSinceNow, 0)))
                    done.fire()
                }
            }
        } onCancel: {
            Task { @MainActor in done.fire() }
        }
    }

    private func wakeCycleWaiters(all: Bool = false) {
        let woken = cycleWaiters.filter { all || $0.number <= cyclesDone }
        cycleWaiters.removeAll { all || $0.number <= cyclesDone }
        for w in woken { w.done.fire() }
    }

    func request(_ add: (inout Work) -> Void) {
        add(&pending)
        guard loop == nil else { return }
        loop = Task { [weak self] in await self?.runLoop() }
    }

    /// Takes the work asked for, one cycle at a time. Each cycle runs as a task of its own: a background deadline
    /// stops that cycle only, and what else it was doing is asked for again.
    private func runLoop() async {
        while !pending.isEmpty, canRun {
            let work = pending
            pending = Work()
            cyclesTaken += 1
            let number = cyclesTaken
            guard await gate.enter() else {
                pending.add(work)
                break
            }
            // The background deadline passed while this one waited for the gate: it doesn't start.
            var cut = cutBeforeStart == number
            if cut {
                cutBeforeStart = nil
            } else {
                let task = Task { await self.cycle(work) }
                runningCycle = (number, task)
                await task.value
                runningCycle = nil
                cut = task.isCancelled
            }
            gate.leave()
            if cut {
                let rest = work.afterDeadline
                pending.add(rest)
                // Whoever waited for this cycle (Sync now) waits for the one that takes its work again.
                if !rest.isEmpty {
                    for i in cycleWaiters.indices where cycleWaiters[i].number == number { cycleWaiters[i].number = number + 1 }
                }
            }
            cyclesDone = number
            wakeCycleWaiters()
        }
        loop = nil
        wakeCycleWaiters(all: true)
    }

    var canRun: Bool {
        guard let app, app.phase == .ready, !app.isDemo, !paused, !stateDamaged,
              DeviceSyncPolicy.mayExchange(isDemo: app.isDemo, mode: mode) else { return false }
        if mode == .iCloud && iCloudSignedOut { return false }
        #if os(iOS)
        // The extras' files (place lists, statement formats) can't be read while the phone is locked.
        guard UIApplication.shared.isProtectedDataAvailable else { return false }
        #endif
        return true
    }

    // MARK: One cycle

    private func cycle(_ work: Work) async {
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
    /// didn't finish can be tried again.
    func refreshUndo() {
        guard let files else { canUndoFirstSync = false; return }
        let exists = FileManager.default.fileExists(atPath: files.undo.path)
        let undoStarted = AppProfile.defaults.object(forKey: Self.undoStartedKey) as? Date
        let since = undoStarted ?? (isOn ? state?.firstSyncAt : nil)
        if exists, let since, Date().timeIntervalSince(since) < DeviceSyncUndo.keepFor {
            canUndoFirstSync = true
            return
        }
        canUndoFirstSync = false
        // Past the 7 days: the copy goes. (Before the first sync finished, a copy may be waiting for it: kept.)
        if exists, let since = undoStarted ?? state?.firstSyncAt, Date().timeIntervalSince(since) >= DeviceSyncUndo.keepFor {
            DeviceSyncUndo.delete(at: files.undo)
            AppProfile.defaults.removeObject(forKey: Self.undoStartedKey)
        }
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

/// Resumes one waiter once, whichever of several events comes first.
@MainActor
final class OneShot {
    private var waiter: CheckedContinuation<Void, Never>?
    private var fired = false

    func arm(_ c: CheckedContinuation<Void, Never>) {
        if fired { c.resume() } else { waiter = c }
    }

    func fire() {
        fired = true
        waiter?.resume()
        waiter = nil
    }
}
