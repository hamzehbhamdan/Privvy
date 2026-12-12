import Foundation
import Testing
@testable import MoneyCore

@Suite("CLI status line")
struct CLIStatusLineTests {
    private let now = ISO8601DateFormatter().date(from: "2026-12-11T08:00:00Z")!
    private let zone = TimeZone(identifier: "America/Chicago")!
    private let locale = Locale(identifier: "en_US")

    private func status(profile: String = "real", locked: Bool = false, until: String? = "2026-12-11T09:14:00Z",
                        unlockFor: String = "24h", engine: String = "apple") -> CLIStatus {
        CLIStatus(profile: profile, demo: false, cliLocked: locked, unlockedUntil: until, access: "read",
                  unlockFor: unlockFor, lockAfter: "5m", saveQuestions: true, syncMode: "off",
                  lastSyncWithIPhone: nil, engine: engine)
    }

    private func text(_ s: CLIStatus?, running: Bool = true, _ a: CLIActivity = .ready) -> String {
        // The system's time format may put a narrow no-break space before AM/PM.
        CLIStatusLine.text(s, running: running, activity: a, now: now, timeZone: zone, locale: locale)
            .replacingOccurrences(of: "\u{202F}", with: " ")
    }

    @Test func unlocked() {
        #expect(text(status()) == "Unlocked until 3:14 AM · Apple Intelligence · / for commands")
    }

    @Test func lockedAndOff() {
        #expect(text(status(locked: true, until: nil))
            == "Locked: your next question asks for Touch ID · Apple Intelligence · / for commands")
        #expect(text(status(locked: false, until: nil, unlockFor: "off"))
            == "Touch ID off · Apple Intelligence · / for commands")
        #expect(text(status(engine: "ollama:llama3.1:8b")).contains("Ollama (llama3.1:8b)"))
    }

    @Test func testProfilePrefix() {
        #expect(text(status(profile: "test")) == "test profile · Unlocked until 3:14 AM · Apple Intelligence · / for commands")
        #expect(text(nil) == "/ for commands")
        #expect(text(nil, .working(spin: 0)).hasPrefix("⠋ Thinking…"))
    }

    @Test func notRunning() {
        #expect(text(status(), running: false) == "Finances isn't running; your next question opens it.")
        #expect(text(status(profile: "test"), running: false)
            == "test profile · Finances isn't running; your next question opens it.")
    }

    @Test func lockTextIsTheLockStateAlone() {
        func lock(_ s: CLIStatus?, running: Bool = true) -> String {
            CLIStatusLine.lockText(s, running: running, now: now, timeZone: zone, locale: locale)
                .replacingOccurrences(of: "\u{202F}", with: " ")
        }
        #expect(lock(status()) == "Unlocked until 3:14 AM")
        #expect(lock(status(until: nil)) == "Unlocked")
        #expect(lock(status(locked: true, until: nil)) == "Locked: your next question asks for Touch ID")
        #expect(lock(status(until: nil, unlockFor: "off")) == "Touch ID off")
        #expect(lock(status(), running: false) == "Finances isn't running; your next question opens it.")
        #expect(lock(nil, running: false) == "Finances isn't running; your next question opens it.")
        #expect(lock(nil) == "")
        // The status line is the lock state, the engine and the hint.
        #expect(text(status()) == lock(status()) + " · Apple Intelligence · / for commands")
    }

    @Test func activities() {
        #expect(text(status(), .working(spin: 0)) == "⠋ Thinking…  Esc stops it")
        #expect(text(status(), .working(spin: 13)) == "⠸ Thinking…  Esc stops it")
        #expect(text(status(), .touchID) == "Waiting for Touch ID on your Mac…  Esc stops it")
        #expect(text(status(profile: "test"), .touchID)
            == "test profile · Waiting for Touch ID on your Mac…  Esc stops it")
        #expect(text(status(), .note("Press Ctrl-C again to quit")) == "Press Ctrl-C again to quit")
    }
}
