import CryptoKit
import Foundation
import Observation

/// The app around sync, as the coordinator reads it.
@MainActor
public protocol DeviceSyncHost: AnyObject {
    /// While the demo runs, sync reads and writes nothing.
    var isDemo: Bool { get }
    /// Deletes an item the other device owns from the store, here only (no removal stamp: the other device keeps it).
    func deleteReceivedItem(id: String) async throws
    /// The store changed outside the app's own writes: it's read again and everything worked out from it again.
    func reloadAfterSync() async
    /// The store's checked read and write, run off the main thread.
    var storeIO: DeviceSyncStoreIO { get }
    /// This device's bank logins, sealed to the group's recovery public key with the main's MAC key: sync only ever
    /// holds the sealed bytes.
    func sealedBankLogins(groupID: Data, epoch: UInt32, recoveryPublicKey: Data, macKey: SymmetricKey) async throws -> Data
    /// Some bank here syncs from this device: a restore, which replaces the store, would leave its login behind.
    var hasBanksLinkedHere: Bool { get }
    /// A restore's import (`RecoveryRestore.apply`): the old main's bank logins into this device's vault, then its data
    /// into the store as `plan` decides from the logins that opened, with the import's progress.
    func applyRestore(banksPayload: Data?, groupID: Data, key: RecoveryKey, progress: (@Sendable (Double) -> Void)?,
                      plan: @escaping @Sendable (Set<String>) -> RestorePlan) async throws -> RestorePlan
}

/// The store's payload now with a mark of the saves it includes, and a write of a payload in one save unless
/// something was saved since the mark (false: nothing was written).
public struct DeviceSyncStoreIO: Sendable {
    public var export: @Sendable () async throws -> (BackupPayload, UInt64)
    public var write: @Sendable (BackupPayload, UInt64) async throws -> Bool

    public init(export: @escaping @Sendable () async throws -> (BackupPayload, UInt64),
                write: @escaping @Sendable (BackupPayload, UInt64) async throws -> Bool) {
        self.export = export
        self.write = write
    }
}

/// Where sync's records are kept on this device: its state file, and the journal of an apply cut short. The app's
/// `DeviceSyncController` keeps them beside the store; each device of the two-device simulation keeps them in memory.
/// Every state write goes through `saveStateFile`, in order: a cycle step's own (`DeviceSyncCycleHost.io(since:)`)
/// through `commitNow`.
@MainActor
public protocol DeviceSyncStorage: AnyObject {
    /// The state file as it reads now; nil when sync's folder can't be made.
    func readStateFile() -> DeviceSyncStateRead?
    /// Writes `state` after every write asked for before it. The task ends once it's on disk, or throws.
    @discardableResult func saveStateFile(_ state: DeviceSyncState) -> Task<Void, Error>
    /// Deletes the journal of an apply cut short. One that isn't there is already deleted.
    func deleteJournalFile() throws
    /// Whether the journal of an apply cut short is there.
    func journalFileExists() -> Bool
    /// The journal of an apply cut short, as it reads now; nil if there's none or it can't be read.
    func readJournalFile() -> DeviceSyncJournal?
    /// Keeps the mode for the next launch.
    func keepModeForNextLaunch(_ mode: DeviceSyncMode)
    /// The first sync's undo copy is over: it's deleted, and so is the note of an undo that didn't finish. With
    /// `clockToo`, the time the copy was kept is forgotten as well.
    func deleteUndoCopy(clockToo: Bool)
    /// Whether the first sync's undo copy is there.
    func undoCopyExists() -> Bool
    /// The undo copy, read off the main thread; nil if it isn't there or can't be read.
    func loadUndoCopy() async -> UndoCopy?
    /// Saves the undo copy, off the main thread, returning once it's on disk.
    func saveUndoCopy(_ copy: UndoCopy) async throws
    /// The first sync an undo that didn't finish counts its 7 days from; nil when none is under way.
    func undoStarted() -> Date?
    /// Notes the first sync an undo under way counts from, or forgets it (nil).
    func keepUndoStarted(_ since: Date?)
    /// How long the copy for the first sync at `since` has been kept: counted on from the clock kept for it (a new one
    /// for another first sync), which is kept again.
    func undoClock(since: Date) -> DeviceSyncUndoClock
    /// Puts the side data back as `extras` holds it (the undo copy's, a restore's): a write sync made, not a change
    /// made here.
    func putBackExtras(_ extras: SyncExtras) async throws
}

/// What this device shows of sync, worked out again as the state or the group changes.
@MainActor
public protocol DeviceSyncScreen: AnyObject {
    /// The state was read, or made: where this device stands and what the screen shows are worked out again.
    func stateWasLoaded()
    /// The state file is damaged, or another role's: sync stops until it's turned off and on.
    func stateFileWasFoundDamaged()
    /// The keyring was saved, or the group's notice: where this device stands in its group is worked out again.
    func groupWasChanged()
    /// The state changed, in a cycle's commit or outside one (a removal, the group's notice, a new pairing): what the
    /// screen shows from it is worked out again.
    func stateWasChanged()
    /// Sync was turned on, or moved to another transport: the last problem goes, and so do the notes about another
    /// device syncing and about files that couldn't be read.
    func syncWasTurnedOn()
    /// A join went through on this device: the last problem goes.
    func joinWentThrough()
    /// Sync is being turned off, its group left: what the recovery key and the old copy offered go.
    func syncIsTurningOff()
    /// Sync is off and its records started over: the first sync's message, the problem and the notes about files
    /// that couldn't be read go, and what the screen shows is worked out again.
    func syncWasTurnedOff()
    /// A step failed: logged with its phase and code only. A damaged journal stops sync like a damaged state does;
    /// files that can't be read until an unlock say so.
    func failed(_ error: Error, in phase: DeviceSyncCoordinator.Phase)
    /// Undo first sync found its copy gone, or past its 7 days: nothing was put back.
    func undoCopyIsGone()
    /// Undo first sync didn't finish: its copy is kept, to try again. `savesKeptLanding`: the store kept changing
    /// under it, rather than a step failing.
    func undoDidNotFinish(savesKeptLanding: Bool)
    /// The undo copy, or the note of an undo under way, changed: whether Undo first sync is offered is worked out
    /// again.
    func undoWasChanged()
    /// The main said no to adding `m` without asking, or again just before the welcome: what to do first.
    func addWasRefused(_ refusal: SyncGroupRules.AddRefusal, joining m: SyncMember)
    /// The records start over for another device: the note about another device syncing goes.
    func strayDeviceIsForgotten()
    /// A bundle from a device of the other kind that this one isn't bound to (another iPhone syncing through the same
    /// iCloud) was turned away: the problem line says another device is syncing.
    func strayBundleIgnored()
    /// A bundle arrived from a newer version of Finances (`DeviceSyncError.unsupportedVersion`): updating is the only
    /// fix, and the problem line says so.
    func bundleNeedsNewerVersion(_ error: Error)
    /// A bundle opened from iCloud after one in a newer format was seen: the problem line that said to update goes.
    func newerFormatGone()
    /// A merge of what arrived ended in `outcome` (never `.nothing`): what the screen says of it (the problem line, the
    /// first sync's message), and the merge's own backoff.
    func mergeEnded(_ outcome: DeviceSyncCoordinator.MergeOutcome) async
    /// The iPhone's Nearby exchange with the Mac failed in a cycle: whether it counts and when it's tried again (the
    /// cycle queue's backoff), and, for Sync now (`userStarted`), what went wrong in words.
    func exchangeFailed(_ error: Error, userStarted: Bool)
    /// An iCloud exchange went through: the main offers the old copies there that it can't read for deletion.
    func offerOldCopies()
}

/// This device's transports, as the group's keys change: its Nearby side and its iCloud side.
public typealias DeviceSyncTransports = DeviceSyncNearbySide & DeviceSyncICloudSide

/// Nearby, and the joins that run over a direct local connection.
@MainActor
public protocol DeviceSyncNearbySide: AnyObject {
    /// The Nearby listener answers to the group's keys of now: one made for other keys (an older epoch, a group left)
    /// stops at once.
    func restartListener()
    /// The Nearby listener stops, whatever keys it answers to.
    func stopListener()
    /// The Mac's listener as its cycle wants it: on `group`'s keys answering as `me`, started if none runs, or the one
    /// running is on other keys, failed or went stale (a healthy one is left alone: restarting drops an exchange under
    /// way); with nothing to listen for, one running stops.
    func listen(_ wanted: (group: SyncGroup, me: NearbySessionHello)?) async
    /// The main's close of its group, to the other device over Nearby: best-effort, on the keys of the epoch it
    /// closes, and Off never waits on a device that isn't there.
    func deliverClose(_ record: EpochRecord, group: SyncGroup, hello: NearbySessionHello) async
    /// The join code shown, and the listeners of codes already spent, stop; the join's line goes.
    func stopJoins()
    /// The iPhone's exchange with the Mac listening on `keys` (`NearbyClient.exchange`): `outgoing` sent under `hello`,
    /// and the Mac's hello and bundle back. Throws when it didn't go through.
    func exchange(keys: NearbySessionKeys, hello: NearbySessionHello, outgoing: Data) async throws
        -> (NearbySessionHello, Data)
}

/// Leaving iCloud, and what a group leaves there as it closes. The cycle's own iCloud steps go through
/// `DeviceSyncICloud`.
@MainActor
public protocol DeviceSyncICloudSide: AnyObject {
    /// The iCloud transport running, made if there's none: with iCloud chosen, or `evenIfOff` (a restore from Off, and
    /// deletes still owed after this device left iCloud). Nil where sync never reaches iCloud (a demo, the sync test
    /// profile).
    func iCloud(evenIfOff: Bool) -> (any DeviceSyncICloud)?
    /// The iCloud transport for a restore, made if there's none. From Off, only once iCloud is there: signed out throws
    /// `RestoreFailure.signedOut`, any other reason `DeviceSyncError.connectionFailed`.
    func iCloudForRestore() async throws -> any DeviceSyncICloud
    /// This device's own bundles come down from iCloud, and the iCloud transport stops.
    func leaveICloud() async
    /// The iCloud transport running now, if there's one; none is made.
    var iCloudRunning: (any DeviceSyncICloud)? { get }
    /// `t`, made outside iCloud mode for the deletes owed, stops if it's still the one running.
    func stopICloud(_ t: any DeviceSyncICloud)
    /// The main's close of its group, into iCloud as the group's epoch record through the transport still running;
    /// never into a group already stopped, nor one deleted from iCloud (it would put its record back). A failure is
    /// logged.
    func publishClose(_ record: EpochRecord, groupID: Data) async
}

/// What a cycle runs on, apart from the state and the keyring: whether the app lets one run, the bundles that arrived,
/// and the reads and writes `DeviceSyncApply` makes. The app's `DeviceSyncController` keeps them; each device of the
/// two-device simulation keeps its own. A few only keep the books of the app's cycle queue and problem line, which the
/// simulation doesn't run, so they do little or nothing there: `exchangeWentThrough`, `fetchedFromICloud`,
/// `stopAskingForCycles`, `recoverySeals(saved:)` and `cyclesStartAfresh`.
@MainActor
public protocol DeviceSyncCycleHost: AnyObject {
    /// The app lets a cycle run now, apart from the mode and the state (which the coordinator checks): it's set up,
    /// sync isn't paused, and it's signed in to iCloud while sync runs over it.
    var appMayRunCycle: Bool { get }
    /// The bundles that arrived for a merge, oldest first.
    var arrivedBundles: [DeviceSyncBundle] { get }
    /// A cycle's bundle was made and its state committed (`DeviceSyncCoordinator.buildBundle`): the side files were
    /// read.
    func bundleWasBuilt(_ prepared: DeviceSyncPrepared)
    /// An exchange with the other device went through: the retries start over, and the problem it left goes.
    func exchangeWentThrough()
    /// The first `count` arrived bundles are done with (merged, or replaced by the one merged): let go. One opened from
    /// iCloud is accepted (its mark rises) and consumed (its pieces leave the transport's inbox).
    func finishInbox(upTo count: Int)
    /// A bundle with this header is queued for the merge or held for the unlock: it isn't opened again.
    func holdsICloudBundle(_ header: BundleHeader) -> Bool
    /// A bundle queued for the merge: a member's opened from iCloud, with its header, or one with none, of which nothing
    /// of iCloud's moves once it's merged (the Mac's reply over Nearby, or a restore's, opened under the old group).
    func queueBundle(_ bundle: DeviceSyncBundle, header: BundleHeader?)
    /// A fetch from iCloud ended, with `error` if it failed (logged already): the problem line words it for Sync now
    /// (`userStarted`), or clears; a fetch that went through learns the account deletes are owed in.
    func fetchedFromICloud(_ error: Error?, userStarted: Bool) async
    /// The first `count` arrived bundles were merged while locked folders couldn't be read: they're kept,
    /// unacknowledged, to be merged again once the iPhone is unlocked, and their deliveries stop waiting.
    func holdForUnlock(upTo count: Int)
    /// At the start of a cycle: once the files can be read (the iPhone was unlocked), the bundles held for the unlock
    /// go back to the front of the queue, to be merged again.
    func requeueHeldForUnlock()
    /// Each try of a merge starts here, just before it reads anything. The simulation starts each try with its own
    /// step; the app has nothing to do (the default).
    func mergeWillTry() async throws
    /// The store, the extras, the undo copy and the journal as `DeviceSyncApply` reads and writes them for one step of a
    /// cycle, the state saved through `commitNow(_:since: seq)`. Each read or write keeps the isolation it's made with:
    /// the files' are made off the main actor.
    func io(since seq: Int) -> DeviceSyncIO
    /// No cycle is asked for any more: a change waiting to be sent and a retry are let go.
    func stopAskingForCycles()
    /// The recovery seals went up (the retries start over), or didn't (tried again after the cycle's backoff, never in
    /// a hot loop).
    func recoverySeals(saved: Bool)
    /// What arrived, queued or held, is let go unmerged, except bundles from the engines in `senders`: no mark moves,
    /// and a delivery waiting stops.
    func dropInbox(except senders: Set<String>)
    /// What the cycles learned is forgotten: their backoffs, the listener's failures, a sign-out from iCloud, another
    /// device seen syncing.
    func cyclesStartAfresh()
}

extension DeviceSyncCycleHost {
    public func mergeWillTry() async throws {}
}

/// What differs from one device or run to another: the clock, new keys and IDs, and the name a group lists this
/// device by.
public struct DeviceSyncEnvironment: Sendable {
    public var now: @MainActor () -> Date
    /// A new engine ID (`DeviceSyncState.deviceID`), for a device whose state is made afresh.
    public var newEngineID: @MainActor () -> String
    public var makeIdentity: @MainActor () throws -> DeviceIdentity
    public var makeSigner: @MainActor () throws -> MainSigner
    /// This device's kind as the group lists it ("iPhone", "Mac").
    public var deviceName: String
    /// The iCloud account signed in, opaque, or nil if it can't be had now. Only to tell one account from another
    /// (`ICloudOwedDeletes`); never logged.
    public var iCloudAccount: @MainActor () async -> String?
    /// An iCloud account is signed in and can be reached now.
    public var iCloudReachable: @MainActor () async -> Bool

    public init(now: @escaping @MainActor () -> Date, newEngineID: @escaping @MainActor () -> String,
                makeIdentity: @escaping @MainActor () throws -> DeviceIdentity,
                makeSigner: @escaping @MainActor () throws -> MainSigner, deviceName: String,
                iCloudAccount: @escaping @MainActor () async -> String?,
                iCloudReachable: @escaping @MainActor () async -> Bool) {
        self.now = now
        self.newEngineID = newEngineID
        self.makeIdentity = makeIdentity
        self.makeSigner = makeSigner
        self.deviceName = deviceName
        self.iCloudAccount = iCloudAccount
        self.iCloudReachable = iCloudReachable
    }

    /// The device's own clock, new random IDs and keys, and the iCloud account CloudKit reports.
    public static func live(deviceName: String) -> DeviceSyncEnvironment {
        DeviceSyncEnvironment(now: { Date() }, newEngineID: { UUID().uuidString }, makeIdentity: { try DeviceIdentity.make() },
                              makeSigner: { try MainSigner.make() }, deviceName: deviceName,
                              iCloudAccount: { await ICloudTransport.accountName() },
                              iCloudReachable: { await ICloudTransport.accountStatus() == .available })
    }
}

/// Sync's steps on one device, apart from what the screen shows and how it's worded: the state and the keyring as
/// last read or written, and the steps that change them. The app's `DeviceSyncController` runs them and keeps the
/// screen; the two-device simulation runs the same steps on each of its devices.
@MainActor
@Observable
public final class DeviceSyncCoordinator {
    public let role: DeviceRole
    /// This device can hold the bank links (not a Mac), so it leads a group: it's the main of any group it makes.
    /// Set once in the app; the simulation hands the lead to the Mac for some runs.
    public internal(set) var canHoldBankLinks: Bool
    @ObservationIgnored public let keyrings: any SyncKeyringStore
    @ObservationIgnored public let environment: DeviceSyncEnvironment
    @ObservationIgnored public weak var host: (any DeviceSyncHost)?
    @ObservationIgnored public weak var storage: (any DeviceSyncStorage)?
    @ObservationIgnored public weak var screen: (any DeviceSyncScreen)?
    @ObservationIgnored public weak var transports: (any DeviceSyncTransports)?
    @ObservationIgnored public weak var cycleHost: (any DeviceSyncCycleHost)?
    /// One cycle or action at a time on this device. A change made outside one while it runs is kept for its commit.
    @ObservationIgnored public let gate = DeviceSyncSerialGate()
    /// The app's cycles, which run through `gate`: what a step asks for next, and their backoffs. The simulation runs
    /// each cycle itself and has none.
    @ObservationIgnored public var cycles: DeviceSyncCycleQueue?

    /// The state as last read or written here.
    @ObservationIgnored public var state: DeviceSyncState?
    /// The state file was damaged (or another role's): sync stops until it's turned off and on.
    @ObservationIgnored public var stateDamaged = false
    /// State changes made outside a cycle (a removal, a new pairing) while one ran, reapplied when it commits.
    @ObservationIgnored public var outside: [(seq: Int, change: (inout DeviceSyncState) -> Void)] = []
    @ObservationIgnored public var outsideSeq = 0
    /// The keyring as last read or written (nil before the first read, or after a read failed: read again).
    /// Observed: Settings' restore row waits on it (an iPhone's first unlock).
    public var keyringRead: Result<SyncKeyring?, Error>?
    /// Off, or the transport sync runs over. Observed: Settings shows it. Set through `saveMode`, which keeps it for
    /// the next launch.
    public internal(set) var mode: DeviceSyncMode
    public var isOn: Bool { mode != .off }
    /// What the other device was last sent and has, from this run's exchanges: a change goes out only when it lacks
    /// something. A new pairing, turning on and Off forget it.
    @ObservationIgnored public var peerView = DeviceSyncPeerView()
    /// Which iPhone this Mac lets in over Nearby before it's bound to one (`NearbyPeerGate`). A new pairing and Off
    /// forget it.
    @ObservationIgnored public var peerGate = NearbyPeerGate()
    /// What this device did through its iCloud transport since the transport started: the app starts it over with each
    /// transport it makes.
    @ObservationIgnored public var iCloudRun = ICloudRun()
    /// A bundle of the group in a newer format was seen in iCloud, and the problem line says to update.
    @ObservationIgnored var newerFormatSeen = false
    /// A recovery key made and shown, waiting for `confirmRecovery(lastGroup:)` before the group changes.
    @ObservationIgnored public var pendingRecoveryKey: RecoveryKey?
    /// A restore's import, from 0 to 1, while it runs; nil otherwise. Observed: the restore screen shows it.
    public internal(set) var restoreProgress: Double?
    /// Signed out of iCloud while sync runs over it, as the transport reported, and the account signed out of (with
    /// sync off too): deletes owed meanwhile belong to it.
    @ObservationIgnored public var iCloudSignedOut = false
    @ObservationIgnored public var signedOutFrom: String?
    /// While an account switch turns sync off: the account switched from, which the deletes owed meanwhile belong to.
    @ObservationIgnored public var switchedFromAccount: String?
    /// The owed iCloud deletes are being tried, another try was asked for meanwhile, and when the last one ran.
    @ObservationIgnored var settlingDeletes = false
    @ObservationIgnored var settleAgain = false
    @ObservationIgnored var settleTriedAt: Date?

    /// `mode` is the one kept from the last run.
    public init(role: DeviceRole, canHoldBankLinks: Bool, keyrings: any SyncKeyringStore,
                environment: DeviceSyncEnvironment, mode: DeviceSyncMode = .off) {
        self.role = role
        self.canHoldBankLinks = canHoldBankLinks
        self.keyrings = keyrings
        self.environment = environment
        self.mode = mode
    }

    /// The mode, kept for the next launch too.
    public func saveMode(_ m: DeviceSyncMode) {
        mode = m
        storage?.keepModeForNextLaunch(m)
    }

    /// The step a cycle or an action failed in, for the log.
    public enum Phase: String, Sendable {
        case build, merge, upload, fetch, listener, undo, group, join
    }
}
