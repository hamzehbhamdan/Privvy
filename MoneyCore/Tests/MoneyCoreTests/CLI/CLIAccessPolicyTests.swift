// The CLI's gate: access off refuses everything, the unlock window and "every command", elevation, and what ends an unlock.
import Foundation
import Testing
@testable import MoneyCore

@Suite("CLI access policy")
struct CLIAccessPolicyTests {
    static let readOnly = CLISettingsModel(access: .read)
    /// The ops a locked CLI refuses: everything but status, unlock, lock and the elevated settingsSet.
    static let dataOps = CLIOp.allCases.filter { $0.needsUnlock && !$0.isElevated }

    static func policy(_ unlockFor: CLIUnlockDuration = .default) -> CLIAccessPolicy {
        CLIAccessPolicy(settings: CLISettingsModel(access: .read, unlockFor: unlockFor))
    }

    @Test func offRefusesEverything() {
        let t0 = ContinuousClock.now
        var policy = CLIAccessPolicy(settings: CLISettingsModel())
        #expect(policy.settings.access == .off)
        for op in CLIOp.allCases {
            #expect(policy.decide(op, now: t0) == .accessOff, "\(op)")
        }
        policy.recordUnlock(at: t0)
        for op in CLIOp.allCases {
            #expect(policy.decide(op, now: t0) == .accessOff, "\(op)")
        }
        #expect(policy.unlockedUntil(now: t0) == nil)
    }

    @Test func lockedUntilFirstUnlock() {
        let t0 = ContinuousClock.now
        var policy = Self.policy()
        #expect(!Self.dataOps.isEmpty)
        for op in Self.dataOps {
            #expect(policy.decide(op, now: t0) == .locked, "\(op)")
        }
        #expect(policy.unlockedUntil(now: t0) == nil)
        policy.recordUnlock(at: t0)
        for op in Self.dataOps {
            #expect(policy.decide(op, now: t0) == .allow, "\(op)")
        }
    }

    @Test func unlockLasts24HoursByDefault() {
        let t0 = ContinuousClock.now
        var policy = CLIAccessPolicy(settings: Self.readOnly)
        #expect(policy.settings.unlockFor == .h24)
        policy.recordUnlock(at: t0)
        #expect(policy.unlockedUntil(now: t0) == t0.advanced(by: .seconds(86_400)))
        #expect(policy.decide(.summary, now: t0.advanced(by: .seconds(86_399))) == .allow)
        #expect(policy.unlockedUntil(now: t0.advanced(by: .seconds(86_399))) == t0.advanced(by: .seconds(86_400)))
        #expect(policy.decide(.summary, now: t0.advanced(by: .seconds(86_400))) == .locked)
        #expect(policy.unlockedUntil(now: t0.advanced(by: .seconds(86_400))) == nil)
    }

    @Test(arguments: [CLIUnlockDuration.m5, .h1, .h8, .h24, .d7])
    func everyTimedUnlockEndsOnTime(_ duration: CLIUnlockDuration) throws {
        let t0 = ContinuousClock.now
        let seconds = try #require(duration.seconds)
        var policy = Self.policy(duration)
        policy.recordUnlock(at: t0)
        #expect(policy.unlockedUntil(now: t0) == t0.advanced(by: .seconds(seconds)))
        #expect(policy.decide(.accounts, now: t0.advanced(by: .seconds(seconds - 1))) == .allow)
        // A timed window isn't used up by commands: the same instant still allows.
        #expect(policy.decide(.accounts, now: t0.advanced(by: .seconds(seconds - 1))) == .allow)
        #expect(policy.decide(.accounts, now: t0.advanced(by: .seconds(seconds))) == .locked)
        #expect(policy.unlockedUntil(now: t0.advanced(by: .seconds(seconds))) == nil)
    }

    @Test func anotherUnlockRestartsTheClock() {
        let t0 = ContinuousClock.now
        var policy = Self.policy(.h1)
        policy.recordUnlock(at: t0)
        policy.recordUnlock(at: t0.advanced(by: .seconds(3_000)))
        #expect(policy.unlockedUntil(now: t0) == t0.advanced(by: .seconds(6_600)))
        #expect(policy.decide(.summary, now: t0.advanced(by: .seconds(6_599))) == .allow)
        #expect(policy.decide(.summary, now: t0.advanced(by: .seconds(6_600))) == .locked)
    }

    @Test func eachAllowsExactlyOneCommand() {
        let t0 = ContinuousClock.now
        var policy = Self.policy(.each)
        #expect(policy.decide(.summary, now: t0) == .locked)
        policy.recordUnlock(at: t0)
        // There's no "until" under "every command".
        #expect(policy.unlockedUntil(now: t0) == nil)
        #expect(policy.decide(.transactions, now: t0) == .allow)
        #expect(policy.decide(.transactions, now: t0) == .locked)
        #expect(policy.decide(.ask, now: t0) == .locked)

        // Two unlocks before a command still let only one command through.
        policy.recordUnlock(at: t0)
        policy.recordUnlock(at: t0)
        #expect(policy.decide(.accounts, now: t0) == .allow)
        #expect(policy.decide(.accounts, now: t0) == .locked)
    }

    @Test func eachIsOnlyUsedByACommandThatNeedsTheUnlock() {
        let t0 = ContinuousClock.now
        var policy = Self.policy(.each)
        policy.recordUnlock(at: t0)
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
        policy.recordUnlock(at: t0)
        #expect(policy.decide(.settingsSet, now: t0) == .needsElevation)
        #expect(policy.decide(.settingsSet, now: t0) == .needsElevation)
        // The elevated op didn't use up "every command"'s one grant, and a timed window is still open.
        #expect(policy.decide(.summary, now: t0) == .allow)
    }

    @Test(arguments: [CLIUnlockDuration.each, .h24])
    func lockNowEndsUnlock(_ duration: CLIUnlockDuration) {
        let t0 = ContinuousClock.now
        var policy = Self.policy(duration)
        policy.recordUnlock(at: t0)
        policy.lockNow()
        #expect(policy.unlockedUntil(now: t0) == nil)
        #expect(policy.decide(.summary, now: t0) == .locked)
        #expect(policy.decide(.lock, now: t0) == .allow)
    }

    @Test func turningAccessOffEndsUnlock() {
        let t0 = ContinuousClock.now
        var policy = Self.policy()
        policy.recordUnlock(at: t0)
        policy.update(settings: CLISettingsModel(access: .off))
        #expect(policy.decide(.summary, now: t0) == .accessOff)
        #expect(policy.unlockedUntil(now: t0) == nil)
        policy.update(settings: Self.readOnly)
        #expect(policy.decide(.summary, now: t0) == .locked)
        #expect(policy.unlockedUntil(now: t0) == nil)
    }

    @Test func turningAccessOffEndsEachsGrant() {
        let t0 = ContinuousClock.now
        var policy = Self.policy(.each)
        policy.recordUnlock(at: t0)
        policy.update(settings: CLISettingsModel(access: .off, unlockFor: .each))
        policy.update(settings: CLISettingsModel(access: .read, unlockFor: .each))
        #expect(policy.decide(.summary, now: t0) == .locked)
    }

    @Test func unlockWhileOffIsIgnored() {
        let t0 = ContinuousClock.now
        var policy = CLIAccessPolicy(settings: CLISettingsModel())
        policy.recordUnlock(at: t0)
        policy.update(settings: Self.readOnly)
        #expect(policy.decide(.summary, now: t0) == .locked)
        #expect(policy.unlockedUntil(now: t0) == nil)
    }

    @Test func shorteningDurationEndsAnExpiredWindow() {
        let t0 = ContinuousClock.now
        let t2h = t0.advanced(by: .seconds(7_200))
        var policy = Self.policy(.h24)
        policy.recordUnlock(at: t0)
        #expect(policy.decide(.summary, now: t2h) == .allow)
        policy.update(settings: CLISettingsModel(access: .read, unlockFor: .h1))
        #expect(policy.decide(.summary, now: t2h) == .locked)
        #expect(policy.unlockedUntil(now: t2h) == nil)
    }

    @Test func shorteningDurationKeepsTheStart() {
        let t0 = ContinuousClock.now
        var policy = Self.policy(.h24)
        policy.recordUnlock(at: t0)
        policy.update(settings: CLISettingsModel(access: .read, unlockFor: .h8))
        let t2h = t0.advanced(by: .seconds(7_200))
        #expect(policy.unlockedUntil(now: t2h) == t0.advanced(by: .seconds(28_800)))
        #expect(policy.decide(.summary, now: t0.advanced(by: .seconds(28_799))) == .allow)
        #expect(policy.decide(.summary, now: t0.advanced(by: .seconds(28_800))) == .locked)
    }

    @Test func lengtheningDurationKeepsTheStart() {
        let t0 = ContinuousClock.now
        var policy = Self.policy(.h24)
        policy.recordUnlock(at: t0)
        policy.update(settings: CLISettingsModel(access: .read, unlockFor: .d7))
        let t2h = t0.advanced(by: .seconds(7_200))
        #expect(policy.unlockedUntil(now: t2h) == t0.advanced(by: .seconds(604_800)))
        #expect(policy.decide(.summary, now: t0.advanced(by: .seconds(86_400))) == .allow)
        #expect(policy.decide(.summary, now: t0.advanced(by: .seconds(604_799))) == .allow)
        #expect(policy.decide(.summary, now: t0.advanced(by: .seconds(604_800))) == .locked)
    }

    @Test func switchingToEachEndsATimedUnlock() {
        let t0 = ContinuousClock.now
        var policy = Self.policy(.h24)
        policy.recordUnlock(at: t0)
        policy.update(settings: CLISettingsModel(access: .read, unlockFor: .each))
        #expect(policy.decide(.summary, now: t0) == .locked)
    }

    @Test func switchingFromEachEndsItsGrant() {
        let t0 = ContinuousClock.now
        var policy = Self.policy(.each)
        policy.recordUnlock(at: t0)
        policy.update(settings: CLISettingsModel(access: .read, unlockFor: .h24))
        #expect(policy.decide(.summary, now: t0) == .locked)
        #expect(policy.unlockedUntil(now: t0) == nil)
    }

    @Test func otherSettingChangesKeepTheUnlock() {
        let t0 = ContinuousClock.now
        var policy = Self.policy(.h1)
        policy.recordUnlock(at: t0)
        policy.update(settings: CLISettingsModel(access: .read, unlockFor: .h1, lockAfter: .h1, saveQuestions: true))
        #expect(policy.settings.saveQuestions)
        #expect(policy.unlockedUntil(now: t0) == t0.advanced(by: .seconds(3_600)))
        #expect(policy.decide(.summary, now: t0) == .allow)

        var each = Self.policy(.each)
        each.recordUnlock(at: t0)
        each.update(settings: CLISettingsModel(access: .read, unlockFor: .each, lockAfter: .m1))
        #expect(each.decide(.summary, now: t0) == .allow)
    }
}
