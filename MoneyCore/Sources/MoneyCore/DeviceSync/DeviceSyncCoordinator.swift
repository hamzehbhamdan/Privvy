import Foundation
import Observation

/// The app around sync, as the coordinator reads it.
@MainActor
public protocol DeviceSyncHost: AnyObject {
    /// While the demo runs, sync reads and writes nothing.
    var isDemo: Bool { get }
}

/// This device's side of sync outside the store: its state file, and the screen that shows where sync stands. The
/// app's `DeviceSyncController` is one; each device of the two-device simulation is another.
@MainActor
public protocol DeviceSyncDevice: AnyObject {
    /// The state file as it reads now; nil when sync's folder can't be made.
    func readStateFile() -> DeviceSyncStateRead?
    /// Writes `state` after every write asked for before it. The task ends once it's on disk, or throws.
    @discardableResult func saveStateFile(_ state: DeviceSyncState) -> Task<Void, Error>
    /// Deletes the journal of an apply cut short. One that isn't there is already deleted.
    func deleteJournalFile() throws
    /// The state was read, or made: where this device stands and what the screen shows are worked out again.
    func stateWasLoaded()
    /// The state file is damaged, or another role's: sync stops until it's turned off and on.
    func stateFileIsDamaged()
    /// The keyring was saved: where this device stands is worked out again, and the Nearby listener moves to the
    /// group's keys of now.
    func keyringWasSaved()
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

    public init(now: @escaping @MainActor () -> Date, newEngineID: @escaping @MainActor () -> String,
                makeIdentity: @escaping @MainActor () throws -> DeviceIdentity,
                makeSigner: @escaping @MainActor () throws -> MainSigner, deviceName: String) {
        self.now = now
        self.newEngineID = newEngineID
        self.makeIdentity = makeIdentity
        self.makeSigner = makeSigner
        self.deviceName = deviceName
    }

    /// The device's own clock, new random IDs and keys.
    public static func live(deviceName: String) -> DeviceSyncEnvironment {
        DeviceSyncEnvironment(now: { Date() }, newEngineID: { UUID().uuidString }, makeIdentity: { try DeviceIdentity.make() },
                              makeSigner: { try MainSigner.make() }, deviceName: deviceName)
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
    @ObservationIgnored public weak var device: (any DeviceSyncDevice)?

    /// The state as last read or written. Every write goes through here first, then to the file, in order.
    @ObservationIgnored public var state: DeviceSyncState?
    /// The state file was damaged (or another role's): sync stops until it's turned off and on.
    @ObservationIgnored public var stateDamaged = false
    /// State changes made outside a cycle (a removal, a new pairing) while one ran, reapplied when it commits.
    @ObservationIgnored public var outside: [(seq: Int, change: (inout DeviceSyncState) -> Void)] = []
    @ObservationIgnored public var outsideSeq = 0
    /// The keyring as last read or written (nil before the first read, or after a read failed: read again).
    /// Observed: Settings' restore row waits on it (an iPhone's first unlock).
    public var keyringRead: Result<SyncKeyring?, Error>?

    public init(role: DeviceRole, canHoldBankLinks: Bool, keyrings: any SyncKeyringStore,
                environment: DeviceSyncEnvironment) {
        self.role = role
        self.canHoldBankLinks = canHoldBankLinks
        self.keyrings = keyrings
        self.environment = environment
    }
}
