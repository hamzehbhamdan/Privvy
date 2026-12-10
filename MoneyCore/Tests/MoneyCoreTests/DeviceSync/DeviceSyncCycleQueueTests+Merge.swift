import Foundation
import Testing
@testable import MoneyCore

/// A merge that keeps failing (final review m3): the store write throws (a full disk), or edits keep landing so the
/// merge is put off. It's asked for again on a backoff of its own, and after the second failure in a row the person is
/// told, in words.
extension DeviceSyncCycleQueueTests {
    @Test func aFailedMergeIsAskedForAgainWithBackoff() async {
        let rig = Rig()
        rig.finishAtOnce = true

        // Each failure asks for a merge again after the backoff's wait: 30 s, 2 min, then 10 min.
        for (attempt, wait) in [(1, 30.0), (2, 120.0), (3, 600.0)] {
            #expect(rig.queue.mergeFailed() == attempt)
            #expect(await Self.until { rig.waits.open == [wait] }, "attempt \(attempt): \(rig.waits.open)")
            rig.waits.elapse()
            #expect(await Self.until { rig.cycles.count == attempt && rig.cycles[attempt - 1].finished })
            #expect(rig.cycles[attempt - 1].work == DeviceSyncWork(merge: true))
        }

        // An exchange going through (or the app opening) starts the exchange backoff over, not the merge's: the merge
        // still fails, and the person still needs to hear so.
        #expect(rig.queue.mergeFailed() == 4)
        rig.queue.resetRetries()
        #expect(rig.queue.mergeFailures == 4)
        #expect(await Self.until { rig.waits.open == [600] })

        // The demo, or turning sync off, drops the retry waiting; the count stays.
        rig.queue.cancelRetry()
        #expect(await Self.until { rig.waits.open.isEmpty })
        #expect(rig.queue.mergeFailures == 4)

        // A merge that went through starts over.
        rig.queue.mergeWentThrough()
        #expect(rig.queue.mergeFailures == 0)
        #expect(rig.queue.mergeFailed() == 1)
        #expect(await Self.until { rig.waits.open == [30] })
        rig.queue.mergeWentThrough()
        #expect(await Self.until { rig.waits.open.isEmpty })

        // Past the backoff's last step nothing more is asked for: never a hot loop.
        for _ in 1...5 { rig.queue.mergeFailed(); rig.waits.elapse() }
        #expect(rig.queue.mergeFailed() == 6)
        await Self.settle()
        #expect(rig.waits.open.isEmpty)
        await rig.letGo()
    }
}
