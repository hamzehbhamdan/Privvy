// The interactive session's engine, shared by both looks: one connection to Finances (as `finances chat` keeps, so the
// app keeps one conversation), the requests on it, and one `poll` loop over stdin, the connection and the terminal's
// wake pipe. The rules for requests (one at a time, the Touch ID resend, stopping, the keepalive and the reconnect
// note) are CLISessionFlow's; this file only performs them. Single-threaded but for one thing: connecting (which may
// start Finances and wait for it) runs on its own thread, one attempt at a time, and wakes the loop through the
// terminal's wake pipe, so keys are read meanwhile and Esc stops the wait at once. It never writes to the terminal and
// never exits: every failure comes back to the look as an event.
import Darwin
import Foundation
import MoneyCore
import notify

final class SessionEngine {
    enum Event {
        case keys([CLIKey])
        /// The person's request finished with the app's answer or refusal.
        case response(CLIResponse)
        /// The person's request was stopped.
        case stopped
        /// The person's request failed: Finances couldn't be reached, or the connection broke.
        case failed(CLIError)
        /// Finances isn't running and the request doesn't start it (`lock`): already locked.
        case notRunning
        /// A line to show before the answer (the reconnect note).
        case note(String)
        case resized
        /// Time passed, or the status changed: redraw if anything shows it.
        case tick
        /// The terminal went away.
        case inputClosed
    }

    private let invocation: CLIInvocation
    private let terminal: Terminal
    private var flow = CLISessionFlow()
    private var connection: CLIClientConnection?
    private var decoder = CLIKeyDecoder()
    private var events: [Event] = []

    /// The connect under way on its own thread; never more than one.
    private var attempt: ConnectAttempt?
    /// The request that attempt was for was stopped: whatever it brings back is closed and dropped.
    private var attemptAbandoned = false
    /// The request waiting for a connection, and whether connecting for it may start Finances.
    private var waiting: (request: CLIRequest, mayLaunch: Bool)?

    /// When the request on the wire must have its answer by.
    private var answerDeadline: ContinuousClock.Instant?
    /// When the keepalive goes next, if the session is still idle then.
    private var keepaliveAt: ContinuousClock.Instant = .now + CLISessionFlow.keepaliveInterval
    /// After this long with no more bytes, a lone ESC is the Escape key (and, while a paste is open, after
    /// `CLIKeyDecoder.pasteQuiet` the paste ends).
    private var flushAt: ContinuousClock.Instant?
    /// When the terminal last sent bytes.
    private var lastInputAt: ContinuousClock.Instant = .now
    /// Readable when Finances posts that the command line's lock changed; -1 if it can't be watched, and then the
    /// keepalive brings the change within a minute.
    private let lockNotice: Int32

    private static let escapeWait: Duration = .milliseconds(50)
    /// After a connection is lost, the keepalive looks again this soon, to learn whether Finances is still running.
    private static let lostRetry: Duration = .seconds(2)
    /// How long a frame that has started to arrive may take to finish.
    private static let frameWait: Duration = .seconds(30)
    private static let sendWait: Duration = .seconds(15)

    init(invocation: CLIInvocation, terminal: Terminal) {
        self.invocation = invocation
        self.terminal = terminal
        var fd: Int32 = -1, token: Int32 = 0
        let name = CLINames.lockNotice(testProfile: invocation.testProfile)
        lockNotice = notify_register_file_descriptor(name, &fd, 0, &token) == NOTIFY_STATUS_OK ? fd : -1
    }

    /// The person's request is waiting or out (one at a time).
    var isBusy: Bool { flow.isBusy }
    var phase: CLISessionFlow.Phase { flow.phase }
    var status: CLIStatus? { flow.status }
    var running: Bool { flow.running }
    /// Why Finances, running, didn't answer the last `status`.
    var problem: CLIError? { flow.problem }

    /// Starts the person's request; it is sent first with no prompt allowed and, if the app says the command line is
    /// locked, again letting it ask for Touch ID. Ignored while one is under way.
    func start(_ op: CLIOp, _ args: CLIArgs) {
        perform(flow.start(op, args))
    }

    /// Stops the person's request: the cancel frame goes out, and the next response ends the request.
    func cancel() {
        perform(flow.cancel())
    }

    /// The next question starts a new conversation.
    func newConversation() {
        flow.newConversation()
    }

    func close() {
        connection?.close()
        connection = nil
        waiting = nil
        attemptAbandoned = attempt != nil
    }

    // MARK: The loop

    /// The next thing that happened, waiting at most `timeout` (then `.tick`).
    func next(timeout: Duration) -> Event {
        if !events.isEmpty { return events.removeFirst() }
        let until = ContinuousClock.now + timeout
        while true {
            if attempt?.isDone == true { finishAttempt() }
            let now = ContinuousClock.now
            if flow.awaitingAnswer, let deadline = answerDeadline, now >= deadline {
                perform(lose(.timedOut))
            } else if flow.isIdle, now >= keepaliveAt {
                keepaliveAt = now + CLISessionFlow.keepaliveInterval
                perform(flow.keepalive())
                if events.isEmpty { return .tick }
            }
            if !events.isEmpty { return events.removeFirst() }
            if let at = flushAt, now >= at {
                flushAt = nil
                let keys = decoder.flush(quiet: now - lastInputAt)
                if decoder.isPasting { flushAt = lastInputAt + CLIKeyDecoder.pasteQuiet }
                if !keys.isEmpty { return .keys(keys) }
            }
            if now >= until { return .tick }

            var wake = until
            if flow.isIdle { wake = min(wake, keepaliveAt) }
            if flow.awaitingAnswer, let deadline = answerDeadline { wake = min(wake, deadline) }
            if let at = flushAt { wake = min(wake, at) }
            let socket = connection?.descriptor ?? -1
            var fds = [pollfd(fd: STDIN_FILENO, events: Int16(POLLIN), revents: 0),
                       pollfd(fd: terminal.wakeDescriptor, events: Int16(POLLIN), revents: 0),
                       pollfd(fd: socket, events: Int16(POLLIN), revents: 0),
                       pollfd(fd: lockNotice, events: Int16(POLLIN), revents: 0)]
            let n = poll(&fds, nfds_t(fds.count), Self.milliseconds(until: wake))
            if n < 0 {
                if errno == EINTR { continue }
                return .inputClosed
            }
            if n == 0 { continue }
            let ready = Int16(POLLIN | POLLHUP | POLLERR)
            // Keys first: an Esc already typed is seen before an answer that came meanwhile.
            if fds[0].revents & (ready | Int16(POLLNVAL)) != 0 {
                if let event = readKeys() { return event }
            }
            if fds[1].revents & Int16(POLLIN) != 0 {
                // A finished connect is picked up at the top of the loop.
                if terminal.drainWake().contains(Terminal.resizeWake) { return .resized }
                continue
            }
            if socket >= 0, fds[2].revents & ready != 0 {
                readConnection()
                return events.isEmpty ? .tick : events.removeFirst()
            }
            if fds[3].revents & Int16(POLLIN) != 0 {
                // Each notice is the token, 4 bytes; read them all, then ask for the status now.
                var notices = [UInt8](repeating: 0, count: 64)
                _ = notices.withUnsafeMutableBytes { Darwin.read(lockNotice, $0.baseAddress, $0.count) }
                perform(flow.lockChanged())
            }
        }
    }

    private func readKeys() -> Event? {
        var buffer = [UInt8](repeating: 0, count: 4096)
        let n = buffer.withUnsafeMutableBytes { Darwin.read(STDIN_FILENO, $0.baseAddress, $0.count) }
        if n < 0, errno == EINTR || errno == EAGAIN { return nil }
        guard n > 0 else { return .inputClosed }
        let keys = decoder.feed(Array(buffer[..<n]))
        lastInputAt = .now
        flushAt = lastInputAt + Self.escapeWait
        return keys.isEmpty ? nil : .keys(keys)
    }

    /// The connection is readable: the answer to what's out, or (with nothing out) the app closing it.
    private func readConnection() {
        guard let connection else { return }
        guard flow.awaitingAnswer else {
            // Nothing was asked: Finances closed the connection (it quit), or sent what nobody asked for.
            do { _ = try connection.receive(timeout: .seconds(1)) } catch {
                dropConnection(appClosed: Self.closedByApp(error))
            }
            return
        }
        let response: CLIResponse
        do { response = try connection.receive(timeout: Self.frameWait) } catch {
            perform(lose(error))
            return
        }
        answerDeadline = nil
        keepaliveAt = .now + CLISessionFlow.keepaliveInterval
        perform(flow.received(response))
    }

    // MARK: Performing the flow's effects

    private func perform(_ effects: [CLISessionFlow.Effect]) {
        var work = effects
        while !work.isEmpty {
            switch work.removeFirst() {
            case .note(let text): events.append(.note(text))
            case .finished(.response(let response)): events.append(.response(response))
            case .finished(.stopped): events.append(.stopped)
            case .finished(.failed(let error)): events.append(.failed(error))
            case .finished(.notRunning): events.append(.notRunning)
            case .sendCancel:
                if let connection {
                    do { try connection.sendCancel() } catch { work += lose(error) }
                } else if waiting != nil {
                    // Still reaching Finances, so nothing went out: stop waiting now. The attempt can't be stopped;
                    // what it brings back is dropped.
                    waiting = nil
                    attemptAbandoned = attempt != nil
                    work += flow.notSent()
                }
            case .send(let request, let mayLaunch):
                work += send(request, mayLaunch: mayLaunch)
            }
        }
    }

    /// Sends on the connection; with none, connects first on the attempt's thread and sends when it's made.
    private func send(_ request: CLIRequest, mayLaunch: Bool) -> [CLISessionFlow.Effect] {
        guard let connection else {
            waiting = (request, mayLaunch)
            if attempt == nil { startAttempt(mayLaunch: mayLaunch) }
            return []
        }
        return transmit(request, on: connection)
    }

    private func transmit(_ request: CLIRequest, on connection: CLIClientConnection) -> [CLISessionFlow.Effect] {
        do { try connection.send(request, timeout: Self.sendWait) } catch {
            // A request that couldn't be framed was never written, so the connection is as good as it was. The flow
            // refuses one too long before it gets here; this keeps the connection if anything else ever is.
            if case .codec = error {
                let message = request.op == .ask ? CLISessionText.questionTooLong : CLISessionText.commandTooLong
                return flow.failed(CLIError(kind: .usage, message: message))
            }
            return lose(error)
        }
        answerDeadline = .now + Self.answerWait(request)
        return []
    }

    /// Connects (starting Finances if `mayLaunch`) on a thread of its own, then wakes the loop.
    private func startAttempt(mayLaunch: Bool) {
        let attempt = ConnectAttempt()
        self.attempt = attempt
        let invocation = invocation
        let wake = terminal.wakeWriteDescriptor
        Thread {
            attempt.finish(FinancesCLI.attemptConnect(invocation, mayLaunch: mayLaunch))
            Terminal.wake(wake, Terminal.connectWake)
        }.start()
    }

    /// The attempt came back: the waiting request goes out on the new connection, or ends with why it couldn't.
    private func finishAttempt() {
        guard let outcome = attempt?.take() else { return }
        attempt = nil
        if attemptAbandoned {
            attemptAbandoned = false
            if case .connected(let c, _) = outcome { c.close() }
            // A request that came since waited for this one to finish; it gets its own attempt.
            if let next = waiting { startAttempt(mayLaunch: next.mayLaunch) }
            return
        }
        guard let next = waiting else {
            if case .connected(let c, _) = outcome { c.close() }
            return
        }
        waiting = nil
        switch outcome {
        case .connected(let c, let fresh):
            connection = c
            perform(flow.connected(fresh: fresh))
            perform(transmit(next.request, on: c))
        case .notRunning:
            keepaliveAt = .now + CLISessionFlow.keepaliveInterval
            perform(flow.notRunning())
        case .failed(let error):
            keepaliveAt = .now + CLISessionFlow.keepaliveInterval
            perform(flow.failed(error))
        }
    }

    /// The request on the wire failed and the connection with it (the transport closed it, or it's out of step).
    private func lose(_ error: CLITransportError) -> [CLISessionFlow.Effect] {
        dropConnection(appClosed: Self.closedByApp(error))
        return flow.failed(FinancesCLI.transportFailure(error))
    }

    private func dropConnection(appClosed: Bool) {
        connection?.close()
        connection = nil
        answerDeadline = nil
        flow.connectionLost(appClosed: appClosed)
        keepaliveAt = .now + Self.lostRetry
    }

    /// Finances' side closed the connection (it quit or restarted), as against a timeout or an unreadable answer.
    private static func closedByApp(_ error: CLITransportError) -> Bool {
        switch error {
        case .closed: true
        case .system(let code): code == EPIPE || code == ECONNRESET
        default: false
        }
    }

    /// A question may take minutes; a Touch ID prompt waits for a person; anything else is quick.
    private static func answerWait(_ request: CLIRequest) -> Duration {
        switch request.op {
        case .ask: .seconds(240)
        case .status: .seconds(15)
        default: .seconds(75)
        }
    }

    private static func milliseconds(until instant: ContinuousClock.Instant) -> Int32 {
        let left = instant - .now
        guard left > .zero else { return 0 }
        let ms = left.components.seconds * 1000 + left.components.attoseconds / 1_000_000_000_000_000 + 1
        return Int32(clamping: ms)
    }
}

/// One connect, made on its own thread. The loop takes the outcome once it's there; nothing else is shared.
private final class ConnectAttempt: @unchecked Sendable {
    private let lock = NSLock()
    private var outcome: Launcher.Outcome?

    var isDone: Bool { lock.withLock { outcome != nil } }

    func finish(_ outcome: Launcher.Outcome) {
        lock.withLock { self.outcome = outcome }
    }

    func take() -> Launcher.Outcome? {
        lock.withLock {
            defer { outcome = nil }
            return outcome
        }
    }
}
