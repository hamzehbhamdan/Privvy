// The status line under the Inline box: lock state and engine when idle, a spinner while working. Its lock state alone
// is the Full-screen title row's right side.
import Foundation

public enum CLIActivity: Equatable, Sendable {
    case ready, working(spin: Int), touchID, note(String)
}

public enum CLIStatusLine {
    public static let spinnerFrames = Array("⠋⠙⠹⠸⠼⠴⠦⠧⠇⠏")

    /// What the status or hint row says while the session is busy or has a note; nil when ready.
    public static func activityText(_ activity: CLIActivity) -> String? {
        switch activity {
        case .working(let spin):
            let n = spinnerFrames.count
            return "\(spinnerFrames[((spin % n) + n) % n]) Thinking…  Esc stops it"
        case .touchID: return "Waiting for Touch ID on your Mac…  Esc stops it"
        case .note(let note): return note
        case .ready: return nil
        }
    }

    public static func text(_ status: CLIStatus?, running: Bool, activity: CLIActivity,
                            now: Date, timeZone: TimeZone, locale: Locale) -> String {
        let prefix = status?.profile == "test" ? "test profile · " : ""
        if let busy = activityText(activity) { return prefix + busy }
        let lock = lockText(status, running: running, now: now, timeZone: timeZone, locale: locale)
        if !running { return prefix + lock }
        guard let status else { return prefix + "/ for commands" }
        let words = CLIWords(locale: locale, timeZone: timeZone, now: now)
        return prefix + "\(lock) · \(words.engine(status.engine)) · / for commands"
    }

    /// The lock state alone, for the Full-screen title row: `Unlocked until 3:14 AM`,
    /// `Locked: your next question asks for Touch ID`, `Touch ID off`, or that Finances isn't running. Empty before
    /// the first status.
    public static func lockText(_ status: CLIStatus?, running: Bool, now: Date, timeZone: TimeZone,
                                locale: Locale) -> String {
        if !running { return "Finances isn't running; your next question opens it." }
        guard let status else { return "" }
        if status.unlockFor == CLIUnlockDuration.off.rawValue { return "Touch ID off" }
        if status.cliLocked { return "Locked: your next question asks for Touch ID" }
        let words = CLIWords(locale: locale, timeZone: timeZone, now: now)
        return status.unlockedUntil.map { "Unlocked until \(words.time($0))" } ?? "Unlocked"
    }
}
