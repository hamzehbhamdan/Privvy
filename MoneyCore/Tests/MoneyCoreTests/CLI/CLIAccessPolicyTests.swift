// The CLI's gate: access off refuses everything, the unlock window and "every command", elevation, and what ends an unlock.
import Foundation
import Testing
@testable import MoneyCore

@Suite("CLI access policy")
struct CLIAccessPolicyTests {
    static let readOnly = CLISettingsModel(access: .read)
    /// The ops a locked CLI refuses: everything but status, unlock, lock and the elevated settingsSet.
    static let dataOps = CLIOp.allCases.filter { $0.needsUnlock && !$0.isElevated }
    static let timed: [CLIUnlockDuration] = [.m5, .h1, .h8, .h24, .d7]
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
    @Test(arguments: [CLIUnlockDuration.each, .m5, .h24])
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
        #expect(readWrite.decide(.summary, now: t0.advanced(by: .seconds(604_800))) == .locked)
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

    @Test func eachAllowsExactlyOneCommand() {
        let t0 = ContinuousClock.now
        var policy = Self.policy(.each)
        #expect(policy.decide(.summary, now: t0) == .locked)
        policy.recordUnlock(at: t0, source: .cli)
        // There's no "until" under "every command".
        #expect(policy.unlockedUntil(now: t0) == nil)
        #expect(policy.decide(.transactions, now: t0) == .allow)
        #expect(policy.decide(.transactions, now: t0) == .locked)
        #expect(policy.decide(.ask, now: t0) == .locked)

        // Two unlocks before a command still let only one command through.
        policy.recordUnlock(at: t0, source: .cli)
        policy.recordUnlock(at: t0, source: .cli)
        #expect(policy.decide(.accounts, now: t0) == .allow)
        #expect(policy.decide(.accounts, now: t0) == .locked)
    }

    @Test func eachGrantExpiresAfter60Seconds() {
        let t0 = ContinuousClock.now
        var policy = Self.policy(.each)
        policy.recordUnlock(at: t0, source: .cli)
        #expect(policy.decide(.summary, now: t0.advanced(by: .seconds(59))) == .allow)

        // Nothing uses this grant before it expires.
        policy.recordUnlock(at: t0, source: .cli)
        #expect(policy.decide(.summary, now: t0.advanced(by: .seconds(60))) == .locked)
        // The stale grant was dropped, not just refused: an earlier instant doesn't revive it.
        #expect(policy.decide(.summary, now: t0.advanced(by: .seconds(59))) == .locked)

        // A non-gated op neither uses nor expires it.
        policy.recordUnlock(at: t0, source: .cli)
        #expect(policy.decide(.status, now: t0.advanced(by: .seconds(120))) == .allow)
        #expect(policy.decide(.summary, now: t0.advanced(by: .seconds(30))) == .allow)
    }

    @Test func windowUnlockNeverGrantsUnderEach() {
        let t0 = ContinuousClock.now
        var policy = Self.policy(.each)
        policy.recordUnlock(at: t0, source: .window)
        #expect(policy.decide(.summary, now: t0) == .locked)
        #expect(policy.unlockedUntil(now: t0) == nil)

        // Nor does it add a second command to a CLI grant, or keep that grant alive longer.
        policy.recordUnlock(at: t0, source: .cli)
        policy.recordUnlock(at: t0.advanced(by: .seconds(50)), source: .window)
        #expect(policy.decide(.summary, now: t0.advanced(by: .seconds(60))) == .locked)
        policy.recordUnlock(at: t0, source: .cli)
        policy.recordUnlock(at: t0, source: .window)
        #expect(policy.decide(.summary, now: t0) == .allow)
        #expect(policy.decide(.summary, now: t0) == .locked)
    }

    @Test func eachIsOnlyUsedByACommandThatNeedsTheUnlock() {
        let t0 = ContinuousClock.now
        var policy = Self.policy(.each)
        policy.recordUnlock(at: t0, source: .cli)
        #expect(policy.decide(.status, now: t0) == .allow)
        #expect(policy.decide(.unlock, now: t0) == .allow)
        #expect(policy.decide(.lock, now: t0) == .allow)
        #expect(policy.decide(.settingsSet, now: t0) == .needsElevation)
        #expect(policy.decide(.settingsGet, now: t0) == .allow)
        #expect(policy.decide(.settingsGet, now: t0) == .locked)
    }

    @Test(arguments: [CLIUnlockDuration.each, .m5, .h24])
    func statusUnlockLockNeverNeedUnlock(_ duration: CLIUnlockDuration) {
        let t0 = ContinuousClock.now
        var policy = Self.policy(duration)
        for op in [CLIOp.status, .unlock, .lock] {
            #expect(policy.decide(op, now: t0) == .allow, "\(op)")
        }
        #expect(policy.decide(.summary, now: t0) == .locked)
    }

    @Test(arguments: [CLIUnlockDuration.each, .m5, .h24, .d7])
    func settingsSetAlwaysNeedsElevation(_ duration: CLIUnlockDuration) {
        let t0 = ContinuousClock.now
        var policy = Self.policy(duration)
        #expect(policy.decide(.settingsSet, now: t0) == .needsElevation)
        policy.recordUnlock(at: t0, source: .cli)
        #expect(policy.decide(.settingsSet, now: t0) == .needsElevation)
        #expect(policy.decide(.settingsSet, now: t0) == .needsElevation)
        // The elevated op didn't use up "every command"'s one grant, and a timed window is still open.
        #expect(policy.decide(.summary, now: t0) == .allow)
    }

    @Test(arguments: [CLIUnlockDuration.each, .h24])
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

    @Test func turningAccessOffEndsEachsGrant() {
        let t0 = ContinuousClock.now
        var policy = Self.policy(.each)
        policy.recordUnlock(at: t0, source: .cli)
        policy.update(settings: CLISettingsModel(access: .off, unlockFor: .each), now: t0)
        policy.update(settings: Self.read(.each), now: t0)
        #expect(policy.decide(.summary, now: t0) == .locked)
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

    @Test func switchingToEachEndsATimedUnlock() {
        let t0 = ContinuousClock.now
        var policy = Self.policy(.h24)
        policy.recordUnlock(at: t0, source: .cli)
        policy.update(settings: Self.read(.each), now: t0)
        #expect(policy.decide(.summary, now: t0) == .locked)
    }

    @Test func switchingFromEachEndsItsGrant() {
        let t0 = ContinuousClock.now
        var policy = Self.policy(.each)
        policy.recordUnlock(at: t0, source: .cli)
        policy.update(settings: Self.read(.h24), now: t0)
        #expect(policy.decide(.summary, now: t0) == .locked)
        #expect(policy.unlockedUntil(now: t0) == nil)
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

        var each = Self.policy(.each)
        each.recordUnlock(at: t0, source: .cli)
        each.update(settings: CLISettingsModel(access: .read, unlockFor: .each, lockAfter: .m1), now: t0)
        #expect(each.decide(.summary, now: t0) == .allow)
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

    @Test func isUnlockedSeesAWaitingGrantWithoutUsingIt() {
        let t0 = ContinuousClock.now
        var policy = Self.policy(.each)
        policy.recordUnlock(at: t0, source: .window)
        #expect(!policy.isUnlocked(now: t0))

        policy.recordUnlock(at: t0, source: .cli)
        #expect(policy.isUnlocked(now: t0.advanced(by: .seconds(59))))
        #expect(!policy.isUnlocked(now: t0.advanced(by: .seconds(60))))
        // Asking didn't use it up.
        #expect(policy.isUnlocked(now: t0))
        #expect(policy.decide(.summary, now: t0) == .allow)
        #expect(!policy.isUnlocked(now: t0))

        policy.recordUnlock(at: t0, source: .cli)
        policy.lockNow()
        #expect(!policy.isUnlocked(now: t0))
    }

    // MARK: When a grant ends

    /// The owner wakes when a waiting "every command" grant expires; the policy says when, so nothing guesses.
    @Test func grantSaysWhenItExpires() {
        let t0 = ContinuousClock.now
        var policy = Self.policy(.each)
        #expect(policy.grantExpires(now: t0) == nil)
        policy.recordUnlock(at: t0, source: .window)
        #expect(policy.grantExpires(now: t0) == nil, "a window unlock makes no grant")
        policy.recordUnlock(at: t0, source: .cli)
        #expect(policy.grantExpires(now: t0) == t0.advanced(by: CLIAccessPolicy.grantLifetime))
        #expect(policy.grantExpires(now: t0.advanced(by: .seconds(59))) == t0.advanced(by: .seconds(60)))
        #expect(policy.grantExpires(now: t0.advanced(by: .seconds(60))) == nil, "expired")
        #expect(policy.decide(.summary, now: t0) == .allow)
        #expect(policy.grantExpires(now: t0) == nil, "used")

        var timed = Self.policy(.h1)
        timed.recordUnlock(at: t0, source: .cli)
        #expect(timed.grantExpires(now: t0) == nil, "a timed unlock has an end, not a grant")
        #expect(timed.unlockedUntil(now: t0) == t0.advanced(by: .seconds(3_600)))

        var off = Self.policy(.each)
        off.recordUnlock(at: t0, source: .cli)
        off.update(settings: CLISettingsModel(access: .off, unlockFor: .each), now: t0)
        #expect(off.grantExpires(now: t0) == nil)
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
        // Locking again still moves it: an answer let through under "every command" holds no unlock at all.
        let g1 = policy.generation
        policy.lockNow()
        #expect(policy.generation != g1)

        var each = Self.policy(.each)
        each.recordUnlock(at: t0, source: .cli)
        let e0 = each.generation
        #expect(each.decide(.summary, now: t0) == .allow)
        #expect(each.generation == e0, "using the grant takes nothing away")
        each.lockNow()
        #expect(each.generation != e0)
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

        // Off moves it even while locked: under "every command" an answer can be in flight with no unlock left.
        var each = Self.policy(.each)
        let e0 = each.generation
        each.update(settings: CLISettingsModel(access: .off, unlockFor: .each), now: t0)
        #expect(each.generation != e0)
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
        // Switched to "every command".
        var each = Self.policy(.h24)
        each.recordUnlock(at: t0, source: .cli)
        let e0 = each.generation
        each.update(settings: Self.read(.each), now: t0)
        #expect(each.generation != e0)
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
        locked.update(settings: Self.read(.each), now: t0)
        locked.update(settings: Self.read(.h1), now: t0)
        #expect(locked.generation == l0)
    }
}
