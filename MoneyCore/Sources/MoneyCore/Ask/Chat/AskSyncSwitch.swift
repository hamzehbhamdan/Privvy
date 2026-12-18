import Foundation

/// A device's "Sync Ask conversations" switch, as sync reads it. Each device's own: it never syncs.
///
/// Turning it off is remembered (`offPending`) until sync has looked with Ask unknown and saved that look
/// (`letGo(after:)`), so the time it was off holds even if it's turned on again before any sync runs (a burst of changes,
/// a bank refresh holding the send): nothing deleted or forgotten here meanwhile reaches the other device while its own
/// switch is on, and its recent copies come back, since the folder's values yield to the other device's as it returns
/// (`EditKeys.yieldOnReturn`). (Older conversations it keeps back stay there, and stay deleted here, through any later
/// sync start-over too, until a reply there brings one back.) That holds until the look after that, the first to read
/// Ask again (`carriesDeletes`). With both switches off at once, the device back first wins: conversations it deleted
/// meanwhile are deleted on the other too.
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

    /// Whether a delete or forget made here now reaches the other device (what Settings' Delete all conversations and
    /// Forget learned wordings say): sync reads Ask, and its last look (`last`, the state as it stands) did too. After a
    /// time off, or one Ask couldn't be read, it's false until a look has read Ask again: what's deleted or forgotten
    /// meanwhile isn't deleted on the other device, and its recent copies come back, while its own switch is on.
    public func carriesDeletes(after last: DeviceSyncState?) -> Bool {
        readsAsk && last?.unknownAtLastLook?.contains(DeviceSyncExtrasCodec.askPrefix) != true
    }

    /// After a sync look's state was saved: once it holds no Ask stamp and found Ask unknown
    /// (`SyncExtras.mayReturn`), the time it was off is over. True if it ended now.
    public mutating func letGo(after saved: DeviceSyncState) -> Bool {
        guard offPending, SyncExtras.mayReturn(DeviceSyncExtrasCodec.askPrefix, after: saved) else { return false }
        offPending = false
        return true
    }
}
