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
    let endpoint: NWEndpoint

    /// What the client sent, in order.
    var clientToServer: Data { toServerBytes.withLock { $0 } }
    /// What the server sent, in order.
    var serverToClient: Data { toClientBytes.withLock { $0 } }

    private init(listener: NWListener, upstream: NWEndpoint, delay: Duration, endpoint: NWEndpoint) {
        self.listener = listener
        self.upstream = upstream
        self.delay = delay
        self.endpoint = endpoint
    }

    /// `holdFor` holds each connection that long before it's passed on, as a slow network would: the client is
    /// connected meanwhile, but nothing reaches `upstream`.
    static func start(upstream: NWEndpoint, holdFor delay: Duration = .zero) async throws -> TapProxy {
        let parameters = NWParameters.tcp
        parameters.requiredInterfaceType = .loopback
        let listener = try NWListener(using: parameters)
        // The connection handler needs the proxy, and the proxy needs the port: the handler looks it up late.
        let box = Mutex<TapProxy?>(nil)
        listener.newConnectionHandler = { client in
            if let proxy = box.withLock({ $0 }) { proxy.relay(client) } else { client.cancel() }
        }
        let port = try await NearbyPeers.startLoopbackListener(listener, queue: DispatchQueue(label: "nearby-tests.tap.accept"))
        let proxy = TapProxy(listener: listener, upstream: upstream, delay: delay,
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
        pipe(from: client, to: server, record: { [self] chunk in toServerBytes.withLock { $0.append(chunk) } }, finished: finished)
        pipe(from: server, to: client, record: { [self] chunk in toClientBytes.withLock { $0.append(chunk) } }, finished: finished)
    }

    private func pipe(from: NWConnection, to: NWConnection, record: @escaping @Sendable (Data) -> Void, finished: @escaping @Sendable () -> Void) {
        from.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { [self] content, _, isComplete, error in
            if let content, !content.isEmpty {
                record(content)
                to.send(content: content, completion: .contentProcessed { _ in })
            }
            if error != nil || isComplete {
                // Pass the end on, then count this direction as done; the relay closes once both are.
                to.send(content: nil, contentContext: .finalMessage, isComplete: true, completion: .contentProcessed { _ in })
                finished()
            } else {
                pipe(from: from, to: to, record: record, finished: finished)
            }
        }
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

/// A Mac on loopback that is keyed like a real one, answers every connection with the same hello bytes (whatever they
/// are) and then waits: for the phone-side checks of a hello that is another version, or someone else's.
final class HelloServer: Sendable {
    private let listener: NWListener
    private let held = Mutex<[NWConnection]>([])
    let endpoint: NWEndpoint

    private init(listener: NWListener, endpoint: NWEndpoint) {
        self.listener = listener
        self.endpoint = endpoint
    }

    static func start(keys: NearbySessionKeys, hello: Data) async throws -> HelloServer {
        let parameters = NearbyTLS.parameters(keys)
        parameters.requiredInterfaceType = .loopback
        let listener = try NWListener(using: parameters)
        let queue = DispatchQueue(label: "nearby-tests.hello-server")
        let box = Mutex<HelloServer?>(nil)
        let frame = try NearbyPeers.framed(hello)
        listener.newConnectionHandler = { connection in
            guard let server = box.withLock({ $0 }) else { return connection.cancel() }
            server.held.withLock { $0.append(connection) }
            connection.start(queue: queue)
            connection.send(content: frame, completion: .contentProcessed { _ in })
        }
        let port = try await NearbyPeers.startLoopbackListener(listener, queue: queue)
        let server = HelloServer(listener: listener, endpoint: .hostPort(host: "127.0.0.1", port: port))
        box.withLock { $0 = server }
        return server
    }

    func stop() {
        listener.cancel()
        held.withLock { $0.forEach { $0.cancel() }; $0.removeAll() }
    }
}
