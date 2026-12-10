import Foundation
import Testing
@testable import MoneyCore

/// How long the first sync's undo copy has been kept (final review m2): by the time that really went by, so setting the
/// clock forward doesn't end the 7 days early and setting it back doesn't keep the copy past them. Within one boot
/// the time the system counts since it started (sleep included) decides; across a restart the clock's own gap counts,
/// never less than nothing.
extension DeviceSyncUndoTests {
    static let day: TimeInterval = 86_400

    @Test func aClockSetForwardDoesntEndTheUndoEarly() {
        var clock = DeviceSyncUndoClock(since: t0, now: t0, uptime: 1_000, boot: "boot-a")
        // A minute later by the system's count, the clock was set 8 days ahead.
        clock.advance(now: t0.addingTimeInterval(8 * Self.day), uptime: 1_060, boot: "boot-a")
        #expect(!clock.isExpired)
        #expect(abs(clock.age - 60) < 0.001)
    }

    @Test func aClockSetBackDoesntKeepTheUndoPastSevenDays() {
        var clock = DeviceSyncUndoClock(since: t0, now: t0, uptime: 1_000, boot: "boot-a")
        // 7 days and a second went by, and the clock was set 30 days back.
        clock.advance(now: t0.addingTimeInterval(-30 * Self.day), uptime: 1_000 + 7 * Self.day + 1, boot: "boot-a")
        #expect(clock.isExpired)
    }

    @Test func aRestartCountsTheClocksGapButNeverLessThanNothing() {
        var clock = DeviceSyncUndoClock(since: t0, now: t0, uptime: 5_000, boot: "boot-a")
        clock.advance(now: t0.addingTimeInterval(Self.day), uptime: 5_000 + Self.day, boot: "boot-a")
        // Restarted: the system's count starts over, so the clock's gap counts.
        clock.advance(now: t0.addingTimeInterval(3 * Self.day), uptime: 100, boot: "boot-b")
        #expect(abs(clock.age - 3 * Self.day) < 0.001)
        // Restarted with the clock set back: nothing is taken off.
        clock.advance(now: t0.addingTimeInterval(-10 * Self.day), uptime: 50, boot: "boot-c")
        #expect(abs(clock.age - 3 * Self.day) < 0.001)
        #expect(!clock.isExpired)
        clock.advance(now: t0.addingTimeInterval(-10 * Self.day), uptime: 50 + 4 * Self.day + 1, boot: "boot-c")
        #expect(clock.isExpired)
        // The same boot name with a count that went down is a restart too.
        var same = DeviceSyncUndoClock(since: t0, now: t0, uptime: 9_000, boot: "")
        same.advance(now: t0.addingTimeInterval(2 * Self.day), uptime: 10, boot: "")
        #expect(abs(same.age - 2 * Self.day) < 0.001)
    }

    /// The clock kept is for one first sync: another one (a later first sync, or none kept yet) starts from the time
    /// the clock gives since it, never less than nothing. It survives being saved.
    @Test func theClockFollowsItsFirstSyncAndSurvivesASave() throws {
        let fresh = DeviceSyncUndoClock.current(nil, since: t0, now: t0.addingTimeInterval(2 * Self.day), uptime: 10,
                                                boot: "boot-a")
        #expect(abs(fresh.age - 2 * Self.day) < 0.001)
        let later = t0.addingTimeInterval(9 * Self.day)
        let other = DeviceSyncUndoClock.current(fresh, since: later, now: later.addingTimeInterval(-5), uptime: 20,
                                                boot: "boot-a")
        #expect(other.since == later && other.age == 0)
        let kept = DeviceSyncUndoClock.current(fresh, since: t0, now: t0, uptime: 70, boot: "boot-a")
        #expect(abs(kept.age - (2 * Self.day + 60)) < 0.001)

        let data = try JSONEncoder().encode(kept)
        #expect(try JSONDecoder().decode(DeviceSyncUndoClock.self, from: data) == kept)
        #expect(DeviceSyncUndoClock.systemUptime() > 0)
    }
}
