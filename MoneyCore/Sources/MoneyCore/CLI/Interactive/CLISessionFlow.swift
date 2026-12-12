// The session engine's rules for its requests, kept apart from the socket and the clock so they can be tested:
// - one request on the wire at a time: the person's request waits behind the session's own `status` rather than going
//   out after it, so Esc always reaches the request that's running;
// - the person's request goes out first with no prompt allowed; if the app answers with the plain locked refusal it
//   goes again, this time letting the app ask for Touch ID (`unlock` and `settings set` always ask);
// - after a stop, the one response that follows ends the request: an answer that won the race is shown as it is;
// - `lock` never starts Finances (as the one-shot `lock`); with Finances not running it's answered as already locked;
// - `status` after every request, and as the keepalive when the session is idle (every few seconds while the status
//   says Locked, so an unlock made elsewhere shows); neither ever starts Finances;
// - after a lost connection the next question starts a new conversation, saying so once: that Finances restarted when
//   it went away, or that the connection was lost when it may not have;
// - a request stopped while Finances is still being reached never went out, and leaves the conversation as it was;
// - a request too long to send (a long paste) is refused before anything goes out, and the connection is kept.
// Pure: the engine performs the effects and reports back what happened, including each new connection.
import Foundation

public struct CLISessionFlow: Equatable, Sendable {
    /// What the engine does next, in order.
    public enum Effect: Equatable, Sendable {
        /// Put `request` on the wire, connecting first if there's no connection; `mayLaunch` says whether that may
        /// start Finances. The engine reports its answer with `received`, or `failed`/`notRunning`.
        case send(CLIRequest, mayLaunch: Bool)
        /// Write the cancel frame for the request on the wire.
        case sendCancel
        /// A line for the session to show before the answer.
        case note(String)
        /// The person's request is over.
        case finished(Outcome)
    }

    public enum Outcome: Equatable, Sendable {
        /// The app's answer or refusal, shown as it came.
        case response(CLIResponse)
        /// Stopped by the person.
        case stopped
        /// Finances couldn't be reached, or the connection failed.
        case failed(CLIError)
        /// Finances isn't running and the request doesn't start it (`lock`): the one-shot's answer, already locked.
        case notRunning
    }

    public enum Phase: Equatable, Sendable {
        case idle, working, touchID
    }

    /// How long the session waits for the person before it sends `status` to keep the connection.
    public static let keepaliveInterval: Duration = .seconds(60)
    /// The wait while the status says Locked, so an unlock made elsewhere (Touch ID in the window, another `finances`)
    /// shows within it. 3 s is about the time it takes to get back to the terminal, and each look is cheap: `status`
    /// never asks for Touch ID, and Finances' access check only reads, so it uses nothing up.
    public static let lockedKeepaliveInterval: Duration = .seconds(3)

    /// The app's last `status`, for the status line; nil until one came, or after one was refused.
    public private(set) var status: CLIStatus?
    /// False once Finances was found not running, until it answers again.
    public private(set) var running = true
    /// Why the session's own `status` failed with Finances running (updated while open, not answering), for the status
    /// line; nil once Finances answers, or is found not running.
    public private(set) var problem: CLIError?
    /// What the person's request is waiting for.
    public private(set) var phase: Phase = .idle

    private enum Wire: Equatable, Sendable {
        case none, status, user(CLIRequest)
    }

    /// The note owed to the next question.
    private enum Note: Equatable, Sendable {
        case lost, restarted

        var text: String { self == .restarted ? CLISessionText.restartedNote : CLISessionText.lostNote }
    }

    /// The one request out and not yet answered.
    private var wire: Wire = .none
    /// The person's request, waiting for the session's `status` on the wire.
    private var queued: CLIRequest?
    /// The cancel frame went out for the person's request on the wire.
    private var stopping = false
    /// The next question starts a new conversation.
    private var newChat = true
    /// What the next question says about the conversation starting over.
    private var noteDue: Note?
    /// `/new` was typed: the next question starts over by choice, so it says nothing about why.
    private var chosenNew = false
    /// Finances has answered something this session.
    private var heard = false
    /// The engine has a connection. A request put on the wire without one waits for `connected`, and a question's note
    /// is said then.
    private var linked = false

    public init() {}

    /// The person's request is waiting or out.
    public var isBusy: Bool { queued != nil || isUserOnWire }
    /// Nothing is out and nothing waits: the keepalive may go.
    public var isIdle: Bool { wire == .none && queued == nil }
    /// Something is out, so the engine watches the connection for its answer.
    public var awaitingAnswer: Bool { wire != .none }
    /// How long the keepalive waits now: the short wait while the status line says Locked.
    public var keepaliveWait: Duration {
        running && status?.cliLocked == true ? Self.lockedKeepaliveInterval : Self.keepaliveInterval
    }

    private var isUserOnWire: Bool {
        if case .user = wire { return true }
        return false
    }

    private static let statusRequest = CLIRequest(v: CLICodec.version, op: .status, interactive: false, args: CLIArgs())

    // MARK: The person's requests

    /// Starts the person's request; ignored while one is already under way.
    public mutating func start(_ op: CLIOp, _ args: CLIArgs) -> [Effect] {
        guard !isBusy else { return [] }
        // `unlock` and `settings set` always may ask for Touch ID; `unlock` under Off answers at once without it.
        let prompts = op == .unlock || op == .settingsSet
        let request = CLIRequest(v: CLICodec.version, op: op, interactive: prompts, args: args)
        // Checked as it would go out at its longest (a question may carry the new-conversation flag; the Touch ID
        // resend only turns `interactive` on), so a request that passes here can always be framed.
        var longest = request
        if op == .ask { longest.args.newChat = true }
        guard CLICodec.fits(longest) else {
            let message = op == .ask ? CLISessionText.questionTooLong : CLISessionText.commandTooLong
            return [.finished(.failed(CLIError(kind: .usage, message: message)))]
        }
        let touchIDOff = status?.unlockFor == CLIUnlockDuration.off.rawValue
        phase = op == .settingsSet || (op == .unlock && !touchIDOff) ? .touchID : .working
        if wire == .status {
            queued = request
            return []
        }
        return putOnWire(request)
    }

    /// Stops the person's request: one that's waiting is dropped; one that's out gets the cancel frame, and the next
    /// response ends it.
    public mutating func cancel() -> [Effect] {
        if queued != nil {
            queued = nil
            phase = .idle
            return [.finished(.stopped)]
        }
        guard isUserOnWire, !stopping else { return [] }
        stopping = true
        return [.sendCancel]
    }

    /// The next question starts a new conversation.
    public mutating func newConversation() {
        newChat = true
        noteDue = nil
        chosenNew = true
    }

    // MARK: The session's own status

    /// The keepalive: `status`, only when nothing else is out or waiting. It never starts Finances.
    public mutating func keepalive() -> [Effect] {
        guard isIdle else { return [] }
        wire = .status
        return [.send(Self.statusRequest, mayLaunch: false)]
    }

    // MARK: What happened

    /// The answer to the request on the wire.
    public mutating func received(_ response: CLIResponse) -> [Effect] {
        switch wire {
        case .none:
            return []
        case .status:
            wire = .none
            answered()
            if case .status(let s)? = response.data { status = s } else { status = nil }
            return sendQueued()
        case .user(let request):
            answered()
            if !stopping, !request.interactive, request.op.needsUnlock, response.error?.mayAskForTouchID == true {
                var again = request
                again.interactive = true
                wire = .user(again)
                phase = .touchID
                return [.send(again, mayLaunch: Self.mayLaunch(again))]
            }
            let stopped = stopping && response.data == nil
            return end(stopped ? .stopped : .response(response))
        }
    }

    /// The engine made a new connection, for the request on the wire. `fresh`: nothing was listening at first, so the
    /// Finances it reached started since the last one. A question waiting for it says its note now.
    public mutating func connected(fresh: Bool) -> [Effect] {
        linked = true
        if fresh, heard, !chosenNew { noteDue = .restarted }
        guard case .user(let request) = wire, request.op == .ask else { return [] }
        return goingOut()
    }

    /// The request on the wire failed: Finances couldn't be reached, or the connection broke (report that with
    /// `connectionLost` first).
    public mutating func failed(_ error: CLIError) -> [Effect] {
        switch wire {
        case .none:
            return []
        case .status:
            wire = .none
            problem = error
            return sendQueued()
        case .user(let request):
            unsent(request)
            return end(.failed(error))
        }
    }

    /// Finances isn't running, and the request on the wire may not start it: the session's own `status`, or `lock`.
    public mutating func notRunning() -> [Effect] {
        running = false
        problem = nil
        if noteDue == .lost { noteDue = .restarted }   // it went away after all
        switch wire {
        case .none:
            return []
        case .status:
            wire = .none
            return sendQueued()
        case .user(let request):
            unsent(request)
            return end(.notRunning)
        }
    }

    /// The person's request was stopped before it went out, while Finances was still being reached.
    public mutating func notSent() -> [Effect] {
        guard case .user(let request) = wire else { return [] }
        unsent(request)
        wire = .none
        return [finish(.stopped)]
    }

    /// The connection closed: the app's conversation went with it. `appClosed`: Finances' side closed it (it quit or
    /// restarted); otherwise it broke here (no answer in time, an answer that couldn't be read).
    public mutating func connectionLost(appClosed: Bool) {
        linked = false
        newChat = true
        guard heard, !chosenNew else { return }
        if appClosed || noteDue == .restarted { noteDue = .restarted } else { noteDue = .lost }
    }

    private mutating func sendQueued() -> [Effect] {
        guard let request = queued else { return [] }
        queued = nil
        return putOnWire(request)
    }

    /// Sends the person's request. A question learns here whether it starts a new conversation; its note is said as
    /// it goes out, now if there's a connection, else once `connected`.
    private mutating func putOnWire(_ request: CLIRequest) -> [Effect] {
        var request = request
        if request.op == .ask {
            if newChat { request.args.newChat = true }
            newChat = false
        }
        wire = .user(request)
        let note = request.op == .ask && linked ? goingOut() : []
        return note + [.send(request, mayLaunch: Self.mayLaunch(request))]
    }

    /// A question is going out: the note it owes, once.
    private mutating func goingOut() -> [Effect] {
        defer { noteDue = nil; chosenNew = false }
        guard let note = noteDue, !chosenNew else { return [] }
        return [.note(note.text)]
    }

    /// The person's request never reached the app: a question it was to start a conversation leaves that to the next.
    private mutating func unsent(_ request: CLIRequest) {
        if request.op == .ask, request.args.newChat == true { newChat = true }
    }

    /// The person's request is over; the status follows, as after every request.
    private mutating func end(_ outcome: Outcome) -> [Effect] {
        wire = .status
        return [finish(outcome), .send(Self.statusRequest, mayLaunch: false)]
    }

    private mutating func finish(_ outcome: Outcome) -> Effect {
        stopping = false
        phase = .idle
        return .finished(outcome)
    }

    private mutating func answered() {
        heard = true
        running = true
        problem = nil
    }

    /// `lock` never starts Finances: not running, it's already locked. Everything else may.
    private static func mayLaunch(_ request: CLIRequest) -> Bool {
        request.op != .lock
    }
}
