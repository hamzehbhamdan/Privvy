// The local socket between `finances` and the Mac app, on real sockets in the temp folder: the peer check gate, many
// exchanges on one connection, cancellation when the client hangs up or sends a cancel frame, timeouts, and the socket
// file's lifecycle. The code-signing verifier itself is exercised end to end in Task 10; here the gate is a test
// double. Every wait is bounded, so a bug fails a test within seconds instead of hanging the suite. Test code never
// removes a file.
#if os(macOS)
import Darwin
import Foundation
import Synchronization
import Testing
@testable import MoneyCore

@Suite("CLI transport", .timeLimit(.minutes(1)))
struct CLITransportTests {
    // MARK: Test doubles

    struct AllowAll: CLIPeerVerifier {
        func verify(socket fd: Int32) -> Bool { true }
    }

    struct DenyAll: CLIPeerVerifier {
        func verify(socket fd: Int32) -> Bool { false }
    }

    /// Lets every peer in, and signals each connection the server takes, so a client can wait for that before it goes
    /// on. A connection the server never took never reaches the handler, not even `connectionClosed`: one still
    /// waiting when the server stops is never accepted, and one whose client hung up first is closed unseen (Darwin
    /// refuses `setsockopt` on a socket whose peer has gone, so `admit` drops it).
    final class Admitting: CLIPeerVerifier {
        private let taken = DispatchSemaphore(value: 0)

        func verify(socket fd: Int32) -> Bool {
            taken.signal()
            return true
        }

        /// Blocks until the server has taken `count` more connections, at most 10 s each; false if it didn't. Only off
        /// the concurrency pool (in `offPool`).
        func waitUntilTaken(_ count: Int = 1) -> Bool {
            (0..<count).allSatisfy { _ in taken.wait(timeout: .now() + 10) == .success }
        }
    }

    /// Waits (at most 1 s) until a whole frame is queued on the socket, and records how many bytes were queued then:
    /// if the server had read anything before the check, fewer than a frame would be left.
    final class QueuedBytesVerifier: CLIPeerVerifier {
        /// `FIONREAD`, `_IOR('f', 127, int)`: a C macro Swift doesn't import.
        static let fionread: UInt = 0x4004_667F
        let expected: Int
        let seen = Mutex<Int?>(nil)
        init(expected: Int) { self.expected = expected }
        func verify(socket fd: Int32) -> Bool {
            let end = ContinuousClock.now + .seconds(1)
            var queued: Int32 = 0
            repeat {
                _ = withUnsafeMutablePointer(to: &queued) { ioctl(fd, Self.fionread, $0) }
                if Int(queued) >= expected { break }
                usleep(5_000)
            } while ContinuousClock.now < end
            seen.withLock { $0 = Int(queued) }
            return true
        }
    }

    enum Event: Equatable, Sendable {
        case began(CLIConnectionID, CLIOp)
        case ended(CLIConnectionID, CLIOp, cancelled: Bool)
        case closed(CLIConnectionID)
    }

    /// Records every call in order, and answers with `behaviour` (by default at once, with a status payload).
    final class Handler: CLIRequestHandling {
        typealias Behaviour = @Sendable (CLIRequest, CLICancellation) async -> CLIResponse
        let behaviour: Behaviour
        let events = Mutex<[Event]>([])
        let cancelledAt = Mutex<ContinuousClock.Instant?>(nil)

        init(_ behaviour: @escaping Behaviour = { request, _ in CLITransportTests.reply(to: request) }) {
            self.behaviour = behaviour
        }

        func handle(_ request: CLIRequest, connection: CLIConnectionID, cancelled: CLICancellation) async
            -> CLIResponse {
            events.withLock { $0.append(.began(connection, request.op)) }
            cancelled.onCancel { [self] in cancelledAt.withLock { $0 = $0 ?? .now } }
            let response = await behaviour(request, cancelled)
            events.withLock { $0.append(.ended(connection, request.op, cancelled: cancelled.isCancelled)) }
            return response
        }

        func connectionClosed(_ id: CLIConnectionID) async {
            events.withLock { $0.append(.closed(id)) }
        }

        var log: [Event] { events.withLock { $0 } }
        var began: [CLIConnectionID] {
            log.compactMap { if case .began(let id, _) = $0 { id } else { nil } }
        }
        var ended: Int { log.filter { if case .ended = $0 { true } else { false } }.count }
        var closed: [CLIConnectionID] {
            log.compactMap { if case .closed(let id) = $0 { id } else { nil } }
        }
    }

    // MARK: Helpers

    static let status = CLIStatus(profile: "test", demo: false, cliLocked: false, unlockedUntil: nil, access: "read",
                                  unlockFor: "24h", lockAfter: "5m", saveQuestions: false, syncMode: "off",
                                  lastSyncWithIPhone: nil, engine: "apple")

    static func reply(to request: CLIRequest, message: String? = nil) -> CLIResponse {
        if let message {
            return CLIResponse(v: CLICodec.version, op: request.op, data: nil,
                               error: CLIError(kind: .other, message: message))
        }
        return CLIResponse(v: CLICodec.version, op: request.op, data: .status(status), error: nil)
    }

    static func request(_ op: CLIOp) -> CLIRequest {
        CLIRequest(v: CLICodec.version, op: op, interactive: false, args: CLIArgs())
    }

    /// A short, unique socket path in the temp folder, so it fits in `sun_path`.
    static func socketPath() -> String {
        let hex = String(format: "%08x", UInt32.random(in: .min ... .max))
        return FileManager.default.temporaryDirectory.appendingPathComponent("fx-\(hex).sock").path
    }

    static func server(_ path: String, verifier: any CLIPeerVerifier = AllowAll(), handler: Handler,
                       readTimeout: Duration = .seconds(600), writeTimeout: Duration = .seconds(5))
        -> CLIServerTransport {
        CLIServerTransport(socketPath: path, verifier: verifier, handler: handler, readTimeout: readTimeout,
                           writeTimeout: writeTimeout)
    }

    /// Runs blocking socket work on its own dispatch queue, never on the Swift concurrency pool, so the server's
    /// handler tasks always get a thread.
    static func offPool<T: Sendable>(_ body: @escaping @Sendable () throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue(label: "CLITransportTests.client").async {
                continuation.resume(with: Result { try body() })
            }
        }
    }

    /// A client that trusts the test server: the code-signing check can't pass for a test process, so a test double
    /// stands in for it, as it does on the server side.
    static func trusted(_ path: String) throws(CLITransportError) -> CLIClientConnection {
        let client = try CLIClientConnection.connect(path: path)
        guard client.checkServer(with: AllowAll()) else { throw .peerRejected }
        return client
    }

    /// Polls `condition` every 5 ms until it holds or `limit` passes. The default is generous: in the full suite every
    /// test starts at once, and for the first seconds even a trivial one can wait that long for a thread.
    static func eventually(within limit: Duration = .seconds(10), _ condition: () -> Bool) async -> Bool {
        let end = ContinuousClock.now + limit
        while ContinuousClock.now < end {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(5))
        }
        return condition()
    }

    /// `eventually` for blocking code inside `offPool`: checks `condition` every 2 ms until it holds or `limit` passes.
    static func blockUntil(within limit: Duration = .seconds(10), _ condition: () -> Bool) -> Bool {
        let end = ContinuousClock.now + limit
        while ContinuousClock.now < end {
            if condition() { return true }
            usleep(2_000)
        }
        return condition()
    }

    /// `ask` is the slow one: it waits until its call is cancelled, for at most `limit`, then gives its own answer
    /// (`slowAnswer`), cancelled or not; what a stopped call answers is the transport's to say. Anything else is
    /// answered at once, with the status payload.
    static func slowAsk(limit: Duration) -> Handler {
        Handler { request, cancelled in
            guard request.op == .ask else { return CLITransportTests.reply(to: request) }
            _ = await CLITransportTests.wait(for: cancelled, limit: limit)
            return CLITransportTests.reply(to: request, message: "ask")
        }
    }

    static let slowAnswer = reply(to: request(.ask), message: "ask")
    static let statusAnswer = reply(to: request(.status))

    static func cancelled(_ op: CLIOp) -> CLIResponse {
        CLIResponse(v: CLICodec.version, op: op, data: nil, error: CLIError(kind: .other, message: "Cancelled."))
    }

    /// Suspends until `signal` fires or `limit` passes; true when it fired.
    static func wait(for signal: CLICancellation, limit: Duration = .seconds(5)) async -> Bool {
        final class Once: Sendable {
            let continuation: Mutex<CheckedContinuation<Bool, Never>?>
            init(_ c: CheckedContinuation<Bool, Never>) { continuation = Mutex(c) }
            func resume(_ value: Bool) { continuation.withLock { c in c.take() }?.resume(returning: value) }
        }
        return await withCheckedContinuation { continuation in
            let once = Once(continuation)
            signal.onCancel { once.resume(true) }
            let ms = Int(limit.components.seconds * 1000 + limit.components.attoseconds / 1_000_000_000_000_000)
            DispatchQueue.global().asyncAfter(deadline: .now() + .milliseconds(ms)) { once.resume(false) }
        }
    }

    /// Raw client sockets, for what `CLIClientConnection` won't do: half a frame, an oversized header, no reading.
    enum Raw {
        /// Connected, with SIGPIPE off and a receive timeout (3 s unless given); -1 when the connect failed.
        static func connect(_ path: String, receiveTimeout seconds: Int = 3) -> Int32 {
            let fd = socket(AF_UNIX, SOCK_STREAM, 0)
            guard fd >= 0 else { return -1 }
            var one: Int32 = 1
            setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
            var timeout = timeval(tv_sec: seconds, tv_usec: 0)
            setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
            var addr = address(path)
            let result = withUnsafePointer(to: &addr) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
                }
            }
            guard result == 0 else { Darwin.close(fd); return -1 }
            return fd
        }

        static func address(_ path: String) -> sockaddr_un {
            var addr = sockaddr_un()
            addr.sun_family = sa_family_t(AF_UNIX)
            addr.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
            let bytes = Array(path.utf8)
            withUnsafeMutableBytes(of: &addr.sun_path) { raw in
                raw.copyBytes(from: bytes)
                raw[bytes.count] = 0
            }
            return addr
        }

        @discardableResult
        static func send(_ fd: Int32, _ data: Data) -> Bool {
            data.withUnsafeBytes { raw in
                var sent = 0
                while sent < raw.count {
                    let n = Darwin.send(fd, raw.baseAddress! + sent, raw.count - sent, 0)
                    if n > 0 { sent += n } else if n < 0, errno == EINTR { continue } else { return false }
                }
                return true
            }
        }

        /// Reads until end of file (or the 3 s timeout, or an error): how many bytes came, and whether it was EOF.
        static func drain(_ fd: Int32) -> (bytes: Int, eof: Bool) {
            var total = 0
            var buffer = [UInt8](repeating: 0, count: 4096)
            while true {
                let n = Darwin.read(fd, &buffer, buffer.count)
                if n > 0 { total += n; continue }
                if n < 0, errno == EINTR { continue }
                return (total, n == 0 || errno == ECONNRESET)
            }
        }

        static func readExactly(_ fd: Int32, _ count: Int) throws -> Data {
            var out = Data(count: count)
            var got = 0
            try out.withUnsafeMutableBytes { (raw: UnsafeMutableRawBufferPointer) in
                while got < count {
                    let n = Darwin.read(fd, raw.baseAddress! + got, count - got)
                    if n > 0 { got += n } else if n < 0, errno == EINTR { continue } else { throw CLICodecError.truncated }
                }
            }
            return out
        }

        static func response(_ fd: Int32) throws -> CLIResponse {
            try CLICodec.response(from: CLICodec.readBody(cap: CLICodec.maxResponseBytes) { try readExactly(fd, $0) })
        }

        /// Leaves a socket file nobody listens on: bound, never listened on, closed.
        static func makeStaleSocket(at path: String) -> Bool {
            let fd = socket(AF_UNIX, SOCK_STREAM, 0)
            guard fd >= 0 else { return false }
            defer { Darwin.close(fd) }
            var addr = address(path)
            return withUnsafePointer(to: &addr) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
                }
            } == 0
        }
    }

    /// `lstat` of a path: its type bits and permission bits, or nil when nothing is there.
    static func node(_ path: String) -> (type: mode_t, permissions: mode_t)? {
        var info = stat()
        guard lstat(path, &info) == 0 else { return nil }
        return (info.st_mode & S_IFMT, info.st_mode & 0o7777)
    }

    // MARK: Exchanges

    @Test func roundTripStatus() async throws {
        let path = Self.socketPath()
        let handler = Handler()
        let server = Self.server(path, handler: handler)
        try server.start()
        defer { server.stop() }

        #expect(Self.node(path)?.type == S_IFSOCK)
        #expect(Self.node(path)?.permissions == 0o600)
        let response = try await Self.offPool {
            let client = try Self.trusted(path)
            defer { client.close() }
            return try client.exchange(Self.request(.status), timeout: .seconds(3))
        }
        #expect(response == Self.reply(to: Self.request(.status)))
        #expect(handler.began.count == 1)
    }

    @Test func manyExchangesOnOneConnection() async throws {
        let path = Self.socketPath()
        let handler = Handler { request, _ in CLITransportTests.reply(to: request, message: request.op.rawValue) }
        let server = Self.server(path, handler: handler)
        try server.start()
        defer { server.stop() }

        let ops: [CLIOp] = [.status, .summary, .accounts]
        let responses = try await Self.offPool {
            let client = try Self.trusted(path)
            defer { client.close() }
            return try ops.map { try client.exchange(Self.request($0), timeout: .seconds(3)) }
        }
        #expect(responses == ops.map { Self.reply(to: Self.request($0), message: $0.rawValue) })
        #expect(await Self.eventually { handler.closed.count == 1 })
        #expect(handler.began.count == 3)
        #expect(Set(handler.began).count == 1, "all three on one connection")
        #expect(handler.closed == [handler.began[0]])
    }

    @Test func pipelinedRequestsAreAnsweredInOrderAndAreNotAHangUp() async throws {
        let path = Self.socketPath()
        let handler = Handler { request, _ in
            try? await Task.sleep(for: .milliseconds(request.op == .status ? 300 : 10))
            return CLITransportTests.reply(to: request, message: request.op.rawValue)
        }
        let server = Self.server(path, handler: handler)
        try server.start()
        defer { server.stop() }

        let responses = try await Self.offPool {
            let fd = Raw.connect(path)
            guard fd >= 0 else { throw CLITransportError.refused }
            defer { Darwin.close(fd) }
            // Both requests at once: the second one's bytes wait on the socket while the first is handled.
            Raw.send(fd, try CLICodec.frame(Self.request(.status)) + CLICodec.frame(Self.request(.summary)))
            return [try Raw.response(fd), try Raw.response(fd)]
        }
        #expect(responses.map(\.error?.message) == ["status", "summary"])
        let log = handler.log
        let id = handler.began.first!
        #expect(Array(log.prefix(4)) == [.began(id, .status), .ended(id, .status, cancelled: false),
                                         .began(id, .summary), .ended(id, .summary, cancelled: false)])
    }

    // MARK: The peer check

    @Test func deniedPeerGetsNoBytes() async throws {
        let path = Self.socketPath()
        let handler = Handler()
        let server = Self.server(path, verifier: DenyAll(), handler: handler)
        try server.start()
        defer { server.stop() }

        let raw = try await Self.offPool {
            let fd = Raw.connect(path)
            guard fd >= 0 else { throw CLITransportError.refused }
            defer { Darwin.close(fd) }
            Raw.send(fd, try CLICodec.frame(Self.request(.status)))
            return Raw.drain(fd)
        }
        #expect(raw.bytes == 0)
        #expect(raw.eof)

        await #expect(throws: CLITransportError.closed) {
            try await Self.offPool {
                let client = try Self.trusted(path)
                defer { client.close() }
                return try client.exchange(Self.request(.status), timeout: .seconds(3))
            }
        }
        try await Task.sleep(for: .milliseconds(100))
        #expect(handler.log.isEmpty, "a refused peer never reaches the handler, not even connectionClosed")
    }

    @Test func verifierRunsBeforeAnyByteIsRead() async throws {
        let path = Self.socketPath()
        let frame = try CLICodec.frame(Self.request(.status))
        let verifier = QueuedBytesVerifier(expected: frame.count)
        let handler = Handler()
        let server = Self.server(path, verifier: verifier, handler: handler)
        try server.start()
        defer { server.stop() }

        let response = try await Self.offPool {
            let client = try Self.trusted(path)
            defer { client.close() }
            return try client.exchange(Self.request(.status), timeout: .seconds(3))
        }
        #expect(response == Self.reply(to: Self.request(.status)))
        #expect(verifier.seen.withLock { $0 } == frame.count)
    }

    // MARK: Bad input and timeouts

    @Test func oversizedRequestClosesConnection() async throws {
        let path = Self.socketPath()
        let handler = Handler()
        let server = Self.server(path, handler: handler)
        try server.start()
        defer { server.stop() }

        let raw = try await Self.offPool {
            let fd = Raw.connect(path)
            guard fd >= 0 else { throw CLITransportError.refused }
            defer { Darwin.close(fd) }
            let n = UInt32(CLICodec.maxRequestBytes + 1)
            Raw.send(fd, Data([UInt8(n >> 24 & 0xFF), UInt8(n >> 16 & 0xFF), UInt8(n >> 8 & 0xFF), UInt8(n & 0xFF)]))
            return Raw.drain(fd)
        }
        #expect(raw.bytes == 0)
        #expect(raw.eof)
        #expect(await Self.eventually { handler.closed.count == 1 })
        #expect(handler.began.isEmpty)
    }

    @Test func malformedRequestClosesConnection() async throws {
        let path = Self.socketPath()
        let handler = Handler()
        let server = Self.server(path, handler: handler)
        try server.start()
        defer { server.stop() }

        let raw = try await Self.offPool {
            let fd = Raw.connect(path)
            guard fd >= 0 else { throw CLITransportError.refused }
            defer { Darwin.close(fd) }
            let body = Data(#"{"v":2,"op":"transferMoney","interactive":false,"args":{}}"#.utf8)
            let n = UInt32(body.count)
            Raw.send(fd, Data([0, 0, UInt8(n >> 8 & 0xFF), UInt8(n & 0xFF)]) + body)
            return Raw.drain(fd)
        }
        #expect(raw.bytes == 0)
        #expect(raw.eof)
        #expect(await Self.eventually { handler.closed.count == 1 })
        #expect(handler.began.isEmpty)
    }

    @Test func versionMismatchGetsAppUpdatedReply() async throws {
        let path = Self.socketPath()
        let handler = Handler()
        let server = Self.server(path, handler: handler)
        try server.start()
        defer { server.stop() }

        let outcome = try await Self.offPool {
            let fd = Raw.connect(path)
            guard fd >= 0 else { throw CLITransportError.refused }
            defer { Darwin.close(fd) }
            // A `finances` from before the cancel frame.
            let body = Data(#"{"args":{},"interactive":false,"op":"status","v":1}"#.utf8)
            let n = UInt32(body.count)
            Raw.send(fd, Data([0, 0, UInt8(n >> 8 & 0xFF), UInt8(n & 0xFF)]) + body)
            let response = try Raw.response(fd)
            return (response, Raw.drain(fd))
        }
        #expect(outcome.0 == CLIResponse(v: CLICodec.version, op: nil, data: nil, error: CLIError(
            kind: .appUpdated,
            message: "Finances and the finances command are different versions. Quit Finances and open it again.")))
        #expect(outcome.0.error?.kind.exitCode == 6)
        #expect(outcome.1.bytes == 0 && outcome.1.eof, "one reply, then the connection is closed")
        #expect(await Self.eventually { handler.closed.count == 1 })
        #expect(handler.began.isEmpty)
    }

    @Test func tooBigAnswerGetsShortError() async throws {
        let path = Self.socketPath()
        let huge = String(repeating: "z", count: CLICodec.maxResponseBytes + 1)
        let handler = Handler { request, _ in
            request.op == .transactions ? CLITransportTests.reply(to: request, message: huge)
                : CLITransportTests.reply(to: request)
        }
        let server = Self.server(path, handler: handler)
        try server.start()
        defer { server.stop() }

        let responses = try await Self.offPool {
            let client = try Self.trusted(path)
            defer { client.close() }
            return [try client.exchange(Self.request(.transactions), timeout: .seconds(5)),
                    try client.exchange(Self.request(.status), timeout: .seconds(3))]
        }
        #expect(responses[0] == CLIResponse(v: CLICodec.version, op: .transactions, data: nil, error: CLIError(
            kind: .other, message: "That answer is too big to send. Try a shorter period or fewer rows with -n.")))
        #expect(responses[0].error?.kind.exitCode == 1)
        #expect(responses[1].op == .status, "the connection carries on")
    }

    @Test func idleOrHalfSentFrameTimesOut() async throws {
        // What `finances chat` measures its quiet time against.
        #expect(CLIServerTransport.idleTimeout == .seconds(600))
        let path = Self.socketPath()
        let handler = Handler()
        let server = Self.server(path, handler: handler, readTimeout: .milliseconds(500))
        try server.start()
        defer { server.stop() }

        let results = try await Self.offPool {
            let idle = Raw.connect(path)
            let half = Raw.connect(path)
            guard idle >= 0, half >= 0 else { throw CLITransportError.refused }
            defer { Darwin.close(idle); Darwin.close(half) }
            let start = ContinuousClock.now
            Raw.send(half, Data([0, 0]))  // half a header, then nothing
            let a = Raw.drain(idle)
            let b = Raw.drain(half)
            return (a.bytes, a.eof, b.bytes, b.eof, start.duration(to: .now))
        }
        #expect(results.0 == 0 && results.1, "the idle connection is closed")
        #expect(results.2 == 0 && results.3, "the half-sent frame is closed")
        // The server's clock starts as it takes each connection, a little before `start`; the bounds leave room both ways.
        #expect(results.4 >= .milliseconds(300) && results.4 < .seconds(5))
        #expect(await Self.eventually { handler.closed.count == 2 })
        #expect(handler.began.isEmpty)
    }

    @Test func stalledReaderHitsWriteTimeout() async throws {
        let path = Self.socketPath()
        let big = String(repeating: "x", count: 4_000_000)  // far more than the socket buffers hold
        let handler = Handler { request, _ in CLITransportTests.reply(to: request, message: big) }
        let server = Self.server(path, handler: handler, writeTimeout: .milliseconds(300))
        try server.start()
        defer { server.stop() }

        let fd = try await Self.offPool {
            let fd = Raw.connect(path)
            guard fd >= 0 else { throw CLITransportError.refused }
            Raw.send(fd, try CLICodec.frame(Self.request(.status)))
            return fd  // and never read
        }
        defer { Darwin.close(fd) }
        #expect(await Self.eventually { handler.closed.count == 1 }, "the server gave up writing and closed")
    }

    @Test func clientTimesOutAndHangsUp() async throws {
        let path = Self.socketPath()
        let handler = Handler { request, cancelled in
            _ = await CLITransportTests.wait(for: cancelled)
            return CLITransportTests.reply(to: request)
        }
        let admitting = Admitting()
        let server = Self.server(path, verifier: admitting, handler: handler)
        try server.start()
        defer { server.stop() }

        let outcome = try await Self.offPool { () -> (Bool, CLITransportError?, Duration, CLITransportError?) in
            let client = try Self.trusted(path)
            defer { client.close() }
            // Taken before the request goes, so the hang-up below is on a connection the server is serving.
            let taken = admitting.waitUntilTaken()
            let start = ContinuousClock.now
            var first: CLITransportError?
            do throws(CLITransportError) {
                _ = try client.exchange(Self.request(.status), timeout: .milliseconds(200))
            } catch { first = error }
            let took = start.duration(to: .now)
            var second: CLITransportError?
            do throws(CLITransportError) {
                _ = try client.exchange(Self.request(.status), timeout: .seconds(1))
            } catch { second = error }
            return (taken, first, took, second)
        }
        try #require(outcome.0, "the server took the connection")
        #expect(outcome.1 == .timedOut)
        #expect(outcome.2 < .seconds(1))
        #expect(outcome.3 == .closed, "a timed-out connection is closed, not reused out of step")
        #expect(await Self.eventually { handler.cancelledAt.withLock { $0 } != nil }, "the server saw the hang-up")
    }

    // MARK: Cancellation and concurrency

    @Test func clientDisconnectCancelsHandler() async throws {
        let path = Self.socketPath()
        let handler = Handler { request, cancelled in
            _ = await CLITransportTests.wait(for: cancelled)
            return CLITransportTests.reply(to: request)
        }
        let server = Self.server(path, handler: handler)
        try server.start()
        defer { server.stop() }

        let fd = try await Self.offPool {
            let fd = Raw.connect(path)
            guard fd >= 0 else { throw CLITransportError.refused }
            Raw.send(fd, try CLICodec.frame(Self.request(.unlock)))
            return fd
        }
        #expect(await Self.eventually { handler.began.count == 1 })
        try await Task.sleep(for: .milliseconds(50))
        #expect(handler.cancelledAt.withLock { $0 } == nil, "nothing is cancelled while the client waits")

        let closedAt = ContinuousClock.now
        Darwin.close(fd)
        #expect(await Self.eventually(within: .seconds(2)) { handler.cancelledAt.withLock { $0 } != nil })
        let cancelledAt = try #require(handler.cancelledAt.withLock { $0 })
        #expect(closedAt.duration(to: cancelledAt) < .seconds(1))
        #expect(await Self.eventually { handler.closed.count == 1 })
    }

    @Test func hangUpBehindPipelinedBytesCancels() async throws {
        let path = Self.socketPath()
        let handler = Handler { request, cancelled in
            if request.op == .unlock { _ = await CLITransportTests.wait(for: cancelled) }
            return CLITransportTests.reply(to: request)
        }
        let server = Self.server(path, handler: handler)
        try server.start()
        defer { server.stop() }

        let fd = try await Self.offPool {
            let fd = Raw.connect(path)
            guard fd >= 0 else { throw CLITransportError.refused }
            Raw.send(fd, try CLICodec.frame(Self.request(.unlock)) + CLICodec.frame(Self.request(.status)))
            return fd
        }
        #expect(await Self.eventually { handler.began.count == 1 })
        try await Task.sleep(for: .milliseconds(150))
        #expect(handler.cancelledAt.withLock { $0 } == nil, "bytes waiting behind a request aren't a hang-up")

        let closedAt = ContinuousClock.now
        Darwin.close(fd)
        #expect(await Self.eventually(within: .seconds(2)) { handler.cancelledAt.withLock { $0 } != nil })
        let cancelledAt = try #require(handler.cancelledAt.withLock { $0 })
        #expect(closedAt.duration(to: cancelledAt) < .seconds(1))
        #expect(await Self.eventually { handler.closed.count == 1 })
    }

    @Test func writeToClosedPeerDoesNotKillProcess() async throws {
        let path = Self.socketPath()
        let handler = Handler { request, cancelled in
            guard request.op == .unlock else { return CLITransportTests.reply(to: request) }
            _ = await CLITransportTests.wait(for: cancelled)
            // Answer anyway, after the client is gone: the write must fail quietly, not raise SIGPIPE.
            return CLITransportTests.reply(to: request, message: String(repeating: "y", count: 100_000))
        }
        let server = Self.server(path, handler: handler)
        try server.start()
        defer { server.stop() }

        let fd = try await Self.offPool {
            let fd = Raw.connect(path)
            guard fd >= 0 else { throw CLITransportError.refused }
            Raw.send(fd, try CLICodec.frame(Self.request(.unlock)))
            return fd
        }
        #expect(await Self.eventually { handler.began.count == 1 })
        Darwin.close(fd)
        #expect(await Self.eventually { handler.closed.count == 1 })
        #expect(handler.ended == 1)

        // Still alive, and still serving.
        let response = try await Self.offPool {
            let client = try Self.trusted(path)
            defer { client.close() }
            return try client.exchange(Self.request(.status), timeout: .seconds(3))
        }
        #expect(response.op == .status)
    }

    @Test func twoClientsConcurrently() async throws {
        let path = Self.socketPath()
        let gate = CLICancellation()
        let handler = Handler { request, _ in
            if request.op == .unlock { _ = await CLITransportTests.wait(for: gate) }
            return CLITransportTests.reply(to: request)
        }
        let server = Self.server(path, handler: handler)
        try server.start()
        defer { server.stop() }

        async let slow = Self.offPool {
            let client = try Self.trusted(path)
            defer { client.close() }
            return try client.exchange(Self.request(.unlock), timeout: .seconds(10))
        }
        #expect(await Self.eventually { handler.began.count == 1 })

        let fast = try await Self.offPool {
            let client = try Self.trusted(path)
            defer { client.close() }
            let start = ContinuousClock.now
            let response = try client.exchange(Self.request(.status), timeout: .seconds(3))
            return (response, start.duration(to: .now))
        }
        #expect(fast.0.op == .status)
        #expect(fast.1 < .seconds(1), "B is answered while A's handler is still waiting")
        #expect(handler.ended == 1, "only B has finished")

        gate.cancel()
        #expect(try await slow.op == .unlock)
    }

    @Test func connectionClosedCalledOnce() async throws {
        let path = Self.socketPath()
        let handler = Handler()
        let admitting = Admitting()
        let server = Self.server(path, verifier: admitting, handler: handler)
        try server.start()

        // One connection ends by the client closing, after two exchanges.
        _ = try await Self.offPool {
            let client = try Self.trusted(path)
            defer { client.close() }
            _ = try client.exchange(Self.request(.status), timeout: .seconds(3))
            return try client.exchange(Self.request(.summary), timeout: .seconds(3))
        }
        #expect(await Self.eventually { handler.closed.count == 1 })
        let first = handler.began[0]

        // Another stays open and idle after one exchange, and a third never sends a byte, until the server stops.
        let idle = try await Self.offPool {
            let fd = Raw.connect(path)
            let silent = Raw.connect(path)
            guard fd >= 0, silent >= 0 else { throw CLITransportError.refused }
            Raw.send(fd, try CLICodec.frame(Self.request(.status)))
            _ = try Raw.response(fd)
            // All three taken (the first one, then these two) before the server stops: one still waiting to be
            // accepted then would never be served, so it would have no `connectionClosed` to count.
            return (fd, silent, admitting.waitUntilTaken(3))
        }
        defer { Darwin.close(idle.0); Darwin.close(idle.1) }
        #expect(idle.2, "the server took all three connections")
        #expect(await Self.eventually { handler.began.count == 3 })
        let second = handler.began[2]
        server.stop()
        #expect(await Self.eventually { handler.closed.count == 3 })
        try await Task.sleep(for: .milliseconds(200))

        let log = handler.log
        #expect(handler.closed.count == 3)
        #expect(handler.closed.filter { $0 == first }.count == 1)
        #expect(handler.closed.filter { $0 == second }.count == 1)
        for id in [first, second] {
            let last = log.lastIndex { if case .closed(id) = $0 { true } else { false } }!
            #expect(!log[(last + 1)...].contains { if case .ended(id, _, _) = $0 { true } else { false } })
            #expect(!log[(last + 1)...].contains { if case .began(id, _) = $0 { true } else { false } })
        }
    }

    // MARK: The cancel frame

    @Test func cancelStopsTheRunningRequestAndTheConnectionCarriesOn() async throws {
        let path = Self.socketPath()
        let handler = Self.slowAsk(limit: .seconds(20))
        let server = Self.server(path, handler: handler)
        try server.start()
        defer { server.stop() }

        let outcome = try await Self.offPool { () -> (Bool, CLIResponse, CLIResponse) in
            let client = try Self.trusted(path)
            defer { client.close() }
            try client.send(Self.request(.ask), timeout: .seconds(10))
            let running = Self.blockUntil { handler.began.count == 1 }
            try client.sendCancel()
            let stopped = try client.receive(timeout: .seconds(10))
            let next = try client.exchange(Self.request(.status), timeout: .seconds(10))
            return (running, stopped, next)
        }
        #expect(outcome.0, "the cancel came while the request was running")
        #expect(outcome.1 == Self.cancelled(.ask), "the stopped request's own answer slot says so")
        #expect(CLIError.cancelledMessage == "Cancelled.")
        #expect(outcome.2 == Self.statusAnswer, "the connection carries on")
        #expect(handler.cancelledAt.withLock { $0 } != nil, "the handler saw the cancellation")
        let id = try #require(handler.began.first)
        #expect(Array(handler.log.prefix(4)) == [.began(id, .ask), .ended(id, .ask, cancelled: true),
                                                 .began(id, .status), .ended(id, .status, cancelled: false)])
        #expect(handler.began.count == 2, "the cancel itself never reached the handler")
    }

    @Test func cancelAfterTheAnswerIsDroppedWithNoReply() async throws {
        let path = Self.socketPath()
        let handler = Self.slowAsk(limit: .seconds(10))
        let server = Self.server(path, handler: handler)
        try server.start()
        defer { server.stop() }

        let outcome = try await Self.offPool { () -> (CLIResponse, CLIResponse, Int32, Int32) in
            let client = try Self.trusted(path)
            let open = client.descriptor
            let fast = try client.exchange(Self.request(.summary), timeout: .seconds(10))
            try client.sendCancel()  // too late: the answer already came
            let next = try client.exchange(Self.request(.status), timeout: .seconds(10))
            client.close()
            return (fast, next, open, client.descriptor)
        }
        #expect(outcome.0 == Self.reply(to: Self.request(.summary)))
        #expect(outcome.1 == Self.statusAnswer, "no answer to the cancel came first")
        #expect(outcome.2 >= 0)
        #expect(outcome.3 == -1, "a closed connection has no descriptor")
        #expect(await Self.eventually(within: .seconds(10)) { handler.closed.count == 1 })
        let id = try #require(handler.began.first)
        #expect(handler.log == [.began(id, .summary), .ended(id, .summary, cancelled: false),
                                .began(id, .status), .ended(id, .status, cancelled: false), .closed(id)])
    }

    /// Esc just as the answer goes out. However the race goes, the client reads exactly one answer for the request,
    /// its own or `Cancelled.`, and nothing stray is left to be taken for the next request's.
    @Test func cancelRacingAFastAnswerLeavesExactlyOneResponse() async throws {
        let path = Self.socketPath()
        // `bills` fails at once, so a cancel that catches it running turns it into `Cancelled.`; `summary` succeeds.
        let handler = Handler { request, _ in
            CLITransportTests.reply(to: request, message: request.op == .bills ? "fast" : nil)
        }
        let server = Self.server(path, handler: handler)
        try server.start()
        defer { server.stop() }

        let rounds = 50
        let outcomes = try await Self.offPool { () -> [CLIResponse] in
            let client = try Self.trusted(path)
            defer { client.close() }
            var out: [CLIResponse] = []
            for round in 0..<rounds {
                try client.send(Self.request(round.isMultiple(of: 2) ? .summary : .bills), timeout: .seconds(10))
                try client.sendCancel()
                out.append(try client.receive(timeout: .seconds(10)))
                out.append(try client.exchange(Self.request(.status), timeout: .seconds(10)))
            }
            return out
        }
        try #require(outcomes.count == rounds * 2)
        for round in 0..<rounds {
            let op: CLIOp = round.isMultiple(of: 2) ? .summary : .bills
            let own = Self.reply(to: Self.request(op), message: op == .bills ? "fast" : nil)
            let raced = outcomes[round * 2], next = outcomes[round * 2 + 1]
            #expect(raced == own || raced == Self.cancelled(op), "round \(round): its own answer or Cancelled.")
            #expect(next == Self.statusAnswer, "round \(round): the next request got its own answer")
        }
        let began = handler.log.compactMap { event -> CLIOp? in if case .began(_, let op) = event { op } else { nil } }
        #expect(began == (0..<rounds).flatMap { [$0.isMultiple(of: 2) ? CLIOp.summary : .bills, .status] },
                "no cancel ever reached the handler")
    }

    /// A request that finished its work after the cancel frame reached it (a setting that was changed, an answer that
    /// was worked out) goes back as it is: it won the race. Only a failure is told as `Cancelled.`.
    @Test func successAfterTheCancelIsDeliveredAsItIs() async throws {
        let path = Self.socketPath()
        let handler = Handler { request, cancelled in
            guard request.op == .ask else { return CLITransportTests.reply(to: request) }
            _ = await CLITransportTests.wait(for: cancelled, limit: .seconds(20))
            return CLITransportTests.reply(to: request)  // finished anyway: a success
        }
        let server = Self.server(path, handler: handler)
        try server.start()
        defer { server.stop() }

        let outcome = try await Self.offPool { () -> (Bool, CLIResponse, CLIResponse) in
            let client = try Self.trusted(path)
            defer { client.close() }
            try client.send(Self.request(.ask), timeout: .seconds(10))
            let running = Self.blockUntil { handler.began.count == 1 }
            try client.sendCancel()
            let answer = try client.receive(timeout: .seconds(10))
            let next = try client.exchange(Self.request(.status), timeout: .seconds(10))
            return (running, answer, next)
        }
        #expect(outcome.0, "the cancel came while the request was running")
        #expect(outcome.1 == Self.reply(to: Self.request(.ask)), "a success isn't turned into Cancelled.")
        #expect(outcome.2 == Self.statusAnswer, "the connection carries on")
        let id = try #require(handler.began.first)
        #expect(Array(handler.log.prefix(2)) == [.began(id, .ask), .ended(id, .ask, cancelled: true)],
                "the cancel frame did stop the call")
    }

    @Test func pipelinedRequestStillWaitsItsTurn() async throws {
        let path = Self.socketPath()
        // Long enough for the watcher to look at the queued request many times over, were it to mistake it.
        let handler = Self.slowAsk(limit: .milliseconds(500))
        let server = Self.server(path, handler: handler)
        try server.start()
        defer { server.stop() }

        let responses = try await Self.offPool {
            let client = try Self.trusted(path)
            defer { client.close() }
            try client.send(Self.request(.ask), timeout: .seconds(10))
            try client.send(Self.request(.status), timeout: .seconds(10))
            return [try client.receive(timeout: .seconds(10)), try client.receive(timeout: .seconds(10))]
        }
        #expect(responses == [Self.slowAnswer, Self.statusAnswer])
        let id = try #require(handler.began.first)
        #expect(Array(handler.log.prefix(4)) == [.began(id, .ask), .ended(id, .ask, cancelled: false),
                                                 .began(id, .status), .ended(id, .status, cancelled: false)])
    }

    @Test func cancelBehindAPipelinedRequestIsNotSeenEarly() async throws {
        let path = Self.socketPath()
        let handler = Self.slowAsk(limit: .milliseconds(500))
        let server = Self.server(path, handler: handler)
        try server.start()
        defer { server.stop() }

        let responses = try await Self.offPool {
            let client = try Self.trusted(path)
            defer { client.close() }
            try client.send(Self.request(.ask), timeout: .seconds(10))
            try client.send(Self.request(.status), timeout: .seconds(10))
            try client.sendCancel()
            return [try client.receive(timeout: .seconds(10)), try client.receive(timeout: .seconds(10)),
                    try client.exchange(Self.request(.status), timeout: .seconds(10))]
        }
        #expect(responses[0] == Self.slowAnswer, "the ask finished normally: the cancel sat behind the status")
        // The cancel was sent before the ask's answer could be read, so it was for the ask: once the status is taken
        // up it's the first frame behind it, but it still doesn't stop the status.
        #expect(responses[1] == Self.statusAnswer)
        #expect(responses[2] == Self.statusAnswer, "the cancel got no answer of its own")
        let id = try #require(handler.began.first)
        #expect(Array(handler.log.prefix(4)) == [.began(id, .ask), .ended(id, .ask, cancelled: false),
                                                 .began(id, .status), .ended(id, .status, cancelled: false)])
        let began = handler.log.compactMap { event -> CLIOp? in if case .began(_, let op) = event { op } else { nil } }
        #expect(began == [.ask, .status, .status])
    }

    @Test func hangUpStillCancels() async throws {
        let path = Self.socketPath()
        let handler = Self.slowAsk(limit: .seconds(20))
        let server = Self.server(path, handler: handler)
        try server.start()
        defer { server.stop() }

        // A client that sent its request and hung up.
        let running = try await Self.offPool {
            let client = try Self.trusted(path)
            try client.send(Self.request(.ask), timeout: .seconds(10))
            let running = Self.blockUntil { handler.began.count == 1 }
            client.close()
            return running
        }
        #expect(running)
        #expect(await Self.eventually(within: .seconds(10)) { handler.closed.count == 1 })
        let first = try #require(handler.began.first)
        #expect(handler.log.contains(.ended(first, .ask, cancelled: true)))

        // One that hung up with part of a next frame queued, which the watcher was still waiting to see whole.
        let partial = Data(try CLICodec.frame(CLIRequest(v: CLICodec.version, op: .cancel, interactive: false,
                                                         args: CLIArgs())).prefix(3))
        let fd = try await Self.offPool {
            let fd = Raw.connect(path, receiveTimeout: 10)
            guard fd >= 0 else { throw CLITransportError.refused }
            Raw.send(fd, try CLICodec.frame(Self.request(.ask)) + partial)
            return fd
        }
        #expect(await Self.eventually(within: .seconds(10)) { handler.began.count == 2 })
        let second = handler.began[1]
        Darwin.close(fd)
        #expect(await Self.eventually(within: .seconds(10)) { handler.closed.count == 2 })
        #expect(handler.log.contains(.ended(second, .ask, cancelled: true)))
    }

    /// The design's last cancel-frame case: something that isn't a request, queued behind a running one, is left for
    /// the loop as before (the request is answered, then the connection ends with nothing more).
    @Test func malformedFrameBehindARunningRequestIsTreatedAsBefore() async throws {
        let path = Self.socketPath()
        let handler = Self.slowAsk(limit: .milliseconds(300))
        let server = Self.server(path, handler: handler)
        try server.start()
        defer { server.stop() }

        let outcome = try await Self.offPool {
            let fd = Raw.connect(path, receiveTimeout: 10)
            guard fd >= 0 else { throw CLITransportError.refused }
            defer { Darwin.close(fd) }
            let body = Data(#"{"v":2,"op":"cancel""#.utf8)  // cut short: not a request
            let n = UInt32(body.count)
            let header = Data([0, 0, UInt8(n >> 8 & 0xFF), UInt8(n & 0xFF)])
            Raw.send(fd, try CLICodec.frame(Self.request(.ask)) + header + body)
            return (try Raw.response(fd), Raw.drain(fd))
        }
        #expect(outcome.0 == Self.slowAnswer, "not a cancel, so the request ran its course")
        #expect(outcome.1.bytes == 0 && outcome.1.eof, "then the connection ended with no answer")
        #expect(await Self.eventually(within: .seconds(10)) { handler.closed.count == 1 })
        #expect(handler.began.count == 1)
    }

    // MARK: The socket file

    @Test func staleSocketFileReplaced() async throws {
        let path = Self.socketPath()
        #expect(Raw.makeStaleSocket(at: path))
        #expect(Self.node(path)?.type == S_IFSOCK)
        #expect(throws: CLITransportError.refused) { try CLIClientConnection.connect(path: path) }

        let handler = Handler()
        let server = Self.server(path, handler: handler)
        try server.start()
        defer { server.stop() }
        #expect(Self.node(path)?.permissions == 0o600)
        let response = try await Self.offPool {
            let client = try Self.trusted(path)
            defer { client.close() }
            return try client.exchange(Self.request(.status), timeout: .seconds(3))
        }
        #expect(response.op == .status)
    }

    @Test func existingNonSocketIsNeverRemoved() throws {
        let files = FileManager.default
        let keep = Data("keep me".utf8)

        let file = Self.socketPath()
        #expect(files.createFile(atPath: file, contents: keep))
        let folder = Self.socketPath()
        try files.createDirectory(atPath: folder, withIntermediateDirectories: false)
        let link = Self.socketPath()
        try files.createSymbolicLink(atPath: link, withDestinationPath: file)
        let dangling = Self.socketPath()
        try files.createSymbolicLink(atPath: dangling, withDestinationPath: Self.socketPath())

        for path in [file, folder, link, dangling] {
            let server = Self.server(path, handler: Handler())
            #expect(throws: CLITransportError.system(EEXIST)) { try server.start() }
            server.stop()
        }
        #expect(files.contents(atPath: file) == keep)
        #expect(Self.node(file)?.type == S_IFREG)
        #expect(Self.node(folder)?.type == S_IFDIR)
        #expect(Self.node(link)?.type == S_IFLNK)
        #expect(try files.destinationOfSymbolicLink(atPath: link) == file)
        #expect(Self.node(dangling)?.type == S_IFLNK)
    }

    @Test func liveSocketIsNotStolen() async throws {
        let path = Self.socketPath()
        let first = Self.server(path, handler: Handler())
        try first.start()
        defer { first.stop() }

        let second = Self.server(path, handler: Handler())
        #expect(throws: CLITransportError.system(EADDRINUSE)) { try second.start() }
        second.stop()  // never started: must not touch the first one's socket

        #expect(Self.node(path)?.type == S_IFSOCK)
        let response = try await Self.offPool {
            let client = try Self.trusted(path)
            defer { client.close() }
            return try client.exchange(Self.request(.status), timeout: .seconds(3))
        }
        #expect(response.op == .status)
    }

    @Test func stopCancelsHandlersAndUnlinksItsSocket() async throws {
        let path = Self.socketPath()
        let handler = Handler { request, cancelled in
            _ = await CLITransportTests.wait(for: cancelled)
            return CLITransportTests.reply(to: request)
        }
        let server = Self.server(path, handler: handler)
        try server.start()

        let fd = try await Self.offPool {
            let fd = Raw.connect(path)
            guard fd >= 0 else { throw CLITransportError.refused }
            Raw.send(fd, try CLICodec.frame(Self.request(.unlock)))
            return fd
        }
        defer { Darwin.close(fd) }
        #expect(await Self.eventually { handler.began.count == 1 })

        let stoppedAt = ContinuousClock.now
        server.stop()
        #expect(Self.node(path) == nil, "its own socket is unlinked")
        #expect(throws: CLITransportError.notFound) { try CLIClientConnection.connect(path: path) }
        #expect(await Self.eventually(within: .seconds(2)) { handler.cancelledAt.withLock { $0 } != nil })
        let cancelledAt = try #require(handler.cancelledAt.withLock { $0 })
        #expect(stoppedAt.duration(to: cancelledAt) < .seconds(1))
        #expect(await Self.eventually { handler.closed.count == 1 })
        server.stop()  // twice is harmless
        #expect(throws: CLITransportError.self) { try server.start() }
    }

    @Test func stopLeavesAReplacedPathAlone() throws {
        let files = FileManager.default
        let path = Self.socketPath()
        let server = Self.server(path, handler: Handler())
        try server.start()
        // Someone moves the socket aside and puts a file of theirs at the path: stop() must leave both alone.
        let aside = path + ".moved"
        try files.moveItem(atPath: path, toPath: aside)
        #expect(files.createFile(atPath: path, contents: Data("theirs".utf8)))
        server.stop()
        #expect(files.contents(atPath: path) == Data("theirs".utf8))
        #expect(Self.node(aside)?.type == S_IFSOCK)
    }

    @Test func pathTooLongRejected() throws {
        let folder = FileManager.default.temporaryDirectory.path
        let long = folder + "/" + String(repeating: "f", count: max(1, CLINames.maxSocketPathBytes + 1 - folder.utf8.count - 1))
        #expect(long.utf8.count == CLINames.maxSocketPathBytes + 1)
        let server = Self.server(long, handler: Handler())
        #expect(throws: CLITransportError.pathTooLong) { try server.start() }
        #expect(throws: CLITransportError.pathTooLong) { try CLIClientConnection.connect(path: long) }
        #expect(Self.node(long) == nil, "nothing was created")
    }

    @Test func longestPathFits() async throws {
        // A folder name padded so `<folder>/fx-xxxxxxxx.sock` is exactly the longest path `sun_path` holds.
        let temp = FileManager.default.temporaryDirectory.path
        let name = 16  // "fx-" + 8 hex + ".sock"
        let pad = CLINames.maxSocketPathBytes - temp.utf8.count - 1 - 1 - name
        try #require(pad >= 4, "the temp folder's path is too long for this check")
        let folder = temp + "/" + "fx-p" + String(repeating: "a", count: pad - 4)
        try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        let hex = String(format: "%08x", UInt32.random(in: .min ... .max))
        let path = folder + "/fx-\(hex).sock"
        #expect(path.utf8.count == CLINames.maxSocketPathBytes)

        let server = Self.server(path, handler: Handler())
        try server.start()
        defer { server.stop() }
        let response = try await Self.offPool {
            let client = try Self.trusted(path)
            defer { client.close() }
            return try client.exchange(Self.request(.status), timeout: .seconds(3))
        }
        #expect(response.op == .status)
    }

    // MARK: The client

    /// macOS can answer a send to a peer that just dropped the connection with ENOTCONN, not EPIPE. A socket that was
    /// never connected gives ENOTCONN every time, on both send and recv, so it drives the real read and write paths.
    @Test func enotconnIsClosed() throws {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        try #require(fd >= 0)
        defer { Darwin.close(fd) }
        #expect(CLISocket.setNoSigPipe(fd) && CLISocket.setNonBlocking(fd))
        let deadline = ContinuousClock.now + .seconds(1)
        #expect(throws: CLITransportError.closed) { try CLISocket.writeAll(fd, Data([0, 0, 0, 1, 0]), deadline: deadline) }
        #expect(throws: CLITransportError.closed) { try CLISocket.readExactly(fd, 4, deadline: deadline) }
        #expect(throws: CLITransportError.closed) { try CLISocket.readFrame(fd, cap: 16, deadline: deadline) }
    }

    @Test func peerGoneErrnosAreClosed() {
        for error in [EPIPE, ECONNRESET, ENOTCONN] { #expect(CLISocket.failure(error) == .closed) }
        for error in [EBADF, EIO, ENOBUFS] { #expect(CLISocket.failure(error) == .system(error)) }
    }

    @Test func clientConnectErrorsAndClose() async throws {
        #expect(throws: CLITransportError.notFound) { try CLIClientConnection.connect(path: Self.socketPath()) }

        let path = Self.socketPath()
        let server = Self.server(path, handler: Handler())
        try server.start()
        defer { server.stop() }
        let after = try await Self.offPool { () -> CLITransportError? in
            let client = try Self.trusted(path)
            client.close()
            client.close()  // idempotent
            do throws(CLITransportError) {
                _ = try client.exchange(Self.request(.status), timeout: .seconds(1))
            } catch { return error }
            return nil
        }
        #expect(after == .closed)
    }

    @Test func clientSendsNothingBeforeTheServerPassedItsCheck() async throws {
        let path = Self.socketPath()
        let handler = Handler()
        let admitting = Admitting()
        let server = Self.server(path, verifier: admitting, handler: handler)
        try server.start()
        defer { server.stop() }

        let outcome = try await Self.offPool { () -> (Bool, CLIPeerCheck, [CLITransportError?]) in
            let client = try CLIClientConnection.connect(path: path)
            defer { client.close() }
            // The server is reading this connection before the client tries anything, so a byte sent would reach the
            // handler, and the connection's end comes as `connectionClosed`.
            let taken = admitting.waitUntilTaken()
            func attempt() -> CLITransportError? {
                do throws(CLITransportError) {
                    _ = try client.exchange(Self.request(.status), timeout: .seconds(1))
                } catch { return error }
                return nil
            }
            let unchecked = attempt()
            // The test process isn't signed as Finances, so the real check runs, fails, and says where.
            let check = client.checkServer(identifier: CLINames.appIdentifier)
            let failed = attempt()
            let refused = client.checkServer(with: DenyAll()) ? nil : attempt()
            return (taken, check, [unchecked, failed, refused])
        }
        try #require(outcome.0, "the server took the connection")
        #expect(outcome.2 == [.peerRejected, .peerRejected, .peerRejected])
        #expect(outcome.1.passed == false)
        #expect(outcome.1.sockoptErrno == 0, "the audit token was read from the connection")
        #expect(outcome.1.pid == getpid())
        #expect(await Self.eventually { handler.closed.count == 1 })
        #expect(handler.began.isEmpty, "not a byte of the request reached the server")
    }

    // MARK: CLICancellation

    @Test func cancellationRunsEachBodyExactlyOnce() async throws {
        let before = CLICancellation()
        let count = Mutex(0)
        before.onCancel { count.withLock { $0 += 1 } }
        #expect(!before.isCancelled)
        before.cancel()
        before.cancel()
        #expect(before.isCancelled)
        #expect(count.withLock { $0 } == 1)
        before.onCancel { count.withLock { $0 += 10 } }  // already cancelled: runs at once
        #expect(count.withLock { $0 } == 11)

        let finished = CLICancellation()
        finished.onCancel { count.withLock { $0 += 100 } }
        finished.finish()
        finished.cancel()
        #expect(!finished.isCancelled, "a call that already returned is never cancelled after the fact")
        #expect(count.withLock { $0 } == 11)

        // Racing registration and cancellation: every body still runs exactly once.
        for _ in 0..<200 {
            let token = CLICancellation()
            let runs = Mutex(0)
            await withTaskGroup(of: Void.self) { group in
                for _ in 0..<4 { group.addTask { token.onCancel { runs.withLock { $0 += 1 } } } }
                group.addTask { token.cancel() }
            }
            #expect(runs.withLock { $0 } == 4)
        }
    }

    /// The watcher's race rule rests on this: a call that already returned is never cancelled after the fact, so a
    /// cancel read just as the answer went out reports that the answer won.
    @Test func finishedCallIsNeverCancelled() {
        let call = CLICancellation()
        let ran = Mutex(0)
        call.onCancel { ran.withLock { $0 += 1 } }
        call.finish()
        call.cancel()
        #expect(!call.isCancelled)
        call.onCancel { ran.withLock { $0 += 1 } }  // registered once it finished: never runs
        call.cancel()
        #expect(!call.isCancelled)
        #expect(ran.withLock { $0 } == 0, "nothing registered runs after the call returned")
    }
}
#endif
