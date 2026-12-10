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
    /// How long an "every command" grant waits for its command.
    static let grantLifetime: Duration = .seconds(60)

    private enum Unlock: Sendable {
        /// A timed unlock: open while `now < end`. `end` never moves later than `start` plus the duration at the time.
        case window(start: ContinuousClock.Instant, end: ContinuousClock.Instant)
        /// "Every command": the one command a CLI Touch ID allows, if it comes before `expires`.
        case grant(expires: ContinuousClock.Instant)
    }

    public private(set) var settings: CLISettingsModel
    private var unlock: Unlock?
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
    /// - Under "every command", only a `.cli` Touch ID creates the one grant, which lasts 60 s. A window unlock never
    ///   creates a CLI grant and leaves an existing one as it is.
    public mutating func recordUnlock(at now: ContinuousClock.Instant, source: CLIUnlockSource) {
        guard settings.access != .off else { return }
        if let seconds = settings.unlockFor.seconds {
            unlock = .window(start: now, end: now.advanced(by: .seconds(seconds)))
        } else if source == .cli {
            unlock = .grant(expires: now.advanced(by: Self.grantLifetime))
        }
    }

    /// `finances lock`, or Lock Finances in the window. Moves the generation on even while locked: under "every
    /// command" an answer can be in flight with no unlock left.
    public mutating func lockNow() {
        unlock = nil
        generation &+= 1
    }

    /// Takes new settings.
    /// - Turning access off ends the unlock.
    /// - Switching to or from "every command" ends the unlock: a timed window never turns into a command, and a
    ///   waiting command never turns into a window.
    /// - A new timed duration never extends the current unlock: its end becomes the earlier of the old end and the
    ///   original Touch ID plus the new duration, and if that's at or before `now` the CLI locks. A longer duration
    ///   applies from the next Touch ID.
    /// - Turning access off, or a change that ends an open unlock, moves the generation on.
    public mutating func update(settings new: CLISettingsModel, now: ContinuousClock.Instant) {
        let old = settings
        let wasUnlocked = isUnlocked(now: now)
        settings = new
        if new.access == .off || (new.unlockFor == .each) != (old.unlockFor == .each) {
            unlock = nil
        } else if case .window(let start, let end)? = unlock, let seconds = new.unlockFor.seconds {
            let newEnd = min(end, start.advanced(by: .seconds(seconds)))
            unlock = newEnd > now ? .window(start: start, end: newEnd) : nil
        }
        if (new.access == .off && old.access != .off) || (wasUnlocked && !isUnlocked(now: now)) {
            generation &+= 1
        }
    }

    /// When a timed unlock ends, or nil when the CLI is locked or the duration is "every command" (there's no until).
    public func unlockedUntil(now: ContinuousClock.Instant) -> ContinuousClock.Instant? {
        guard settings.access != .off, case .window(_, let end)? = unlock else { return nil }
        return now < end ? end : nil
    }

    /// When the waiting "every command" grant expires, or nil when none is waiting (used, expired, or the duration
    /// is timed). Its owner wakes then to say the CLI is locked again.
    public func grantExpires(now: ContinuousClock.Instant) -> ContinuousClock.Instant? {
        guard settings.access != .off, settings.unlockFor == .each, case .grant(let expires)? = unlock,
              now < expires else { return nil }
        return expires
    }

    /// True while a command that needs the unlock would be let through: a timed unlock is open, or an "every command"
    /// grant is waiting and hasn't expired. Only reports; it uses nothing up.
    public func isUnlocked(now: ContinuousClock.Instant) -> Bool {
        guard settings.access != .off, let unlock else { return false }
        switch unlock {
        case .window(_, let end): return now < end
        case .grant(let expires): return settings.unlockFor == .each && now < expires
        }
    }

    /// In order: access off refuses every op; an elevated op always needs its own Touch ID, even while unlocked; an op
    /// that needs the unlock is locked unless the window is open (or, under "every command", it takes the one waiting
    /// command, which a stale grant can't give); anything else is allowed.
    public mutating func decide(_ op: CLIOp, now: ContinuousClock.Instant) -> CLIDecision {
        if settings.access == .off { return .accessOff }
        if op.isElevated { return .needsElevation }
        guard op.needsUnlock else { return .allow }
        if settings.unlockFor == .each {
            guard case .grant(let expires)? = unlock else { return .locked }
            unlock = nil  // used up, or dropped as stale
            return now < expires ? .allow : .locked
        }
        return unlockedUntil(now: now) != nil ? .allow : .locked
    }
}
