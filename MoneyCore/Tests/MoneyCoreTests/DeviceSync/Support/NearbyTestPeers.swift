import CryptoKit
import Foundation
import Network
import Synchronization
@testable import MoneyCore

/// Loopback-only stand-ins for hostile or broken peers, for the Nearby adversarial tests. Nothing here leaves the
/// machine: every listener requires the loopback interface.
enum NearbyPeers {
    /// `count` bytes from a seeded generator, so a failure replays exactly.
    static func bytes(seed: UInt64, count: Int) -> Data {
        var generator = SplitMix64(seed: seed)
        return Data((0..<count).map { _ in UInt8.random(in: 0...255, using: &generator) })
    }

    /// A frame as it goes on the wire: the 4-byte length, then the payload.
    static func framed(_ payload: Data) throws -> Data {
        try NearbyFrame.header(for: payload.count) + payload
    }

    /// A TLS-keyed channel to `endpoint`, open.
    static func keyedChannel(_ keys: NearbySessionKeys, to endpoint: NWEndpoint) async throws -> NearbyChannel {
        try await keyedChannel(psk: keys.psk, identity: keys.identity, to: endpoint)
    }

    /// A channel keyed with exactly this PSK and identity (as `NearbyTLS` does it), open.
    static func keyedChannel(psk: SymmetricKey, identity: Data, to endpoint: NWEndpoint) async throws -> NearbyChannel {
        let channel = NearbyChannel(NWConnection(to: endpoint, using: NearbyTLS.parameters(psk: psk, identity: identity)))
        do { try await channel.open() } catch { channel.close(); throw error }
        return channel
    }

    /// A plain TCP channel (no TLS at all) to `endpoint`, open.
    static func plainChannel(to endpoint: NWEndpoint) async throws -> NearbyChannel {
        let channel = NearbyChannel(NWConnection(to: endpoint, using: .tcp))
        do { try await channel.open() } catch { channel.close(); throw error }
        return channel
    }

    /// A loopback listener that is ready, with its port.
    static func startLoopbackListener(_ listener: NWListener, queue: DispatchQueue) async throws -> NWEndpoint.Port {
        let ready = Mutex<CheckedContinuation<Void, any Error>?>(nil)
        try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, any Error>) in
            ready.withLock { $0 = c }
            listener.stateUpdateHandler = { state in
                switch state {
                case .ready: ready.withLock { $0.take() }?.resume()
                case .waiting, .failed, .cancelled:
                    ready.withLock { $0.take() }?.resume(throwing: DeviceSyncError.connectionFailed)
                default: break
                }
            }
            listener.start(queue: queue)
        }
        guard let port = listener.port else { throw DeviceSyncError.connectionFailed }
        return port
    }
}

/// A transparent TCP relay in front of a listener that writes down every byte each way, so a test can replay a real
/// session's bytes. The relay doesn't touch TLS: the client and the listener still do their own handshake through it.
final class TapProxy: Sendable {
    private let listener: NWListener
    private let queue = DispatchQueue(label: "nearby-tests.tap")
    private let held = Mutex<[NWConnection]>([])
    private let toServerBytes = Mutex(Data())
    private let toClientBytes = Mutex(Data())
    private let upstream: NWEndpoint
    /// How long each connection is held before it's passed on.
    private let delay: Duration
    /// The byte to flip on the way to the client, if any.
    private let flip: Flip?
    private let flipState = Mutex(FlipState())
    let endpoint: NWEndpoint

    /// Which byte of the server's TLS stream to flip: the byte `offset` into the payload of the first application-data
    /// record (content type 23) the server sends that is at least `minimumRecordBytes` long. On a keys session that is
    /// the record carrying the listener's offer. The TLS record's MAC then fails, so the connection drops.
    struct Flip: Sendable {
        let minimumRecordBytes: Int
        let offset: Int
    }

    private struct FlipState {
        /// The server's bytes so far, and where the next TLS record starts in them.
        var seen = Data()
        var nextRecord = 0
        var done = false
    }

    /// What the client sent, in order.
    var clientToServer: Data { toServerBytes.withLock { $0 } }
    /// What the server sent, in order.
    var serverToClient: Data { toClientBytes.withLock { $0 } }
    /// The flip was made.
    var flipped: Bool { flipState.withLock { $0.done } }

    private init(listener: NWListener, upstream: NWEndpoint, delay: Duration, flip: Flip?, endpoint: NWEndpoint) {
        self.listener = listener
        self.upstream = upstream
        self.delay = delay
        self.flip = flip
        self.endpoint = endpoint
    }

    /// `holdFor` holds each connection that long before it's passed on, as a slow network would: the client is
    /// connected meanwhile, but nothing reaches `upstream`. `flip` changes one byte the server sends, once; it reads the
    /// server's bytes as one stream, so a flipping proxy carries one connection at a time.
    static func start(upstream: NWEndpoint, holdFor delay: Duration = .zero, flip: Flip? = nil) async throws -> TapProxy {
        let parameters = NWParameters.tcp
        parameters.requiredInterfaceType = .loopback
        let listener = try NWListener(using: parameters)
        // The connection handler needs the proxy, and the proxy needs the port: the handler looks it up late.
        let box = Mutex<TapProxy?>(nil)
        listener.newConnectionHandler = { client in
            if let proxy = box.withLock({ $0 }) { proxy.relay(client) } else { client.cancel() }
        }
        let port = try await NearbyPeers.startLoopbackListener(listener, queue: DispatchQueue(label: "nearby-tests.tap.accept"))
        let proxy = TapProxy(listener: listener, upstream: upstream, delay: delay, flip: flip,
                             endpoint: .hostPort(host: "127.0.0.1", port: port))
        box.withLock { $0 = proxy }
        return proxy
    }

    private func relay(_ client: NWConnection) {
        guard delay > .zero else { return relayNow(client) }
        held.withLock { $0.append(client) }
        queue.asyncAfter(deadline: .now() + .milliseconds(Int(delay / .milliseconds(1)))) { [self] in relayNow(client) }
    }

    private func relayNow(_ client: NWConnection) {
        let parameters = NWParameters.tcp
        parameters.requiredInterfaceType = .loopback
        let server = NWConnection(to: upstream, using: parameters)
        held.withLock { $0.append(client); $0.append(server) }
        let open = Mutex(2)
        let finished: @Sendable () -> Void = {
            let left = open.withLock { n -> Int in n -= 1; return n }
            if left == 0 { client.cancel(); server.cancel() }
        }
        client.start(queue: queue)
        server.start(queue: queue)
        pipe(from: client, to: server, record: { [self] chunk in toServerBytes.withLock { $0.append(chunk) } },
             transform: { $0 }, finished: finished)
        pipe(from: server, to: client, record: { [self] chunk in toClientBytes.withLock { $0.append(chunk) } },
             transform: { [self] chunk in flipping(chunk) }, finished: finished)
    }

    private func pipe(from: NWConnection, to: NWConnection, record: @escaping @Sendable (Data) -> Void,
                      transform: @escaping @Sendable (Data) -> Data, finished: @escaping @Sendable () -> Void) {
        from.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { [self] content, _, isComplete, error in
            if let content, !content.isEmpty {
                record(content)
                to.send(content: transform(content), completion: .contentProcessed { _ in })
            }
            if error != nil || isComplete {
                // Pass the end on, then count this direction as done; the relay closes once both are.
                to.send(content: nil, contentContext: .finalMessage, isComplete: true, completion: .contentProcessed { _ in })
                finished()
            } else {
                pipe(from: from, to: to, record: record, transform: transform, finished: finished)
            }
        }
    }

    /// The server's next chunk, with the flip made if its byte is in it. TLS records are walked as the bytes arrive: a
    /// record header (type, version, length u16) comes before its payload, so the byte is found by the time it passes.
    private func flipping(_ chunk: Data) -> Data {
        guard let flip else { return chunk }
        var out = Data(chunk)
        flipState.withLock { s in
            guard !s.done else { return }
            let start = s.seen.count
            s.seen.append(out)
            while s.nextRecord + 5 <= s.seen.count {
                let header = s.nextRecord
                let type = s.seen[header]
                let length = Int(s.seen[header + 3]) << 8 | Int(s.seen[header + 4])
                if type == 23, length >= flip.minimumRecordBytes {
                    let target = header + 5 + flip.offset
                    if target >= start, target < s.seen.count {
                        out[target - start] ^= 0x01
                        s.done = true
                    }
                    return
                }
                s.nextRecord = header + 5 + length
            }
        }
        return out
    }

    func stop() {
        listener.cancel()
        held.withLock { $0.forEach { $0.cancel() }; $0.removeAll() }
    }
}

/// A server on loopback that answers every connection with the same bytes and then waits: a recording of a real
/// session played back at a client.
final class ReplayServer: Sendable {
    private let listener: NWListener
    private let held = Mutex<[NWConnection]>([])
    private let receivedBytes = Mutex(0)
    let endpoint: NWEndpoint

    /// How many bytes clients sent to it.
    var received: Int { receivedBytes.withLock { $0 } }

    private init(listener: NWListener, endpoint: NWEndpoint) {
        self.listener = listener
        self.endpoint = endpoint
    }

    static func start(replaying recording: Data) async throws -> ReplayServer {
        let parameters = NWParameters.tcp
        parameters.requiredInterfaceType = .loopback
        let listener = try NWListener(using: parameters)
        let queue = DispatchQueue(label: "nearby-tests.replay")
        let box = Mutex<ReplayServer?>(nil)
        listener.newConnectionHandler = { connection in
            guard let server = box.withLock({ $0 }) else { return connection.cancel() }
            server.held.withLock { $0.append(connection) }
            connection.start(queue: queue)
            connection.send(content: recording, completion: .contentProcessed { _ in })
            server.drain(connection)
        }
        let port = try await NearbyPeers.startLoopbackListener(listener, queue: queue)
        let server = ReplayServer(listener: listener, endpoint: .hostPort(host: "127.0.0.1", port: port))
        box.withLock { $0 = server }
        return server
    }

    private func drain(_ connection: NWConnection) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { [self] content, _, isComplete, error in
            if let content { receivedBytes.withLock { $0 += content.count } }
            if error == nil, !isComplete { drain(connection) }
        }
    }

    func stop() {
        listener.cancel()
        held.withLock { $0.forEach { $0.cancel() }; $0.removeAll() }
    }
}

/// A Mac on loopback that is keyed like a real one and speaks the inner layer as `id` (its offer names `id`), then
/// answers every connection with the same hello bytes, sealed as a hello (whatever they are), and `bundle` if given,
/// sealed as a bundle, and waits: for the phone-side checks of a hello that is another version, or someone else's.
final class HelloServer: Sendable {
    private let listener: NWListener
    private let held = Mutex<[NearbyChannel]>([])
    let endpoint: NWEndpoint

    private init(listener: NWListener, endpoint: NWEndpoint) {
        self.listener = listener
        self.endpoint = endpoint
    }

    static func start(keys: NearbySessionKeys, hello: Data, as id: SyncDeviceID,
                      bundle: Data? = nil) async throws -> HelloServer {
        let parameters = NearbyTLS.parameters(keys)
        parameters.requiredInterfaceType = .loopback
        let listener = try NWListener(using: parameters)
        let queue = DispatchQueue(label: "nearby-tests.hello-server")
        let box = Mutex<HelloServer?>(nil)
        listener.newConnectionHandler = { connection in
            guard let server = box.withLock({ $0 }) else { return connection.cancel() }
            let channel = NearbyChannel(connection)
            server.held.withLock { $0.append(channel) }
            Task {
                do {
                    try await channel.open()
                    guard let exporter = NearbyTLS.exporter(channel.connection) else { return channel.close() }
                    let offer = try NearbyInner.Offer(me: id)
                    try await channel.sendFrame(offer.message)
                    let reply = try await channel.receiveFrame(limit: NearbyInner.replyBytes)
                    var inner = try offer.accept(reply, keys: keys, exporter: exporter)
                    try await channel.sendFrame(try inner.seal(kind: NearbyInner.Kind.hello, hello))
                    if let bundle { try await channel.sendFrame(try inner.seal(kind: NearbyInner.Kind.bundle, bundle)) }
                } catch {
                    channel.close()
                }
            }
        }
        let port = try await NearbyPeers.startLoopbackListener(listener, queue: queue)
        let server = HelloServer(listener: listener, endpoint: .hostPort(host: "127.0.0.1", port: port))
        box.withLock { $0 = server }
        return server
    }

    func stop() {
        listener.cancel()
        held.withLock { $0.forEach { $0.close() }; $0.removeAll() }
    }
}

/// A connector that speaks the inner layer by hand over a TLS-keyed channel: it reads the listener's offer, replies as
/// `me` (with `innerKeys`' MAC key, the session's own unless given), and then sends whatever the test gives it, sealed
/// or raw.
final class InnerPeer: Sendable {
    let channel: NearbyChannel
    /// The device ID the listener's offer named.
    let listenerID: SyncDeviceID
    private let inner: Mutex<NearbyInnerChannel>

    private init(channel: NearbyChannel, inner: NearbyInnerChannel) {
        self.channel = channel
        self.listenerID = inner.peer
        self.inner = Mutex(inner)
    }

    static func connect(_ keys: NearbySessionKeys, as me: SyncDeviceID, to endpoint: NWEndpoint,
                        innerKeys: NearbySessionKeys? = nil) async throws -> InnerPeer {
        let channel = try await NearbyPeers.keyedChannel(keys, to: endpoint)
        do {
            guard let exporter = NearbyTLS.exporter(channel.connection) else { throw DeviceSyncError.connectionFailed }
            let offer = try await channel.receiveFrame(limit: NearbyInner.offerBytes)
            let (reply, inner) = try NearbyInner.connect(offer: offer, me: me, keys: innerKeys ?? keys, exporter: exporter)
            try await channel.sendFrame(reply)
            return InnerPeer(channel: channel, inner: inner)
        } catch {
            channel.close()
            throw error
        }
    }

    /// `body` sealed as `kind` at the next count, framed as it goes on the wire.
    func sealedFrame(_ kind: UInt8, _ body: Data) throws -> Data {
        try NearbyPeers.framed(try inner.withLock { try $0.seal(kind: kind, body) })
    }

    func send(_ kind: UInt8, _ body: Data) async throws {
        try await channel.sendRaw(try sealedFrame(kind, body))
    }

    func sendRaw(_ data: Data) async throws {
        try await channel.sendRaw(data)
    }

    /// The next frame, opened.
    func receive(limit: Int = NearbyFrame.maxPayloadBytes) async throws -> (kind: UInt8, body: Data) {
        let frame = try await channel.receiveFrame(limit: limit)
        return try inner.withLock { try $0.open(frame) }
    }

    func close() {
        channel.close()
    }
}
