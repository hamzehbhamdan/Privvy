// The command-line tool's access state in the Mac app: its settings, its unlock clock and its Touch ID prompts. The
// socket server asks it about every request; Settings and Lock Finances change it.
import Foundation
import MoneyCore
import notify
import os

private let log = Logger(subsystem: "com.example.money", category: "cli")

@MainActor
@Observable
final class CLIAccess {
    static let shared = CLIAccess()

    /// The CLI and lock settings, read once from the Keychain at launch and kept here.
    private(set) var settings: CLISettingsModel
    /// Whether a command that needs the unlock would be let through now: a timed unlock is open, or Touch ID is Off
    /// and access is on. Refreshed whenever the policy changes, when the unlock runs out, and by `refresh()`.
    private(set) var isUnlocked = false
    /// When the timed unlock ends; nil while locked, and under Off.
    private(set) var unlockedUntil: ContinuousClock.Instant?
    /// Moves on when Lock, access Off or a settings change takes the unlock away (`CLIAccessPolicy.generation`). The
    /// request handler notes it when it lets a request through and refuses the answer if it has moved by then.
    var generation: UInt64 { policy.generation }

    let touchID = CLITouchID()

    @ObservationIgnored private var policy: CLIAccessPolicy
    /// The settings' one Keychain item. If it couldn't be read at launch, nothing is written over it.
    @ObservationIgnored private var stored: CLISettingsPersistence
    /// The window's lock, whose away time follows "Lock after".
    @ObservationIgnored private weak var lock: AppLock?
    /// Refreshes `isUnlocked` once the current unlock runs out, at `at`.
    @ObservationIgnored private var expiry: (at: ContinuousClock.Instant, task: Task<Void, Never>)?

    private init() {
        let store = KeychainCLISettingsStore(service: AppProfile.isSyncTest ? "com.example.money.synctest" : "com.example.money")
        let stored = CLISettingsPersistence(store: store)
        if !stored.writesBack { log.error("settings.read failed; changes stay in memory code=\(-1, privacy: .public)") }
        self.stored = stored
        settings = stored.settings
        policy = CLIAccessPolicy(settings: stored.settings)
    }

    /// Wires the window's lock: its away time follows "Lock after" from now on.
    func attach(lock: AppLock) {
        self.lock = lock
        lock.awayTimeout = .seconds(settings.lockAfter.seconds)
    }

    /// True when Touch ID is Off for the command line: reads need none. Settings changes still do.
    var touchIDOff: Bool { settings.unlockFor == .off }

    /// What to do with one request, now.
    func decide(_ op: CLIOp) -> CLIDecision {
        let decision = policy.decide(op, now: .now)
        refresh()
        return decision
    }

    /// The window's Touch ID succeeded (`AppLock.onAuthenticated`). Starts a timed CLI unlock; under Off there is none.
    func recordWindowUnlock() {
        policy.recordUnlock(at: .now, source: .window)
        refresh()
    }

    /// A Touch ID the CLI asked for succeeded.
    func recordCLIUnlock() {
        policy.recordUnlock(at: .now, source: .cli)
        refresh()
    }

    /// `finances lock`, Lock Finances (⌃⌘L), or Settings' Lock Now. An answer already being worked out is refused.
    func lockNow() {
        policy.lockNow()
        refresh()
    }

    /// Applies one change, from Settings or from `finances settings set`, after whatever confirmation it needed. A new
    /// unlock duration never extends the current unlock. Turning access off, or a change that ends the unlock, refuses
    /// an answer already being worked out. If the Keychain can't be written, the change still holds until Finances
    /// quits; so does every change if the item couldn't be read at launch, so the defaults never replace it.
    func apply(_ change: CLISettingChange) {
        let new = change.applied(to: settings)
        guard new != settings else { return }
        settings = new
        policy.update(settings: new, now: .now)
        lock?.awayTimeout = .seconds(new.lockAfter.seconds)
        do {
            try stored.set(new)
        } catch {
            log.error("settings.save failed code=\(Self.code(error), privacy: .public)")
        }
        refresh()
    }

    /// Re-reads the unlock state from the policy. Only writes what changed, so views don't redraw for nothing. A
    /// change is posted (`CLINames.lockNotice`), so an open `finances` session shows it at once.
    func refresh() {
        let now = ContinuousClock.now
        let unlocked = policy.isUnlocked(now: now)
        let until = policy.unlockedUntil(now: now)
        let changed = unlocked != isUnlocked || until != unlockedUntil
        if unlocked != isUnlocked { isUnlocked = unlocked }
        if until != unlockedUntil { unlockedUntil = until }
        scheduleExpiry(unlocked: unlocked, until: until)
        if changed { notify_post(CLINames.lockNotice(testProfile: AppProfile.isSyncTest)) }
    }

    /// Wakes once when the timed unlock should have run out, as the policy reports it. Left alone while that time
    /// doesn't change.
    private func scheduleExpiry(unlocked: Bool, until: ContinuousClock.Instant?) {
        let wake = unlocked ? until : nil
        guard wake != expiry?.at else { return }
        expiry?.task.cancel()
        expiry = wake.map { at in
            (at, Task { @MainActor [weak self] in
                guard (try? await Task.sleep(until: at, clock: .continuous)) != nil, !Task.isCancelled else { return }
                self?.expiry = nil
                self?.refresh()
            })
        }
    }

    /// An Int for the log, never the settings themselves.
    private static func code(_ error: any Error) -> Int {
        switch error {
        case VaultError.keychain(let status): Int(status)
        case VaultError.corruptValue: -1
        default: (error as NSError).code
        }
    }
}
