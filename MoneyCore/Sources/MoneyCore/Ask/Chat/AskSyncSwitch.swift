import Foundation

/// A device's "Sync Ask conversations" switch, as sync reads it. Each device's own: it never syncs.
///
/// Turning it off is remembered (`offPending`) until sync has looked with Ask unknown and saved that look
/// (`letGo(after:)`), so the time it was off holds even if it's turned on again before any sync runs (a burst of changes,
/// a bank refresh holding the send): nothing deleted or forgotten here meanwhile reaches the other device, and its
/// copies come back as the folder returns as a baseline (`EditKeys.baselineOnReturn`).
public struct AskSyncSwitch: Equatable, Sendable {
    /// What the person chose.
    public var on: Bool
    /// Turned off since sync last let go of a time it was off.
    public var offPending: Bool

    public init(on: Bool = true, offPending: Bool = false) {
        self.on = on
        self.offPending = offPending
    }

    /// Whether sync reads (and writes) Ask now. Otherwise the folder is unknown to it.
    public var readsAsk: Bool { on && !offPending }

    public mutating func set(_ on: Bool) {
        if !on { offPending = true }
        self.on = on
    }

    /// After a sync look's state was saved: once it holds no Ask stamp and found Ask unknown
    /// (`SyncExtras.mayReturn`), the time it was off is over. True if it ended now.
    public mutating func letGo(after saved: DeviceSyncState) -> Bool {
        guard offPending, SyncExtras.mayReturn(DeviceSyncExtrasCodec.askPrefix, after: saved) else { return false }
        offPending = false
        return true
    }
}
