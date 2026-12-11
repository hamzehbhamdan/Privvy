// The interactive session's engine, shared by both looks: one connection to Finances (as `finances chat` keeps, so the
// app keeps one conversation), the requests on it, and one `poll` loop over stdin, the connection and the terminal's
// wake pipe. The rules for requests (one at a time, the Touch ID resend, stopping, the keepalive and the reconnect
// note) are CLISessionFlow's; this file only performs them. Single-threaded, and it never exits: every failure comes
// back to the look as an event.
import Darwin
import Foundation
import MoneyCore

final class SessionEngine {
    enum Event {
        case keys([CLIKey])
        /// The person's request finished with the app's answer or refusal.
        case response(CLIResponse)
        /// The person's request was stopped.
        case stopped
        /// The person's request failed: Finances couldn't be reached, or the connection broke.
        case failed(CLIError)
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

    /// When the request on the wire must have its answer by.
    private var answerDeadline: ContinuousClock.Instant?
    /// When the keepalive goes next, if the session is still idle then.
    private var keepaliveAt: ContinuousClock.Instant = .now + CLISessionFlow.keepaliveInterval
    /// After this long with no more bytes, a lone ESC is the Escape key.
    private var flushAt: ContinuousClock.Instant?

    private static let escapeWait: Duration = .milliseconds(50)
    /// After a connection is lost, the keepalive looks again this soon, to learn whether Finances is still running.
    private static let lostRetry: Duration = .seconds(2)
    /// How long a frame that has started to arrive may take to finish.
    private static let frameWait: Duration = .seconds(30)
    private static let sendWait: Duration = .seconds(15)

    init(invocation: CLIInvocation, terminal: Terminal) {
        self.invocation = invocation
        self.terminal = terminal
    }

    /// The person's request is waiting or out (one at a time).
    var isBusy: Bool { flow.isBusy }
    var phase: CLISessionFlow.Phase { flow.phase }
    var status: CLIStatus? { flow.status }
    var running: Bool { flow.running }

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
    }

    // MARK: The loop

    /// The next thing that happened, waiting at most `timeout` (then `.tick`).
    func next(timeout: Duration) -> Event {
        if !events.isEmpty { return events.removeFirst() }
        let until = ContinuousClock.now + timeout
        while true {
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
                let keys = decoder.flush()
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
                       pollfd(fd: socket, events: Int16(POLLIN), revents: 0)]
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
                terminal.drainWake()
                return .resized
            }
            if socket >= 0, fds[2].revents & ready != 0 {
                readConnection()
                return events.isEmpty ? .tick : events.removeFirst()
            }
        }
    }

    private func readKeys() -> Event? {
        var buffer = [UInt8](repeating: 0, count: 4096)
        let n = buffer.withUnsafeMutableBytes { Darwin.read(STDIN_FILENO, $0.baseAddress, $0.count) }
        if n < 0, errno == EINTR || errno == EAGAIN { return nil }
        guard n > 0 else { return .inputClosed }
        let keys = decoder.feed(Array(buffer[..<n]))
        flushAt = .now + Self.escapeWait
        return keys.isEmpty ? nil : .keys(keys)
    }

    /// The connection is readable: the answer to what's out, or (with nothing out) the app closing it.
    private func readConnection() {
        guard let connection else { return }
        guard flow.awaitingAnswer else {
            // Nothing was asked: Finances closed the connection (it quit), or sent what nobody asked for.
            do { _ = try connection.receive(timeout: .seconds(1)) } catch { dropConnection() }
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
            case .sendCancel:
                guard let connection else { continue }
                do { try connection.sendCancel() } catch { work += lose(error) }
            case .send(let request, let mayLaunch):
                work += send(request, mayLaunch: mayLaunch)
            }
        }
    }

    private func send(_ request: CLIRequest, mayLaunch: Bool) -> [CLISessionFlow.Effect] {
        if connection == nil {
            switch FinancesCLI.attemptConnect(invocation, mayLaunch: mayLaunch) {
            case .connected(let c):
                connection = c
            case .notRunning:
                keepaliveAt = .now + CLISessionFlow.keepaliveInterval
                return flow.notRunning()
            case .failed(let error):
                keepaliveAt = .now + CLISessionFlow.keepaliveInterval
                return flow.failed(error)
            }
        }
        guard let connection else { return [] }
        do { try connection.send(request, timeout: Self.sendWait) } catch { return lose(error) }
        answerDeadline = .now + Self.answerWait(request)
        return []
    }

    /// The request on the wire failed and the connection with it (the transport closed it, or it's out of step).
    private func lose(_ error: CLITransportError) -> [CLISessionFlow.Effect] {
        dropConnection()
        return flow.failed(FinancesCLI.transportFailure(error))
    }

    private func dropConnection() {
        connection?.close()
        connection = nil
        answerDeadline = nil
        flow.connectionLost()
        keepaliveAt = .now + Self.lostRetry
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
