import Testing
@testable import MoneyCore

@Suite("CLI session flow")
struct CLISessionFlowTests {
    private typealias Flow = CLISessionFlow

    private func request(_ op: CLIOp, interactive: Bool = false, _ args: CLIArgs = CLIArgs()) -> CLIRequest {
        CLIRequest(v: CLICodec.version, op: op, interactive: interactive, args: args)
    }
    private var statusRequest: CLIRequest { request(.status) }
    private var sendStatus: Flow.Effect { .send(statusRequest, mayLaunch: false) }

    private func ok(_ op: CLIOp) -> CLIResponse {
        CLIResponse(v: CLICodec.version, op: op, data: .locked(CLILocked()), error: nil)
    }
    private func refused(_ op: CLIOp, _ kind: CLIErrorKind, _ message: String) -> CLIResponse {
        CLIResponse(v: CLICodec.version, op: op, data: nil, error: CLIError(kind: kind, message: message))
    }
    private func lockedRefusal(_ op: CLIOp) -> CLIResponse { refused(op, .locked, CLIError.lockedMessage) }
    private func cancelled(_ op: CLIOp) -> CLIResponse { refused(op, .other, CLIError.cancelledMessage) }
    private func status(unlockFor: String = "24h", locked: Bool = false) -> CLIStatus {
        CLIStatus(profile: "test", demo: false, cliLocked: locked, unlockedUntil: nil, access: "read",
                  unlockFor: unlockFor, lockAfter: "5m", saveQuestions: false, syncMode: "off",
                  lastSyncWithIPhone: nil, engine: "apple")
    }
    private func statusResponse(_ s: CLIStatus) -> CLIResponse {
        CLIResponse(v: CLICodec.version, op: .status, data: .status(s), error: nil)
    }
    private func ask(_ question: String) -> CLIRequest {
        request(.ask, CLIArgs(question: question))
    }

    @Test func aTableIsSentQuietlyThenTheStatusIsRefreshed() {
        var f = Flow()
        #expect(f.isIdle && !f.isBusy && f.phase == .idle)
        let args = CLIArgs(limit: 3)
        #expect(f.start(.transactions, args) == [.send(request(.transactions, args), mayLaunch: true)])
        #expect(f.isBusy && f.phase == .working && f.awaitingAnswer)
        #expect(f.received(ok(.transactions)) == [.finished(.response(ok(.transactions))), sendStatus])
        #expect(!f.isBusy && !f.isIdle && f.phase == .idle && f.awaitingAnswer)
        let s = status()
        #expect(f.received(statusResponse(s)) == [])
        #expect(f.isIdle && !f.awaitingAnswer && f.status == s && f.running)
    }

    @Test func lockedIsAskedAgainWithTouchID() {
        var f = Flow()
        _ = f.start(.summary, CLIArgs())
        #expect(f.received(lockedRefusal(.summary)) == [.send(request(.summary, interactive: true), mayLaunch: true)])
        #expect(f.phase == .touchID && f.isBusy)
        #expect(f.received(ok(.summary)) == [.finished(.response(ok(.summary))), sendStatus])
        #expect(f.phase == .idle)
    }

    @Test func aTouchIDThatWasntConfirmedIsFinal() {
        var f = Flow()
        _ = f.start(.summary, CLIArgs())
        _ = f.received(lockedRefusal(.summary))
        let notConfirmed = refused(.summary, .locked, "Touch ID wasn't confirmed.")
        #expect(f.received(notConfirmed) == [.finished(.response(notConfirmed)), sendStatus])
        // Even the plain locked refusal isn't sent a third time.
        var g = Flow()
        _ = g.start(.summary, CLIArgs())
        _ = g.received(lockedRefusal(.summary))
        #expect(g.received(lockedRefusal(.summary)) == [.finished(.response(lockedRefusal(.summary))), sendStatus])
    }

    @Test func onlyOpsThatNeedTheUnlockAreAskedAgain() {
        var f = Flow()
        #expect(f.start(.lock, CLIArgs()) == [.send(request(.lock), mayLaunch: false)])
        #expect(f.received(lockedRefusal(.lock)) == [.finished(.response(lockedRefusal(.lock))), sendStatus])
        // Another kind of refusal is the answer.
        var g = Flow()
        _ = g.start(.budget, CLIArgs())
        let off = refused(.budget, .notAllowed, "Command-line access is off.")
        #expect(g.received(off) == [.finished(.response(off)), sendStatus])
    }

    @Test func unlockAndSettingsSetAskForTouchIDAtOnce() {
        var f = Flow()
        #expect(f.start(.unlock, CLIArgs()) == [.send(request(.unlock, interactive: true), mayLaunch: true)])
        #expect(f.phase == .touchID)
        var g = Flow()
        let args = CLIArgs(key: "cli.unlock-for", value: "7d")
        #expect(g.start(.settingsSet, args) == [.send(request(.settingsSet, interactive: true, args), mayLaunch: true)])
        #expect(g.phase == .touchID)
    }

    @Test func unlockUnderOffDoesntSayItsWaitingForTouchID() {
        var f = Flow()
        _ = f.keepalive()
        _ = f.received(statusResponse(status(unlockFor: "off")))
        #expect(f.start(.unlock, CLIArgs()) == [.send(request(.unlock, interactive: true), mayLaunch: true)])
        #expect(f.phase == .working)
    }

    @Test func oneRequestOnTheWireAtATime() {
        var f = Flow()
        #expect(f.keepalive() == [sendStatus])
        // A question while the keepalive is out waits for its answer rather than going out behind it.
        #expect(f.start(.ask, CLIArgs(question: "hi")) == [])
        #expect(f.isBusy && f.phase == .working)
        #expect(f.keepalive() == [])
        #expect(f.start(.budget, CLIArgs()) == [])   // and nothing else starts meanwhile
        #expect(f.received(statusResponse(status())) == [.send(ask("hi"), mayLaunch: true)])
        #expect(f.keepalive() == [])
        let answer = ok(.ask)
        #expect(f.received(answer) == [.finished(.response(answer)), sendStatus])
        #expect(f.keepalive() == [])                 // the refresh is still out
        _ = f.received(statusResponse(status()))
        #expect(f.keepalive() == [sendStatus])
    }

    @Test func aStartWhileBusyIsIgnored() {
        var f = Flow()
        _ = f.start(.summary, CLIArgs())
        #expect(f.start(.budget, CLIArgs()) == [])
        #expect(f.received(ok(.summary)) == [.finished(.response(ok(.summary))), sendStatus])
    }

    @Test func stoppingSendsTheCancelFrameOnce() {
        var f = Flow()
        _ = f.start(.ask, CLIArgs(question: "hi"))
        #expect(f.cancel() == [.sendCancel])
        #expect(f.cancel() == [])
        #expect(f.received(cancelled(.ask)) == [.finished(.stopped), sendStatus])
        #expect(!f.isBusy)
        #expect(f.cancel() == [])
    }

    @Test func anAnswerThatWonTheRaceIsShown() {
        var f = Flow()
        _ = f.start(.ask, CLIArgs(question: "hi"))
        _ = f.cancel()
        let answer = ok(.ask)
        #expect(f.received(answer) == [.finished(.response(answer)), sendStatus])
    }

    @Test func stoppingTheQuietSendNeverAsksForTouchID() {
        var f = Flow()
        _ = f.start(.summary, CLIArgs())
        _ = f.cancel()
        #expect(f.received(lockedRefusal(.summary)) == [.finished(.stopped), sendStatus])
    }

    @Test func stoppingTheTouchIDWait() {
        var f = Flow()
        _ = f.start(.summary, CLIArgs())
        _ = f.received(lockedRefusal(.summary))
        #expect(f.cancel() == [.sendCancel])
        #expect(f.received(cancelled(.summary)) == [.finished(.stopped), sendStatus])
    }

    @Test func stoppingAQueuedRequestSendsNothing() {
        var f = Flow()
        _ = f.keepalive()
        _ = f.start(.ask, CLIArgs(question: "hi"))
        #expect(f.cancel() == [.finished(.stopped)])
        #expect(!f.isBusy)
        #expect(f.received(statusResponse(status())) == [])
        #expect(f.start(.ask, CLIArgs(question: "again")) == [.send(ask("again"), mayLaunch: true)])
    }

    @Test func aQuestionStoppedBeforeItWentOutLeavesNothingBusy() {
        // Esc while Finances was still being reached: nothing went out.
        var f = Flow()
        _ = f.keepalive()
        _ = f.start(.ask, CLIArgs(question: "two"))
        #expect(f.cancel() == [.finished(.stopped)])
        #expect(!f.isBusy && f.phase == .idle)
        _ = f.received(statusResponse(status()))
        #expect(f.isIdle)
        #expect(f.start(.ask, CLIArgs(question: "three")) == [.send(ask("three"), mayLaunch: true)])
        // Not for the session's own status.
        var g = Flow()
        _ = g.keepalive()
        #expect(g.notSent() == [])
    }

    @Test func aFailureEndsTheRequestThenTheStatusIsRefreshed() {
        var f = Flow()
        _ = f.start(.transactions, CLIArgs())
        let error = CLIError(kind: .unavailable, message: "Couldn't reach Finances.")
        #expect(f.failed(error) == [.finished(.failed(error)), sendStatus])
        #expect(!f.isBusy && f.phase == .idle && f.awaitingAnswer)
        _ = f.received(statusResponse(status()))
        #expect(f.isIdle)
        // A failure with nothing out is ignored.
        #expect(f.failed(error) == [])
    }

    @Test func aQuestionThatNeverWentOutLeavesTheNextOneFree() {
        var f = Flow()
        _ = f.start(.ask, CLIArgs(question: "one"))
        _ = f.failed(CLIError(kind: .unavailable, message: "Couldn't reach Finances."))
        _ = f.notRunning()
        #expect(f.start(.ask, CLIArgs(question: "two")) == [.send(ask("two"), mayLaunch: true)])
    }

    @Test func aStoppedRequestThatFailsReportsTheFailure() {
        var f = Flow()
        _ = f.start(.ask, CLIArgs(question: "hi"))
        _ = f.cancel()
        let error = CLIError(kind: .unavailable, message: "Couldn't reach Finances.")
        #expect(f.failed(error) == [.finished(.failed(error)), sendStatus])
    }

    @Test func theKeepaliveNeverLaunchesAndLearnsWhetherFinancesRuns() {
        var f = Flow()
        #expect(f.running)
        #expect(f.keepalive() == [.send(statusRequest, mayLaunch: false)])
        #expect(f.notRunning() == [])
        #expect(!f.running && f.isIdle && f.problem == nil)
        _ = f.keepalive()
        _ = f.received(statusResponse(status()))
        #expect(f.running)
    }

    /// While the status line says Locked, the keepalive looks every few seconds, so an unlock made elsewhere (Touch ID
    /// in the window, another `finances`) shows within them; otherwise it waits a minute. It's the same `status`, which
    /// never asks for Touch ID.
    @Test func theKeepaliveLooksOftenWhileLocked() {
        var f = Flow()
        #expect(f.keepaliveWait == Flow.keepaliveInterval)
        _ = f.keepalive()
        _ = f.received(statusResponse(status(locked: true)))
        #expect(f.keepaliveWait == Flow.lockedKeepaliveInterval)
        #expect(Flow.lockedKeepaliveInterval <= .seconds(5) && Flow.keepaliveInterval == .seconds(60))
        #expect(f.keepalive() == [sendStatus])
        _ = f.received(statusResponse(status()))
        #expect(f.keepaliveWait == Flow.keepaliveInterval)
        _ = f.keepalive()
        _ = f.received(statusResponse(status(unlockFor: "off")))
        #expect(f.keepaliveWait == Flow.keepaliveInterval)

        // Locked, then Finances quit: the status line says it isn't running, not Locked.
        _ = f.keepalive()
        _ = f.received(statusResponse(status(locked: true)))
        _ = f.keepalive()
        _ = f.notRunning()
        #expect(f.keepaliveWait == Flow.keepaliveInterval)
    }

    @Test func aStatusThatFailsSaysWhyAndDoesntCallFinancesStopped() {
        // Running but refusing (updated while open, not answering): the status line shows that, not "isn't running".
        var f = Flow()
        _ = f.keepalive()
        _ = f.received(statusResponse(status()))
        _ = f.keepalive()
        let updated = CLIError(kind: .appUpdated, message: "Finances was updated while open. Quit and reopen it.")
        #expect(f.failed(updated) == [])
        #expect(f.running && f.problem == updated && f.isIdle)
        // An answer clears it; so does finding Finances not running, which says so itself.
        _ = f.keepalive()
        _ = f.received(statusResponse(status()))
        #expect(f.problem == nil)
        _ = f.keepalive(); _ = f.failed(updated)
        _ = f.keepalive(); _ = f.notRunning()
        #expect(f.problem == nil && !f.running)
    }

    @Test func lockNeverStartsFinancesAndIsAnsweredWhenItIsntRunning() {
        var f = Flow()
        #expect(f.start(.lock, CLIArgs()) == [.send(request(.lock), mayLaunch: false)])
        // As the one-shot `lock`: not running means already locked. The request ends; the status follows.
        #expect(f.notRunning() == [.finished(.notRunning), sendStatus])
        #expect(!f.isBusy && f.phase == .idle && !f.running)
        #expect(f.notRunning() == [])
        #expect(f.isIdle)
        // Everything else may start Finances.
        for op: CLIOp in [.summary, .ask, .transactions, .settingsGet, .status, .unlock] {
            var g = Flow()
            let effects = g.start(op, CLIArgs())
            guard case .send(_, let mayLaunch)? = effects.last else { Issue.record("\(op) sent nothing"); continue }
            #expect(mayLaunch, "\(op)")
        }
    }

    @Test func aQuestionWaitingBehindAFailedKeepaliveGoesOut() {
        var f = Flow()
        _ = f.keepalive()
        _ = f.start(.ask, CLIArgs(question: "hi"))
        // The keepalive found Finances not running; the question may start it.
        #expect(f.notRunning() == [.send(ask("hi"), mayLaunch: true)])
        #expect(f.isBusy)
    }

    @Test func aRefusedStatusLeavesNoStaleLockState() {
        var f = Flow()
        _ = f.keepalive()
        _ = f.received(statusResponse(status()))
        #expect(f.status != nil)
        _ = f.keepalive()
        _ = f.received(refused(.status, .notAllowed, "Command-line access is off."))
        #expect(f.status == nil && f.running)
    }

    // MARK: A request too long to send

    /// The longest question whose request still fits the frame cap.
    private func longestQuestionThatFits() -> Int {
        var low = 0, high = CLICodec.maxRequestBytes
        while low < high {
            let mid = (low + high + 1) / 2
            let probe = ask(String(repeating: "a", count: mid))
            if CLICodec.fits(probe) { low = mid } else { high = mid - 1 }
        }
        return low
    }

    @Test func aQuestionTooLongToSendIsRefusedAndNothingGoesOut() {
        var f = Flow()
        let tooLong = String(repeating: "a", count: CLICodec.maxRequestBytes)
        let refusal = CLIError(kind: .usage, message: "That question is too long.")
        #expect(f.start(.ask, CLIArgs(question: tooLong)) == [.finished(.failed(refusal))])
        // Nothing went out, so the session is free at once and the connection is never touched.
        #expect(f.isIdle && !f.isBusy && f.phase == .idle && !f.awaitingAnswer)
        // The next question goes out as usual.
        #expect(f.start(.ask, CLIArgs(question: "hi")) == [.send(ask("hi"), mayLaunch: true)])
    }

    @Test func aTooLongRequestIsRefusedEvenBehindTheKeepalive() {
        var f = Flow()
        _ = f.keepalive()
        let tooLong = String(repeating: "\"", count: CLICodec.maxRequestBytes / 2)   // each one is two bytes in JSON
        #expect(f.start(.ask, CLIArgs(question: tooLong))
            == [.finished(.failed(CLIError(kind: .usage, message: "That question is too long.")))])
        #expect(!f.isBusy)
        // The keepalive's answer has nothing waiting behind it.
        #expect(f.received(statusResponse(status())) == [])
    }

    @Test func aTooLongCommandIsRefusedToo() {
        var f = Flow()
        let args = CLIArgs(merchant: String(repeating: "m", count: CLICodec.maxRequestBytes))
        #expect(f.start(.transactions, args)
            == [.finished(.failed(CLIError(kind: .usage, message: "That command is too long.")))])
        #expect(f.isIdle && f.phase == .idle)
    }

    @Test func theLongestQuestionThatFitsGoesOutAndEncodes() throws {
        let n = longestQuestionThatFits()
        #expect(n > 60_000)
        var f = Flow()
        let effects = f.start(.ask, CLIArgs(question: String(repeating: "a", count: n)))
        guard case .send(let request, _)? = effects.last else {
            Issue.record("the longest question that fits wasn't sent: \(effects)")
            return
        }
        _ = try CLICodec.frame(request)
        // So is its Touch ID resend, which only turns `interactive` on.
        var again = request
        again.interactive = true
        _ = try CLICodec.frame(again)
        // One more Character and it's refused before it goes out.
        var g = Flow()
        #expect(g.start(.ask, CLIArgs(question: String(repeating: "a", count: n + 1)))
            == [.finished(.failed(CLIError(kind: .usage, message: "That question is too long.")))])
    }

    @Test func aResponseWithNothingOutIsDropped() {
        var f = Flow()
        #expect(f.received(ok(.summary)) == [])
        #expect(f.isIdle)
    }
}
