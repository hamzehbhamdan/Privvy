import Foundation

/// What a sync cycle is asked to do. Requests that arrive while a cycle runs fold into one follow-up (`add`).
public struct DeviceSyncWork: Equatable, Sendable {
    /// Reach the other device even if nothing changed here (launch, activation, Sync now).
    public var exchange = false
    /// The person asked for it (Sync now, a new pairing): a failure is put into words for them.
    public var userStarted = false
    /// The same as `exchange`, for a background refresh: its deadline may cut the cycle short.
    public var backgroundExchange = false
    /// Send if this device has something the other one lacks (a local change).
    public var send = false
    /// Merge what arrived.
    public var merge = false

    public init(exchange: Bool = false, userStarted: Bool = false, backgroundExchange: Bool = false, send: Bool = false,
                merge: Bool = false) {
        self.exchange = exchange
        self.userStarted = userStarted
        self.backgroundExchange = backgroundExchange
        self.send = send
        self.merge = merge
    }

    /// Nothing to do. `userStarted` alone isn't work: it only says how to word a failure of the work it came with.
    public var isEmpty: Bool { !anyExchange && !send && !merge }
    public var anyExchange: Bool { exchange || backgroundExchange }

    public mutating func add(_ other: DeviceSyncWork) {
        exchange = exchange || other.exchange
        userStarted = userStarted || other.userStarted
        backgroundExchange = backgroundExchange || other.backgroundExchange
        send = send || other.send
        merge = merge || other.merge
    }

    /// What still has to run after the background deadline cut a cycle short: all but the background's own reach.
    public var afterDeadline: DeviceSyncWork {
        var w = self
        w.backgroundExchange = false
        return w
    }
}

/// Runs sync cycles one at a time, through the gate every other sync step also holds, and keeps their books.
///
/// Work asked for while a cycle runs folds into one follow-up. Cycles are numbered as they take their work, so a caller
/// can wait for the cycle that takes its own request (Sync now), and a background refresh's deadline can stop just its
/// cycle: withdrawn if no cycle took it yet, cancelled if it runs, kept from starting if it waits for the gate. What
/// else a stopped cycle was doing is asked for again, and whoever waited for it waits for the cycle that takes that.
///
/// It also keeps the backoff of failed exchanges with the other device: each is asked for again after
/// `DeviceSyncBackoff`'s wait, and an exchange the deadline cut short isn't a failure. Failed merges of what arrived
/// keep a backoff of their own, on the same steps. And it asks for the send that follows a change made here while the
/// app is in front (`noteChange`, `inFront`).
@MainActor
public final class DeviceSyncCycleQueue {
    /// Waits the given seconds. Tests pass their own, to say when a deadline or a retry's wait is up.
    typealias Sleep = @Sendable (TimeInterval) async -> Void

    public enum ExchangeFailure: Equatable, Sendable {
        /// The background deadline stopped it (its cycle was cancelled): not a failure, nothing to back off from.
        case cutShort
        /// A failure that waiting won't fix (the other device runs another version): not counted, not tried again.
        case permanent
        /// Counted. Asked for again after `retryAfter`; nil past the backoff's last step, when it waits for something
        /// else to ask (the app opening, a change, Sync now).
        case counted(attempt: Int, retryAfter: TimeInterval?)
    }

    /// A background cycle stops this long before the background task's deadline.
    public nonisolated static let deadlineMargin: TimeInterval = 1
    /// Less time than this before the stop and a background cycle isn't started.
    public nonisolated static let shortestBackgroundCycle: TimeInterval = 3
    /// A background Nearby exchange gives up after at most this long.
    public nonisolated static let longestBackgroundExchange: TimeInterval = 8
    /// A change made here is sent this long after the last of a burst.
    public nonisolated static let changeQuiet: TimeInterval = 3

    private let gate: DeviceSyncSerialGate
    private let canRun: @MainActor () -> Bool
    private let cycle: @MainActor (DeviceSyncWork) async -> Void
    private let sleep: Sleep

    /// Asked for and not yet taken by a cycle.
    private(set) var pending = DeviceSyncWork()
    /// Cycles numbered as they take their work, and done (run, cut, or kept from starting).
    private(set) var cyclesTaken = 0
    private(set) var cyclesDone = 0
    /// Failed exchanges in a row, for the backoff.
    private(set) var failures = 0
    /// Failed merges in a row (the store write threw, or edits kept landing), for the merge's own backoff.
    public private(set) var mergeFailures = 0
    private var loop: Task<Void, Never>?
    private var running: (number: Int, task: Task<Void, Never>)?
    private var waiters: [(number: Int, done: Waiter)] = []
    /// A background cycle the deadline reached while it waited for the gate: it doesn't start.
    private var cutBeforeStart: Int?
    private var retry: Task<Void, Never>?
    private var mergeRetry: Task<Void, Never>?
    /// The send a change asked for, waiting for the change's quiet.
    private var changeSend: Task<Void, Never>?
    /// What the last change said about a bank refresh under way (`noteChange`).
    private var refreshing: @MainActor () -> Bool = { false }

    /// The app is in front. Only then does a change ask for a send of its own: in the background (iOS) a cycle could
    /// still be running when iOS suspends the app or a background task's time runs out. What's saved there goes with
    /// the next exchange: a background refresh's own cycle (`requestInBackground`), or the one the app asks for as it
    /// comes back to the front. Leaving the front sends at once a change still waiting for its quiet, unless a bank
    /// refresh is still under way: that one goes once the refresh ends, as in front, never part of a refresh.
    public var inFront = true {
        didSet {
            guard !inFront, let waiting = changeSend, !refreshing() else { return }
            waiting.cancel()
            changeSend = nil
            request { $0.send = true }
        }
    }

    /// - Parameters:
    ///   - gate: held by each cycle while it runs (and by every other sync step that mustn't overlap one).
    ///   - canRun: checked before each cycle takes its work: false leaves the work asked for, for the next request.
    ///   - cycle: one cycle. Cancelled if a background deadline stops it; it should honour that.
    public convenience init(gate: DeviceSyncSerialGate, canRun: @escaping @MainActor () -> Bool,
                            cycle: @escaping @MainActor (DeviceSyncWork) async -> Void) {
        self.init(gate: gate, canRun: canRun, cycle: cycle, sleep: { try? await Task.sleep(for: .seconds($0)) })
    }

    init(gate: DeviceSyncSerialGate, canRun: @escaping @MainActor () -> Bool,
         cycle: @escaping @MainActor (DeviceSyncWork) async -> Void, sleep: @escaping Sleep) {
        self.gate = gate
        self.canRun = canRun
        self.cycle = cycle
        self.sleep = sleep
    }

    /// The cycles' loop is going (running a cycle, or waiting for the gate to run one).
    var isLooping: Bool { loop != nil }
    /// The number of the cycle running now, if one is.
    var runningCycle: Int? { running?.number }

    // MARK: Asking for work

    /// Asks for work. A cycle takes it once the one running (if any) is done; requests that arrive meanwhile fold
    /// into one follow-up.
    public func request(_ add: (inout DeviceSyncWork) -> Void) {
        add(&pending)
        guard loop == nil else { return }
        loop = Task { [weak self] in await self?.runLoop() }
    }

    /// Asks for work and returns once the cycle that takes it is done, or once no cycle will run (sync can't run now),
    /// or when the caller is cancelled. Sync now waits like this for its own cycle.
    public func requestAndWait(_ add: (inout DeviceSyncWork) -> Void) async {
        let number = cyclesTaken + 1
        request(add)
        await waitForCycle(number, until: nil)
    }

    /// The Nearby exchange's time limit for a background cycle that has to be done by `deadline`: a second short of
    /// the cycle's stop, at most `longestBackgroundExchange`. Nil when there isn't time for one.
    public nonisolated static func backgroundExchangeTimeout(deadline: Date, now: Date) -> TimeInterval? {
        let left = deadline.timeIntervalSince(now) - deadlineMargin
        guard left >= shortestBackgroundCycle else { return nil }
        return min(left - 1, longestBackgroundExchange)
    }

    /// One cycle for a background refresh. Returns once that cycle is done, at `deadline` less `deadlineMargin`, or at
    /// once when the caller is cancelled (the background task expired), whichever comes first; then that cycle stops
    /// if it hasn't finished. Withdrawn if no cycle took it yet; cancelled if it runs (`ExchangeFailure.cutShort`);
    /// kept from starting if it waits for the gate. What else it was doing, and what was asked for meanwhile, still
    /// runs.
    public func requestInBackground(deadline: Date) async {
        let number = cyclesTaken + 1
        request { $0.backgroundExchange = true }
        await waitForCycle(number, until: deadline.addingTimeInterval(-Self.deadlineMargin))
        if cyclesTaken < number {
            // Its cycle never took its work: it's no longer wanted.
            pending.backgroundExchange = false
        } else if let running, running.number == number {
            running.task.cancel()
        } else if cyclesDone < number {
            // Taken, but still waiting for the gate: it won't start.
            cutBeforeStart = number
        }
    }

    // MARK: Changes made here

    /// Something changed here (a save in the store, a value kept outside it) while the app is in front: a send is
    /// asked for `changeQuiet` seconds after the last of a burst, and while `refreshing` says a bank refresh is still
    /// under way, once it ends: a refresh is sent once, whole.
    public func noteChange(refreshing: @escaping @MainActor () -> Bool) {
        guard inFront else { return }
        self.refreshing = refreshing
        changeSend?.cancel()
        let sleep = self.sleep
        changeSend = Task { [weak self] in
            repeat { await sleep(Self.changeQuiet) } while !Task.isCancelled && refreshing()
            guard !Task.isCancelled, let self else { return }
            changeSend = nil
            request { $0.send = true }
        }
    }

    // MARK: Retries

    /// An exchange with the other device failed. Call it from the cycle that tried. One the background deadline cut
    /// short isn't a failure. One that `counts` (all but a failure waiting won't fix) is counted, and the exchange is
    /// asked for again after `DeviceSyncBackoff`'s wait, until the backoff runs out: never a hot loop.
    public func exchangeFailed(counts: Bool = true) -> ExchangeFailure {
        if Task.isCancelled { return .cutShort }
        guard counts else { return .permanent }
        failures += 1
        retry?.cancel()
        guard let delay = DeviceSyncBackoff.delay(afterFailures: failures) else {
            return .counted(attempt: failures, retryAfter: nil)
        }
        let sleep = self.sleep
        retry = Task { [weak self] in
            await sleep(delay)
            guard !Task.isCancelled else { return }
            self?.request { $0.exchange = true }
        }
        return .counted(attempt: failures, retryAfter: delay)
    }

    /// The backoff starts over and a retry waiting is dropped: an exchange went through, the app became active, the
    /// phone was unlocked, Sync now, a new pairing, sync turned off.
    public func resetRetries() {
        failures = 0
        retry?.cancel()
    }

    /// A retry waiting is dropped; the count stays (the demo started, sync is turning off). A merge's retry too, and
    /// a change's send.
    public func cancelRetry() {
        retry?.cancel()
        mergeRetry?.cancel()
        changeSend?.cancel()
        changeSend = nil
    }

    /// A merge of what arrived failed: the store couldn't be written (a full disk), or edits kept landing and it was
    /// put off. Counted, and the merge is asked for again after `DeviceSyncBackoff`'s wait, until the backoff runs out.
    /// Returns the failures in a row, for `DeviceSyncWording.mergeProblem`. Not for a failure only an unlock fixes.
    /// An exchange going through doesn't start this over (`resetRetries`); only a merge that went through does.
    @discardableResult
    public func mergeFailed() -> Int {
        mergeFailures += 1
        mergeRetry?.cancel()
        mergeRetry = nil
        guard let delay = DeviceSyncBackoff.delay(afterFailures: mergeFailures) else { return mergeFailures }
        let sleep = self.sleep
        mergeRetry = Task { [weak self] in
            await sleep(delay)
            guard !Task.isCancelled else { return }
            self?.request { $0.merge = true }
        }
        return mergeFailures
    }

    /// A merge went through, or there's nothing left to merge (sync off): the merge's backoff starts over.
    public func mergeWentThrough() {
        mergeFailures = 0
        mergeRetry?.cancel()
        mergeRetry = nil
    }

    // MARK: The loop

    /// Takes the work asked for, one cycle at a time. Each cycle runs as a task of its own: a background deadline
    /// stops that cycle only, and what else it was doing is asked for again.
    private func runLoop() async {
        while !pending.isEmpty, canRun() {
            let work = pending
            pending = DeviceSyncWork()
            cyclesTaken += 1
            let number = cyclesTaken
            guard await gate.enter() else {
                pending.add(work)
                break
            }
            // The background deadline passed while this one waited for the gate: it doesn't start.
            var cut = cutBeforeStart == number
            if cut {
                cutBeforeStart = nil
            } else {
                let task = Task { await self.cycle(work) }
                running = (number, task)
                await task.value
                running = nil
                cut = task.isCancelled
            }
            gate.leave()
            if cut {
                let rest = work.afterDeadline
                pending.add(rest)
                // Whoever waited for this cycle (Sync now) waits for the one that takes its work again.
                if !rest.isEmpty {
                    for i in waiters.indices where waiters[i].number == number { waiters[i].number = number + 1 }
                }
            }
            cyclesDone = number
            wakeWaiters()
        }
        loop = nil
        wakeWaiters(all: true)
    }

    /// Waits until cycle `number` is done (or none will run), until `end`, or until the caller is cancelled.
    private func waitForCycle(_ number: Int, until end: Date?) async {
        guard cyclesDone < number, loop != nil else { return }
        let done = Waiter()
        waiters.append((number, done))
        let sleep = self.sleep
        await withTaskCancellationHandler {
            await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
                done.arm(c)
                guard let end else { return }
                Task { @MainActor in
                    await sleep(max(end.timeIntervalSinceNow, 0))
                    done.fire()
                }
            }
        } onCancel: {
            Task { @MainActor in done.fire() }
        }
    }

    private func wakeWaiters(all: Bool = false) {
        let woken = waiters.filter { all || $0.number <= cyclesDone }
        waiters.removeAll { all || $0.number <= cyclesDone }
        for w in woken { w.done.fire() }
    }

    /// Resumes one waiter once, whichever of several events comes first.
    @MainActor private final class Waiter {
        private var waiter: CheckedContinuation<Void, Never>?
        private var fired = false

        func arm(_ c: CheckedContinuation<Void, Never>) {
            if fired { c.resume() } else { waiter = c }
        }

        func fire() {
            fired = true
            waiter?.resume()
            waiter = nil
        }
    }
}
