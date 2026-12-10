// Decides, for each request from the `finances` command-line tool, whether the app answers: the base access level, the
// CLI's own unlock window, and the per-action Touch ID for elevated ops.

public enum CLIDecision: Sendable, Equatable {
    case allow
    /// Needs `finances unlock` (a Touch ID) first.
    case locked
    /// Command-line access is off: every op is refused.
    case accessOff
    /// Needs its own Touch ID, which grants nothing else.
    case needsElevation
}

/// The CLI's gate. Its owner holds it on the main actor and asks it about every request.
///
/// Time is only ever a `ContinuousClock.Instant`, never a `Date`: it keeps counting while the Mac sleeps, and changing
/// the Mac's date or time neither extends nor ends an unlock.
public struct CLIAccessPolicy: Sendable {
    public private(set) var settings: CLISettingsModel
    /// When the last Touch ID unlocked the CLI, or nil when it's locked. Under "every command" a non-nil value is the
    /// one command that Touch ID allows, and `decide` uses it up.
    private var unlockedAt: ContinuousClock.Instant?

    public init(settings: CLISettingsModel) {
        self.settings = settings
    }

    /// A Touch ID succeeded, in the window or from `finances unlock`. Ignored while access is off, so a window unlock
    /// followed by turning access on doesn't hand the CLI an old Touch ID.
    public mutating func recordUnlock(at now: ContinuousClock.Instant) {
        guard settings.access != .off else { return }
        unlockedAt = now
    }

    /// `finances lock`, or Lock Finances in the window.
    public mutating func lockNow() {
        unlockedAt = nil
    }

    /// Takes new settings.
    /// - Turning access off ends the unlock.
    /// - A timed unlock keeps its start, so a new duration counts from the original Touch ID: shortening it below the
    ///   time already used ends the unlock, and lengthening it extends the same window.
    /// - Switching to or from "every command" ends the unlock: a timed window never turns into a command, and a
    ///   waiting command never turns into a window.
    public mutating func update(settings new: CLISettingsModel) {
        if new.access == .off || (new.unlockFor == .each) != (settings.unlockFor == .each) {
            unlockedAt = nil
        }
        settings = new
    }

    /// When a timed unlock ends, or nil when the CLI is locked or the duration is "every command" (there's no until).
    public func unlockedUntil(now: ContinuousClock.Instant) -> ContinuousClock.Instant? {
        guard settings.access != .off, let start = unlockedAt, let seconds = settings.unlockFor.seconds else {
            return nil
        }
        let end = start.advanced(by: .seconds(seconds))
        return now < end ? end : nil
    }

    /// In order: access off refuses every op; an elevated op always needs its own Touch ID, even while unlocked; an op
    /// that needs the unlock is locked unless the window is open (or, under "every command", it takes the one waiting
    /// command); anything else is allowed.
    public mutating func decide(_ op: CLIOp, now: ContinuousClock.Instant) -> CLIDecision {
        if settings.access == .off { return .accessOff }
        if op.isElevated { return .needsElevation }
        guard op.needsUnlock else { return .allow }
        if settings.unlockFor == .each {
            guard unlockedAt != nil else { return .locked }
            unlockedAt = nil
            return .allow
        }
        return unlockedUntil(now: now) != nil ? .allow : .locked
    }
}
