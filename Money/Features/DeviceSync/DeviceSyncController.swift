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
/// from it, through iCloud (CloudKit `encryptedValues`: end-to-end encrypted only with Advanced Data Protection on; otherwise Apple holds the keys) or Nearby (the local network, on the group's keys).
/// The two devices are a group (`SyncGroup`, kept in the keyring): one scan of a join code adds a device, and only
/// members of the group sync. The device that can hold the bank links is the group's main.
///
/// One cycle at a time (`cycles`, through `gate`): settle an apply that was cut short, export, collect the extras,
/// observe the stamps, send; then merge what arrived and apply it (`DeviceSyncApply`, in MoneyCore). Requests that
/// arrive while one runs fold into one follow-up (`DeviceSyncCycleQueue`). Nothing runs in a demo or with sync off.
/// While an iPhone is locked, cycles run with the place lists and statement formats locked (their files can't be
/// opened then): nothing in them is read, sent or taken, and a first sync waits for the unlock.
///
/// Split by concern: `+Merge` (merging and deliveries), `+ICloud`, `+Nearby`, `+Settings` (what Settings calls),
/// `+State` (sync's records), `+Group` (the keyring, membership and Off's group step) and `+Join` (join codes). `core`
/// (`DeviceSyncCoordinator`, in MoneyCore) runs sync's steps on the state and the keyring; the two-device simulation
/// runs the same coordinator on each of its devices.
@MainActor @Observable
final class DeviceSyncController {
    nonisolated static let modeKey = "deviceSync.mode"
    static let firstSyncMessageKey = "deviceSync.firstSyncMessage"
    /// Set while an Undo first sync is under way (the first sync's date, for its 7 days): it can be tried again with
    /// sync off until it finishes.
    static let undoStartedKey = "deviceSync.undoStartedFor"
    /// How long the first sync's undo copy has been kept (`DeviceSyncUndoClock`), so changing the clock doesn't move it.
    static let undoClockKey = "deviceSync.undoClock"
    static let nearbyTimeout: Duration = .seconds(20)

    enum ControllerError: LocalizedError {
        case demo, notReady
        /// A join was asked for with sync off.
        case syncOff
        var errorDescription: String? {
            switch self {
            case .demo: "End the demo to set up sync."
            case .notReady: "Sync isn't ready yet. Unlock your \(Device.model) and try again."
            case .syncOff: "Turn sync on first, then try again."
            }
        }
    }

    // MARK: State for Settings (views read it; it changes only through `setMode`, `turnOff` and the other actions,
    // and the writers below)

    /// The coordinator's: set only through `saveMode`, which keeps it for the next launch.
    var mode: DeviceSyncMode { core.mode }
    var isOn: Bool { core.isOn }
    /// When a merge with the other device was last saved. Only a merge counts, never a send or a fetch.
    private(set) var lastSyncedAt: Date?
    /// "iPhone" or "Mac" once this device is bound to the other one. Never a device's own name.
    private(set) var peerName: String?
    /// This device has synced with (or is bound to) the other one: on the Mac, a new pairing code then warns that a
    /// different iPhone would start sync over.
    private(set) var hasSyncedBefore = false
    /// Why sync isn't working, in words for the person. Nil when it is. What the group said (removed, turned off on the
    /// other device, needs a new scan) comes first; else the last problem a cycle had.
    var problem: String? { groupLine ?? lastProblem }
    /// The last problem a cycle or an action had.
    private(set) var lastProblem: String?
    /// What the first sync did, until the person dismisses it.
    private(set) var firstSyncMessage: String? = AppProfile.defaults.string(forKey: DeviceSyncController.firstSyncMessageKey)
    /// The first sync's undo copy is still kept (for 7 days), or an undo that didn't finish can be tried again.
    private(set) var canUndoFirstSync = false
    /// In a group with the other device (`groupStatus == .joined`), on either transport.
    var isPaired: Bool { groupStatus == .joined }
    private(set) var isSyncing = false
    /// Items the other device owns: the iPhone's banks and imports on the Mac, the Mac's imports on the iPhone.
    private(set) var receivedItemIDs: Set<String> = []
    /// iCloud can be chosen: signed in to iCloud on this device. Nil until `checkICloud()` has looked. Always false in
    /// the sync test profile, which never reaches iCloud.
    private(set) var iCloudAvailable: Bool?

    // MARK: The group (`+Group`, `+Join`)

    /// Where this device stands in its group (`SyncGroupRules.status`).
    var groupStatus: SyncGroupStatus = .off
    /// The group's members, the main first: what Settings lists, and what Remove picks from (a member that stopped
    /// syncing included).
    var members: [SyncMember] = []
    /// This device is its group's main: it adds and removes devices.
    var isMain = false
    /// Whether iCloud confirmed the recovery seals of the group's current epoch (final review, I4): the recovery row
    /// says "not saved to iCloud yet" until it has. Only the main seals; another device can't tell, so it's true there.
    var recoverySaved = true
    /// This device can hold the bank links (not a Mac), so it leads a group: it's the main of any group it makes.
    var canHoldBankLinks: Bool { core.canHoldBankLinks }
    /// The join code this device shows, and its seconds left. Nil once it's taken (`joinWaiting`), once it ran out
    /// (`joinProblem` says "Code expired · Show a new code"), or when none is shown.
    var joinCode: (text: String, secondsLeft: Int)?
    /// The code shown was taken: waiting for the main device to confirm.
    var joinWaiting = false
    /// On the main, while a join waits for the person: the device asking to be added. `answerAdd` answers.
    var pendingAdd: SyncMember?
    /// Why the last join didn't go through, in words for the person. Nil while one runs or after one went through.
    var joinProblem: String?
    /// When this device last joined a group or added a device to its own (in memory): what a join screen closes on.
    var lastJoinedAt: Date?
    /// What the group said, for `problem`: nil while there's nothing to say.
    var groupLine: String?

    // MARK: Inner state

    struct Inbound {
        let bundle: DeviceSyncBundle
        /// The delivery waiting for its merge (the Mac's Nearby session), resumed once it's merged.
        var waiter: CheckedContinuation<Void, Never>?
        /// iCloud: the opened bundle's header. Once the merge is done with it, its mark rises and its pieces go
        /// (`ICloudTransport.accept`, `consume`); until then a relaunch lists it again.
        var header: BundleHeader? = nil
    }

    /// What "Delete old copy" offers to delete (design §8, §10): the old group after a restore, or groups this device
    /// can't read (a fresh setup without the recovery key). Each is a group ID, 32 lowercase hex characters.
    enum OldCopyPrompt: Equatable {
        case afterRestore(String)
        case unreadable(Set<String>)
    }

    /// The old synced copy to offer for deletion, if there is one.
    var oldCopyPrompt: OldCopyPrompt?
    /// After a restore: offer to turn on a new recovery key (the old one opened the old group, which is gone).
    var offerNewRecoveryKey = false
    /// A restore's import, from 0 to 1, while it runs; nil otherwise.
    var restoreProgress: Double?
    /// iCloud deletes still owed after a few tries (a recovery copy, data from before the update): a plain line saying
    /// they'll keep being tried (`ICloudOwedDeletes.line`). Nil otherwise.
    var iCloudCleanupLine: String?

    @ObservationIgnored weak var app: AppModel? {
        didSet { core.host = app }
    }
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
    var state: DeviceSyncState? {
        get { core.state }
        set { core.state = newValue }
    }
    var stateDamaged: Bool {
        get { core.stateDamaged }
        set { core.stateDamaged = newValue }
    }
    /// This cycle: a build committed or a merge went through (the files could be read).
    @ObservationIgnored var filesReadThisCycle = false
    /// This cycle: something couldn't be read until an unlock.
    @ObservationIgnored var filesUnreadableThisCycle = false
    /// Beside the store: the real profile's, or the sync test profile's (`AppProfile`).
    @ObservationIgnored lazy var files: DeviceSyncFiles? = try? AppProfile.deviceSyncFiles()
    /// The pairing from before the update: read to tell a device paired the old way, deleted once it has joined.
    @ObservationIgnored let legacyPairings: any PairingStore = AppProfile.pairingStore()
    var keyrings: any SyncKeyringStore { core.keyrings }
    /// The keyring as last read or written (nil before the first read, or after a read failed: read again).
    /// Observed: Settings' restore row waits on it (an iPhone's first unlock).
    var keyringRead: Result<SyncKeyring?, Error>? {
        get { core.keyringRead }
        set { core.keyringRead = newValue }
    }
    /// The old pairing is still in the Keychain, as last looked.
    @ObservationIgnored var hasLegacyPairing = false
    /// An old Mac's service was seen while joined or needing a new scan: the line says to update it.
    @ObservationIgnored var oldMacSeen = false
    @ObservationIgnored var transport: ICloudTransport?
    /// The running transport finished a fetch: until then nothing is republished (a group deleted meanwhile is seen
    /// first).
    @ObservationIgnored var iCloudFetched = false
    /// The group and epoch this device's bundle last went up in, this run (`"<group hex>-<epoch>"`): a new epoch
    /// uploads it again under the new key.
    @ObservationIgnored var uploadedEpoch: String?
    /// The group and epoch whose epoch record this device put in iCloud, this run.
    @ObservationIgnored var epochPublished: String?
    /// The group and epoch whose recovery seals went up, this run.
    @ObservationIgnored var sealsPublished: String?
    /// This engine's records from before the update were owed for deletion after an upload, this run.
    @ObservationIgnored var legacyRemoved = false
    /// The owed iCloud deletes are being tried (`settleICloudDeletes`).
    @ObservationIgnored var settlingDeletes = false
    /// A try was asked for while one ran: another follows it.
    @ObservationIgnored var settleAgain = false
    /// When the owed iCloud deletes were last tried on an activation or a cycle, this run.
    @ObservationIgnored var settleTriedAt: Date?
    /// While an account switch turns sync off: the account switched from, which the deletes owed meanwhile belong to.
    @ObservationIgnored var switchedFromAccount: String?
    /// The account signed out of (while `iCloudSignedOut`): deletes owed meanwhile (Off) belong to it.
    @ObservationIgnored var signedOutFrom: String?
    /// A bundle of this group in a newer format is waiting: the problem line says to update.
    @ObservationIgnored var newerFormatSeen = false
    /// A recovery key turned on and shown, waiting for `confirmRecovery(lastGroup:)` before the group changes.
    @ObservationIgnored var pendingRecoveryKey: RecoveryKey?
    /// Old copies the person chose to keep, not offered again this run (group IDs in hex).
    @ObservationIgnored var oldCopiesKept: Set<String> = []
    @ObservationIgnored var listener: NearbyListener?
    /// The group the running listener was made for: a listener keeps the keys (and roster) it started with.
    @ObservationIgnored var listenerGroup: SyncGroup?
    /// The join this device shows: its offer, listener and countdown, and the token its listener reports with (a
    /// report from one taken down is ignored).
    @ObservationIgnored var joinOffer: JoinOffer?
    @ObservationIgnored var joinListener: JoinListener?
    @ObservationIgnored var joinTicker: Task<Void, Never>?
    @ObservationIgnored var joinToken: UUID?
    /// Listeners of codes that were spent (their join ended), kept answering "already used" until each code's expiry,
    /// when they stop themselves (`keepAnsweringUsed`, final review, I6). Held here: a listener let go stops.
    @ObservationIgnored var spentJoins: [(listener: JoinListener, offer: JoinOffer)] = []
    /// The main's "Add?" waiting for `answerAdd`, and which ask it is.
    @ObservationIgnored var addAnswer: CheckedContinuation<Bool, Never>?
    @ObservationIgnored var addAsk: UUID?
    /// How this device, leading the join under way, said no; nil until it does. Its line replaces the guest's.
    @ObservationIgnored var addRefused: AddRefused?
    /// A scan's join runs.
    @ObservationIgnored var scanning = false
    /// Whether the listener is running or stale, its failures and when it last started (`DeviceSyncListenerPolicy`).
    @ObservationIgnored var listenerPolicy = DeviceSyncListenerPolicy()
    @ObservationIgnored var listenerRetry: Task<Void, Never>?
    /// A network change within a minute of the last start waits for the minute to be up.
    @ObservationIgnored var pathRestart: Task<Void, Never>?
    @ObservationIgnored var pathMonitor: NWPathMonitor?
    @ObservationIgnored var nearbyTimeout = DeviceSyncController.nearbyTimeout
    /// One cycle or action at a time: `core`'s, which keeps the changes made outside a cycle while one runs.
    var gate: DeviceSyncSerialGate { core.gate }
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
    var outside: [(seq: Int, change: (inout DeviceSyncState) -> Void)] {
        get { core.outside }
        set { core.outside = newValue }
    }
    var outsideSeq: Int {
        get { core.outsideSeq }
        set { core.outsideSeq = newValue }
    }

    var role: DeviceRole { Device.isMac ? .mac : .phone }
    var otherDevice: String { Device.isMac ? "iPhone" : "Mac" }

    /// Sync's steps, run on this device's state, keyring and files.
    @ObservationIgnored let core: DeviceSyncCoordinator

    init(canHoldBankLinks: Bool) {
        core = DeviceSyncCoordinator(role: Device.isMac ? .mac : .phone, canHoldBankLinks: canHoldBankLinks,
                                     keyrings: AppProfile.keyringStore(), environment: .live(deviceName: Device.model))
        core.mode = Self.savedMode()
        core.storage = self
        core.screen = self
        core.transports = self
    }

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
        // iCloud deletes still owed are tried at every launch, with sync off too.
        Task { await settleICloudDeletes(now: true) }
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
        reloadGroup()
        // A device that may lead starts its group at launch too, not only when sync is turned on (carry 23).
        do { try createGroupIfLeading() } catch { failed(error, in: .group) }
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
        Task { await settleICloudDeletes(now: false) }
        readKeyringIfNeeded()
        guard isOn, !paused, let app, !app.isDemo else { return }
        cycles.resetRetries()
        request { $0.exchange = true }
    }

    /// iPhone: the phone was unlocked, so the extras' files can be read again. What waited (a delivery, a change, a
    /// failed exchange) goes now: fetch or reach the Mac, then merge.
    private func unlocked() {
        readKeyringIfNeeded()
        guard isOn, !paused, let app, !app.isDemo else { return }
        // The keyring couldn't be read while locked: it can now.
        if !keyringIsRead { reloadGroup() }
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
            if filesReadThisCycle, !filesUnreadableThisCycle, lastProblem == Self.filesUnavailableMessage { clearProblem() }
        }
        // A keyring that couldn't be read (a locked iPhone) is read again.
        if !keyringIsRead { reloadGroup() }
        // An apply cut short (the app quit mid-merge) is settled before anything reads the stamps.
        guard await settle() else { return }
        // Unlocked now: what was merged while locked is merged again, so the folders it couldn't take come in.
        if !heldForUnlock.isEmpty, !DeviceSyncExtras.filesLocked {
            inbox.insert(contentsOf: heldForUnlock, at: 0)
            heldForUnlock = []
        }
        if work.anyExchange || work.send {
            switch (mode, role) {
            // iCloud keeps a copy only in a group (alone or joined), never while waiting to join or needing the new
            // scan; what it fetches merges only from a member (`deliver`).
            case (.iCloud, _):
                if SyncGroupRules.mayUpload(groupStatus, mode: .iCloud) { await sendThroughICloud(work) }
                await settleICloudDeletes(now: false)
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
        case build, merge, upload, fetch, listener, undo, group, join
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
            if lastProblem == nil { setProblem(Self.filesUnavailableMessage) }
        }
        log.error("sync step failed, phase \(phase.rawValue, privacy: .public), code \(code, privacy: .public)")
    }

    static var damagedMessage: String { "Sync's records on this \(Device.model) are damaged. Turn sync off and on again." }
    static var filesUnavailableMessage: String { sentence(for: DeviceSyncError.filesUnavailable, during: .syncing) }

    // MARK: Writers of the state Settings shows

    /// For DeviceSync's own use; views call setMode/turnOff/scanned/showJoinCode/syncNow/undoFirstSync.
    func setProblem(_ text: String?) {
        lastProblem = text
    }

    /// For DeviceSync's own use; views call setMode/turnOff/scanned/showJoinCode/syncNow/undoFirstSync.
    func saveMode(_ m: DeviceSyncMode) {
        core.mode = m
        AppProfile.defaults.set(m.rawValue, forKey: Self.modeKey)
    }

    /// Just before a merge reaches the store: the items it brings count as received from here on, so a recompute
    /// that runs meanwhile leaves their categories alone.
    /// For DeviceSync's own use; views call setMode/turnOff/scanned/showJoinCode/syncNow/undoFirstSync.
    func countAsReceived(_ ids: Set<String>) {
        guard isOn else { return }
        receivedItemIDs.formUnion(ids)
    }

    /// For DeviceSync's own use; views call setMode/turnOff/scanned/showJoinCode/syncNow/undoFirstSync.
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
        refreshGroup()
        refreshCleanupLine()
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

    /// For DeviceSync's own use; views call setMode/turnOff/scanned/showJoinCode/syncNow/undoFirstSync.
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
