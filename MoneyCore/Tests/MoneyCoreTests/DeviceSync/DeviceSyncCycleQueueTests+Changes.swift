import Foundation
import Testing
@testable import MoneyCore

/// The send a change made here asks for: once, after the last of a burst, and after a bank refresh has saved every
/// bank, never in between; and none from a background refresh until the app comes to the front.
extension DeviceSyncCycleQueueTests {
    @Test func aBurstOfChangesIsSentOnceAfterTheLast() async {
        let rig = Rig()
        rig.finishAtOnce = true
        for _ in 0..<3 {
            rig.queue.noteChange { false }
            #expect(await Self.until { rig.waits.open == [DeviceSyncCycleQueue.changeQuiet] })
        }
        #expect(rig.waits.asked.count == 3)
        rig.waits.elapse()
        #expect(await Self.until { rig.cycles.count == 1 && rig.cycles[0].finished })
        #expect(rig.cycles[0].work == DeviceSyncWork(send: true))
        await Self.settle()
        #expect(rig.cycles.count == 1)

        // The demo, or sync turning off, drops a send waiting.
        rig.queue.noteChange { false }
        #expect(await Self.until { rig.waits.open == [DeviceSyncCycleQueue.changeQuiet] })
        rig.queue.cancelRetry()
        #expect(await Self.until { rig.waits.open.isEmpty })
        await Self.settle()
        #expect(rig.cycles.count == 1)
        await rig.letGo()
    }

    /// A refresh saves bank by bank, with network calls between: a quiet between two banks sends nothing, and the
    /// refresh is sent once it has saved them all.
    @Test func aBankRefreshIsSentOnceItEnds() async {
        let rig = Rig()
        rig.finishAtOnce = true
        var refreshing = true
        rig.queue.noteChange { refreshing }
        for quiet in 1...3 {
            #expect(await Self.until { rig.waits.open == [DeviceSyncCycleQueue.changeQuiet] }, "quiet \(quiet)")
            rig.waits.elapse()
            #expect(await Self.until { rig.waits.asked.count == quiet + 1 })
        }
        #expect(rig.cycles.isEmpty)
        refreshing = false
        #expect(await Self.until { rig.waits.open == [DeviceSyncCycleQueue.changeQuiet] })
        rig.waits.elapse()
        #expect(await Self.until { rig.cycles.count == 1 && rig.cycles[0].finished })
        #expect(rig.cycles[0].work == DeviceSyncWork(send: true))
        await Self.settle()
        #expect(rig.cycles.count == 1)
        await rig.letGo()
    }

    /// A background refresh sends in its own cycle. The send its saves asked for is dropped, and what's saved after
    /// (the merge in that cycle) asks for none, so no cycle runs past the background task's deadline. Once the app
    /// comes to the front, changes ask for sends again.
    @Test func aBackgroundRefreshAsksForNoSendUntilTheAppComesToTheFront() async {
        let rig = Rig()
        rig.queue.noteChange { false }
        #expect(await Self.until { rig.waits.open == [DeviceSyncCycleQueue.changeQuiet] })
        rig.queue.holdChanges()
        #expect(await Self.until { rig.waits.open.isEmpty })

        rig.onStart = { _ in rig.queue.noteChange { false } }
        rig.spawn("background") { await rig.queue.requestInBackground(deadline: Date().addingTimeInterval(100)) }
        #expect(await Self.until { rig.cycles.count == 1 })
        rig.onStart = nil
        rig.queue.noteChange { false }
        rig.finish(1)
        #expect(await Self.until { rig.returned == ["background"] })
        await Self.settle()
        #expect(rig.cycles.count == 1)
        #expect(rig.cycles[0].work == DeviceSyncWork(backgroundExchange: true))
        #expect(!rig.waits.open.contains(DeviceSyncCycleQueue.changeQuiet), "a held change asked for a send")

        rig.queue.cameToFront()
        rig.finishAtOnce = true
        rig.queue.noteChange { false }
        #expect(await Self.until { rig.waits.open.contains(DeviceSyncCycleQueue.changeQuiet) })
        rig.waits.elapse { $0 == DeviceSyncCycleQueue.changeQuiet }
        #expect(await Self.until { rig.cycles.count == 2 && rig.cycles[1].finished })
        #expect(rig.cycles[1].work == DeviceSyncWork(send: true))
        await rig.letGo()
    }
}
