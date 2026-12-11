// The session engine's rules for its requests, kept apart from the socket and the clock so they can be tested:
// - one request on the wire at a time: the person's request waits behind the session's own `status` rather than going
//   out after it, so Esc always reaches the request that's running;
// - the person's request goes out first with no prompt allowed; if the app answers with the plain locked refusal it
//   goes again, this time letting the app ask for Touch ID (`unlock` and `settings set` always ask);
// - after a stop, the one response that follows ends the request: an answer that won the race is shown as it is;
// - `status` after every request, and as the keepalive when the session is idle; neither ever starts Finances;
// - after a lost connection the next question starts a new conversation, saying so once.
// Pure: the engine performs the effects and reports back what happened.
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
    }

    public enum Phase: Equatable, Sendable {
        case idle, working, touchID
    }

    public static let restartedNote = "Finances restarted, so this is a new conversation."
    /// How long the session waits for the person before it sends `status` to keep the connection.
    public static let keepaliveInterval: Duration = .seconds(60)

    /// The app's last `status`, for the status line; nil until one came, or after one was refused.
    public private(set) var status: CLIStatus?
    /// False once the session's own `status` found Finances not running (or couldn't reach it), until it answers again.
    public private(set) var running = true
    /// What the person's request is waiting for.
    public private(set) var phase: Phase = .idle

    private enum Wire: Equatable, Sendable {
        case none, status, user(CLIRequest)
    }

    /// The one request out and not yet answered.
    private var wire: Wire = .none
    /// The person's request, waiting for the session's `status` on the wire.
    private var queued: CLIRequest?
    /// The cancel frame went out for the person's request on the wire.
    private var stopping = false
    /// The next question starts a new conversation.
    private var newChat = true
    /// The next question says the conversation started over.
    private var noteDue = false
    /// Finances has answered something this session.
    private var heard = false

    public init() {}

    /// The person's request is waiting or out.
    public var isBusy: Bool { queued != nil || isUserOnWire }
    /// Nothing is out and nothing waits: the keepalive may go.
    public var isIdle: Bool { wire == .none && queued == nil }
    /// Something is out, so the engine watches the connection for its answer.
    public var awaitingAnswer: Bool { wire != .none }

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
            heard = true
            running = true
            if case .status(let s)? = response.data { status = s } else { status = nil }
            return sendQueued()
        case .user(let request):
            heard = true
            running = true
            if !stopping, !request.interactive, request.op.needsUnlock, response.error?.mayAskForTouchID == true {
                var again = request
                again.interactive = true
                wire = .user(again)
                phase = .touchID
                return [.send(again, mayLaunch: true)]
            }
            let stopped = stopping && response.data == nil
            stopping = false
            phase = .idle
            wire = .status
            return [.finished(stopped ? .stopped : .response(response)), .send(Self.statusRequest, mayLaunch: false)]
        }
    }

    /// The request on the wire failed: Finances couldn't be reached, or the connection broke (report that with
    /// `connectionLost` first).
    public mutating func failed(_ error: CLIError) -> [Effect] {
        switch wire {
        case .none:
            return []
        case .status:
            wire = .none
            running = false
            return sendQueued()
        case .user:
            wire = .none
            stopping = false
            phase = .idle
            return [.finished(.failed(error))]
        }
    }

    /// The session's own `status` found Finances not running (it doesn't start it).
    public mutating func notRunning() -> [Effect] {
        guard wire == .status else { return [] }
        wire = .none
        running = false
        return sendQueued()
    }

    /// The connection closed: the app's conversation went with it.
    public mutating func connectionLost() {
        newChat = true
        if heard { noteDue = true }
    }

    private mutating func sendQueued() -> [Effect] {
        guard let request = queued else { return [] }
        queued = nil
        return putOnWire(request)
    }

    /// Sends the person's request. A question learns here, as it goes out, whether it starts a new conversation.
    private mutating func putOnWire(_ request: CLIRequest) -> [Effect] {
        var request = request
        var effects: [Effect] = []
        if request.op == .ask {
            if newChat { request.args.newChat = true }
            newChat = false
            if noteDue { effects.append(.note(Self.restartedNote)) }
            noteDue = false
        }
        wire = .user(request)
        return effects + [.send(request, mayLaunch: true)]
    }
}
