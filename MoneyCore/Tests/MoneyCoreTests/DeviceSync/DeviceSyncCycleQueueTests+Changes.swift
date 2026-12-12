import Foundation
import Testing
@testable import MoneyCore

/// The send a change made here asks for: once, after the last of a burst, and after a bank refresh has saved every
/// bank, never in between; and none of its own while the app is away from the front.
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

    /// Leaving the front sends a change still waiting for its quiet at once, or once a refresh under way ends, never
    /// part of one. Away from the front, changes ask for no send of their own: a background refresh's saves, and the
    /// merge in its own cycle, go with that cycle, so no cycle runs past the background task's deadline. Back in
    /// front, changes ask for sends again.
    @Test func awayFromTheFrontChangesWaitForTheNextExchange() async {
        let rig = Rig()
        rig.finishAtOnce = true
        var refreshing = true
        rig.queue.noteChange { refreshing }
        #expect(await Self.until { rig.waits.open == [DeviceSyncCycleQueue.changeQuiet] })
        rig.queue.inFront = false
        await Self.settle()
        #expect(rig.cycles.isEmpty, "left the front mid-refresh, part of the refresh was sent")
        rig.waits.elapse()
        #expect(await Self.until { rig.waits.asked.count == 2 })
        #expect(rig.cycles.isEmpty)
        refreshing = false
        rig.waits.elapse()
        #expect(await Self.until { rig.cycles.count == 1 && rig.cycles[0].finished })
        #expect(rig.cycles[0].work == DeviceSyncWork(send: true))

        rig.queue.inFront = true
        rig.queue.noteChange { false }
        #expect(await Self.until { rig.waits.open == [DeviceSyncCycleQueue.changeQuiet] })
        rig.queue.inFront = false
        #expect(await Self.until { rig.cycles.count == 2 && rig.cycles[1].finished && rig.waits.open.isEmpty })
        #expect(rig.cycles[1].work == DeviceSyncWork(send: true))

        rig.finishAtOnce = false
        rig.queue.noteChange { false }
        rig.onStart = { _ in rig.queue.noteChange { false } }
        rig.spawn("background") { await rig.queue.requestInBackground(deadline: Date().addingTimeInterval(100)) }
        #expect(await Self.until { rig.cycles.count == 3 })
        rig.onStart = nil
        rig.queue.noteChange { false }
        rig.finish(3)
        #expect(await Self.until { rig.returned == ["background"] })
        await Self.settle()
        #expect(rig.cycles.count == 3)
        #expect(rig.cycles[2].work == DeviceSyncWork(backgroundExchange: true))
        #expect(!rig.waits.open.contains(DeviceSyncCycleQueue.changeQuiet), "a change away from the front asked for a send")

        rig.queue.inFront = true
        rig.finishAtOnce = true
        rig.queue.noteChange { false }
        #expect(await Self.until { rig.waits.open.contains(DeviceSyncCycleQueue.changeQuiet) })
        rig.waits.elapse { $0 == DeviceSyncCycleQueue.changeQuiet }
        #expect(await Self.until { rig.cycles.count == 4 && rig.cycles[3].finished })
        #expect(rig.cycles[3].work == DeviceSyncWork(send: true))
        await rig.letGo()
    }

    /// The app is opened while a background refresh's cycle runs: changes made then ask for sends at once, and still
    /// do once that cycle is done. Nothing holds them while the app is in front.
    @Test func openedDuringABackgroundRefreshChangesAreSent() async {
        let rig = Rig()
        rig.queue.inFront = false
        rig.spawn("background") { await rig.queue.requestInBackground(deadline: Date().addingTimeInterval(100)) }
        #expect(await Self.until { rig.cycles.count == 1 })
        rig.queue.inFront = true
        rig.queue.noteChange { false }
        #expect(await Self.until { rig.waits.open.contains(DeviceSyncCycleQueue.changeQuiet) })
        rig.finish(1)
        #expect(await Self.until { rig.returned == ["background"] })
        rig.finishAtOnce = true
        rig.waits.elapse { $0 == DeviceSyncCycleQueue.changeQuiet }
        #expect(await Self.until { rig.cycles.count == 2 && rig.cycles[1].finished })
        #expect(rig.cycles[1].work == DeviceSyncWork(send: true))

        rig.queue.noteChange { false }
        #expect(await Self.until { rig.waits.open.contains(DeviceSyncCycleQueue.changeQuiet) })
        rig.waits.elapse { $0 == DeviceSyncCycleQueue.changeQuiet }
        #expect(await Self.until { rig.cycles.count == 3 && rig.cycles[2].finished })
        #expect(rig.cycles[2].work == DeviceSyncWork(send: true))
        await rig.letGo()
    }
}
