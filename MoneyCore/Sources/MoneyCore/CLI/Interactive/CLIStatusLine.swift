// The status line under the Inline box: lock state and engine when idle, a spinner while working.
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
        switch activity {
        case .working, .touchID, .note: return ""   // handled above
        case .ready:
            if !running { return prefix + "Finances isn't running; your next question opens it." }
            guard let status else { return prefix + "/ for commands" }
            let words = CLIWords(locale: locale, timeZone: timeZone, now: now)
            let lock: String
            if status.unlockFor == CLIUnlockDuration.off.rawValue {
                lock = "Touch ID off"
            } else if status.cliLocked {
                lock = "Locked: your next question asks for Touch ID"
            } else {
                lock = status.unlockedUntil.map { "Unlocked until \(words.time($0))" } ?? "Unlocked"
            }
            return prefix + "\(lock) · \(words.engine(status.engine)) · / for commands"
        }
    }
}
