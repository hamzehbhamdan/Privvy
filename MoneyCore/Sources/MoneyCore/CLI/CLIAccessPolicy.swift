// Decides, for each request from the `finances` command-line tool, whether the app answers: the base access level, the
// CLI's own unlock window (or none, when Touch ID is Off), and the per-action Touch ID for elevated ops.

public enum CLIDecision: Sendable, Equatable {
    case allow
    /// Needs `finances unlock` (a Touch ID) first.
    case locked
    /// Command-line access is off: every op is refused.
    case accessOff
    /// Needs its own Touch ID, which grants nothing else.
    case needsElevation
}

/// Where a successful Touch ID came from.
public enum CLIUnlockSource: Sendable {
    /// Unlocking the Finances window.
    case window
    /// A prompt the CLI asked for (`finances unlock`, or a locked command run from a terminal).
    case cli
}

/// The CLI's gate. Its owner holds it on the main actor and asks it about every request.
///
/// Time is only ever a `ContinuousClock.Instant`, never a `Date`: it keeps counting while the Mac sleeps, and changing
/// the Mac's date or time neither extends nor ends an unlock.
public struct CLIAccessPolicy: Sendable {
    /// A timed unlock: open while `now < end`. `end` never moves later than `start` plus the duration at the time.
    private struct Window: Sendable {
        var start: ContinuousClock.Instant
        var end: ContinuousClock.Instant
    }

    public private(set) var settings: CLISettingsModel
    private var unlock: Window?
    /// Moves on whenever access is taken away: `lockNow`, access turned off, or a settings change that ends an open
    /// unlock. Its owner notes it when a request is let through and checks it again before answering, so Lock and
    /// access Off stop an answer already being worked out. Unlocking, deciding, and an unlock simply running out
    /// leave it as it is: what was let through while it was open may finish.
    public private(set) var generation: UInt64 = 0

    public init(settings: CLISettingsModel) {
        self.settings = settings
    }

    /// A Touch ID succeeded.
    /// - Ignored while access is off, so a window unlock followed by turning access on doesn't hand the CLI an old
    ///   Touch ID.
    /// - Under a timed duration, either source starts the clock (one Touch ID starts both clocks).
    /// - Under Off (Touch ID off for the command line) there is no unlock to start.
    public mutating func recordUnlock(at now: ContinuousClock.Instant, source: CLIUnlockSource) {
        guard settings.access != .off, let seconds = settings.unlockFor.seconds else { return }
        unlock = Window(start: now, end: now.advanced(by: .seconds(seconds)))
    }

    /// `finances lock`, Lock Finances in the window, or Lock Now. Moves the generation on even while locked, and
    /// under Off (which never locks), so an answer being worked out is refused.
    public mutating func lockNow() {
        unlock = nil
        generation &+= 1
    }

    /// Takes new settings.
    /// - Turning access off ends the unlock.
    /// - Switching to or from Off ends the unlock: from Off to a length, the CLI is locked until the next Touch ID,
    ///   since no window was ever opened; from a length to Off, it's open anyway.
    /// - A new timed duration never extends the current unlock: its end becomes the earlier of the old end and the
    ///   original Touch ID plus the new duration, and if that's at or before `now` the CLI locks. A longer duration
    ///   applies from the next Touch ID.
    /// - Turning access off, or a change that ends an open unlock, moves the generation on.
    public mutating func update(settings new: CLISettingsModel, now: ContinuousClock.Instant) {
        let old = settings
        let wasUnlocked = isUnlocked(now: now)
        settings = new
        if new.access == .off || (new.unlockFor == .off) != (old.unlockFor == .off) {
            unlock = nil
        } else if let window = unlock, let seconds = new.unlockFor.seconds {
            let newEnd = min(window.end, window.start.advanced(by: .seconds(seconds)))
            unlock = newEnd > now ? Window(start: window.start, end: newEnd) : nil
        }
        if (new.access == .off && old.access != .off) || (wasUnlocked && !isUnlocked(now: now)) {
            generation &+= 1
        }
    }

    /// When a timed unlock ends, or nil when the CLI is locked or Touch ID is Off (there's no until).
    public func unlockedUntil(now: ContinuousClock.Instant) -> ContinuousClock.Instant? {
        guard settings.access != .off, let unlock else { return nil }
        return now < unlock.end ? unlock.end : nil
    }

    /// True while a command that needs the unlock would be let through: a timed unlock is open, or Touch ID is Off
    /// and access is on. Only reports; it uses nothing up.
    public func isUnlocked(now: ContinuousClock.Instant) -> Bool {
        guard settings.access != .off else { return false }
        return settings.unlockFor == .off || unlockedUntil(now: now) != nil
    }

    /// In order: access off refuses every op; an elevated op always needs its own Touch ID, even while unlocked or
    /// under Off; an op that needs the unlock is allowed under Off, otherwise locked unless the window is open;
    /// anything else is allowed.
    public func decide(_ op: CLIOp, now: ContinuousClock.Instant) -> CLIDecision {
        if settings.access == .off { return .accessOff }
        if op.isElevated { return .needsElevation }
        guard op.needsUnlock else { return .allow }
        return isUnlocked(now: now) ? .allow : .locked
    }
}
