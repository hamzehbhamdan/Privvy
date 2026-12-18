import Foundation
import Network
import os
import Synchronization

private let log = Logger(subsystem: AppIdentity.main.baseID, category: "devicesync")

// MARK: - Channel

/// A join's messages over one TLS connection: each message is one `NearbyFrame` of at most 256 KiB. A longer one is
/// refused before it's sent, and before a byte of it is read.
struct NWJoinChannel: JoinChannel {
    let channel: NearbyChannel

    init(_ channel: NearbyChannel) {
        self.channel = channel
    }

    func send(_ d: Data) async throws {
        guard d.count <= JoinProtocol.maxMessageBytes else { throw DeviceSyncError.malformed }
        try await channel.sendFrame(d)
    }

    func receive(maxBytes: Int) async throws -> Data {
        try await channel.receiveFrame(limit: min(maxBytes, JoinProtocol.maxMessageBytes))
    }
}

// MARK: - The showing device

/// The showing device's side of a join over a direct connection: TLS keyed with the offer's `derive(secret, .joinTLS)`
/// and, with `advertise`, the Bonjour service `_finsync._tcp` under the offer's one-time name.
///
/// - **Handshakes:** each connection gets `handshakeTimeout` (5 s) to finish the ECDHE-PSK handshake on the
///   forward-secret suite. One that doesn't (another key, another suite, silence) is dropped then, so it never spends
///   the code. Handshakes run side by side, at most 8 connections at once; when all are taken, the oldest one still in
///   its handshake makes room, so idle sockets can't keep the scanner out.
/// - **Sessions:** a connection that finished its handshake gets a session (`JoinDriver.shower`), one at a time, in
///   the order they finished, each within `sessionTimeout` (150 s, as the scanner's). The first spends the code; every
///   later one is told "used".
/// - **Lifetime:** it keeps answering until the offer expires by `uptime` (this device's monotonic clock), so a scanner
///   after the first hears "used" rather than finding nothing. At expiry it stops listening and drops every connection
///   except a session still running on the code it spent, which runs to its end. `stop()` ends everything at once.
///
/// `onResult` is called exactly once for a listener whose `start` returned, on no particular thread:
/// - with the ending of the session that spent the code: its join, or why it failed (a connection that dropped or
///   stalled after its handshake is `.noAnswer`);
/// - else with what ended the listener: `.codeExpired` at expiry, `.connectionFailed` if the listener failed, or
///   `CancellationError` on `stop()`.
///
/// It's never called for a scanner told "used", nor for a connection that didn't finish its handshake.
///
/// Locking: every mutable value is in `state`, a `Mutex`, held only for short steps that never await and never call
/// out. `onResult`, closing connections, cancelling the listener and its tasks all happen after it's released. All else
/// is immutable and `Sendable`.
public final class JoinListener: @unchecked Sendable {
    /// The most connections open at once, the one in a session included.
    static let maxConnections = 8
    static let defaultHandshakeTimeout: Duration = .seconds(5)
    static let defaultSessionTimeout: Duration = .seconds(150)
    /// How long `start` waits for the listener to be ready.
    static let readyTimeout: Duration = .seconds(10)
    /// How often, at most, expiry is looked for. The offer refuses a late spend by itself; this only bounds how long
    /// the listener outlives its code.
    static let expiryCheck: Duration = .milliseconds(500)

    private let offer: JoinOffer
    private let side: JoinSide
    private let uptime: @Sendable () -> Duration
    private let onResult: @Sendable (Result<JoinResult, Error>) -> Void
    private let handshakeTimeout: Duration
    private let sessionTimeout: Duration
    private let queue = DispatchQueue(label: AppIdentity.main.named("devicesync.join"))
    /// Connections that finished their handshake, in order, for the one task that runs sessions.
    private let handshaken: AsyncStream<UUID>
    private let handshakenQueue: AsyncStream<UUID>.Continuation
    private let state = Mutex(State())

    private enum Phase {
        case idle, starting, listening
        /// No longer listening: the session that spent the code runs to its end, and its ending is the result.
        case finishing
        case ended
    }

    private struct Connection {
        let channel: NearbyChannel
        let order: Int
        /// Finished its handshake, so it holds the code's key: it's never dropped to make room.
        var handshaken = false
    }

    private struct State {
        var phase = Phase.idle
        var listener: ListenerHandle?
        var connections: [UUID: Connection] = [:]
        var arrivals = 0
        /// The session running now, and whether it spends the code.
        var session: (id: UUID, spends: Bool)?
        var reported = false
        var serving: Task<Void, Never>?
        var watching: Task<Void, Never>?
    }

    /// - Parameters:
    ///   - offer: the code being shown. Its TLS key is taken when `start` runs.
    ///   - side: this device in the join. On a main, `confirm` asks the person; once its task is cancelled (`stop()`),
    ///     it should return false, as the scanner is gone.
    ///   - uptime: this device's monotonic clock, the one `offer` was made with. It alone judges expiry.
    ///   - onResult: how it ended (see the type).
    public convenience init(offer: JoinOffer, side: JoinSide, uptime: @escaping @Sendable () -> Duration,
                            onResult: @escaping @Sendable (Result<JoinResult, Error>) -> Void) {
        self.init(offer: offer, side: side, uptime: uptime, onResult: onResult,
                  handshakeTimeout: Self.defaultHandshakeTimeout, sessionTimeout: Self.defaultSessionTimeout)
    }

    init(offer: JoinOffer, side: JoinSide, uptime: @escaping @Sendable () -> Duration,
         onResult: @escaping @Sendable (Result<JoinResult, Error>) -> Void, handshakeTimeout: Duration,
         sessionTimeout: Duration) {
        self.offer = offer
        self.side = side
        self.uptime = uptime
        self.onResult = onResult
        self.handshakeTimeout = handshakeTimeout
        self.sessionTimeout = sessionTimeout
        (handshaken, handshakenQueue) = AsyncStream.makeStream(of: UUID.self)
    }

    deinit { stop() }

    /// Starts listening and, with `advertise`, publishes the offer's Bonjour service on every interface, peer-to-peer
    /// Wi-Fi included. Returns the port. `advertise: false` is for tests: nothing is published and only the loopback
    /// interface is used, so the network is never touched.
    ///
    /// A listener starts once. Throws `.codeExpired` if the offer has run out, and `.connectionFailed` if `start`
    /// already ran, or the listener fails, isn't ready within 10 s, or is stopped before it is. `onResult` never
    /// follows a `start` that threw.
    public func start(advertise: Bool) async throws -> NWEndpoint.Port {
        let fresh = state.withLock { s in
            guard s.phase == .idle else { return false }
            s.phase = .starting
            return true
        }
        guard fresh else { throw DeviceSyncError.connectionFailed }
        do {
            return try await listen(advertise: advertise)
        } catch {
            shutDown(nil, keepingSpender: false)
            let failureCode = Self.code(error)
            log.notice("Join listener didn't start, code \(failureCode)")
            throw error
        }
    }

    /// Stops advertising and closes every connection, a session in progress included, and its task is cancelled. If
    /// nothing was reported yet, `onResult` gets `CancellationError`. Safe at any time, and more than once.
    public func stop() {
        shutDown(.failure(CancellationError()), keepingSpender: false)
    }

    /// Whether it's listening, for tests.
    var isListening: Bool { state.withLock { $0.listener != nil } }

    /// Connections open now, in their handshake or in a session, for tests.
    var openConnections: Int { state.withLock { $0.connections.count } }

    // MARK: Listening

    private func listen(advertise: Bool) async throws -> NWEndpoint.Port {
        guard let key = offer.tlsKey(uptime: uptime()) else { throw DeviceSyncError.codeExpired }
        let parameters = NearbyTLS.parameters(psk: key, identity: NearbyTLS.joinIdentity)
        if !advertise { parameters.requiredInterfaceType = .loopback }
        let listener: NWListener
        do { listener = try NWListener(using: parameters) } catch { throw DeviceSyncError.connectionFailed }
        if advertise { listener.service = NWListener.Service(name: offer.serviceName, type: NearbyTLS.serviceType) }
        let handle = ListenerHandle(listener, queue: queue)
        let current = state.withLock { s in
            guard s.phase == .starting else { return false }
            s.listener = handle
            return true
        }
        guard current else { throw DeviceSyncError.connectionFailed }

        // Every terminal state ends the wait below; a `stop()` before the listener starts means it never starts.
        let once = ResumeOnce<Void>()
        let wasReady = Mutex(false)
        listener.newConnectionHandler = { [weak self] connection in
            guard let self else { return connection.cancel() }
            self.accept(connection)
        }
        listener.stateUpdateHandler = { [weak self, weak listener] state in
            switch state {
            case .ready:
                wasReady.withLock { $0 = true }
                once.finish(.success(()))
            case .waiting, .failed:
                once.finish(.failure(DeviceSyncError.connectionFailed))
                listener?.cancel()
                // After it was ready (the network went away, say), the listener is over; a session that spent the code
                // runs on.
                if wasReady.withLock({ $0 }) {
                    log.notice("Join listener failed")
                    self?.shutDown(.failure(DeviceSyncError.connectionFailed), keepingSpender: true)
                }
            case .cancelled:
                once.finish(.failure(DeviceSyncError.connectionFailed))
            default:
                break
            }
        }
        handle.start(willStart: {}, instead: { once.finish(.failure(DeviceSyncError.connectionFailed)) })
        do {
            try await withDeadline(Self.readyTimeout, onTimeout: { handle.cancel() }) {
                try await withTaskCancellationHandler {
                    try await withCheckedThrowingContinuation { once.arm($0) }
                } onCancel: {
                    once.finish(.failure(CancellationError()))
                    handle.cancel()
                }
            }
        } catch {
            throw DeviceSyncError.connectionFailed
        }
        guard let port = listener.port else { throw DeviceSyncError.connectionFailed }

        // Serving starts in the same step as `.listening`, so its tasks never see an earlier phase.
        let listening = state.withLock { s in
            guard s.phase == .starting else { return false }
            s.phase = .listening
            s.serving = serveSessions()
            s.watching = watchExpiry()
            return true
        }
        guard listening else { throw DeviceSyncError.connectionFailed }
        return port
    }

    /// Ends the listener once the offer has expired by `uptime`, looking at least every `expiryCheck`.
    private func watchExpiry() -> Task<Void, Never> {
        let offer = self.offer, uptime = self.uptime
        return Task { [weak self] in
            while self != nil {
                let left = offer.secondsLeft(uptime: uptime())
                if left == 0 {
                    self?.shutDown(.failure(DeviceSyncError.codeExpired), keepingSpender: true)
                    return
                }
                do { try await Task.sleep(for: min(.seconds(left), JoinListener.expiryCheck)) } catch { return }
            }
        }
    }

    // MARK: Connections

    /// Takes a new connection and starts its handshake. At the cap, the oldest connection still in its handshake makes
    /// room; if every one has finished its handshake (only holders of the code's key get that far), the newcomer is
    /// turned away.
    private func accept(_ connection: NWConnection) {
        let id = UUID()
        let channel = NearbyChannel(connection)
        let (admitted, evicted): (Bool, NearbyChannel?) = state.withLock { s in
            guard s.phase == .starting || s.phase == .listening else { return (false, nil) }
            var evicted: NearbyChannel?
            if s.connections.count >= Self.maxConnections {
                guard let oldest = s.connections.filter({ !$0.value.handshaken })
                    .min(by: { $0.value.order < $1.value.order }) else { return (false, nil) }
                s.connections.removeValue(forKey: oldest.key)
                evicted = oldest.value.channel
            }
            s.arrivals += 1
            s.connections[id] = Connection(channel: channel, order: s.arrivals)
            return (true, evicted)
        }
        evicted?.close()
        guard admitted else { return connection.cancel() }
        Task { [weak self] in await self?.handshake(channel, id: id) }
    }

    /// The connection's TLS handshake, on the forward-secret suite, within `handshakeTimeout`. One that finishes waits
    /// for its session; any other is dropped, having spent nothing.
    private func handshake(_ channel: NearbyChannel, id: UUID) async {
        do {
            try await channel.open(timeout: handshakeTimeout)
            try NearbyTLS.requireForwardSecrecy(channel.connection)
        } catch {
            channel.close()
            state.withLock { _ = $0.connections.removeValue(forKey: id) }
            log.notice("Join connection dropped before its handshake finished")
            return
        }
        let waiting = state.withLock { s in
            guard s.phase == .starting || s.phase == .listening, s.connections[id] != nil else { return false }
            s.connections[id]?.handshaken = true
            return true
        }
        if waiting { handshakenQueue.yield(id) } else { channel.close() }
    }

    // MARK: Sessions

    /// Runs the sessions of connections that finished their handshake, one at a time, in order.
    private func serveSessions() -> Task<Void, Never> {
        let handshaken = self.handshaken
        return Task { [weak self] in
            for await id in handshaken {
                guard let self else { return }
                await self.serve(id)
            }
        }
    }

    private func serve(_ id: UUID) async {
        // Sessions run one at a time and only they spend the code, so whether it's still there now says whether this
        // session spends it (or finds it expired).
        let spends = offer.code != nil
        let channel: NearbyChannel? = state.withLock { s in
            guard s.phase == .listening, let connection = s.connections[id] else { return nil }
            s.session = (id, spends)
            return connection.channel
        }
        guard let channel else { return }
        let ending = await session(on: channel)
        channel.close()
        sessionEnded(id, spends: spends, ending: ending)
    }

    private func session(on channel: NearbyChannel) async -> Result<JoinResult, Error> {
        let side = self.side, offer = self.offer, uptime = self.uptime
        do {
            return .success(try await withDeadline(sessionTimeout, onTimeout: { channel.close() }) {
                try await JoinDriver.shower(side, offer: offer, channel: NWJoinChannel(channel), uptime: uptime)
            })
        } catch let error as DeviceSyncError {
            // The scanner finished its handshake, so it was there: a session that dropped or stalled didn't answer.
            let ending = NearbyClient.failure(error, macSeen: true)
            let failureCode = Self.code(ending)
            log.notice("Join session ended, code \(failureCode)")
            return .failure(ending)
        } catch {
            return .failure(error)
        }
    }

    /// The session that spent the code gives the result. One that found the code expired ends the listener; one told
    /// "used" changes nothing.
    private func sessionEnded(_ id: UUID, spends: Bool, ending: Result<JoinResult, Error>) {
        let (report, finishing): (Bool, Bool) = state.withLock { s in
            s.session = nil
            s.connections.removeValue(forKey: id)
            guard s.phase == .listening || s.phase == .finishing else { return (false, false) }
            let report = spends && !s.reported
            if report { s.reported = true }
            return (report, s.phase == .finishing)
        }
        if report { onResult(ending) }
        if finishing {
            shutDown(nil, keepingSpender: false)
        } else if case .failure(let error) = ending, error as? DeviceSyncError == .codeExpired {
            shutDown(.failure(DeviceSyncError.codeExpired), keepingSpender: true)
        }
    }

    // MARK: Ending

    /// Stops listening: the listener and every connection go. With `keepingSpender`, a session running on the code it
    /// spent runs on, and its ending is the result. With nothing kept, the listener ends, reporting `result` unless a
    /// result was reported already, or unless `start` hasn't returned (it throws instead).
    private func shutDown(_ result: Result<JoinResult, Error>?, keepingSpender: Bool) {
        let (listener, channels, tasks, report): (ListenerHandle?, [NearbyChannel], [Task<Void, Never>], Bool) =
            state.withLock { s in
                guard s.phase != .ended else { return (nil, [], [], false) }
                let kept = keepingSpender && s.phase == .listening ? s.session.flatMap { $0.spends ? $0.id : nil } : nil
                let wasServing = s.phase == .listening || s.phase == .finishing
                let channels = s.connections.filter { $0.key != kept }.map(\.value.channel)
                s.connections = s.connections.filter { $0.key == kept }
                let listener = s.listener
                s.listener = nil
                var tasks = [s.watching].compactMap { $0 }
                s.watching = nil
                if kept != nil {
                    s.phase = .finishing
                    return (listener, channels, tasks, false)
                }
                s.phase = .ended
                tasks += [s.serving].compactMap { $0 }
                s.serving = nil
                s.session = nil
                let report = wasServing && result != nil && !s.reported
                if report { s.reported = true }
                return (listener, channels, tasks, report)
            }
        listener?.cancel()
        channels.forEach { $0.close() }
        handshakenQueue.finish()
        tasks.forEach { $0.cancel() }
        if report, let result { onResult(result) }
    }

    /// The error's number, for the log.
    private static func code(_ error: Error) -> Int { (error as NSError).code }
}

// MARK: - The scanning device

public enum JoinClient {
    /// How long finding the service, connecting and the TLS handshake may take together: today's Nearby budget, since
    /// over peer-to-peer Wi-Fi the first two alone can take seconds. The showing device still drops a handshake that
    /// isn't done 5 s after it accepted the connection.
    static let openTimeout = NearbyChannel.defaultOpenTimeout

    /// Joins over a direct connection to the device showing `code`, at `endpoint`: `NearbyTLS.endpoint(serviceName:)`
    /// with the code's service name. TLS is keyed with `derive(secret, .joinTLS)`. Finding the service, connecting and
    /// the handshake on the forward-secret suite get `openTimeout` (20 s); then `JoinDriver.scanner` runs. All of it
    /// within `timeout`, which leaves time for the person on the main device to answer "Add?".
    ///
    /// It ends as soon as the connection does:
    /// - a join the other device refused ends with its reason (`.codeUsed`, `.codeExpired`, `.cancelled`,
    ///   `.wrongPair`);
    /// - one it dropped without a word, refused in the handshake (another key), or let stall is `.noAnswer`;
    /// - `.connectionFailed` or `.timedOut` mean nothing answered there at all.
    public static func run(code: JoinCode, endpoint: NWEndpoint, side: JoinSide,
                           timeout: Duration = .seconds(150)) async throws -> JoinResult {
        try await run(code: code, endpoint: endpoint, side: side, timeout: timeout, wrap: { $0 })
    }

    /// `wrap` is for tests: it gets the connection's channel before the join runs on it.
    static func run(code: JoinCode, endpoint: NWEndpoint, side: JoinSide, timeout: Duration,
                    wrap: @escaping @Sendable (NWJoinChannel) -> any JoinChannel) async throws -> JoinResult {
        let parameters = NearbyTLS.parameters(psk: SyncCrypto.derive(code.secret, .joinTLS),
                                              identity: NearbyTLS.joinIdentity)
        let channel = NearbyChannel(NWConnection(to: endpoint, using: parameters))
        defer { channel.close() }
        let openLimit = min(openTimeout, timeout)
        do {
            return try await withDeadline(timeout, onTimeout: { channel.close() }) {
                try await channel.open(timeout: openLimit)
                try NearbyTLS.requireForwardSecrecy(channel.connection)
                return try await JoinDriver.scanner(side, code: code, channel: wrap(NWJoinChannel(channel)))
            }
        } catch let error as DeviceSyncError {
            let ending = NearbyClient.failure(error, macSeen: channel.peerAnswered)
            let failureCode = (ending as NSError).code
            log.notice("Join client ended, code \(failureCode)")
            throw ending
        }
    }
}
