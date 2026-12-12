// The CLI's gate: access off refuses everything, the unlock window, Touch ID Off, elevation, and what ends an unlock.
import Foundation
import Testing
@testable import MoneyCore

@Suite("CLI access policy")
struct CLIAccessPolicyTests {
    static let readOnly = CLISettingsModel(access: .read)
    /// The ops a locked CLI refuses: everything but status, unlock, lock and the elevated settingsSet.
    static let dataOps = CLIOp.allCases.filter { $0.needsUnlock && !$0.isElevated }
    static let timed: [CLIUnlockDuration] = [.m5, .h1, .h8, .h24, .d7, .d14]
    static let sources: [CLIUnlockSource] = [.window, .cli]

    static func policy(_ unlockFor: CLIUnlockDuration = .default) -> CLIAccessPolicy {
        CLIAccessPolicy(settings: CLISettingsModel(access: .read, unlockFor: unlockFor))
    }

    static func read(_ unlockFor: CLIUnlockDuration) -> CLISettingsModel {
        CLISettingsModel(access: .read, unlockFor: unlockFor)
    }

    @Test func offRefusesEverything() {
        let t0 = ContinuousClock.now
        var policy = CLIAccessPolicy(settings: CLISettingsModel())
        #expect(policy.settings.access == .off)
        for op in CLIOp.allCases {
            #expect(policy.decide(op, now: t0) == .accessOff, "\(op)")
        }
        for source in Self.sources { policy.recordUnlock(at: t0, source: source) }
        for op in CLIOp.allCases {
            #expect(policy.decide(op, now: t0) == .accessOff, "\(op)")
        }
        #expect(policy.unlockedUntil(now: t0) == nil)
    }

    /// Loading never produces `.readWrite`, but given it directly the policy treats it exactly like `.read`.
    @Test(arguments: [CLIUnlockDuration.m5, .h24, .off])
    func readWriteDecidesLikeRead(_ duration: CLIUnlockDuration) {
        let t0 = ContinuousClock.now
        var read = CLIAccessPolicy(settings: CLISettingsModel(access: .read, unlockFor: duration))
        var readWrite = CLIAccessPolicy(settings: CLISettingsModel(access: .readWrite, unlockFor: duration))
        for op in CLIOp.allCases {
            #expect(readWrite.decide(op, now: t0) == read.decide(op, now: t0), "locked \(op)")
        }
        for source in Self.sources {
            read.recordUnlock(at: t0, source: source)
            readWrite.recordUnlock(at: t0, source: source)
            #expect(readWrite.unlockedUntil(now: t0) == read.unlockedUntil(now: t0))
            for op in CLIOp.allCases {
                #expect(readWrite.decide(op, now: t0) == read.decide(op, now: t0), "\(source) \(op)")
            }
        }
        // Read-write is still a level whose ops can be refused: it locks like read.
        #expect(readWrite.decide(.summary, now: t0.advanced(by: .seconds(1_209_600)))
            == (duration == .off ? .allow : .locked))
    }

    @Test func lockedUntilFirstUnlock() {
        let t0 = ContinuousClock.now
        var policy = Self.policy()
        #expect(!Self.dataOps.isEmpty)
        for op in Self.dataOps {
            #expect(policy.decide(op, now: t0) == .locked, "\(op)")
        }
        #expect(policy.unlockedUntil(now: t0) == nil)
        policy.recordUnlock(at: t0, source: .cli)
        for op in Self.dataOps {
            #expect(policy.decide(op, now: t0) == .allow, "\(op)")
        }
    }

    @Test func unlockLasts24HoursByDefault() {
        let t0 = ContinuousClock.now
        var policy = CLIAccessPolicy(settings: Self.readOnly)
        #expect(policy.settings.unlockFor == .h24)
        policy.recordUnlock(at: t0, source: .cli)
        #expect(policy.unlockedUntil(now: t0) == t0.advanced(by: .seconds(86_400)))
        #expect(policy.decide(.summary, now: t0.advanced(by: .seconds(86_399))) == .allow)
        #expect(policy.unlockedUntil(now: t0.advanced(by: .seconds(86_399))) == t0.advanced(by: .seconds(86_400)))
        #expect(policy.decide(.summary, now: t0.advanced(by: .seconds(86_400))) == .locked)
        #expect(policy.unlockedUntil(now: t0.advanced(by: .seconds(86_400))) == nil)
    }

    /// One Touch ID starts both clocks: under a timed duration, an unlock from either place opens the same window.
    @Test(arguments: timed, sources)
    func everyTimedUnlockEndsOnTime(_ duration: CLIUnlockDuration, _ source: CLIUnlockSource) throws {
        let t0 = ContinuousClock.now
        let seconds = try #require(duration.seconds)
        var policy = Self.policy(duration)
        policy.recordUnlock(at: t0, source: source)
        #expect(policy.unlockedUntil(now: t0) == t0.advanced(by: .seconds(seconds)))
        #expect(policy.decide(.accounts, now: t0.advanced(by: .seconds(seconds - 1))) == .allow)
        // A timed window isn't used up by commands: the same instant still allows.
        #expect(policy.decide(.accounts, now: t0.advanced(by: .seconds(seconds - 1))) == .allow)
        #expect(policy.decide(.accounts, now: t0.advanced(by: .seconds(seconds))) == .locked)
        #expect(policy.unlockedUntil(now: t0.advanced(by: .seconds(seconds))) == nil)
    }

    @Test func windowUnlockStartsTimedClock() {
        let t0 = ContinuousClock.now
        var policy = Self.policy(.h24)
        #expect(policy.decide(.summary, now: t0) == .locked)
        policy.recordUnlock(at: t0, source: .window)
        #expect(policy.decide(.summary, now: t0) == .allow)
        #expect(policy.unlockedUntil(now: t0) == t0.advanced(by: .seconds(86_400)))
    }

    @Test func anotherUnlockRestartsTheClock() {
        let t0 = ContinuousClock.now
        var policy = Self.policy(.h1)
        policy.recordUnlock(at: t0, source: .cli)
        policy.recordUnlock(at: t0.advanced(by: .seconds(3_000)), source: .window)
        #expect(policy.unlockedUntil(now: t0) == t0.advanced(by: .seconds(6_600)))
        #expect(policy.decide(.summary, now: t0.advanced(by: .seconds(6_599))) == .allow)
        #expect(policy.decide(.summary, now: t0.advanced(by: .seconds(6_600))) == .locked)
    }

    @Test(arguments: [CLIUnlockDuration.m5, .h24, .off])
    func statusUnlockLockNeverNeedUnlock(_ duration: CLIUnlockDuration) {
        let t0 = ContinuousClock.now
        let policy = Self.policy(duration)
        for op in [CLIOp.status, .unlock, .lock] {
            #expect(policy.decide(op, now: t0) == .allow, "\(op)")
        }
        #expect(policy.decide(.summary, now: t0) == (duration == .off ? .allow : .locked))
    }

    @Test(arguments: [CLIUnlockDuration.m5, .h24, .d7, .d14, .off])
    func settingsSetAlwaysNeedsElevation(_ duration: CLIUnlockDuration) {
        let t0 = ContinuousClock.now
        var policy = Self.policy(duration)
        #expect(policy.decide(.settingsSet, now: t0) == .needsElevation)
        policy.recordUnlock(at: t0, source: .cli)
        #expect(policy.decide(.settingsSet, now: t0) == .needsElevation)
        #expect(policy.decide(.settingsSet, now: t0) == .needsElevation)
        // The elevated op leaves the unlock as it was: a timed window is still open, and Off still reads freely.
        #expect(policy.decide(.summary, now: t0) == .allow)
    }

    @Test(arguments: [CLIUnlockDuration.h24, .d14])
    func lockNowEndsUnlock(_ duration: CLIUnlockDuration) {
        let t0 = ContinuousClock.now
        var policy = Self.policy(duration)
        policy.recordUnlock(at: t0, source: .cli)
        policy.lockNow()
        #expect(policy.unlockedUntil(now: t0) == nil)
        #expect(policy.decide(.summary, now: t0) == .locked)
        #expect(policy.decide(.lock, now: t0) == .allow)
    }

    @Test func turningAccessOffEndsUnlock() {
        let t0 = ContinuousClock.now
        var policy = Self.policy()
        policy.recordUnlock(at: t0, source: .cli)
        policy.update(settings: CLISettingsModel(access: .off), now: t0)
        #expect(policy.decide(.summary, now: t0) == .accessOff)
        #expect(policy.unlockedUntil(now: t0) == nil)
        policy.update(settings: Self.readOnly, now: t0)
        #expect(policy.decide(.summary, now: t0) == .locked)
        #expect(policy.unlockedUntil(now: t0) == nil)
    }

    @Test(arguments: sources)
    func unlockWhileOffIsIgnored(_ source: CLIUnlockSource) {
        let t0 = ContinuousClock.now
        var policy = CLIAccessPolicy(settings: CLISettingsModel())
        policy.recordUnlock(at: t0, source: source)
        policy.update(settings: Self.readOnly, now: t0)
        #expect(policy.decide(.summary, now: t0) == .locked)
        #expect(policy.unlockedUntil(now: t0) == nil)
    }

    @Test func shorteningDurationEndsAnExpiredWindow() {
        let t0 = ContinuousClock.now
        let t2h = t0.advanced(by: .seconds(7_200))
        var policy = Self.policy(.h24)
        policy.recordUnlock(at: t0, source: .cli)
        #expect(policy.decide(.summary, now: t2h) == .allow)
        policy.update(settings: Self.read(.h1), now: t2h)
        #expect(policy.decide(.summary, now: t2h) == .locked)
        #expect(policy.unlockedUntil(now: t2h) == nil)
    }

    @Test func shorteningToExactlyTheTimeUsedLocks() {
        let t0 = ContinuousClock.now
        let t1h = t0.advanced(by: .seconds(3_600))
        var policy = Self.policy(.h24)
        policy.recordUnlock(at: t0, source: .cli)
        policy.update(settings: Self.read(.h1), now: t1h)
        #expect(policy.decide(.summary, now: t1h) == .locked)
        // The unlock ended, rather than merely being past its end: an earlier instant doesn't see it.
        #expect(policy.unlockedUntil(now: t0) == nil)
    }

    @Test func shorteningDurationKeepsTheStart() {
        let t0 = ContinuousClock.now
        let t2h = t0.advanced(by: .seconds(7_200))
        var policy = Self.policy(.h24)
        policy.recordUnlock(at: t0, source: .cli)
        policy.update(settings: Self.read(.h8), now: t2h)
        #expect(policy.unlockedUntil(now: t2h) == t0.advanced(by: .seconds(28_800)))
        #expect(policy.decide(.summary, now: t0.advanced(by: .seconds(28_799))) == .allow)
        #expect(policy.decide(.summary, now: t0.advanced(by: .seconds(28_800))) == .locked)
    }

    @Test func lengtheningNeverReopensAnEndedUnlock() {
        let t0 = ContinuousClock.now
        let t1h = t0.advanced(by: .seconds(3_600))
        var policy = Self.policy(.m5)
        policy.recordUnlock(at: t0, source: .cli)
        policy.update(settings: Self.read(.d7), now: t1h)
        #expect(policy.decide(.summary, now: t1h) == .locked)
        #expect(policy.unlockedUntil(now: t1h) == nil)

        // Shortening below the time used, then lengthening again, doesn't bring it back either.
        var again = Self.policy(.h24)
        again.recordUnlock(at: t0, source: .cli)
        again.update(settings: Self.read(.h1), now: t0.advanced(by: .seconds(7_200)))
        again.update(settings: Self.read(.h24), now: t0.advanced(by: .seconds(9_000)))
        #expect(again.decide(.summary, now: t0.advanced(by: .seconds(9_000))) == .locked)
        #expect(again.unlockedUntil(now: t0.advanced(by: .seconds(9_000))) == nil)
    }

    @Test func lengtheningDoesntExtendAnOpenUnlock() {
        let t0 = ContinuousClock.now
        var policy = Self.policy(.h24)
        policy.recordUnlock(at: t0, source: .cli)
        policy.update(settings: Self.read(.d7), now: t0.advanced(by: .seconds(3_600)))
        #expect(policy.unlockedUntil(now: t0.advanced(by: .seconds(3_600))) == t0.advanced(by: .seconds(86_400)))
        #expect(policy.decide(.summary, now: t0.advanced(by: .seconds(86_340))) == .allow)
        #expect(policy.decide(.summary, now: t0.advanced(by: .seconds(86_399))) == .allow)
        #expect(policy.decide(.summary, now: t0.advanced(by: .seconds(86_400))) == .locked)

        // The longer duration applies from the next Touch ID.
        let t2h = t0.advanced(by: .seconds(7_200))
        policy.recordUnlock(at: t2h, source: .cli)
        #expect(policy.unlockedUntil(now: t2h) == t2h.advanced(by: .seconds(604_800)))
    }

    @Test func otherSettingChangesKeepTheUnlock() {
        let t0 = ContinuousClock.now
        var policy = Self.policy(.h1)
        policy.recordUnlock(at: t0, source: .cli)
        policy.update(settings: CLISettingsModel(access: .read, unlockFor: .h1, lockAfter: .h1, saveQuestions: true),
                      now: t0)
        #expect(policy.settings.saveQuestions)
        #expect(policy.unlockedUntil(now: t0) == t0.advanced(by: .seconds(3_600)))
        #expect(policy.decide(.summary, now: t0) == .allow)
    }

    @Test func isUnlockedFollowsTheTimedWindow() {
        let t0 = ContinuousClock.now
        var policy = Self.policy(.m5)
        #expect(!policy.isUnlocked(now: t0))
        policy.recordUnlock(at: t0, source: .window)
        #expect(policy.isUnlocked(now: t0.advanced(by: .seconds(299))))
        #expect(!policy.isUnlocked(now: t0.advanced(by: .seconds(300))))
        policy.lockNow()
        #expect(!policy.isUnlocked(now: t0))

        policy.recordUnlock(at: t0, source: .cli)
        policy.update(settings: CLISettingsModel(access: .off, unlockFor: .m5), now: t0)
        #expect(!policy.isUnlocked(now: t0))
    }

    // MARK: Generation: taking an unlock away

    /// Locking moves the generation on, so an answer let through before can be refused when it's ready. Unlocking
    /// and deciding don't.
    @Test func lockingMovesTheGeneration() {
        let t0 = ContinuousClock.now
        var policy = Self.policy(.h24)
        let g0 = policy.generation
        policy.recordUnlock(at: t0, source: .cli)
        #expect(policy.decide(.summary, now: t0) == .allow)
        #expect(policy.generation == g0)
        policy.lockNow()
        #expect(policy.generation != g0)
        // Locking again still moves it: an answer let through just before holds no unlock at all.
        let g1 = policy.generation
        policy.lockNow()
        #expect(policy.generation != g1)
    }

    @Test func turningAccessOffMovesTheGeneration() {
        let t0 = ContinuousClock.now
        var policy = Self.policy(.h24)
        policy.recordUnlock(at: t0, source: .window)
        let g0 = policy.generation
        policy.update(settings: CLISettingsModel(access: .off), now: t0)
        #expect(policy.generation != g0)
        // Turning it on again takes nothing away.
        let g1 = policy.generation
        policy.update(settings: Self.readOnly, now: t0)
        #expect(policy.generation == g1)

        // Off moves it even while locked: an answer can be in flight with no unlock left.
        var locked = Self.policy(.h24)
        let l0 = locked.generation
        locked.update(settings: CLISettingsModel(access: .off), now: t0)
        #expect(locked.generation != l0)
    }

    @Test func aChangeThatEndsTheUnlockMovesTheGeneration() {
        let t0 = ContinuousClock.now
        // Shortened below the time already used.
        var shorter = Self.policy(.h24)
        shorter.recordUnlock(at: t0, source: .window)
        let s0 = shorter.generation
        shorter.update(settings: Self.read(.m5), now: t0.advanced(by: .seconds(600)))
        #expect(!shorter.isUnlocked(now: t0.advanced(by: .seconds(600))))
        #expect(shorter.generation != s0)
        // Off back to a length locks, which takes the open state away.
        var off = Self.policy(.off)
        let o0 = off.generation
        off.update(settings: Self.read(.h24), now: t0)
        #expect(off.generation != o0)
    }

    @Test func changesThatKeepTheUnlockKeepTheGeneration() {
        let t0 = ContinuousClock.now
        var policy = Self.policy(.h24)
        policy.recordUnlock(at: t0, source: .window)
        let g0 = policy.generation
        policy.update(settings: CLISettingsModel(access: .read, unlockFor: .h24, lockAfter: .m30, saveQuestions: true),
                      now: t0)
        policy.update(settings: Self.read(.h8), now: t0.advanced(by: .seconds(60)))    // shorter, still open
        policy.update(settings: Self.read(.d7), now: t0.advanced(by: .seconds(120)))   // longer, never extended
        #expect(policy.isUnlocked(now: t0.advanced(by: .seconds(120))))
        #expect(policy.generation == g0)
        // Running out isn't taking away: what was let through while it was open may finish.
        #expect(!policy.isUnlocked(now: t0.advanced(by: .seconds(28_800))))
        #expect(policy.decide(.summary, now: t0.advanced(by: .seconds(28_800))) == .locked)
        #expect(policy.generation == g0)
        // A locked CLI has nothing to take away.
        var locked = Self.policy(.h24)
        let l0 = locked.generation
        locked.update(settings: Self.read(.h8), now: t0)
        locked.update(settings: Self.read(.h1), now: t0)
        #expect(locked.generation == l0)
    }

    // MARK: Touch ID Off

    @Test func offAllowsReadsWithNoTouchID() {
        let policy = CLIAccessPolicy(settings: CLISettingsModel(access: .read, unlockFor: .off))
        let now = ContinuousClock.now
        #expect(policy.decide(.summary, now: now) == .allow)
        #expect(policy.decide(.ask, now: now) == .allow)
        #expect(policy.decide(.settingsSet, now: now) == .needsElevation)
        #expect(policy.isUnlocked(now: now))
        #expect(policy.unlockedUntil(now: now) == nil)
    }

    @Test func offWithAccessOffRefuses() {
        let policy = CLIAccessPolicy(settings: CLISettingsModel(access: .off, unlockFor: .off))
        let now = ContinuousClock.now
        #expect(policy.decide(.summary, now: now) == .accessOff)
        #expect(!policy.isUnlocked(now: now))
    }

    @Test func unlockRecordedUnderOffDoesNothing() {
        var policy = Self.policy(.off)
        let now = ContinuousClock.now
        for source in Self.sources { policy.recordUnlock(at: now, source: source) }
        #expect(policy.unlockedUntil(now: now) == nil)
        #expect(policy.isUnlocked(now: now))
        // And no window is invented for the way back to a length.
        policy.update(settings: Self.read(.h24), now: now)
        #expect(policy.decide(.summary, now: now) == .locked)
    }

    @Test func lockUnderOffStopsInFlightOnly() {
        var policy = Self.policy(.off)
        let now = ContinuousClock.now
        let g0 = policy.generation
        policy.lockNow()
        #expect(policy.generation != g0)
        #expect(policy.decide(.summary, now: now) == .allow)
    }

    @Test func offToTimedLocks() {
        var policy = Self.policy(.off)
        let now = ContinuousClock.now
        let g0 = policy.generation
        policy.update(settings: Self.read(.h24), now: now)
        #expect(policy.decide(.summary, now: now) == .locked)
        #expect(policy.generation != g0)
    }

    @Test func timedToOffOpens() {
        var policy = Self.policy(.h24)
        let now = ContinuousClock.now
        #expect(policy.decide(.summary, now: now) == .locked)
        let g0 = policy.generation
        policy.update(settings: Self.read(.off), now: now)
        #expect(policy.decide(.summary, now: now) == .allow)
        #expect(policy.generation == g0)
    }

    /// A window opened before Off must not come back when the length returns.
    @Test func switchingToOffClearsAnOpenWindow() {
        var policy = Self.policy(.h24)
        let now = ContinuousClock.now
        policy.recordUnlock(at: now, source: .cli)
        #expect(policy.decide(.summary, now: now) == .allow)
        let g0 = policy.generation
        policy.update(settings: Self.read(.off), now: now)
        #expect(policy.decide(.summary, now: now) == .allow)
        #expect(policy.generation == g0)
        policy.update(settings: Self.read(.h24), now: now)
        #expect(policy.decide(.summary, now: now) == .locked)
        #expect(policy.unlockedUntil(now: now) == nil)
    }
}
