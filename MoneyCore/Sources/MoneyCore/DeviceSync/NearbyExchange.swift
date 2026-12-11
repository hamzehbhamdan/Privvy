import Foundation
import Network
import os
import Synchronization

private let log = Logger(subsystem: "com.example.money", category: "devicesync")

/// The first frame each side sends: who it is.
public struct NearbyHello: Codable, Sendable, Equatable {
    public static let currentProtocolVersion = 1

    public var deviceID: String
    public var role: DeviceRole
    public var protocolVersion = NearbyHello.currentProtocolVersion

    public init(deviceID: String, role: DeviceRole, protocolVersion: Int = NearbyHello.currentProtocolVersion) {
        self.deviceID = deviceID
        self.role = role
        self.protocolVersion = protocolVersion
    }

    func encoded() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return try encoder.encode(self)
    }

    static func decoded(from data: Data) throws -> NearbyHello {
        guard let hello = try? JSONDecoder().decode(NearbyHello.self, from: data) else { throw DeviceSyncError.malformed }
        return hello
    }
}

/// A frame is a 4-byte big-endian length followed by that many bytes, at most 64 MiB. The length is checked before
/// anything is read or allocated for the payload.
enum NearbyFrame {
    static let headerByteCount = 4
    static let maxPayloadBytes = 64 * 1024 * 1024
    static let maxHelloBytes = 64 * 1024

    static func header(for count: Int) throws -> Data {
        guard count >= 0, count <= maxPayloadBytes else { throw DeviceSyncError.malformed }
        let length = UInt32(count).bigEndian
        return withUnsafeBytes(of: length) { Data($0) }
    }

    static func payloadLength(header: Data, limit: Int = maxPayloadBytes) throws -> Int {
        guard header.count == headerByteCount else { throw DeviceSyncError.malformed }
        let length = header.reduce(0) { ($0 << 8) | Int($1) }
        guard length <= min(limit, maxPayloadBytes) else { throw DeviceSyncError.malformed }
        return length
    }
}

// MARK: - Channel

/// Frames over one `NWConnection`, with async calls that always return: if the task is cancelled or the connection is
/// closed, a pending call throws instead of waiting on a callback.
final class NearbyChannel: Sendable {
    let connection: NWConnection
    private let queue: DispatchQueue
    private let gate: StartGate
    private let answered = Mutex(false)
    private let ending = Mutex<NWError?>(nil)

    init(_ connection: NWConnection) {
        let queue = DispatchQueue(label: "com.example.money.devicesync.nearby")
        self.connection = connection
        self.queue = queue
        self.gate = StartGate(queue: queue)
    }

    static let defaultOpenTimeout: Duration = .seconds(20)

    /// The other end answered at all: the handshake finished, or it failed in a way only a peer that's there causes
    /// (it refused the TLS handshake, or reset the connection). A refused or unreachable port, or silence, isn't an
    /// answer. Tells a stale pairing code (the Mac is there, and refuses the old key) from a Mac that isn't there.
    var peerAnswered: Bool { answered.withLock { $0 } }
    /// The error the connection ended with while opening, if it did: for tests to say what happened.
    var openError: NWError? { ending.withLock { $0 } }

    /// Whether a connection that ended in `error` reached a peer that answered.
    static func isAnswer(_ error: NWError) -> Bool {
        switch error {
        case .tls: true
        case .posix(let code): [.ECONNRESET, .ECONNABORTED, .EPIPE].contains(code)
        default: false
        }
    }

    /// Starts the connection and waits, up to `timeout`, until it is ready. A connection that fails or starts waiting
    /// (a refused port, a failed handshake), or that was closed before it started, throws `.connectionFailed` at once
    /// rather than retrying; one still not ready at `timeout` is closed and throws `.timedOut`.
    func open(timeout: Duration = NearbyClient.defaultTimeout) async throws {
        try await withDeadline(timeout, onTimeout: { [self] in close() }) { [self] in
            try await callback { [connection, queue, gate] finish in
                connection.stateUpdateHandler = { [weak connection, weak self] state in
                    switch state {
                    case .ready:
                        self?.answered.withLock { $0 = true }
                        finish(.success(()))
                    case .waiting(let error), .failed(let error):
                        self?.ending.withLock { $0 = error }
                        if Self.isAnswer(error) { self?.answered.withLock { $0 = true } }
                        finish(.failure(DeviceSyncError.connectionFailed))
                        connection?.cancel()
                    case .cancelled:
                        finish(.failure(DeviceSyncError.connectionFailed))
                    default:
                        break
                    }
                }
                gate.start({ connection.start(queue: queue) },
                           instead: { finish(.failure(DeviceSyncError.connectionFailed)) })
            }
        }
    }

    func sendFrame(_ payload: Data) async throws {
        try await sendRaw(try NearbyFrame.header(for: payload.count))
        if !payload.isEmpty { try await sendRaw(payload) }
    }

    func sendRaw(_ data: Data) async throws {
        try await callback { [connection] finish in
            connection.send(content: data, completion: .contentProcessed { error in
                finish(error == nil ? .success(()) : .failure(DeviceSyncError.connectionFailed))
            })
        }
    }

    func receiveFrame(limit: Int = NearbyFrame.maxPayloadBytes) async throws -> Data {
        let header = try await receive(exactly: NearbyFrame.headerByteCount)
        let length = try NearbyFrame.payloadLength(header: header, limit: limit)
        return try await receive(exactly: length)
    }

    /// Exactly `count` bytes, or an error if the connection ends or fails first.
    private func receive(exactly count: Int) async throws -> Data {
        if count == 0 { return Data() }
        return try await callback { [connection] finish in
            connection.receive(minimumIncompleteLength: count, maximumLength: count) { content, _, _, error in
                if error == nil, let content, content.count == count {
                    finish(.success(content))
                } else {
                    finish(.failure(DeviceSyncError.connectionFailed))
                }
            }
        }
    }

    /// Cancels the connection, on its queue. A channel closed before `open()` is never started.
    func close() {
        gate.cancel { [connection] in connection.cancel() }
    }

    /// Bridges one Network.framework callback to async. Cancelling the task closes the connection and throws at once.
    private func callback<T: Sendable>(_ start: (_ finish: @escaping @Sendable (Result<T, any Error>) -> Void) -> Void)
        async throws -> T {
        let once = ResumeOnce<T>()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                once.arm(continuation)
                start { once.finish($0) }
            }
        } onCancel: { [self] in
            once.finish(.failure(CancellationError()))
            close()
        }
    }
}

// MARK: - Frames after the handshake

/// One connection's hellos and bundles once TLS is up: framed as they are (the pairing's sessions), or sealed by the
/// post-quantum inner layer first (the group's, `NearbyInner`). The pairing's sessions are byte for byte as they were.
enum NearbyWire: Sendable {
    case plain(NearbyChannel)
    case inner(NearbyChannel, LockedInnerChannel)

    /// What a session runs once the handshake and the suite check are done, to make its wire.
    typealias Setup = @Sendable (NearbyChannel) async throws -> NearbyWire

    /// The device ID the peer bound itself to in the inner layer's offer or reply; nil on the pairing's sessions.
    var peerID: SyncDeviceID? {
        switch self {
        case .plain: nil
        case .inner(_, let inner): inner.peer
        }
    }

    /// Sends `body` as one frame; sealed as `kind` on the inner layer.
    func send(_ kind: UInt8, _ body: Data) async throws {
        switch self {
        case .plain(let channel):
            try await channel.sendFrame(body)
        case .inner(let channel, let inner):
            try await channel.sendFrame(try inner.seal(kind: kind, body))
        }
    }

    /// The next frame, of at most `limit` bytes of body. On the inner layer it must open and be of `kind`: a frame that
    /// doesn't open is `.forged`, one of another kind `.malformed`.
    func receive(_ kind: UInt8, limit: Int) async throws -> Data {
        switch self {
        case .plain(let channel):
            return try await channel.receiveFrame(limit: limit)
        case .inner(let channel, let inner):
            let sealedLimit = min(limit + NearbyInnerChannel.overhead, NearbyFrame.maxPayloadBytes)
            let frame = try await channel.receiveFrame(limit: sealedLimit)
            let opened = try inner.open(frame)
            guard opened.kind == kind else { throw DeviceSyncError.malformed }
            return opened.body
        }
    }

    /// The offer and the reply are read up to `NearbyInner.maxReadBytes`, not their version-2 sizes: a longer message from
    /// a newer version reaches the parser's version check and says "update". Version 2 stays exact in the parser.
    ///
    /// The listener's side of the inner layer, right after the suite check: sends a fresh offer as `me`, reads the
    /// reply, and keys the channel (the MAC is checked before anything is decapsulated). The offer's key pair goes when
    /// this returns.
    static func listen(_ channel: NearbyChannel, me: SyncDeviceID, keys: NearbySessionKeys) async throws -> NearbyWire {
        guard let exporter = NearbyTLS.exporter(channel.connection) else { throw DeviceSyncError.connectionFailed }
        let offer = try NearbyInner.Offer(me: me)
        try await channel.sendFrame(offer.message)
        let reply = try await channel.receiveFrame(limit: NearbyInner.maxReadBytes)
        return .inner(channel, LockedInnerChannel(try offer.accept(reply, keys: keys, exporter: exporter)))
    }

    /// The connector's side: reads the listener's offer, replies as `me`, and keys the channel.
    static func connect(_ channel: NearbyChannel, me: SyncDeviceID, keys: NearbySessionKeys) async throws -> NearbyWire {
        guard let exporter = NearbyTLS.exporter(channel.connection) else { throw DeviceSyncError.connectionFailed }
        let offer = try await channel.receiveFrame(limit: NearbyInner.maxReadBytes)
        let (reply, inner) = try NearbyInner.connect(offer: offer, me: me, keys: keys, exporter: exporter)
        try await channel.sendFrame(reply)
        return .inner(channel, LockedInnerChannel(inner))
    }
}

/// One `NearbyInnerChannel` shared by a session's sending and receiving tasks (a bundle goes out while the other comes
/// in): each call holds the lock while it seals or opens, so the counters stay exact. Prints nothing of the keys.
final class LockedInnerChannel: Sendable {
    private let channel: Mutex<NearbyInnerChannel>
    let peer: SyncDeviceID

    init(_ channel: NearbyInnerChannel) {
        self.peer = channel.peer
        self.channel = Mutex(channel)
    }

    func seal(kind: UInt8, _ body: Data) throws -> Data {
        try channel.withLock { try $0.seal(kind: kind, body) }
    }

    func open(_ frame: Data) throws -> (kind: UInt8, body: Data) {
        try channel.withLock { try $0.open(frame) }
    }
}

/// Starts and cancels one `NWConnection` or `NWListener`, always on its serial queue, and never starts one that was
/// cancelled first. On macOS 27.2, an object cancelled before `start(queue:)` sometimes reports no state at all, ever
/// (0.3–1.6% of the time in our probes, more under load), so anything waiting on its state would wait forever. Started
/// first and then cancelled, it reported `.cancelled` every time (no misses in 4,000 listeners and 4,000 connections).
private final class StartGate: Sendable {
    private let queue: DispatchQueue
    /// Only read or written on `queue`; the mutex just makes that checkable.
    private let cancelled = Mutex(false)

    init(queue: DispatchQueue) {
        self.queue = queue
    }

    /// Runs `start` on the queue, or `instead` if `cancel` got there first.
    func start(_ start: @escaping @Sendable () -> Void, instead: @escaping @Sendable () -> Void) {
        queue.async { [self] in
            if cancelled.withLock({ $0 }) { instead() } else { start() }
        }
    }

    /// Runs `cancel` on the queue; any `start` after it runs its `instead`.
    func cancel(_ cancel: @escaping @Sendable () -> Void) {
        queue.async { [self] in
            cancelled.withLock { $0 = true }
            cancel()
        }
    }
}

/// An `NWListener` that is only ever started and cancelled through a `StartGate`.
final class ListenerHandle: Sendable {
    let listener: NWListener
    private let queue: DispatchQueue
    private let gate: StartGate

    init(_ listener: NWListener, queue: DispatchQueue) {
        self.listener = listener
        self.queue = queue
        self.gate = StartGate(queue: queue)
    }

    /// Starts the listener on its queue, running `willStart` just before; if `cancel()` came first, runs `instead`.
    func start(willStart: @escaping @Sendable () -> Void, instead: @escaping @Sendable () -> Void) {
        gate.start({ [listener, queue] in
            willStart()
            listener.start(queue: queue)
        }, instead: instead)
    }

    func cancel() {
        gate.cancel { [listener] in listener.cancel() }
    }
}

/// Resumes a continuation exactly once, with whichever result comes first.
final class ResumeOnce<T: Sendable>: Sendable {
    private enum State {
        case idle
        case armed(CheckedContinuation<T, any Error>)
        case early(Result<T, any Error>)
        case done
    }

    private let state = Mutex<State>(.idle)

    func arm(_ continuation: CheckedContinuation<T, any Error>) {
        let early: Result<T, any Error>? = state.withLock { s in
            if case .early(let result) = s {
                s = .done
                return result
            }
            s = .armed(continuation)
            return nil
        }
        if let early { continuation.resume(with: early) }
    }

    func finish(_ result: Result<T, any Error>) {
        let continuation: CheckedContinuation<T, any Error>? = state.withLock { s in
            switch s {
            case .idle:
                s = .early(result)
                return nil
            case .armed(let c):
                s = .done
                return c
            case .early, .done:
                return nil
            }
        }
        continuation?.resume(with: result)
    }
}

/// Runs `work`, giving up after `limit`: then `onTimeout` runs (closing the connection) and `.timedOut` is thrown.
func withDeadline<T: Sendable>(_ limit: Duration, onTimeout: @escaping @Sendable () -> Void,
                               _ work: @escaping @Sendable () async throws -> T) async throws -> T {
    try await withThrowingTaskGroup(of: T?.self) { group in
        group.addTask { try await work() }
        group.addTask {
            try await Task.sleep(for: limit)
            return nil
        }
        defer { group.cancelAll() }
        guard let first = try await group.next(), let value = first else {
            onTimeout()
            throw DeviceSyncError.timedOut
        }
        return value
    }
}

private func milliseconds(since start: ContinuousClock.Instant) -> Int {
    Int((ContinuousClock.now - start) / .milliseconds(1))
}

// MARK: - Mac side

/// The Mac's side of Nearby. It advertises the paired Bonjour service and, for each connection:
/// 1. within `handshakeTimeout` (5 s): completes the ECDHE-PSK handshake, checks the negotiated suite, (on the group's
///    keys) runs the post-quantum inner layer, reads the peer's hello and refuses it unless it speaks this protocol
///    version, says it's a phone and `acceptPeer` agrees, so a refused peer gets nothing and `outgoing()` is never
///    called for it;
/// 2. within `sessionTimeout`: sends the Mac's hello, then the bundle from `outgoing()`, while reading the phone's
///    bundle;
/// 3. frees the connection's slot, then hands the phone's hello and bundle to `onReceive`, only once the bundle frame
///    arrived whole.
///
/// At most `maxSessions` connections are open at once. When all are taken, the oldest one that `acceptPeer` hasn't
/// accepted yet is dropped to make room, so idle connections, or ones that hold the key but aren't the paired phone,
/// can't lock the paired phone out.
public final class NearbyListener: @unchecked Sendable {
    enum SessionOutcome: Sendable, Equatable {
        case delivered
        case refused
        case failed
    }

    static let maxSessions = 8
    static let defaultHandshakeTimeout: Duration = .seconds(5)
    static let defaultReadyTimeout: Duration = .seconds(10)

    /// For tests: `afterSwap` runs once, in the next `start()`, after its listener became current and before it is
    /// started; `neverStart` leaves new listeners unstarted, as if Network.framework never reported a state for them.
    struct TestHooks: Sendable {
        var afterSwap: (@Sendable () async -> Void)?
        var neverStart = false
    }
    let testHooks = Mutex(TestHooks())

    /// What a peer's hello leads to once it was let in: the hand-over of its bundle, which knows who the peer is.
    typealias Delivery = @Sendable (Data) async -> Void
    /// Reads a peer's hello and decides: nil to refuse it, else what delivers its bundle. The second argument is the
    /// device the peer bound itself to in the inner layer (nil on the pairing's sessions). Throws if the hello can't be
    /// read or names another device than that one (the session then fails rather than is refused).
    typealias Admit = @Sendable (Data, SyncDeviceID?) async throws -> Delivery?

    private let auth: NearbyAuth
    /// Makes each session's wire after the suite check: plain for the pairing, the inner layer for the group's keys.
    private let secure: NearbyWire.Setup
    /// This side's hello, as sent; nil if it couldn't be encoded (sessions then fail).
    private let ownHello: Data?
    private let admit: Admit
    private let outgoing: @Sendable () async -> Data
    private let sessionTimeout: Duration
    private let handshakeTimeout: Duration
    private let readyTimeout: Duration
    private let onSessionEnd: @Sendable (SessionOutcome) -> Void
    private let onFailure: @Sendable () -> Void
    private let queue = DispatchQueue(label: "com.example.money.devicesync.listener")
    private let state = Mutex(Running())

    private struct Session {
        let channel: NearbyChannel
        let order: Int
        /// Set once `acceptPeer` agreed; from then on the session can't be evicted.
        var accepted = false
    }

    private struct Running {
        var listener: ListenerHandle?
        var sessions: [UUID: Session] = [:]
        var generation = 0
        var accepted = 0
        /// Listeners `start` started that haven't reported `.cancelled` yet.
        var live = 0
    }

    /// - Parameters:
    ///   - acceptPeer: whether this phone may sync. Called after its hello, before anything is sent to it; the app
    ///     binds the listener to the one paired phone here. It runs within the handshake deadline: if that passes, its
    ///     task is cancelled, so `acceptPeer` should honour cancellation (like `outgoing`), or the session waits for it
    ///     to return.
    ///   - outgoing: builds the Mac's bundle, once per accepted phone. If the session times out or the listener stops,
    ///     its task is cancelled; `outgoing` should honour cancellation, or the session waits for it to return.
    ///   - onReceive: gets the phone's hello and bundle once the bundle arrived whole. The connection's slot is already
    ///     free by then, so a slow merge doesn't hold one.
    ///   - sessionTimeout: bounds each accepted connection's exchange, so a stalled phone can't hold one open.
    ///   - onFailure: the running listener failed after it was ready (the network went away, say). It has stopped and
    ///     advertises nothing; call `start()` again. Called once per failure, on the listener's queue. A failure before
    ///     it was ready is reported by `start()` throwing instead.
    public convenience init(pairing: NearbyPairing, hello: NearbyHello,
                            acceptPeer: @escaping @Sendable (NearbyHello) async -> Bool,
                            outgoing: @escaping @Sendable () async -> Data,
                            onReceive: @escaping @Sendable (NearbyHello, Data) async -> Void,
                            sessionTimeout: Duration = .seconds(60),
                            onFailure: @escaping @Sendable () -> Void = {}) {
        self.init(pairing: pairing, hello: hello, acceptPeer: acceptPeer, outgoing: outgoing, onReceive: onReceive,
                  sessionTimeout: sessionTimeout, handshakeTimeout: Self.defaultHandshakeTimeout, onSessionEnd: { _ in },
                  onFailure: onFailure)
    }

    /// A listener keyed with the group's keys for one epoch. It advertises the group's service name. Inside each TLS
    /// session it runs the post-quantum inner layer (`NearbyInner`) as `hello.deviceID` before anything else, and every
    /// frame after it is sealed. It drops any peer whose reply doesn't check out, whose hello names another device than
    /// its reply, or whose hello isn't a member's as the roster lists it (or is this device's own), before it reads or
    /// sends anything else; `acceptPeer` then decides among the members. Otherwise as the pairing's listener, with the
    /// same timing: the inner layer fits in the handshake deadline.
    public convenience init(keys: NearbySessionKeys, hello: NearbySessionHello,
                            acceptPeer: @escaping @Sendable (NearbySessionHello) async -> Bool,
                            outgoing: @escaping @Sendable () async -> Data,
                            onReceive: @escaping @Sendable (NearbySessionHello, Data) async -> Void,
                            sessionTimeout: Duration = .seconds(60),
                            onFailure: @escaping @Sendable () -> Void = {}) {
        self.init(keys: keys, hello: hello, acceptPeer: acceptPeer, outgoing: outgoing, onReceive: onReceive,
                  sessionTimeout: sessionTimeout, handshakeTimeout: Self.defaultHandshakeTimeout, onSessionEnd: { _ in },
                  onFailure: onFailure)
    }

    convenience init(pairing: NearbyPairing, hello: NearbyHello,
                     acceptPeer: @escaping @Sendable (NearbyHello) async -> Bool,
                     outgoing: @escaping @Sendable () async -> Data,
                     onReceive: @escaping @Sendable (NearbyHello, Data) async -> Void, sessionTimeout: Duration,
                     handshakeTimeout: Duration, readyTimeout: Duration = NearbyListener.defaultReadyTimeout,
                     onSessionEnd: @escaping @Sendable (SessionOutcome) -> Void,
                     onFailure: @escaping @Sendable () -> Void = {}) {
        let admit: Admit = { bytes, _ in
            let peer = try NearbyHello.decoded(from: bytes)
            guard peer.protocolVersion == NearbyHello.currentProtocolVersion, peer.role == .phone,
                  await acceptPeer(peer) else { return nil }
            return { bundle in await onReceive(peer, bundle) }
        }
        self.init(auth: .legacy(pairing), secure: { .plain($0) }, ownHello: try? hello.encoded(), admit: admit,
                  outgoing: outgoing, sessionTimeout: sessionTimeout, handshakeTimeout: handshakeTimeout,
                  readyTimeout: readyTimeout, onSessionEnd: onSessionEnd, onFailure: onFailure)
    }

    convenience init(keys: NearbySessionKeys, hello: NearbySessionHello,
                     acceptPeer: @escaping @Sendable (NearbySessionHello) async -> Bool,
                     outgoing: @escaping @Sendable () async -> Data,
                     onReceive: @escaping @Sendable (NearbySessionHello, Data) async -> Void, sessionTimeout: Duration,
                     handshakeTimeout: Duration, readyTimeout: Duration = NearbyListener.defaultReadyTimeout,
                     onSessionEnd: @escaping @Sendable (SessionOutcome) -> Void,
                     onFailure: @escaping @Sendable () -> Void = {}) {
        let group = keys.group
        let ownDeviceID = hello.deviceID
        let admit: Admit = { bytes, boundID in
            let peer: NearbySessionHello
            do {
                peer = try NearbySessionHello(decoding: bytes)
            } catch DeviceSyncError.unsupportedVersion {
                return nil
            }
            // The inner layer bound the peer to the ID in its reply: a hello naming anyone else is forged.
            guard peer.deviceID == boundID else { throw DeviceSyncError.forged }
            guard peer.matches(group), peer.deviceID != ownDeviceID, await acceptPeer(peer) else { return nil }
            return { bundle in await onReceive(peer, bundle) }
        }
        let secure: NearbyWire.Setup = { try await NearbyWire.listen($0, me: ownDeviceID, keys: keys) }
        self.init(auth: .keys(keys), secure: secure, ownHello: hello.encoded(), admit: admit, outgoing: outgoing,
                  sessionTimeout: sessionTimeout, handshakeTimeout: handshakeTimeout, readyTimeout: readyTimeout,
                  onSessionEnd: onSessionEnd, onFailure: onFailure)
    }

    private init(auth: NearbyAuth, secure: @escaping NearbyWire.Setup, ownHello: Data?, admit: @escaping Admit,
                 outgoing: @escaping @Sendable () async -> Data, sessionTimeout: Duration, handshakeTimeout: Duration,
                 readyTimeout: Duration, onSessionEnd: @escaping @Sendable (SessionOutcome) -> Void,
                 onFailure: @escaping @Sendable () -> Void) {
        self.auth = auth
        self.secure = secure
        self.ownHello = ownHello
        self.admit = admit
        self.outgoing = outgoing
        self.sessionTimeout = sessionTimeout
        self.handshakeTimeout = handshakeTimeout
        self.readyTimeout = readyTimeout
        self.onSessionEnd = onSessionEnd
        self.onFailure = onFailure
    }

    deinit { stop() }

    /// Starts listening and publishes the pairing's Bonjour service on every interface, peer-to-peer Wi-Fi included.
    /// Returns the port. Calling it again replaces the running listener and drops its connections; if the new listener
    /// can't be created, the running one is left alone. Overlapping calls are safe: the last one to swap its listener in
    /// is the one left running. Throws `.connectionFailed`, and never waits forever, if the listener fails, isn't ready
    /// within 10 s, or is replaced or stopped before it is ready.
    public func start() async throws -> NWEndpoint.Port {
        try await start(advertise: true)
    }

    /// `advertise: false` is for tests only: nothing is published and only the loopback interface is used, so the
    /// local network is never touched.
    func start(advertise: Bool) async throws -> NWEndpoint.Port {
        let parameters = auth.parameters()
        if !advertise { parameters.requiredInterfaceType = .loopback }
        let listener: NWListener
        do { listener = try NWListener(using: parameters) } catch { throw DeviceSyncError.connectionFailed }
        if advertise { listener.service = NWListener.Service(name: auth.serviceName, type: NearbyTLS.serviceType) }
        let handle = ListenerHandle(listener, queue: queue)

        // The new listener goes in and the old one comes out in one step, so no overlap of starts and stops can leave
        // a listener running (and advertising) that nothing refers to any more.
        let (generation, previous, dropped) = state.withLock { s in
            s.generation += 1
            let previous = s.listener
            let dropped = s.sessions.values.map(\.channel)
            s.listener = handle
            s.sessions = [:]
            return (s.generation, previous, dropped)
        }
        previous?.cancel()
        dropped.forEach { $0.close() }

        // Every terminal state ends the wait below. A newer `start()` or a `stop()` may cancel this listener at any
        // point from here on; if that happens before it starts, it is never started and the wait ends at once.
        let once = ResumeOnce<Void>()
        let wasReady = Mutex(false)
        listener.newConnectionHandler = { [weak self] connection in
            self?.accept(connection, generation: generation)
        }
        listener.stateUpdateHandler = { [weak self, weak listener] state in
            switch state {
            case .ready:
                wasReady.withLock { $0 = true }
                once.finish(.success(()))
            case .waiting, .failed:
                once.finish(.failure(DeviceSyncError.connectionFailed))
                listener?.cancel()
                if let self, Self.reportsFailure(state, wasReady: wasReady.withLock { $0 }, isCurrent: self.isCurrent(generation)) {
                    self.listenerFailed(generation: generation)
                }
            case .cancelled:
                once.finish(.failure(DeviceSyncError.connectionFailed))
                self?.state.withLock { $0.live -= 1 }
            default:
                break
            }
        }
        if let hook = testHooks.withLock({ $0.afterSwap.take() }) { await hook() }
        if !testHooks.withLock({ $0.neverStart }) {
            handle.start(willStart: { [weak self] in self?.state.withLock { $0.live += 1 } },
                         instead: { once.finish(.failure(DeviceSyncError.connectionFailed)) })
        }

        // Bounded too, in case Network.framework never reports a state.
        do {
            try await withDeadline(readyTimeout, onTimeout: { handle.cancel() }) {
                try await withTaskCancellationHandler {
                    try await withCheckedThrowingContinuation { once.arm($0) }
                } onCancel: {
                    once.finish(.failure(CancellationError()))
                    handle.cancel()
                }
            }
        } catch {
            abandon(handle)
            throw DeviceSyncError.connectionFailed
        }
        // Replaced or stopped while it was starting: cancel it rather than hand back a listener that isn't current.
        guard let port = listener.port, isCurrent(generation) else {
            abandon(handle)
            throw DeviceSyncError.connectionFailed
        }
        return port
    }

    /// Whether a listener's state is a failure to report through `onFailure`: it failed (or is stuck waiting for a
    /// network) after it was ready, and it's still the current listener.
    static func reportsFailure(_ state: NWListener.State, wasReady: Bool, isCurrent: Bool) -> Bool {
        switch state {
        case .waiting, .failed: wasReady && isCurrent
        default: false
        }
    }

    /// The current listener failed after it was ready: everything of it goes, then the owner is told.
    private func listenerFailed(generation: Int) {
        if tearDown(where: { _, current in current == generation }) { onFailure() }
    }

    /// For tests: as if the current listener had failed after it was ready.
    func currentListenerFailedForTests() {
        listenerFailed(generation: state.withLock { $0.generation })
    }

    /// Stops advertising and drops every open connection. A session already past its last network step may still
    /// deliver once, if `stop()` lands just as it hands its bundle to `onReceive`; nothing is delivered after that.
    public func stop() {
        tearDown(where: { _, _ in true })
    }

    /// What a failed `start()` runs for the listener it created: it cancels that listener and, only if it is still the
    /// current one, everything else too. A newer `start()` that has replaced it keeps running.
    func abandon(_ listener: ListenerHandle) {
        listener.cancel()
        tearDown(where: { current, _ in current === listener })
    }

    /// Tears down the current listener and its sessions if `isTarget` (given the current listener and generation)
    /// says so. True if it did.
    @discardableResult
    private func tearDown(where isTarget: (ListenerHandle?, Int) -> Bool) -> Bool {
        let (target, listener, sessions): (Bool, ListenerHandle?, [NearbyChannel]) = state.withLock { s in
            guard isTarget(s.listener, s.generation) else { return (false, nil, []) }
            defer {
                s.listener = nil
                s.sessions = [:]
                s.generation += 1
            }
            return (true, s.listener, s.sessions.values.map(\.channel))
        }
        listener?.cancel()
        sessions.forEach { $0.close() }
        return target
    }

    /// The Bonjour name this listener publishes, for tests.
    var advertisedServiceName: String { auth.serviceName }

    /// Open sessions, for tests.
    var sessionCount: Int { state.withLock { $0.sessions.count } }

    /// Listeners started and not yet cancelled, the current one included, for tests.
    var liveListenerCount: Int { state.withLock { $0.live } }

    /// The current listener's port, for tests.
    var currentPort: NWEndpoint.Port? { state.withLock { $0.listener?.listener.port } }

    /// Admits a new connection. At the cap, the oldest connection that `acceptPeer` hasn't accepted makes room; if every
    /// slot holds an accepted session (only the paired phone can get that far), the newcomer is refused.
    private func accept(_ connection: NWConnection, generation: Int) {
        let id = UUID()
        let channel = NearbyChannel(connection)
        let (admitted, evicted): (Bool, NearbyChannel?) = state.withLock { s in
            guard s.generation == generation else { return (false, nil) }
            var evicted: NearbyChannel?
            if s.sessions.count >= Self.maxSessions {
                guard let oldest = s.sessions.filter({ !$0.value.accepted })
                    .min(by: { $0.value.order < $1.value.order }) else { return (false, nil) }
                s.sessions.removeValue(forKey: oldest.key)
                evicted = oldest.value.channel
            }
            s.accepted += 1
            s.sessions[id] = Session(channel: channel, order: s.accepted)
            return (true, evicted)
        }
        evicted?.close()
        guard admitted else {
            connection.cancel()
            return
        }
        Task {
            let outcome = await self.serve(channel, id: id, generation: generation)
            self.state.withLock { _ = $0.sessions.removeValue(forKey: id) }
            self.onSessionEnd(outcome)
        }
    }

    /// Marks a session as accepted by `acceptPeer`, so it can't be evicted; false if it was evicted or the listener
    /// stopped meanwhile.
    private func markAccepted(_ id: UUID) -> Bool {
        state.withLock { s in
            guard s.sessions[id] != nil else { return false }
            s.sessions[id]?.accepted = true
            return true
        }
    }

    /// Frees a finished session's slot; true if the listener that admitted it is still the current one.
    private func release(_ id: UUID, generation: Int) -> Bool {
        state.withLock { s in
            s.sessions.removeValue(forKey: id)
            return s.generation == generation
        }
    }

    private func isCurrent(_ generation: Int) -> Bool {
        state.withLock { $0.generation == generation }
    }

    private enum Admission: Sendable {
        case refused
        case accepted(Delivery, NearbyWire)
    }

    private struct Received: Sendable {
        let bundle: Data
        /// Nil when the Mac's reply didn't get through.
        let sentBytes: Int?
    }

    private func serve(_ channel: NearbyChannel, id: UUID, generation: Int) async -> SessionOutcome {
        let started = ContinuousClock.now
        let ownHello = self.ownHello
        let secure = self.secure
        let admit = self.admit
        let outgoing = self.outgoing
        let handshakeTimeout = self.handshakeTimeout

        // 1. Handshake, suite check, the inner layer (on the group's keys), the phone's hello and `acceptPeer`, all on
        //    the short handshake clock. Until `acceptPeer` agrees, the session can still be evicted to make room.
        let admission: Admission
        do {
            admission = try await withDeadline(handshakeTimeout, onTimeout: { channel.close() }) {
                try await channel.open(timeout: handshakeTimeout)
                try NearbyTLS.requireForwardSecrecy(channel.connection)
                let wire = try await secure(channel)
                let peer = try await wire.receive(NearbyInner.Kind.hello, limit: NearbyFrame.maxHelloBytes)
                guard let delivery = try await admit(peer, wire.peerID) else { return .refused }
                return .accepted(delivery, wire)
            }
        } catch {
            channel.close()
            log.notice("Nearby connection dropped before it was accepted, after \(milliseconds(since: started)) ms")
            return .failed
        }
        guard case .accepted(let deliver, let wire) = admission else {
            channel.close()
            log.notice("Nearby session refused: the peer isn't an accepted member or speaks another version")
            return .refused
        }
        guard markAccepted(id) else {
            channel.close()
            return .failed
        }

        // 2. Both bundles.
        let received: Received
        do {
            received = try await withDeadline(sessionTimeout, onTimeout: { channel.close() }) {
                guard let ownHello else { throw DeviceSyncError.malformed }
                try await wire.send(NearbyInner.Kind.hello, ownHello)
                async let sent: Int = {
                    let bundle = await outgoing()
                    try await wire.send(NearbyInner.Kind.bundle, bundle)
                    return bundle.count
                }()
                let bundle = try await wire.receive(NearbyInner.Kind.bundle, limit: NearbyFrame.maxPayloadBytes)
                // The phone's bundle arrived whole; deliver it even if the reply didn't get through.
                let sentBytes = try? await sent
                return Received(bundle: bundle, sentBytes: sentBytes)
            }
        } catch {
            channel.close()
            log.notice("Nearby session dropped after \(milliseconds(since: started)) ms")
            return .failed
        }
        channel.close()

        // 3. The frames are in hand: free the slot before the merge, however long that takes.
        guard release(id, generation: generation) else { return .failed }
        let receivedBytes = received.bundle.count
        if let sentBytes = received.sentBytes {
            log.info("Nearby session received \(receivedBytes) bytes, sent \(sentBytes) bytes in \(milliseconds(since: started)) ms")
        } else {
            log.notice("Nearby session received \(receivedBytes) bytes; reply failed after \(milliseconds(since: started)) ms")
        }
        await deliver(received.bundle)
        return .delivered
    }
}

// MARK: - Phone side

public enum NearbyClient {
    /// How long a keys-based exchange may take: the channel's open budget.
    public static let defaultTimeout: Duration = NearbyChannel.defaultOpenTimeout

    /// Connects to the paired Mac and swaps bundles. The phone sends its hello, checks the Mac's hello against the
    /// pairing (the QR code's device ID, the Mac role, this protocol version), and only then sends its bundle.
    ///
    /// Throws:
    /// - `.malformed` if `outgoing` is over 64 MiB, before any connection is made.
    /// - `.unsupportedVersion(v)` if the Mac speaks another protocol version.
    /// - `.noAnswer` if the Mac was there (its Bonjour service was seen while this ran, or it answered the handshake)
    ///   but no session finished: the handshake was refused (a pairing code the Mac has replaced) or stalled, it
    ///   negotiated anything but the forward-secret suite, the peer isn't the paired Mac, or the connection dropped.
    /// - `.timedOut` if the exchange doesn't finish within `timeout` and the Mac was never seen.
    /// - `.connectionFailed` otherwise: the Mac wasn't there (nothing listening, or unreachable).
    public static func exchange(pairing: NearbyPairing, endpoint: NWEndpoint, hello: NearbyHello, outgoing: Data,
                                timeout: Duration = .seconds(20)) async throws -> (NearbyHello, Data) {
        guard outgoing.count <= NearbyFrame.maxPayloadBytes, let ownHello = try? hello.encoded() else {
            throw DeviceSyncError.malformed
        }
        return try await run(auth: .legacy(pairing), secure: { .plain($0) }, endpoint: endpoint, ownHello: ownHello,
                             outgoing: outgoing, timeout: timeout) { bytes, _ in
            let peer = try NearbyHello.decoded(from: bytes)
            guard peer.protocolVersion == NearbyHello.currentProtocolVersion else {
                throw DeviceSyncError.unsupportedVersion(peer.protocolVersion)
            }
            guard peer.role == .mac, peer.deviceID == pairing.macDeviceID else {
                throw DeviceSyncError.connectionFailed
            }
            return peer
        }
    }

    /// As `exchange(pairing:…)`, on the group's keys for one epoch, with the post-quantum inner layer inside the TLS:
    /// the phone answers the Mac's offer as `hello.deviceID`, and every frame after it is sealed. The Mac's hello must
    /// name the device its offer named and be a member's as the roster lists it (and not this device's own), else the
    /// phone sends nothing and the exchange fails as for any peer that isn't the group's. The listener's hello is read
    /// only after the handshake, the suite check and the inner layer.
    ///
    /// Throws as `exchange(pairing:…)` does: `.malformed` for an `outgoing` over 64 MiB less the inner layer's 17
    /// bytes, `.unsupportedVersion(v)` for an offer or hello of another version, `.noAnswer`, `.timedOut` or
    /// `.connectionFailed` for the rest.
    public static func exchange(keys: NearbySessionKeys, endpoint: NWEndpoint, hello: NearbySessionHello, outgoing: Data,
                                timeout: Duration = NearbyClient.defaultTimeout) async throws -> (NearbySessionHello, Data) {
        guard outgoing.count <= NearbyInner.maxBodyBytes else { throw DeviceSyncError.malformed }
        let group = keys.group
        let ownDeviceID = hello.deviceID
        let secure: NearbyWire.Setup = { try await NearbyWire.connect($0, me: ownDeviceID, keys: keys) }
        return try await run(auth: .keys(keys), secure: secure, endpoint: endpoint, ownHello: hello.encoded(),
                             outgoing: outgoing, timeout: timeout) { bytes, boundID in
            let peer = try NearbySessionHello(decoding: bytes)
            // The inner layer bound the Mac to the ID in its offer: a hello naming anyone else is forged.
            guard peer.deviceID == boundID else { throw DeviceSyncError.forged }
            guard peer.matches(group), peer.deviceID != ownDeviceID else { throw DeviceSyncError.connectionFailed }
            return peer
        }
    }

    /// The exchange both ways of keying share: connect, check the suite, `secure` the connection (the inner layer, on
    /// the group's keys), swap hellos (the peer's one is read and vetted by `vetPeer`, given the device the inner layer
    /// bound the peer to, which throws to refuse it), then swap bundles.
    private static func run<Peer: Sendable>(auth: NearbyAuth, secure: @escaping NearbyWire.Setup, endpoint: NWEndpoint,
                                            ownHello: Data, outgoing: Data, timeout: Duration,
                                            vetPeer: @escaping @Sendable (Data, SyncDeviceID?) throws -> Peer)
        async throws -> (Peer, Data) {
        let started = ContinuousClock.now
        let channel = NearbyChannel(NWConnection(to: endpoint, using: auth.parameters()))
        defer { channel.close() }
        // Looks for the Mac's Bonjour service while this runs, to tell a Mac that's there and doesn't answer from one
        // that isn't (a connection to a service that does resolve can still stall, as with a stale pairing code).
        let sighting = NearbySighting(endpoint, parameters: auth.parameters())
        defer { sighting?.stop() }
        func macSeen() -> Bool { channel.peerAnswered || sighting?.seen == true }
        do {
            let result = try await withDeadline(timeout, onTimeout: { channel.close() }) {
                try await channel.open(timeout: timeout)
                try NearbyTLS.requireForwardSecrecy(channel.connection)
                let wire = try await secure(channel)
                try await wire.send(NearbyInner.Kind.hello, ownHello)
                let peer = try vetPeer(try await wire.receive(NearbyInner.Kind.hello, limit: NearbyFrame.maxHelloBytes),
                                       wire.peerID)
                async let sent: Void = wire.send(NearbyInner.Kind.bundle, outgoing)
                let bundle = try await wire.receive(NearbyInner.Kind.bundle, limit: NearbyFrame.maxPayloadBytes)
                try await sent
                return (peer, bundle)
            }
            let sentBytes = outgoing.count
            let receivedBytes = result.1.count
            log.info("Nearby exchange sent \(sentBytes) bytes, received \(receivedBytes) bytes in \(milliseconds(since: started)) ms")
            return result
        } catch DeviceSyncError.timedOut {
            let failureCode = Self.code(Self.failure(.timedOut, macSeen: macSeen()))
            log.notice("Nearby exchange timed out after \(milliseconds(since: started)) ms, code \(failureCode)")
            throw Self.failure(.timedOut, macSeen: macSeen())
        } catch DeviceSyncError.unsupportedVersion(let version) {
            log.notice("Nearby exchange refused: the Mac speaks protocol version \(version)")
            throw DeviceSyncError.unsupportedVersion(version)
        } catch {
            let failureCode = Self.code(Self.failure(.connectionFailed, macSeen: macSeen()))
            log.notice("Nearby exchange failed after \(milliseconds(since: started)) ms, code \(failureCode)")
            throw Self.failure(.connectionFailed, macSeen: macSeen())
        }
    }

    /// What a failed exchange throws: once the Mac was seen (its service, or its answer to the handshake), a failure or
    /// a stall is `.noAnswer` ("pair again"); unseen, it stays "not found". Anything else passes through.
    static func failure(_ error: DeviceSyncError, macSeen: Bool) -> DeviceSyncError {
        switch error {
        case .connectionFailed, .timedOut: macSeen ? .noAnswer : error
        default: error
        }
    }

    /// The error's number, for the log.
    private static func code(_ error: DeviceSyncError) -> Int { (error as NSError).code }
}

/// Watches, while an exchange runs, for the paired Mac's Bonjour service (by the name in the QR code). Only for a
/// service endpoint: one given by address has nothing to browse for. Nothing is connected to and nothing is logged.
final class NearbySighting: Sendable {
    private let browser: NWBrowser
    private let saw = Mutex(false)

    init?(_ endpoint: NWEndpoint, parameters: NWParameters) {
        guard case let .service(name, type, domain, _) = endpoint else { return nil }
        browser = NWBrowser(for: .bonjour(type: type, domain: domain), using: parameters)
        browser.browseResultsChangedHandler = { [weak self] results, _ in
            let found = results.contains { result in
                if case let .service(found, _, _, _) = result.endpoint { found == name } else { false }
            }
            if found { self?.saw.withLock { $0 = true } }
        }
        browser.start(queue: DispatchQueue(label: "com.example.money.devicesync.sighting"))
    }

    /// The service was seen since this started.
    var seen: Bool { saw.withLock { $0 } }

    func stop() { browser.cancel() }
}
