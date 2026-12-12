// The local socket between the Mac app and the `finances` tool. The app listens on a Unix socket (mode 0600) in its App
// Group container; each side checks the other's code signature from the connection itself before anything else
// happens, and an unverified peer gets no byte at all. Frames are CLICodec's: a 4-byte length, then JSON.
//
// Every blocking call (accept, poll, recv, send, the peer check, waiting for a handler) runs on a dispatch queue, never
// on the Swift concurrency pool. Each connection has its own serial queue, so a slow handler on one connection never
// holds up another; the async handler is reached through a `Task` the connection's queue waits for. While a handler
// runs, a watcher on the connection cancels its `CLICancellation` as soon as the client hangs up or sends a cancel
// frame (a `cancel` request, which stops that one request and keeps the connection).
#if os(macOS)
import Darwin
import Foundation
import Synchronization

public enum CLITransportError: Error, Equatable, Sendable {
    /// The socket path doesn't fit in `sun_path` (`CLINames.maxSocketPathBytes`).
    case pathTooLong
    /// Nothing at the socket path: no Finances is listening for this profile.
    case notFound
    /// A socket file is there, but nobody is listening on it.
    case refused
    /// The server hasn't passed `checkServer` on this connection, so nothing was sent.
    case peerRejected
    case timedOut
    /// The other side closed the connection, or this side already had.
    case closed
    case codec(CLICodecError)
    /// Any other failure, with its `errno`.
    case system(Int32)
}

/// One accepted connection, for as long as it's open. A `finances` run uses one connection for all its requests.
public struct CLIConnectionID: Hashable, Sendable, CustomStringConvertible {
    public let uuid: UUID
    public init() { uuid = UUID() }
    public var description: String { uuid.uuidString }
}

/// Fires when the client behind a request hangs up or sends a cancel frame (or the server stops) while the request is
/// being handled. One per handler call: once the call has returned, nothing it registered ever runs.
public final class CLICancellation: Sendable {
    private struct State {
        var cancelled = false
        /// The call this belongs to has returned.
        var finished = false
        var bodies: [@Sendable () -> Void] = []
    }

    private let state = Mutex(State())

    public init() {}

    public var isCancelled: Bool { state.withLock { $0.cancelled } }

    /// Runs `body` once: at once if this is already cancelled, otherwise when it's cancelled (never, if it isn't).
    public func onCancel(_ body: @escaping @Sendable () -> Void) {
        let runNow = state.withLock { state -> Bool in
            if state.cancelled { return true }
            if !state.finished { state.bodies.append(body) }
            return false
        }
        if runNow { body() }
    }

    func cancel() {
        let bodies = state.withLock { state -> [@Sendable () -> Void] in
            guard !state.cancelled, !state.finished else { return [] }
            state.cancelled = true
            defer { state.bodies = [] }
            return state.bodies
        }
        for body in bodies { body() }
    }

    /// The call returned: a later hang-up or stop doesn't cancel it, and what it registered is let go.
    func finish() {
        state.withLock { state in
            state.finished = true
            state.bodies = []
        }
    }
}

/// Decides whether the process on the other end of a connected socket may talk to this side. It runs before a byte is
/// read or written.
public protocol CLIPeerVerifier: Sendable {
    func verify(socket fd: Int32) -> Bool
}

/// The real gate: the peer's code signature, from the connection's audit token, against `CLINames.requirement`.
public struct CLICodeSigningVerifier: CLIPeerVerifier {
    public let identifier: String

    public init(identifier: String) { self.identifier = identifier }

    public func verify(socket fd: Int32) -> Bool {
        CLIPeer.check(socket: fd, requirement: CLINames.requirement(identifier: identifier)).passed
    }
}

/// What the app does with requests. Calls on one connection come one at a time, in order; `connectionClosed` comes
/// once per verified connection, after its last `handle` returned. A `cancel` request never comes here.
///
/// What a handler must do:
/// - Once `cancelled` fires (the client sent a cancel frame or hung up, or the server is stopping), return promptly.
///   After a cancel frame a failure is answered as `Cancelled.`, while a success (work that finished anyway) goes back
///   as it is; after a hang-up the answer goes nowhere. The connection's queue waits for `handle` to return before it
///   answers or closes.
/// - A body given to `cancelled.onCancel` runs on whichever thread cancels, which may be the main thread, and maybe
///   before `onCancel` itself returns. It must be quick, must not block or wait for the main actor, and should hop
///   (for example with `Task { @MainActor in … }`) to touch main-actor state.
public protocol CLIRequestHandling: Sendable {
    func handle(_ request: CLIRequest, connection: CLIConnectionID, cancelled: CLICancellation) async -> CLIResponse
    func connectionClosed(_ id: CLIConnectionID) async
}

// MARK: - Server

public final class CLIServerTransport: Sendable {
    private let socketPath: String
    private let verifier: any CLIPeerVerifier
    private let handler: any CLIRequestHandling
    private let readTimeout: Duration
    private let writeTimeout: Duration
    private let acceptQueue = DispatchQueue(label: "com.example.money.cli.accept")
    private let state = Mutex(State())

    private struct FileID: Equatable {
        var device: dev_t
        var inode: ino_t
    }

    private struct Live {
        let fd: Int32
        /// The call being handled right now, if any.
        var call: CLICancellation?
    }

    private struct State {
        enum Phase { case idle, listening, stopped }
        var phase = Phase.idle
        var listener: DispatchSourceRead?
        var listenerClosed: DispatchSemaphore?
        /// The socket file this server made, so nothing else is ever unlinked.
        var socketFile: FileID?
        var live: [CLIConnectionID: Live] = [:]
    }

    /// How long a connection may wait between requests before the app closes it, and its chat with it.
    public static let idleTimeout: Duration = .seconds(600)

    /// `readTimeout` bounds each request frame, including the wait for it (so it's also the idle timeout);
    /// `writeTimeout` bounds each answer frame.
    public init(socketPath: String, verifier: any CLIPeerVerifier, handler: any CLIRequestHandling,
                readTimeout: Duration = CLIServerTransport.idleTimeout, writeTimeout: Duration = .seconds(5)) {
        self.socketPath = socketPath
        self.verifier = verifier
        self.handler = handler
        self.readTimeout = readTimeout
        self.writeTimeout = writeTimeout
    }

    /// Replaces a stale socket file (one nobody answers on), binds, makes the file owner-only, then listens. Anything
    /// at the path that isn't a socket is left alone (`EEXIST`), and so is a socket another copy is answering on
    /// (`EADDRINUSE`). A server starts at most once.
    public func start() throws(CLITransportError) {
        let path = socketPath
        guard path.utf8.count <= CLINames.maxSocketPathBytes else { throw .pathTooLong }
        guard !path.utf8.contains(0) else { throw .system(EINVAL) }
        try state.withLock { (state: inout State) throws(CLITransportError) in
            guard state.phase == .idle else { throw .system(state.phase == .listening ? EALREADY : EINVAL) }
            try Self.clearStaleSocket(at: path)
            let (fd, file) = try Self.listen(at: path)
            let closed = DispatchSemaphore(value: 0)
            let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: acceptQueue)
            source.setEventHandler { [self] in acceptAll(listener: fd, source: source) }
            source.setCancelHandler {
                Darwin.close(fd)
                closed.signal()
            }
            state.phase = .listening
            state.listener = source
            state.listenerClosed = closed
            state.socketFile = file
            source.resume()
        }
    }

    /// Closes the listener and every open connection; handlers in flight see their cancellation. Unlinks the socket
    /// file only if it's still the one this server made. Calling it again, or before `start`, does nothing more.
    public func stop() {
        typealias Taken = (source: DispatchSourceRead?, closed: DispatchSemaphore?, file: FileID?,
                           calls: [CLICancellation])
        let (source, closed, file, calls) = state.withLock { state -> Taken in
            let wasListening = state.phase == .listening
            state.phase = .stopped
            guard wasListening else { return (nil, nil, nil, []) }
            // Wake every connection: its blocked poll returns, and its own queue closes the descriptor. Done under the
            // lock, so a connection that already closed its descriptor (and left `live`) is never touched.
            for live in state.live.values { shutdown(live.fd, SHUT_RDWR) }
            let calls = state.live.values.compactMap(\.call)
            defer {
                state.listener = nil
                state.listenerClosed = nil
                state.socketFile = nil
            }
            return (state.listener, state.listenerClosed, state.socketFile, calls)
        }
        for call in calls { call.cancel() }
        if let source {
            source.cancel()
            _ = closed?.wait(timeout: .now() + 2)
        }
        if let file { Self.unlinkIfOurs(socketPath, file) }
    }

    // MARK: Setting up

    private static func fileID(_ path: String) -> (FileID, mode_t)? {
        var info = stat()
        guard lstat(path, &info) == 0 else { return nil }
        return (FileID(device: info.st_dev, inode: info.st_ino), info.st_mode)
    }

    /// Leaves the path empty, or throws. Never follows a symlink, and only ever unlinks a socket nobody answers on.
    private static func clearStaleSocket(at path: String) throws(CLITransportError) {
        var info = stat()
        guard lstat(path, &info) == 0 else {
            let error = errno
            if error == ENOENT { return }
            throw .system(error)
        }
        guard info.st_mode & S_IFMT == S_IFSOCK else { throw .system(EEXIST) }
        let file = FileID(device: info.st_dev, inode: info.st_ino)
        switch probe(path) {
        case 0: throw .system(EADDRINUSE)  // another copy of Finances is answering there
        case ECONNREFUSED: break           // left behind by a copy that's gone
        case ENOENT: return                // gone meanwhile
        case let error: throw .system(error)
        }
        // Unlink only the very file that was probed.
        guard let (again, againMode) = fileID(path) else { return }
        guard again == file, againMode & S_IFMT == S_IFSOCK else { throw .system(EEXIST) }
        if unlink(path) != 0, errno != ENOENT { throw .system(errno) }
    }

    /// 0 when something accepted a connection at `path`, else the `connect` errno. Sends nothing.
    private static func probe(_ path: String) -> Int32 {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return errno }
        defer { Darwin.close(fd) }
        _ = CLISocket.setCloseOnExec(fd)
        return CLISocket.withAddress(path) { Darwin.connect(fd, $0, $1) } == 0 ? 0 : errno
    }

    /// bind, then chmod 0600, then listen: no client can connect before `listen`, so the file is never wider open.
    private static func listen(at path: String) throws(CLITransportError) -> (Int32, FileID) {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw .system(errno) }
        guard CLISocket.setCloseOnExec(fd) else {
            let error = errno
            Darwin.close(fd)
            throw .system(error)
        }
        guard CLISocket.withAddress(path, { bind(fd, $0, $1) }) == 0 else {
            let error = errno
            Darwin.close(fd)
            throw .system(error)
        }
        guard let (file, mode) = fileID(path), mode & S_IFMT == S_IFSOCK else {
            Darwin.close(fd)  // the path changed under us: whatever is there now isn't known to be ours
            throw .system(EEXIST)
        }
        func fail(_ error: Int32) -> CLITransportError {
            Darwin.close(fd)
            unlinkIfOurs(path, file)
            return .system(error)
        }
        // Not `chmod`: that would follow a symlink swapped in at the path.
        guard fchmodat(AT_FDCWD, path, 0o600, AT_SYMLINK_NOFOLLOW) == 0 else { throw fail(errno) }
        guard let (checked, checkedMode) = fileID(path), checked == file, checkedMode & 0o7777 == 0o600 else {
            throw fail(EPERM)
        }
        guard Darwin.listen(fd, SOMAXCONN) == 0 else { throw fail(errno) }
        guard CLISocket.setNonBlocking(fd) else { throw fail(errno) }
        return (fd, file)
    }

    private static func unlinkIfOurs(_ path: String, _ file: FileID) {
        guard let (now, mode) = fileID(path), now == file, mode & S_IFMT == S_IFSOCK else { return }
        unlink(path)
    }

    // MARK: Connections

    private func acceptAll(listener: Int32, source: any DispatchSourceRead) {
        while true {
            let fd = accept(listener, nil, nil)
            if fd >= 0 {
                admit(fd)
                continue
            }
            switch errno {
            case EINTR, ECONNABORTED:
                continue
            case EMFILE, ENFILE, ENOBUFS, ENOMEM:
                // Out of descriptors: the listener stays readable, so pause instead of spinning on it.
                source.suspend()
                acceptQueue.asyncAfter(deadline: .now() + .milliseconds(100)) { source.resume() }
                return
            default:
                return  // EAGAIN: nothing more waiting
            }
        }
    }

    private func admit(_ fd: Int32) {
        // First of all: a write to a client that hung up must fail with EPIPE, never raise SIGPIPE in the app. A client
        // that already hung up before it was accepted fails here (Darwin refuses `setsockopt` on a socket whose peer
        // has gone, EINVAL), so it's closed unseen: it never reaches the verifier or the handler.
        guard CLISocket.setNoSigPipe(fd), CLISocket.setCloseOnExec(fd), CLISocket.setNonBlocking(fd) else {
            Darwin.close(fd)
            return
        }
        let id = CLIConnectionID()
        let admitted = state.withLock { state -> Bool in
            guard state.phase == .listening else { return false }
            state.live[id] = Live(fd: fd)
            return true
        }
        guard admitted else {
            Darwin.close(fd)
            return
        }
        DispatchQueue(label: "com.example.money.cli.connection").async { [self] in serve(fd, id: id) }
    }

    private func serve(_ fd: Int32, id: CLIConnectionID) {
        // The gate: who is on the other end, from the connection itself, before a byte is read or written. A peer
        // that fails it is closed without a byte and never reaches the handler.
        let verified = verifier.verify(socket: fd)
        if verified { converse(fd, id: id) }
        // Leave `live` first, then close: `stop()` only shuts down descriptors still in `live`.
        state.withLock { _ = $0.live.removeValue(forKey: id) }
        Darwin.close(fd)
        if verified { Self.wait { [handler] in await handler.connectionClosed(id) } }
    }

    /// Request, answer, request, answer… until the client closes, goes quiet, or sends something that isn't a request.
    private func converse(_ fd: Int32, id: CLIConnectionID) {
        let watchQueue = DispatchQueue(label: "com.example.money.cli.watch")
        // How many of the bytes queued now were already there when the last answer was written. The client sent them
        // before it could have read that answer, so a cancel among them was for that request or an earlier one, never
        // for a later one: it's only read here, and dropped.
        var sentBeforeLastAnswer = 0
        while true {
            let body: Data
            do throws(CLITransportError) {
                body = try CLISocket.readFrame(fd, cap: CLICodec.maxRequestBytes, deadline: .now + readTimeout)
            } catch {
                return  // closed, idle too long, too large or cut off: the connection ends with no answer
            }
            sentBeforeLastAnswer = max(0, sentBeforeLastAnswer - CLICodec.headerBytes - body.count)
            let request: CLIRequest
            do {
                request = try CLICodec.request(from: body)
            } catch CLICodecError.unsupportedVersion {
                // A verified `finances` from another build: tell it why, once, in this side's version, then close.
                if let frame = Self.versionMismatch {
                    try? CLISocket.writeAll(fd, frame, deadline: .now + writeTimeout)
                }
                return
            } catch {
                return  // malformed or unknown: refused, with no answer
            }
            // A cancel that came once its request was answered (the answer won the race), or with nothing running:
            // read, and dropped with no answer.
            if request.op == .cancel { continue }
            guard let stop = StopPipe() else { return }
            let call = CLICancellation()
            let began = state.withLock { state -> Bool in
                guard state.phase == .listening else { return false }
                state.live[id]?.call = call
                return true
            }
            guard began else {
                stop.wake()
                stop.closeReadEnd()
                return
            }
            let watcherDone = DispatchSemaphore(value: 0)
            let stoppedByClient = Slot<Bool>()
            // This request was already queued when the last answer went out, and so is everything behind it.
            let pipelined = sentBeforeLastAnswer > 0
            watchQueue.async {
                let stopped = Self.watch(fd, until: stop.readEnd, call: call, pipelined: pipelined)
                stoppedByClient.value.withLock { $0 = stopped }
                watcherDone.signal()
            }
            var response = Self.wait { [handler] in await handler.handle(request, connection: id, cancelled: call) }
            call.finish()
            stop.wake()
            watcherDone.wait()  // from here on, nothing but this queue touches `fd`
            stop.closeReadEnd()
            state.withLock { $0.live[id]?.call = nil }
            // Stopped by the client's cancel frame: a failure (a dismissed Touch ID, a stopped answer) is told as
            // `Cancelled.`. A success is work that finished anyway (a setting changed, an answer worked out): it won
            // the race, and goes back as it is.
            if stoppedByClient.value.withLock({ $0 }) == true, response.error != nil {
                response = Self.cancelled(request)
            }
            sentBeforeLastAnswer = CLISocket.queuedBytes(fd)  // before the answer, which the client may act on at once

            // Answered even after a hang-up: the write then fails with EPIPE (no SIGPIPE) and the loop ends.
            guard let frame = (try? CLICodec.frame(response)) ?? Self.unsendable(request) else { return }
            do { try CLISocket.writeAll(fd, frame, deadline: .now + writeTimeout) } catch { return }
        }
    }

    /// Used when the handler's answer can't be framed (over `maxResponseBytes`), so the client isn't left waiting.
    private static func unsendable(_ request: CLIRequest) -> Data? {
        let message = "That answer is too big to send. Try a shorter period or fewer rows with -n."
        return try? CLICodec.frame(CLIResponse(v: CLICodec.version, op: request.op, data: nil,
                                               error: CLIError(kind: .other, message: message)))
    }

    /// The answer to a request the client stopped with a cancel frame, unless it succeeded anyway.
    private static func cancelled(_ request: CLIRequest) -> CLIResponse {
        CLIResponse(v: CLICodec.version, op: request.op, data: nil,
                    error: CLIError(kind: .other, message: CLIError.cancelledMessage))
    }

    /// The one answer to a request in another protocol version (exit 6).
    private static let versionMismatch = try? CLICodec.frame(CLIResponse(
        v: CLICodec.version, op: nil, data: nil,
        error: CLIError(kind: .appUpdated,
                        message: "Finances and the finances command are different versions. Quit Finances and open it again.")))

    /// Watches the connection while its handler runs, and cancels the call when the client hangs up (end of stream,
    /// `POLLHUP` or an error) or sends a cancel frame. Only a cancel that is the first frame queued behind the running
    /// request counts, and it's read off the socket here. A first frame that's anything else is a next request sent
    /// early (pipelined): it's left for the loop, it isn't a hang-up, and nothing behind it is looked at, so a cancel
    /// queued behind it is never seen early. With `pipelined`, the request itself came queued behind an earlier one,
    /// and so did whatever is queued behind it now: none of that is looked at either. Returns once `stop` becomes
    /// readable (its write end was closed) or after cancelling: true when the client's cancel frame stopped the call.
    private static func watch(_ fd: Int32, until stop: Int32, call: CLICancellation, pipelined: Bool) -> Bool {
        /// What's known of the bytes queued behind the running request.
        enum Queued { case nothing, unread, pipelined }
        var queued = pipelined ? Queued.pipelined : .nothing
        while true {
            if queued == .unread {
                switch CLISocket.firstQueuedFrame(fd, limit: maxCancelFrameBytes) {
                case .nothing:
                    queued = .nothing
                case .incomplete:
                    break  // looked at again on the next tick
                case .other:
                    queued = .pipelined
                case .cancel(let bytes):
                    // Off the socket, so the loop never reads it as a request. The bytes are all there already.
                    do throws(CLITransportError) {
                        _ = try CLISocket.readExactly(fd, bytes, deadline: .now + .seconds(1))
                    } catch {
                        shutdown(fd, SHUT_RDWR)  // the stream may be out of step: the connection ends
                        call.cancel()
                        return false
                    }
                    call.cancel()
                    return call.isCancelled  // false when the call had already returned: its answer won the race
                case .gone:
                    call.cancel()
                    return false
                }
            }
            var fds = [pollfd(fd: stop, events: Int16(POLLIN), revents: 0),
                       pollfd(fd: fd, events: Int16(POLLIN | POLLHUP), revents: 0)]
            // With bytes queued the socket stays readable, so it's polled for the hang-up flag every 50 ms instead
            // (and, while the first queued frame isn't whole yet, looked at again).
            let waiting = queued == .nothing
            let n = poll(&fds, waiting ? 2 : 1, waiting ? -1 : 50)
            if n < 0 {
                if errno == EINTR { continue }
                call.cancel()
                return false
            }
            if fds[0].revents != 0 { return false }
            if !waiting {
                if CLISocket.hungUp(fd) {
                    call.cancel()
                    return false
                }
                continue
            }
            let revents = Int32(fds[1].revents)
            if revents & (POLLHUP | POLLERR | POLLNVAL) != 0 {
                call.cancel()
                return false
            }
            if revents & POLLIN != 0 { queued = .unread }
        }
    }

    /// The most a cancel frame, header included, may take. A first queued frame that says it's longer isn't a cancel.
    static let maxCancelFrameBytes = 1_024

    /// Runs an async call from a dispatch queue and blocks that queue (never a concurrency-pool thread) until it's done.
    private static func wait<T: Sendable>(_ body: @escaping @Sendable () async -> T) -> T {
        let slot = Slot<T>()
        let done = DispatchSemaphore(value: 0)
        Task {
            let value = await body()
            slot.value.withLock { $0 = value }
            done.signal()
        }
        done.wait()
        return slot.value.withLock { $0! }
    }

    private final class Slot<T: Sendable>: Sendable {
        let value = Mutex<T?>(nil)
    }

    /// A pipe that wakes a watcher: closing the write end makes the read end readable. One per handler call.
    private struct StopPipe {
        let readEnd: Int32
        let writeEnd: Int32

        init?() {
            var ends: [Int32] = [-1, -1]
            guard pipe(&ends) == 0 else { return nil }
            readEnd = ends[0]
            writeEnd = ends[1]
            guard CLISocket.setCloseOnExec(readEnd), CLISocket.setCloseOnExec(writeEnd) else {
                Darwin.close(readEnd)
                Darwin.close(writeEnd)
                return nil
            }
        }

        /// Wakes the watcher (or, with none started, just closes this end).
        func wake() { Darwin.close(writeEnd) }

        /// Only once no watcher is polling it any more.
        func closeReadEnd() { Darwin.close(readEnd) }
    }
}

// MARK: - Client

/// The `finances` side of one connection: connect, `checkServer`, then any number of `exchange`s (or `send`s, each
/// followed by its `receive`, with `sendCancel` to stop the one running). Nothing is sent until the server passed the
/// check on this connection. Blocking, and not thread-safe: one connection per run, used from one thread (never from
/// the Swift concurrency pool).
public final class CLIClientConnection {
    private var fd: Int32
    /// Set only by a passed server check; nothing is sent before.
    private var serverVerified = false

    /// How long `sendCancel` may take to write its few bytes; past it the connection is closed like any failed send.
    static let cancelTimeout: Duration = .seconds(5)

    private init(fd: Int32) { self.fd = fd }

    deinit { close() }

    /// The socket, for a caller's own `poll` (readable once an answer is arriving, or the app closed the connection).
    /// -1 once closed. Read and write it only through this connection.
    public var descriptor: Int32 { fd }

    /// `notFound` when nothing is at `path`, `refused` when nobody listens there.
    public static func connect(path: String) throws(CLITransportError) -> CLIClientConnection {
        guard path.utf8.count <= CLINames.maxSocketPathBytes else { throw .pathTooLong }
        guard !path.utf8.contains(0) else { throw .system(EINVAL) }
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw .system(errno) }
        guard CLISocket.setNoSigPipe(fd), CLISocket.setCloseOnExec(fd) else {
            let error = errno
            Darwin.close(fd)
            throw .system(error)
        }
        guard CLISocket.withAddress(path, { Darwin.connect(fd, $0, $1) }) == 0 else {
            let error = errno
            Darwin.close(fd)
            switch error {
            case ENOENT: throw .notFound
            case ECONNREFUSED: throw .refused
            default: throw .system(error)
            }
        }
        guard CLISocket.setNonBlocking(fd) else {
            let error = errno
            Darwin.close(fd)
            throw .system(error)
        }
        return CLIClientConnection(fd: fd)
    }

    /// Who is listening, checked from the connection against `CLINames.requirement(identifier:)`. The whole check, so
    /// the caller can tell "Finances was updated while open" from "this isn't Finances".
    public func checkServer(identifier: String) -> CLIPeerCheck {
        let check = CLIPeer.check(socket: fd, requirement: CLINames.requirement(identifier: identifier))
        serverVerified = fd >= 0 && check.passed
        return check
    }

    /// The same gate with another verifier: how tests stand in for code signing. Not public.
    func checkServer(with verifier: any CLIPeerVerifier) -> Bool {
        serverVerified = fd >= 0 && verifier.verify(socket: fd)
        return serverVerified
    }

    /// Sends one request and reads its answer, both within `timeout`: `send`, then `receive`, against one deadline.
    /// `peerRejected` (with nothing sent) unless the server passed `checkServer` on this connection. Any failure after
    /// the request was encoded closes the connection, since the stream may be out of step.
    public func exchange(_ request: CLIRequest, timeout: Duration) throws(CLITransportError) -> CLIResponse {
        let frame = try encoded(request)
        let deadline = ContinuousClock.now + timeout
        try write(frame, until: deadline)
        return try read(until: deadline)
    }

    /// Sends one request within `timeout`, without waiting for its answer: `receive` reads it. The app answers requests
    /// in the order they came. `peerRejected` (with nothing sent) unless the server passed `checkServer`; any failure
    /// after the request was encoded closes the connection.
    public func send(_ request: CLIRequest, timeout: Duration) throws(CLITransportError) {
        let frame = try encoded(request)
        try write(frame, until: .now + timeout)
    }

    /// Reads the answer to the oldest request sent and not yet answered, within `timeout`. Any failure closes the
    /// connection.
    public func receive(timeout: Duration) throws(CLITransportError) -> CLIResponse {
        guard fd >= 0 else { throw .closed }
        guard serverVerified else { throw .peerRejected }
        return try read(until: .now + timeout)
    }

    /// Asks the app to stop the request it's working on. The cancel gets no answer of its own: the next `receive`
    /// reads that request's one answer, `Cancelled.` if it was stopped, or its real answer if that was already on its
    /// way. A cancel with nothing running is dropped.
    public func sendCancel() throws(CLITransportError) {
        try send(CLIRequest(v: CLICodec.version, op: .cancel, interactive: false, args: CLIArgs()),
                 timeout: Self.cancelTimeout)
    }

    /// The request's frame, once the connection is open and the server passed its check.
    private func encoded(_ request: CLIRequest) throws(CLITransportError) -> Data {
        guard fd >= 0 else { throw .closed }
        guard serverVerified else { throw .peerRejected }
        do { return try CLICodec.frame(request) } catch { throw .codec(error as? CLICodecError ?? .malformed) }
    }

    private func write(_ frame: Data, until deadline: ContinuousClock.Instant) throws(CLITransportError) {
        do throws(CLITransportError) { try CLISocket.writeAll(fd, frame, deadline: deadline) } catch {
            close()
            throw error
        }
    }

    private func read(until deadline: ContinuousClock.Instant) throws(CLITransportError) -> CLIResponse {
        do throws(CLITransportError) {
            let body = try CLISocket.readFrame(fd, cap: CLICodec.maxResponseBytes, deadline: deadline)
            do { return try CLICodec.response(from: body) } catch {
                throw .codec(error as? CLICodecError ?? .malformed)
            }
        } catch {
            close()
            throw error
        }
    }

    /// Closes the connection; calling it again does nothing.
    public func close() {
        guard fd >= 0 else { return }
        Darwin.close(fd)
        fd = -1
    }
}

// MARK: - Socket I/O

/// Non-blocking sockets with a deadline per frame, waited out with `poll`.
enum CLISocket {
    static func setNoSigPipe(_ fd: Int32) -> Bool {
        var one: Int32 = 1
        return setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size)) == 0
    }

    static func setCloseOnExec(_ fd: Int32) -> Bool {
        let flags = fcntl(fd, F_GETFD)
        return flags >= 0 && fcntl(fd, F_SETFD, flags | FD_CLOEXEC) == 0
    }

    static func setNonBlocking(_ fd: Int32) -> Bool {
        let flags = fcntl(fd, F_GETFL)
        return flags >= 0 && fcntl(fd, F_SETFL, flags | O_NONBLOCK) == 0
    }

    /// Calls `body` with a `sockaddr_un` for `path`, which the caller has checked fits.
    static func withAddress<T>(_ path: String, _ body: (UnsafePointer<sockaddr>, socklen_t) -> T) -> T {
        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        addr.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        let bytes = Array(path.utf8)
        precondition(bytes.count <= CLINames.maxSocketPathBytes, "socket path not checked")
        withUnsafeMutableBytes(of: &addr.sun_path) { raw in
            raw.copyBytes(from: bytes)
            raw[bytes.count] = 0
        }
        return withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { body($0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
    }

    /// How many bytes are queued on `fd`, waiting to be read; 0 when that can't be told.
    static func queuedBytes(_ fd: Int32) -> Int {
        var n: Int32 = 0
        var size = socklen_t(MemoryLayout<Int32>.size)
        return getsockopt(fd, SOL_SOCKET, SO_NREAD, &n, &size) == 0 ? Int(max(n, 0)) : 0
    }

    /// True once the peer has closed, even with bytes still queued (Darwin sets `POLLHUP` then).
    static func hungUp(_ fd: Int32) -> Bool {
        var p = pollfd(fd: fd, events: Int16(POLLIN | POLLHUP), revents: 0)
        return poll(&p, 1, 0) > 0 && Int32(p.revents) & (POLLHUP | POLLERR | POLLNVAL) != 0
    }

    /// What the first frame queued on a socket is, seen without reading anything.
    enum QueuedFrame: Equatable {
        /// Nothing is queued.
        case nothing
        /// Not all of it has come yet.
        case incomplete
        /// A whole `cancel` request, `bytes` long with its header.
        case cancel(bytes: Int)
        /// Anything else: another request, or something that isn't one.
        case other
        /// The stream ended, or the socket failed.
        case gone
    }

    /// Peeks at the first frame queued on `fd` (never blocking, never reading it): whether it's a whole, valid
    /// `cancel` request of at most `limit` bytes, header included. A frame that says it's longer is `other` at once.
    static func firstQueuedFrame(_ fd: Int32, limit: Int) -> QueuedFrame {
        var buffer = [UInt8](repeating: 0, count: limit)
        let n = recv(fd, &buffer, limit, MSG_PEEK | MSG_DONTWAIT)
        if n < 0 {
            switch errno {
            case EAGAIN: return .nothing
            case EINTR: return .incomplete
            default: return .gone
            }
        }
        if n == 0 { return .gone }
        guard n >= CLICodec.headerBytes else { return .incomplete }
        let length = Int(buffer[0]) << 24 | Int(buffer[1]) << 16 | Int(buffer[2]) << 8 | Int(buffer[3])
        let bytes = CLICodec.headerBytes + length
        guard length > 0, bytes <= limit else { return .other }
        guard n >= bytes else { return .incomplete }
        let body = Data(buffer[CLICodec.headerBytes ..< bytes])
        guard let request = try? CLICodec.request(from: body), request.op == .cancel else { return .other }
        return .cancel(bytes: bytes)
    }

    /// Whole milliseconds, rounded up so a wait never ends before its deadline.
    static func milliseconds(_ duration: Duration) -> Int32 {
        let (seconds, attoseconds) = duration.components
        guard seconds < Int64(Int32.max / 1000) else { return Int32.max }
        let ms = seconds * 1000 + (attoseconds + 999_999_999_999_999) / 1_000_000_000_000_000
        return Int32(clamping: max(ms, 1))
    }

    /// Waits until `fd` is ready for `events` (or has hung up, which the next read or write reports).
    static func wait(_ fd: Int32, for events: Int32, until deadline: ContinuousClock.Instant) throws(CLITransportError) {
        while true {
            let left = ContinuousClock.now.duration(to: deadline)
            guard left > .zero else { throw .timedOut }
            var p = pollfd(fd: fd, events: Int16(events), revents: 0)
            let n = poll(&p, 1, milliseconds(left))
            if n > 0 { return }
            if n < 0, errno != EINTR, errno != EAGAIN { throw .system(errno) }
        }
    }

    /// Exactly `count` bytes. `closed` when the stream ended before the first of them, `codec(.truncated)` after.
    static func readExactly(_ fd: Int32, _ count: Int, deadline: ContinuousClock.Instant)
        throws(CLITransportError) -> Data {
        var out = Data(count: count)
        var got = 0
        var failure: CLITransportError?
        out.withUnsafeMutableBytes { (raw: UnsafeMutableRawBufferPointer) in
            guard let base = raw.baseAddress else { return }
            while got < count {
                let n = recv(fd, base + got, count - got, 0)
                if n > 0 {
                    got += n
                    continue
                }
                if n == 0 {
                    failure = got == 0 ? .closed : .codec(.truncated)
                    return
                }
                let error = errno
                if error == EINTR { continue }
                if error == EAGAIN {
                    do throws(CLITransportError) { try wait(fd, for: POLLIN, until: deadline) } catch {
                        failure = error
                        return
                    }
                    continue
                }
                failure = Self.failure(error)
                return
            }
        }
        if let failure { throw failure }
        return out
    }

    /// What a failed `recv` or `send` means. The peer having gone shows up as EPIPE, ECONNRESET, or (when the
    /// connection is dropped mid-send) ENOTCONN; all of them are `closed`.
    static func failure(_ error: Int32) -> CLITransportError {
        switch error {
        case EPIPE, ECONNRESET, ENOTCONN: .closed
        default: .system(error)
        }
    }

    /// One frame's body. The length is checked against `cap` before the body is allocated or read.
    static func readFrame(_ fd: Int32, cap: Int, deadline: ContinuousClock.Instant) throws(CLITransportError) -> Data {
        let header = try readExactly(fd, CLICodec.headerBytes, deadline: deadline)
        let length: Int
        do { length = try CLICodec.bodyLength(header: header, cap: cap) } catch {
            throw .codec(error as? CLICodecError ?? .malformed)
        }
        do throws(CLITransportError) { return try readExactly(fd, length, deadline: deadline) } catch {
            throw error == .closed ? .codec(.truncated) : error
        }
    }

    static func writeAll(_ fd: Int32, _ data: Data, deadline: ContinuousClock.Instant) throws(CLITransportError) {
        var failure: CLITransportError?
        data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
            guard let base = raw.baseAddress else { return }
            var sent = 0
            while sent < raw.count {
                let n = send(fd, base + sent, raw.count - sent, 0)
                if n > 0 {
                    sent += n
                    continue
                }
                let error = n < 0 ? errno : EAGAIN
                if error == EINTR { continue }
                if error == EAGAIN {
                    do throws(CLITransportError) { try wait(fd, for: POLLOUT, until: deadline) } catch {
                        failure = error
                        return
                    }
                    continue
                }
                failure = Self.failure(error)
                return
            }
        }
        if let failure { throw failure }
    }
}
#endif
