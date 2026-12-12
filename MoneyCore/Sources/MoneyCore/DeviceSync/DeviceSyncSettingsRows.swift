import Foundation

/// What Settings › Sync shows under the mode choices, on the iPhone's card and the Mac's pane alike: one rule for both,
/// so they show the same lines in the same cases. The words are `DeviceSyncWording`'s; each screen lays them out.
public struct DeviceSyncSettingsRows: Equatable, Sendable {
    public enum Status: Equatable, Sendable {
        /// Sync pauses while the demo is on (`DeviceSyncWording.pausedForDemo`).
        case demo
        /// Sync is on: the status line.
        case on
        /// Sync is off, and this is what stopped it from turning on.
        case problem(String)
    }

    public let status: Status?
    /// The iCloud deletes still owed (`ICloudOwedDeletes`).
    public let cleanupLine: String?
    /// The devices, adding one and leaving.
    public let showsDevices: Bool
    public let offersUndo: Bool

    /// The demo shows only that sync pauses: nothing else, as nothing can be done about sync while it's on.
    public init(isDemo: Bool, isOn: Bool, problem: String?, cleanupLine: String?, canUndoFirstSync: Bool) {
        status = isDemo ? .demo : isOn ? .on : problem.map(Status.problem)
        self.cleanupLine = isDemo ? nil : cleanupLine
        showsDevices = isOn && !isDemo
        offersUndo = canUndoFirstSync && !isDemo
    }

    /// No line and no button: the Mac leaves its section out (unless it has its own error or the test profile's banner).
    public var isEmpty: Bool { status == nil && cleanupLine == nil && !offersUndo }
}
