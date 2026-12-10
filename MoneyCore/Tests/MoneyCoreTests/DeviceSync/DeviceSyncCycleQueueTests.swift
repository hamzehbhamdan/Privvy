import Foundation
import Synchronization
import Testing
@testable import MoneyCore

/// `DeviceSyncCycleQueue`: the controller's sync cycles, one at a time through the gate, numbered so Sync now waits for
/// its own and a background refresh's deadline stops only its own, with the backoff of failed exchanges.
///
/// Every cycle here is run by hand: it notes its work and waits until the test lets it finish, or until it's cancelled
/// (as a real exchange stops when its cycle is). Every wait the queue sleeps (a deadline, a retry's backoff) ends only
/// when the test says its time is up, so nothing depends on the real clock.
@MainActor
@Suite(.timeLimit(.minutes(1))) struct DeviceSyncCycleQueueTests {
    // MARK: What a cycle is asked to do

    @Test func workFoldsAndKeepsAllButTheBackgroundReachAfterADeadline() {
        var w = DeviceSyncWork()
        #expect(w.isEmpty)
        #expect(!w.anyExchange)
        w.add(DeviceSyncWork(send: true))
        w.add(DeviceSyncWork(exchange: true, userStarted: true))
        w.add(DeviceSyncWork(backgroundExchange: true, merge: true))
        let all = DeviceSyncWork(exchange: true, userStarted: true, backgroundExchange: true, send: true, merge: true)
        #expect(w == all)
        // Folding never clears anything.
        w.add(DeviceSyncWork())
        #expect(w == all)

        // Any one of these is work; "the person asked" on its own isn't.
        #expect(!DeviceSyncWork(exchange: true).isEmpty)
        #expect(!DeviceSyncWork(backgroundExchange: true).isEmpty)
        #expect(!DeviceSyncWork(send: true).isEmpty)
        #expect(!DeviceSyncWork(merge: true).isEmpty)
        #expect(DeviceSyncWork(userStarted: true).isEmpty)
        #expect(DeviceSyncWork(exchange: true).anyExchange)
        #expect(DeviceSyncWork(backgroundExchange: true).anyExchange)
        #expect(!DeviceSyncWork(userStarted: true, send: true, merge: true).anyExchange)

        // After the deadline: all but the background's own reach.
        #expect(all.afterDeadline == DeviceSyncWork(exchange: true, userStarted: true, send: true, merge: true))
        #expect(DeviceSyncWork(backgroundExchange: true).afterDeadline.isEmpty)
        #expect(DeviceSyncWork(userStarted: true, backgroundExchange: true).afterDeadline.isEmpty)
    }

    // MARK: One cycle at a time

    @Test func requestsWhileACycleRunsFoldIntoOneFollowUp() async {
        let rig = Rig()
        rig.queue.request { $0.send = true }
        #expect(await Self.until { rig.cycles.count == 1 })
        #expect(rig.queue.runningCycle == 1)
        #expect(rig.gate.isBusy)

        rig.queue.request { $0.merge = true }
        rig.queue.request { $0.exchange = true }
        rig.queue.request { $0.merge = true }
        #expect(rig.queue.pending == DeviceSyncWork(exchange: true, merge: true))
        await Self.settle()
        #expect(rig.cycles.count == 1)

        rig.finish(1)
        #expect(await Self.until { rig.cycles.count == 2 })
        #expect(rig.cycles[0].work == DeviceSyncWork(send: true))
        #expect(rig.cycles[1].work == DeviceSyncWork(exchange: true, merge: true))
        #expect(rig.queue.runningCycle == 2)
        #expect(rig.queue.pending.isEmpty)

        rig.finish(2)
        #expect(await Self.until { !rig.queue.isLooping })
        #expect(rig.queue.cyclesTaken == 2)
        #expect(rig.queue.cyclesDone == 2)
        #expect(rig.mostAtOnce == 1)
        #expect(!rig.gate.isBusy)
        await rig.letGo()
    }

    /// A cycle takes its work, then waits for the gate while something else holds it (a phone's admission, a change of
    /// mode): it doesn't run meanwhile, and what's asked for after it took its work waits for the next cycle.
    @Test func aCycleTakesItsWorkThenWaitsForTheGate() async {
        let rig = Rig()
        #expect(await rig.gate.enter())
        rig.queue.request { $0.send = true }
        #expect(await Self.until { rig.gate.waitingCount == 1 })
        #expect(rig.queue.cyclesTaken == 1)
        #expect(rig.queue.runningCycle == nil)
        #expect(rig.queue.pending.isEmpty)

        rig.queue.request { $0.merge = true }
        await Self.settle()
        #expect(rig.cycles.isEmpty)

        rig.gate.leave()
        #expect(await Self.until { rig.cycles.count == 1 })
        #expect(rig.cycles[0].work == DeviceSyncWork(send: true))
        rig.finish(1)
        #expect(await Self.until { rig.cycles.count == 2 })
        #expect(rig.cycles[1].work == DeviceSyncWork(merge: true))
        rig.finish(2)
        #expect(await Self.until { !rig.queue.isLooping })
        #expect(rig.queue.cyclesDone == 2)
        await rig.letGo()
    }

    /// While sync can't run (a demo, sync off, a locked iPhone, damaged records) no cycle takes anything: what was asked
    /// for waits and goes with the next request once it can run. A loop that finds it can't run between cycles stops.
    @Test func nothingRunsWhileSyncCantRunAndTheWorkWaits() async {
        let rig = Rig()
        rig.canRun = false
        rig.queue.request { $0.send = true }
        #expect(await Self.until { !rig.queue.isLooping })
        #expect(rig.cycles.isEmpty)
        #expect(rig.queue.cyclesTaken == 0)
        #expect(rig.queue.pending == DeviceSyncWork(send: true))

        rig.canRun = true
        rig.queue.request { $0.merge = true }
        #expect(await Self.until { rig.cycles.count == 1 })
        #expect(rig.cycles[0].work == DeviceSyncWork(send: true, merge: true))

        // It stops being able to run while cycle 1 runs: the follow-up waits.
        rig.queue.request { $0.exchange = true }
        rig.canRun = false
        rig.finish(1)
        #expect(await Self.until { !rig.queue.isLooping })
        #expect(rig.cycles.count == 1)
        #expect(rig.queue.cyclesDone == 1)
        #expect(rig.queue.pending == DeviceSyncWork(exchange: true))
        await rig.letGo()
    }

    // MARK: Sync now waits for its own cycle

    @Test func syncNowWaitsForItsOwnCycleNotTheOneRunning() async {
        let rig = Rig()
        rig.queue.request { $0.send = true }
        #expect(await Self.until { rig.cycles.count == 1 })
        rig.spawn("sync now") { await rig.queue.requestAndWait { $0.exchange = true; $0.userStarted = true } }
        #expect(await Self.until { rig.queue.pending.exchange })

        rig.finish(1)
        #expect(await Self.until { rig.cycles.count == 2 })
        #expect(rig.cycles[1].work == DeviceSyncWork(exchange: true, userStarted: true))
        await Self.settle()
        #expect(rig.returned.isEmpty, "Sync now returned when the cycle before its own finished")

        rig.finish(2)
        #expect(await Self.until { rig.returned == ["sync now"] })
        #expect(rig.cycles[1].finished)
        await rig.letGo()
    }

    @Test func syncNowFromIdleWaitsForTheCycleItStarts() async {
        let rig = Rig()
        rig.spawn("sync now") { await rig.queue.requestAndWait { $0.exchange = true; $0.userStarted = true } }
        #expect(await Self.until { rig.cycles.count == 1 })
        await Self.settle()
        #expect(rig.returned.isEmpty)
        rig.finish(1)
        #expect(await Self.until { rig.returned == ["sync now"] })
        #expect(rig.queue.cyclesDone == 1)
        await rig.letGo()
    }

    /// Sync can't run: Sync now returns at once, without a cycle. Its request stays asked for, so it goes with the next
    /// cycle once sync can run (as before the move into MoneyCore).
    @Test func syncNowReturnsAtOnceWhenSyncCantRun() async {
        let rig = Rig()
        rig.canRun = false
        await rig.queue.requestAndWait { $0.exchange = true; $0.userStarted = true }
        #expect(rig.cycles.isEmpty)
        #expect(rig.queue.pending == DeviceSyncWork(exchange: true, userStarted: true))
        #expect(await Self.until { !rig.queue.isLooping })
        await rig.letGo()
    }

    /// The caller of Sync now is cancelled: it stops waiting at once, and its cycle still runs to the end.
    @Test func aCancelledSyncNowStopsWaitingAndItsCycleStillRuns() async {
        let rig = Rig()
        let syncNow = rig.spawn("sync now") { await rig.queue.requestAndWait { $0.exchange = true } }
        #expect(await Self.until { rig.cycles.count == 1 })
        syncNow.cancel()
        #expect(await Self.until { rig.returned == ["sync now"] })
        #expect(!rig.cycles[0].finished)
        #expect(!rig.cycles[0].sawCancel)
        rig.finish(1)
        #expect(await Self.until { !rig.queue.isLooping })
        #expect(rig.queue.cyclesDone == 1)
        await rig.letGo()
    }

    // MARK: A background refresh's deadline

    /// The queue's stop is a second before the background task's deadline, and its exchange gets a second less than
    /// that, at most 8 s; with less than 3 s to the stop there's no cycle at all.
    @Test func aBackgroundCycleKeepsAMarginBeforeTheDeadline() async {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        func timeout(_ left: TimeInterval) -> TimeInterval? {
            DeviceSyncCycleQueue.backgroundExchangeTimeout(deadline: now.addingTimeInterval(left), now: now)
        }
        #expect(timeout(30) == 8)
        #expect(timeout(10) == 8)
        #expect(timeout(9) == 7)
        #expect(timeout(5) == 3)
        #expect(timeout(4) == 2)
        #expect(timeout(3.99) == nil)
        #expect(timeout(0) == nil)
        #expect(timeout(-5) == nil)

        // The wait the queue sleeps ends a second before the deadline.
        let rig = Rig()
        rig.spawn("background") { await rig.queue.requestInBackground(deadline: Date().addingTimeInterval(100)) }
        #expect(await Self.until { rig.waits.open.count == 1 })
        let wait = rig.waits.open.first ?? 0
        #expect(wait > 97 && wait <= 99, "waited \(wait) s for a deadline 100 s away")
        await rig.letGo()
    }

    @Test func theDeadlineStopsTheRunningBackgroundCycle() async {
        let rig = Rig()
        rig.spawn("background") { await rig.queue.requestInBackground(deadline: Date().addingTimeInterval(100)) }
        #expect(await Self.until { rig.cycles.count == 1 })
        #expect(rig.cycles[0].work == DeviceSyncWork(backgroundExchange: true))
        await Self.settle()
        #expect(rig.returned.isEmpty)

        await rig.deadlinePasses()
        #expect(await Self.until { rig.returned == ["background"] })
        #expect(await Self.until { rig.cycles[0].finished })
        #expect(rig.cycles[0].sawCancel)
        // Nothing to ask for again: it only reached for the background.
        #expect(await Self.until { !rig.queue.isLooping })
        #expect(rig.cycles.count == 1)
        #expect(rig.queue.cyclesDone == 1)
        #expect(rig.queue.pending.isEmpty)
        await rig.letGo()
    }

    /// The background task expired (its caller was cancelled): the cycle stops at once, without waiting for the
    /// deadline.
    @Test func anExpiredBackgroundTaskStopsItsCycleAtOnce() async {
        let rig = Rig()
        let background = rig.spawn("background") {
            await rig.queue.requestInBackground(deadline: Date().addingTimeInterval(100))
        }
        #expect(await Self.until { rig.cycles.count == 1 })
        background.cancel()
        #expect(await Self.until { rig.returned == ["background"] })
        #expect(await Self.until { rig.cycles[0].finished })
        #expect(rig.cycles[0].sawCancel)
        #expect(rig.waits.open.count == 1, "the deadline didn't have to come")
        await rig.letGo()
    }

    /// The background cycle finished in time: nothing is stopped, and the deadline coming later changes nothing.
    @Test func aBackgroundCycleThatFinishesInTimeIsLeftAlone() async {
        let rig = Rig()
        rig.spawn("background") { await rig.queue.requestInBackground(deadline: Date().addingTimeInterval(100)) }
        #expect(await Self.until { rig.cycles.count == 1 })
        rig.finish(1)
        #expect(await Self.until { rig.returned == ["background"] })
        #expect(!rig.cycles[0].sawCancel)
        #expect(await Self.until { !rig.queue.isLooping })

        // Another cycle runs when the old deadline's wait ends: it's left alone too.
        rig.queue.request { $0.send = true }
        #expect(await Self.until { rig.cycles.count == 2 })
        await rig.deadlinePasses()
        await Self.settle()
        rig.finish(2)
        #expect(await Self.until { rig.cycles[1].finished })
        #expect(!rig.cycles[1].sawCancel)
        #expect(await Self.until { !rig.queue.isLooping })
        #expect(rig.cycles.count == 2)
        await rig.letGo()
    }

    /// The deadline reaches a background cycle that took its work and waits for the gate (something else holds it): it
    /// never starts, and nothing is asked for again.
    @Test func theDeadlineCutsACycleWaitingAtTheGate() async {
        let rig = Rig()
        #expect(await rig.gate.enter())
        rig.spawn("background") { await rig.queue.requestInBackground(deadline: Date().addingTimeInterval(100)) }
        #expect(await Self.until { rig.gate.waitingCount == 1 })
        #expect(rig.queue.cyclesTaken == 1)
        #expect(rig.queue.runningCycle == nil)

        await rig.deadlinePasses()
        #expect(await Self.until { rig.returned == ["background"] })
        rig.gate.leave()
        #expect(await Self.until { !rig.queue.isLooping })
        #expect(rig.cycles.isEmpty, "the cut cycle started")
        #expect(rig.queue.cyclesDone == 1)
        #expect(rig.queue.pending.isEmpty)
        #expect(!rig.gate.isBusy)

        // The next cycle isn't mistaken for the one that was cut.
        rig.queue.request { $0.send = true }
        #expect(await Self.until { rig.cycles.count == 1 })
        #expect(rig.cycles[0].work == DeviceSyncWork(send: true))
        rig.finish(1)
        #expect(await Self.until { rig.cycles[0].finished })
        #expect(!rig.cycles[0].sawCancel)
        await rig.letGo()
    }

    /// The background task expires just as the gate is handed to its cycle (found by the random schedules below). The
    /// stop lands a main-actor turn after the expiry (as in the controller's own loop before the move into MoneyCore),
    /// so either comes first: the cycle is kept from starting, or it starts (its body maybe already cancelled) and is
    /// stopped by the time the background caller returns. Either way nothing is left running for the background.
    /// Here cycles run until they're let go, so one left running uncancelled would never finish.
    @Test func aDeadlineAsTheGateOpensStopsTheCycleEitherWay() async {
        for round in 1...20 {
            let rig = Rig()
            #expect(await rig.gate.enter())
            let background = rig.spawn("background") {
                await rig.queue.requestInBackground(deadline: Date().addingTimeInterval(100))
            }
            #expect(await Self.until { rig.gate.waitingCount == 1 })
            background.cancel()
            rig.gate.leave()
            #expect(await Self.until { rig.returned == ["background"] && !rig.queue.isLooping }, "round \(round)")
            #expect(rig.cycles.count <= 1, "round \(round)")
            if let cycle = rig.cycles.first {
                #expect(cycle.finished && cycle.sawCancel, "round \(round): the background cycle wasn't stopped")
            }
            #expect(rig.queue.cyclesDone == 1, "round \(round)")
            await rig.letGo()
        }
    }

    /// The same, with foreground work taken in that cycle (a local change and Sync now asked for while the cycle before
    /// it ran): the cut cycle never starts, its foreground work runs in the next cycle, and Sync now waits for that one.
    @Test func aCycleCutAtTheGateStillRunsTheForegroundWorkItTook() async {
        let rig = Rig()
        rig.queue.request { $0.merge = true }
        #expect(await Self.until { rig.cycles.count == 1 })
        // Something else gets in line for the gate behind cycle 1.
        let other = Task { @MainActor in await rig.gate.enter() }
        #expect(await Self.until { rig.gate.waitingCount == 1 })
        rig.queue.request { $0.send = true }
        rig.spawn("sync now") { await rig.queue.requestAndWait { $0.exchange = true; $0.userStarted = true } }
        rig.spawn("background") { await rig.queue.requestInBackground(deadline: Date().addingTimeInterval(100)) }
        #expect(await Self.until { rig.queue.pending.backgroundExchange && rig.queue.pending.exchange })

        rig.finish(1)
        #expect(await other.value)
        // Cycle 2 took everything and waits for the gate behind the other holder.
        #expect(await Self.until { rig.queue.cyclesTaken == 2 && rig.gate.waitingCount == 1 })
        await rig.deadlinePasses()
        #expect(await Self.until { rig.returned == ["background"] })
        rig.gate.leave()

        #expect(await Self.until { rig.cycles.count == 2 })
        #expect(rig.cycles[1].work == DeviceSyncWork(exchange: true, userStarted: true, send: true))
        #expect(rig.queue.cyclesTaken == 3)
        await Self.settle()
        #expect(rig.returned == ["background"], "Sync now returned with the cycle that was cut")
        rig.finish(2)
        #expect(await Self.until { rig.returned == ["background", "sync now"] })
        #expect(await Self.until { !rig.queue.isLooping })
        #expect(rig.queue.cyclesDone == 3)
        await rig.letGo()
    }

    /// The deadline comes before any cycle took the background request (an earlier cycle still runs): the request is
    /// withdrawn, and what else was asked for still runs.
    @Test func theDeadlineWithdrawsABackgroundRequestNoCycleTookYet() async {
        let rig = Rig()
        rig.queue.request { $0.send = true }
        #expect(await Self.until { rig.cycles.count == 1 })
        rig.spawn("background") { await rig.queue.requestInBackground(deadline: Date().addingTimeInterval(100)) }
        rig.queue.request { $0.merge = true }
        #expect(await Self.until { rig.queue.pending.backgroundExchange })

        await rig.deadlinePasses()
        #expect(await Self.until { rig.returned == ["background"] })
        #expect(rig.queue.pending == DeviceSyncWork(merge: true))
        rig.finish(1)
        #expect(await Self.until { rig.cycles.count == 2 })
        #expect(rig.cycles[1].work == DeviceSyncWork(merge: true))
        rig.finish(2)
        #expect(await Self.until { !rig.queue.isLooping })
        #expect(rig.cycles.count == 2)

        // With nothing else asked for, no cycle runs at all.
        let lone = Rig()
        lone.queue.request { $0.send = true }
        #expect(await Self.until { lone.cycles.count == 1 })
        lone.spawn("background") { await lone.queue.requestInBackground(deadline: Date().addingTimeInterval(100)) }
        #expect(await Self.until { lone.queue.pending.backgroundExchange })
        await lone.deadlinePasses()
        #expect(await Self.until { lone.returned == ["background"] })
        #expect(lone.queue.pending.isEmpty)
        lone.finish(1)
        #expect(await Self.until { !lone.queue.isLooping })
        #expect(lone.cycles.count == 1)
        await rig.letGo()
        await lone.letGo()
    }

    /// Sync now asked for while a background cycle runs: the deadline stops the background cycle, and Sync now's cycle
    /// still runs after it, to the end.
    @Test func foregroundWorkAskedForDuringABackgroundCycleStillRuns() async {
        let rig = Rig()
        rig.spawn("background") { await rig.queue.requestInBackground(deadline: Date().addingTimeInterval(100)) }
        #expect(await Self.until { rig.cycles.count == 1 })
        rig.spawn("sync now") { await rig.queue.requestAndWait { $0.exchange = true; $0.userStarted = true } }
        rig.queue.request { $0.send = true }
        #expect(await Self.until { rig.queue.pending.exchange })

        await rig.deadlinePasses()
        #expect(await Self.until { rig.returned == ["background"] })
        #expect(await Self.until { rig.cycles.count == 2 })
        #expect(rig.cycles[0].sawCancel)
        #expect(rig.cycles[1].work == DeviceSyncWork(exchange: true, userStarted: true, send: true))
        await Self.settle()
        #expect(!rig.cycles[1].sawCancel)
        #expect(rig.returned == ["background"])

        rig.finish(2)
        #expect(await Self.until { rig.returned == ["background", "sync now"] })
        #expect(rig.cycles[1].finished)
        #expect(!rig.cycles[1].sawCancel)
        await rig.letGo()
    }

    /// Foreground work that went into the background cycle itself (asked for while the cycle before it ran): the
    /// deadline stops that cycle, the foreground work is asked for again and runs in the next one, and Sync now waits
    /// for that one, not the one that was stopped.
    @Test func foregroundWorkTakenWithAStoppedBackgroundCycleRunsAgain() async {
        let rig = Rig()
        rig.queue.request { $0.merge = true }
        #expect(await Self.until { rig.cycles.count == 1 })
        rig.spawn("background") { await rig.queue.requestInBackground(deadline: Date().addingTimeInterval(100)) }
        rig.spawn("sync now") { await rig.queue.requestAndWait { $0.exchange = true; $0.userStarted = true } }
        rig.queue.request { $0.send = true }
        #expect(await Self.until { rig.queue.pending.backgroundExchange && rig.queue.pending.exchange })

        rig.finish(1)
        #expect(await Self.until { rig.cycles.count == 2 })
        let both = DeviceSyncWork(exchange: true, userStarted: true, backgroundExchange: true, send: true)
        #expect(rig.cycles[1].work == both)

        await rig.deadlinePasses()
        #expect(await Self.until { rig.returned == ["background"] })
        #expect(await Self.until { rig.cycles.count == 3 })
        #expect(rig.cycles[1].sawCancel)
        #expect(rig.cycles[2].work == both.afterDeadline)
        await Self.settle()
        #expect(rig.returned == ["background"], "Sync now returned with the cycle the deadline stopped")

        rig.finish(3)
        #expect(await Self.until { rig.returned == ["background", "sync now"] })
        #expect(await Self.until { !rig.queue.isLooping })
        #expect(rig.queue.cyclesDone == 3)
        await rig.letGo()
    }

    // MARK: Retries

    /// A failed exchange is asked for again after 30 s, 2 min, then 10 min three times; after that nothing more until
    /// something else asks (never a hot loop).
    @Test func aFailedExchangeIsAskedForAgainWithBackoff() async {
        let rig = Rig()
        rig.finishAtOnce = true
        rig.exchangesFail = true
        rig.queue.request { $0.exchange = true }
        for (attempt, wait) in [(1, 30.0), (2, 120.0), (3, 600.0), (4, 600.0), (5, 600.0)] {
            #expect(await Self.until { rig.cycles.count == attempt && rig.cycles[attempt - 1].finished })
            #expect(rig.cycles[attempt - 1].failure == .counted(attempt: attempt, retryAfter: wait))
            #expect(await Self.until { rig.waits.open == [wait] }, "attempt \(attempt): \(rig.waits.open)")
            rig.waits.elapse()
        }
        #expect(await Self.until { rig.cycles.count == 6 && rig.cycles[5].finished })
        #expect(rig.cycles[5].failure == .counted(attempt: 6, retryAfter: nil))
        #expect(await Self.until { !rig.queue.isLooping })
        await Self.settle()
        #expect(rig.waits.open.isEmpty)
        #expect(rig.cycles.count == 6)
        #expect(rig.cycles.allSatisfy { $0.work == DeviceSyncWork(exchange: true) })
        #expect(rig.waits.asked == [30, 120, 600, 600, 600])
        await rig.letGo()
    }

    /// An exchange the background deadline cut short (its cycle was cancelled) isn't a failure: nothing is counted and
    /// no retry waits. The next real failure is the first.
    @Test func aCancelledExchangeDoesNotCountForBackoff() async {
        let rig = Rig()
        rig.exchangesFail = true
        rig.spawn("background") { await rig.queue.requestInBackground(deadline: Date().addingTimeInterval(100)) }
        #expect(await Self.until { rig.cycles.count == 1 })
        await rig.deadlinePasses()
        #expect(await Self.until { rig.cycles[0].finished })
        #expect(rig.cycles[0].sawCancel)
        #expect(rig.cycles[0].failure == .cutShort)
        #expect(rig.queue.failures == 0)
        #expect(await Self.until { !rig.queue.isLooping })
        await Self.settle()
        #expect(rig.waits.open.isEmpty, "a retry waits after an exchange the deadline cut short")
        #expect(rig.waits.asked.count == 1)
        #expect(rig.cycles.count == 1)

        rig.finishAtOnce = true
        rig.queue.request { $0.exchange = true }
        #expect(await Self.until { rig.cycles.count == 2 && rig.cycles[1].finished })
        #expect(rig.cycles[1].failure == .counted(attempt: 1, retryAfter: 30))
        await rig.letGo()
    }

    /// A failure waiting won't fix (the other device runs another version) isn't counted and isn't tried again.
    @Test func aFailureWaitingWontFixIsNotCounted() async {
        let rig = Rig()
        rig.finishAtOnce = true
        rig.exchangesFail = false
        rig.queue.request { $0.exchange = true }
        #expect(await Self.until { rig.cycles.count == 1 && rig.cycles[0].finished })
        #expect(rig.cycles[0].failure == .permanent)
        #expect(rig.queue.failures == 0)
        #expect(await Self.until { !rig.queue.isLooping })
        await Self.settle()
        #expect(rig.waits.asked.isEmpty)
        #expect(rig.cycles.count == 1)
        await rig.letGo()
    }

    /// Starting over (an exchange went through, activation, unlock, Sync now, a pairing, sync off) drops the retry
    /// waiting and the count; dropping only the retry (the demo) keeps the count; a new failure replaces the retry
    /// waiting, so there's never more than one.
    @Test func retriesStartOverOrAreDroppedOrReplaced() async {
        let rig = Rig()
        rig.finishAtOnce = true
        rig.exchangesFail = true
        rig.queue.request { $0.exchange = true }
        #expect(await Self.until { rig.cycles.count == 1 && rig.cycles[0].finished })
        #expect(await Self.until { rig.waits.open == [30] })

        rig.queue.resetRetries()
        #expect(rig.queue.failures == 0)
        #expect(await Self.until { rig.waits.open.isEmpty })
        await Self.settle()
        #expect(rig.cycles.count == 1, "a dropped retry still asked for an exchange")

        rig.queue.request { $0.exchange = true }
        #expect(await Self.until { rig.cycles.count == 2 && rig.cycles[1].finished })
        #expect(rig.cycles[1].failure == .counted(attempt: 1, retryAfter: 30))
        #expect(await Self.until { rig.waits.open == [30] })

        rig.queue.cancelRetry()
        #expect(await Self.until { rig.waits.open.isEmpty })
        #expect(rig.queue.failures == 1)
        await Self.settle()
        #expect(rig.cycles.count == 2)

        rig.queue.request { $0.exchange = true }
        #expect(await Self.until { rig.cycles.count == 3 && rig.cycles[2].finished })
        #expect(rig.cycles[2].failure == .counted(attempt: 2, retryAfter: 120))
        #expect(await Self.until { rig.waits.open == [120] })
        rig.queue.request { $0.exchange = true }
        #expect(await Self.until { rig.cycles.count == 4 && rig.cycles[3].finished })
        #expect(rig.cycles[3].failure == .counted(attempt: 3, retryAfter: 600))
        #expect(await Self.until { rig.waits.open == [600] })
        #expect(rig.waits.asked == [30, 30, 120, 600])

        // A success starts over too.
        rig.queue.resetRetries()
        rig.exchangesFail = nil
        #expect(await Self.until { rig.waits.open.isEmpty })
        await rig.letGo()
    }

    // MARK: Random schedules

    /// Random requests, Sync nows, background refreshes and their deadlines, failed exchanges and their retries, and
    /// other holders of the gate, in a random order. Throughout: one cycle at a time, and none while something else
    /// holds the gate; Sync now returns only after a cycle that took its request ran to the end uncut; once a background
    /// refresh has returned, a cycle carrying its reach begins only already cancelled (its task was started, then
    /// stopped before its body ran); an exchange is cut short exactly when its cycle was cancelled, and only a counted
    /// failure moves the count, by one. Once everything is let go: every caller returned, every cycle taken is done, and
    /// everything asked for (but a background's own reach) ran in a cycle that finished uncut. A failure names the seed,
    /// the step and the last events; `DEVICESYNC_SEED=<seed>` replays one, `DEVICESYNC_SOAK=1` runs 20 times as many.
    @Test(arguments: DeviceSyncSimulationTests.seeds(150, salt: 0xC7C1_E5))
    func randomSchedulesKeepEveryPromise(seed: UInt64) async {
        let run = RandomRun(seed: seed)
        await run.go(steps: 40)
        for problem in run.problems { Issue.record(Comment(rawValue: problem)) }
    }

    // MARK: Helpers

    /// Lets the queue's tasks run until `condition` holds; false if it doesn't within 10 s.
    static func until(_ condition: () -> Bool) async -> Bool {
        let end = ContinuousClock.now + .seconds(10)
        var spins = 0
        while !condition() {
            guard ContinuousClock.now < end else { return false }
            spins += 1
            if spins.isMultiple(of: 50) {
                try? await Task.sleep(for: .milliseconds(1))
            } else {
                await Task.yield()
            }
        }
        return true
    }

    /// Lets every task that can run, run, so a check that something didn't happen means something.
    static func settle() async {
        for _ in 0..<40 { await Task.yield() }
        try? await Task.sleep(for: .milliseconds(5))
        for _ in 0..<40 { await Task.yield() }
    }

    /// A queue whose cycles the test runs by hand.
    @MainActor final class Rig {
        let gate = DeviceSyncSerialGate()
        let waits = Waits()
        var canRun = true
        /// Cycles finish as soon as they start, instead of waiting for `finish(_:)`.
        var finishAtOnce = false
        /// A cycle's exchange fails: in a way that counts (true) or not (false). Nil: exchanges go through.
        var exchangesFail: Bool?
        private(set) var cycles: [Cycle] = []
        private(set) var mostAtOnce = 0
        private(set) var inside = 0
        /// Callers that returned, by name, in order.
        private(set) var returned: [String] = []
        /// Counts every start, finish and return, to order them.
        private(set) var tick = 0
        var onStart: ((Cycle) -> Void)?
        var onFinish: ((Cycle) -> Void)?
        var onReturn: ((String, Int) -> Void)?

        lazy var queue = DeviceSyncCycleQueue(gate: gate, canRun: { [weak self] in self?.canRun ?? false },
                                              cycle: { [weak self] work in await self?.run(work) },
                                              sleep: waits.sleep)

        private func run(_ work: DeviceSyncWork) async {
            tick += 1
            let cycle = Cycle(work: work, startTick: tick)
            cycle.cancelledAtStart = Task.isCancelled
            cycles.append(cycle)
            inside += 1
            mostAtOnce = max(mostAtOnce, inside)
            onStart?(cycle)
            if !finishAtOnce { await cycle.release.wait() }
            cycle.sawCancel = Task.isCancelled
            if work.anyExchange, let counts = exchangesFail {
                cycle.failure = queue.exchangeFailed(counts: counts)
            }
            inside -= 1
            tick += 1
            cycle.finishTick = tick
            onFinish?(cycle)
        }

        /// The background refresh's deadline comes. The queue's timer for it starts on its own task, so this first
        /// waits until the queue is waiting for it.
        func deadlinePasses(sourceLocation: SourceLocation = #_sourceLocation) async {
            let isDeadline: (TimeInterval) -> Bool = { $0 > 90 && $0 <= 100 }
            #expect(await DeviceSyncCycleQueueTests.until { self.waits.open.contains(where: isDeadline) },
                    "no deadline was waited for", sourceLocation: sourceLocation)
            waits.elapse(where: isDeadline)
        }

        /// Lets cycle `n` (1 for the first that started) finish.
        func finish(_ n: Int) {
            cycles[n - 1].release.fire()
        }

        /// Runs `body` as a caller of its own (Sync now, a background refresh), noting when it returns.
        @discardableResult
        func spawn(_ name: String, _ body: @escaping @MainActor () async -> Void) -> Task<Void, Never> {
            Task { @MainActor in
                await body()
                self.tick += 1
                self.returned.append(name)
                self.onReturn?(name, self.tick)
            }
        }

        /// Lets everything go, so no task is left waiting: every cycle finishes, every wait ends, nothing fails.
        func letGo() async {
            exchangesFail = nil
            finishAtOnce = true
            _ = await DeviceSyncCycleQueueTests.until {
                for c in cycles { c.release.fire() }
                waits.elapse()
                return !queue.isLooping && waits.open.isEmpty
            }
        }
    }

    @MainActor final class Cycle {
        let work: DeviceSyncWork
        let startTick: Int
        var finishTick: Int?
        /// It was cancelled before its body began: the deadline stopped it after the queue started its task.
        var cancelledAtStart = false
        /// It was cancelled by the time it finished.
        var sawCancel = false
        var failure: DeviceSyncCycleQueue.ExchangeFailure?
        let release = Signal()
        var finished: Bool { finishTick != nil }

        init(work: DeviceSyncWork, startTick: Int) {
            self.work = work
            self.startTick = startTick
        }
    }

    /// Fired once. A wait on it ends then, or when the task waiting is cancelled.
    @MainActor final class Signal {
        private var fired = false
        private var waiters: [CheckedContinuation<Void, Never>] = []

        func fire() {
            fired = true
            let w = waiters
            waiters = []
            for c in w { c.resume() }
        }

        func wait() async {
            await withTaskCancellationHandler {
                await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
                    if fired { c.resume() } else { waiters.append(c) }
                }
            } onCancel: {
                Task { @MainActor in self.fire() }
            }
        }
    }

    /// The waits the queue sleeps, ended by the test (`elapse`), or early if the task waiting is cancelled.
    final class Waits: Sendable {
        private struct Open {
            let id: Int
            let seconds: TimeInterval
            let resume: CheckedContinuation<Void, Never>
        }

        private struct State {
            var next = 0
            var open: [Open] = []
            var asked: [TimeInterval] = []
            var cancelled: Set<Int> = []
        }

        private let state = Mutex(State())

        var sleep: DeviceSyncCycleQueue.Sleep { { [self] in await self.wait($0) } }
        /// Every wait asked for, in seconds, in order.
        var asked: [TimeInterval] { state.withLock { $0.asked } }
        /// The waits not over yet, in seconds, in the order asked.
        var open: [TimeInterval] { state.withLock { $0.open.map(\.seconds) } }

        /// Ends the waits `which` picks (all by default): their time is up.
        func elapse(where which: (TimeInterval) -> Bool = { _ in true }) {
            let due = state.withLock { s -> [Open] in
                let due = s.open.filter { which($0.seconds) }
                s.open.removeAll { which($0.seconds) }
                return due
            }
            for d in due { d.resume.resume() }
        }

        private func wait(_ seconds: TimeInterval) async {
            let id = state.withLock { s -> Int in
                s.next += 1
                s.asked.append(seconds)
                return s.next
            }
            await withTaskCancellationHandler {
                await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
                    let now = state.withLock { s -> Bool in
                        if s.cancelled.remove(id) != nil { return true }
                        s.open.append(Open(id: id, seconds: seconds, resume: c))
                        return false
                    }
                    if now { c.resume() }
                }
            } onCancel: {
                let open = state.withLock { s -> Open? in
                    if let i = s.open.firstIndex(where: { $0.id == id }) { return s.open.remove(at: i) }
                    s.cancelled.insert(id)
                    return nil
                }
                open?.resume.resume()
            }
        }
    }

    /// One seeded random schedule against a `Rig`, with the promises checked as it goes and once it's let go.
    @MainActor final class RandomRun {
        let seed: UInt64
        let rig = Rig()
        private var rng: SplitMix64
        private var step = 0
        private(set) var problems: [String] = []
        /// Foreground requests (Sync now's included): when, and what.
        private var requests: [(tick: Int, work: DeviceSyncWork)] = []
        /// Sync nows: when each asked, and whether its caller was cancelled.
        private var syncNows: [String: (tick: Int, task: Task<Void, Never>, cancelled: Bool)] = [:]
        private var nextSyncNow = 0
        private var background: Task<Void, Never>?
        private var backgroundRuns = 0
        /// Another holder of the gate: waiting for it, or holding it.
        private var holder: Task<Void, Never>?
        private var holding = false
        private var failuresBefore = 0
        /// What happened, for a failure's message.
        private var trace: [String] = []

        init(seed: UInt64) {
            self.seed = seed
            rng = SplitMix64(seed: seed)
        }

        private func problem(_ text: String) {
            problems.append("seed \(seed), step \(step): \(text)\n  last events: "
                            + trace.suffix(30).joined(separator: "; "))
        }

        private func note(_ event: String) {
            trace.append("\(step): \(event)")
        }

        private static func describe(_ w: DeviceSyncWork) -> String {
            [w.exchange ? "x" : "", w.userStarted ? "u" : "", w.backgroundExchange ? "b" : "", w.send ? "s" : "",
             w.merge ? "m" : ""].joined()
        }

        private var numbers: String { "taken \(rig.queue.cyclesTaken) done \(rig.queue.cyclesDone)" }

        func go(steps: Int) async {
            rig.onStart = { [weak self] cycle in
                guard let self else { return }
                note("start \(rig.cycles.count) [\(Self.describe(cycle.work))] \(numbers)")
                if rig.inside > 1 { problem("\(rig.inside) cycles at once") }
                if holding { problem("a cycle started while something else held the gate") }
                // Once a refresh returned, its reach never runs: a cycle carrying it may still begin, but only
                // already cancelled (its task was started, then stopped before its body ran), as before the move.
                if cycle.work.backgroundExchange && background == nil && !cycle.cancelledAtStart {
                    problem("a cycle started with a background reach, not cancelled, after that refresh returned")
                }
                failuresBefore = rig.queue.failures
            }
            rig.onFinish = { [weak self] cycle in
                guard let self else { return }
                note("finish [\(Self.describe(cycle.work))] cancelled \(cycle.sawCancel) \(numbers)")
                guard let failure = cycle.failure else { return }
                if cycle.sawCancel != (failure == .cutShort) {
                    problem("cancelled \(cycle.sawCancel), but the failure was \(failure)")
                }
                switch failure {
                case .cutShort, .permanent:
                    if rig.queue.failures != failuresBefore {
                        problem("\(failure) changed the count from \(failuresBefore) to \(rig.queue.failures)")
                    }
                case .counted(let attempt, _):
                    if attempt != failuresBefore + 1 || rig.queue.failures != attempt {
                        problem("counted attempt \(attempt) after \(failuresBefore), count now \(rig.queue.failures)")
                    }
                }
            }
            rig.onReturn = { [weak self] name, tick in
                guard let self else { return }
                note("\(name) returned, \(numbers), pending [\(Self.describe(rig.queue.pending))]")
                if name == "background" {
                    background = nil
                    return
                }
                guard let s = syncNows.removeValue(forKey: name), !s.cancelled else { return }
                let carried = rig.cycles.contains { c in
                    c.startTick > s.tick && (c.finishTick ?? .max) < tick && !c.sawCancel && c.work.exchange
                        && c.work.userStarted
                }
                if !carried { problem("\(name) returned before a cycle carrying it finished uncut") }
            }

            for s in 1...steps {
                step = s
                await act()
                await settle()
            }
            step = steps + 1
            await letGo()
            check()
        }

        private func act() async {
            switch Int.random(in: 0..<20, using: &rng) {
            case 0..<4:
                var w = DeviceSyncWork()
                switch Int.random(in: 0..<3, using: &rng) {
                case 0: w.exchange = true
                case 1: w.send = true
                default: w.merge = true
                }
                if Bool.random(using: &rng) { w.merge = true }
                note("request [\(Self.describe(w))]")
                requests.append((rig.tick, w))
                rig.queue.request { $0.add(w) }
            case 4..<6:
                nextSyncNow += 1
                let name = "sync now \(nextSyncNow)"
                let task = rig.spawn(name) { [weak self, rig] in
                    // Noted as it asks: nothing can run between this and the request.
                    self?.asked(name)
                    await rig.queue.requestAndWait { $0.exchange = true; $0.userStarted = true }
                }
                syncNows[name] = (.max, task, false)
                note("spawn \(name)")
            case 6..<8:
                guard background == nil else { return }
                backgroundRuns += 1
                note("spawn background, \(numbers)")
                background = rig.spawn("background") { [rig] in
                    await rig.queue.requestInBackground(deadline: Date().addingTimeInterval(100))
                }
            case 8..<12:
                note("finish the running cycle")
                rig.cycles.last { !$0.finished }?.release.fire()
            case 12..<14:
                note("deadline, open \(rig.waits.open)")
                rig.waits.elapse { $0 > 90 && $0 <= 100 }
            case 14:
                note("retries, open \(rig.waits.open)")
                rig.waits.elapse { $0 <= 90 || $0 > 100 }
            case 15:
                guard holder == nil else { return }
                note("another holder waits for the gate")
                holder = Task { @MainActor [rig] in
                    guard await rig.gate.enter() else { return }
                    self.note("another holder took the gate")
                    self.holding = true
                }
            case 16, 17:
                guard holding else { return }
                note("the other holder leaves the gate")
                holding = false
                holder = nil
                rig.gate.leave()
            case 18:
                let waiting = syncNows.filter { !$0.value.cancelled }.keys.sorted()
                guard let name = waiting.randomElement(using: &rng), let s = syncNows[name] else { return }
                syncNows[name] = (s.tick, s.task, true)
                note("cancel \(name)")
                s.task.cancel()
            default:
                rig.exchangesFail = [nil, true, false].randomElement(using: &rng)!
                note("exchanges fail: \(rig.exchangesFail.map(String.init) ?? "no")")
            }
        }

        private func asked(_ name: String) {
            requests.append((rig.tick, DeviceSyncWork(exchange: true)))
            syncNows[name]?.tick = rig.tick
        }

        private func settle() async {
            for _ in 0..<12 { await Task.yield() }
        }

        private func letGo() async {
            rig.exchangesFail = nil
            rig.finishAtOnce = true
            note("let go")
            let quiet = await DeviceSyncCycleQueueTests.until { [self] in
                if holding {
                    note("the other holder leaves the gate")
                    holding = false
                    holder = nil
                    rig.gate.leave()
                }
                for c in rig.cycles { c.release.fire() }
                rig.waits.elapse()
                return holder == nil && background == nil && syncNows.isEmpty && !rig.queue.isLooping
                    && rig.waits.open.isEmpty && !rig.gate.isBusy
            }
            if !quiet {
                problem("never went quiet: looping \(rig.queue.isLooping), waits \(rig.waits.open), callers "
                        + "\(syncNows.keys.sorted()) background \(background != nil), holder \(holder != nil)")
            }
        }

        private func check() {
            if rig.queue.cyclesDone != rig.queue.cyclesTaken {
                problem("\(rig.queue.cyclesTaken) cycles taken, \(rig.queue.cyclesDone) done")
            }
            if !rig.queue.pending.isEmpty { problem("left asked for: \(rig.queue.pending)") }
            let flags: [(String, KeyPath<DeviceSyncWork, Bool>)] = [("exchange", \.exchange), ("send", \.send),
                                                                     ("merge", \.merge)]
            for (tick, work) in requests {
                for (flag, has) in flags where work[keyPath: has] {
                    let ran = rig.cycles.contains { c in
                        c.startTick > tick && c.finished && !c.sawCancel && c.work[keyPath: has]
                    }
                    if !ran { problem("a \(flag) asked for at tick \(tick) never ran uncut") }
                }
            }
        }
    }
}
