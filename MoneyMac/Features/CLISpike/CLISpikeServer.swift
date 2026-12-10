// SPIKE (cli-spike): a Debug-only local socket server, started only in the sync test profile (`-syncTestStore`), that
// proves the CLI can reach the sandboxed app. It answers `ping`, `status` and `unlock` and nothing else: no financial
// data, not even counts or names. Not Phase 1: see docs/cli-scope.md ("Spike result").
#if DEBUG
import Darwin
import Foundation
import MoneyCore
import os
import Synchronization

private let log = Logger(subsystem: "com.example.money", category: "clispike")

final class CLISpikeServer: Sendable {
    @MainActor private static var shared: CLISpikeServer?

    /// Starts the server once, and only in the sync test profile of a Debug build.
    @MainActor static func startIfTestProfile(lock: AppLock) {
        guard AppProfile.isSyncTest, shared == nil else { return }
        let server = CLISpikeServer(lock: lock)
        shared = server
        server.acceptQueue.async { server.listenAll() }
    }

    /// The longest `unlock` waits for the person before answering `timedOut`. The app's own prompt is left as it is.
    static let unlockWait: Double = 45

    private let lock: AppLock
    private let acceptQueue = DispatchQueue(label: "com.example.money.clispike.accept")
    private let clientQueue = DispatchQueue(label: "com.example.money.clispike.client", attributes: .concurrent)
    private let sources = Mutex<[DispatchSourceRead]>([])
    private let launchedAt = ContinuousClock.now

    private init(lock: AppLock) { self.lock = lock }

    private func listenAll() {
        for group in [CLISpikeNames.iosStyleGroup, CLISpikeNames.teamGroup] { listen(group: group) }
    }

    private func listen(group: String) {
        let sinceLaunch = launchedAt.duration(to: .now)
        guard let container = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group) else {
            log.error("CLISPIKE listen group=\(group, privacy: .public) container=nil")
            return
        }
        guard let path = CLISpikeNames.socketPath(container: container) else {
            log.error("CLISPIKE listen group=\(group, privacy: .public) path too long for sun_path")
            return
        }
        // The spike's own runtime file: a stale one from an earlier run is replaced.
        if unlink(path) != 0, errno != ENOENT {
            log.error("CLISPIKE unlink group=\(group, privacy: .public) errno=\(errno)")
        }
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else {
            log.error("CLISPIKE socket errno=\(errno)")
            return
        }
        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8)
        withUnsafeMutableBytes(of: &addr.sun_path) { raw in
            raw.copyBytes(from: bytes)
            raw[bytes.count] = 0
        }
        addr.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        let bound = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard bound == 0 else {
            log.error("CLISPIKE bind group=\(group, privacy: .public) path=\(path, privacy: .public) errno=\(errno)")
            close(fd)
            return
        }
        chmod(path, 0o600)
        guard Darwin.listen(fd, 8) == 0 else {
            log.error("CLISPIKE listen errno=\(errno)")
            close(fd)
            return
        }
        _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK)
        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: acceptQueue)
        source.setEventHandler { [self] in acceptAll(listener: fd) }
        source.resume()
        sources.withLock { $0.append(source) }
        log.notice("""
            CLISPIKE listening group=\(group, privacy: .public) path=\(path, privacy: .public) \
            bytes=\(path.utf8.count) sinceLaunch=\(sinceLaunch.description, privacy: .public)
            """)
    }

    private func acceptAll(listener: Int32) {
        while true {
            let client = accept(listener, nil, nil)
            guard client >= 0 else { return }
            // An accepted socket keeps the listener's O_NONBLOCK on Darwin; this one reads with timeouts instead.
            _ = fcntl(client, F_SETFL, fcntl(client, F_GETFL) & ~O_NONBLOCK)
            clientQueue.async { [self] in serve(client) }
        }
    }

    private func serve(_ fd: Int32) {
        defer { close(fd) }
        var one: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
        var timeout = timeval(tv_sec: 5, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))

        let start = ContinuousClock.now
        let requirement = CLISpikeNames.requirement(identifier: CLISpikeNames.cliIdentifier)
        let check = CLISpikePeer.check(socket: fd, requirement: requirement)
        let checkTime = start.duration(to: .now)
        guard check.passed else {
            // Diagnostics only: the pid check is never accepted, it just shows whether the audit token was the problem.
            let byPID = CLISpikePeer.check(socket: fd, requirement: requirement, method: .pid)
            log.error("""
                CLISPIKE refused peer \(check.description, privacy: .public) took=\(checkTime.description, privacy: .public) \
                [diagnostic, not accepted: \(byPID.description, privacy: .public)]
                """)
            return  // Dropped without a byte.
        }
        log.notice("CLISPIKE peer ok \(check.description, privacy: .public) took=\(checkTime.description, privacy: .public)")

        let response: CLISpikeResponse
        do {
            let body = try CLISpikeCodec.readBody { try Self.read(fd, exactly: $0) }
            switch try CLISpikeCodec.request(from: body) {
            case .ping:
                response = .pong
            case .status:
                response = .status(locked: onMain(waiting: 5) { [lock] in lock.isLocked } ?? true)
            case .unlock:
                log.notice("CLISPIKE unlock asked: running the app's own App Lock prompt")
                let outcome = onMain(waiting: Self.unlockWait) { [lock] () async -> CLISpikeUnlockResult in
                    guard lock.isLocked else { return .unlocked }
                    await lock.unlock()
                    return lock.isLocked ? .stillLocked : .unlocked
                }
                response = .unlock(outcome ?? .timedOut)
                log.notice("CLISPIKE unlock answered \(String(describing: response), privacy: .public)")
            }
        } catch {
            log.error("CLISPIKE bad request \(String(describing: error), privacy: .public)")
            response = .refused
        }
        guard let frame = try? CLISpikeCodec.frame(response) else { return }
        Self.write(fd, frame)
        log.notice("CLISPIKE answered in \(start.duration(to: .now).description, privacy: .public)")
    }

    /// Runs `body` on the main actor and waits for it at most `seconds`; nil when it took longer.
    private func onMain<T: Sendable>(waiting seconds: Double, _ body: @escaping @MainActor @Sendable () async -> T) -> T? {
        let slot = Slot<T>()
        let done = DispatchSemaphore(value: 0)
        Task { @MainActor in
            let value = await body()
            slot.value.withLock { $0 = value }
            done.signal()
        }
        guard done.wait(timeout: .now() + seconds) == .success else { return nil }
        return slot.value.withLock { $0 }
    }

    private final class Slot<T: Sendable>: Sendable {
        let value = Mutex<T?>(nil)
    }

    private static func read(_ fd: Int32, exactly count: Int) throws -> Data {
        var out = Data(count: count)
        var got = 0
        try out.withUnsafeMutableBytes { (raw: UnsafeMutableRawBufferPointer) in
            while got < count {
                let n = Darwin.read(fd, raw.baseAddress! + got, count - got)
                if n > 0 { got += n } else if n < 0, errno == EINTR { continue } else { throw CLISpikeCodecError.truncated }
            }
        }
        return out
    }

    private static func write(_ fd: Int32, _ data: Data) {
        data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
            var sent = 0
            while sent < raw.count {
                let n = Darwin.write(fd, raw.baseAddress! + sent, raw.count - sent)
                if n > 0 { sent += n } else if n < 0, errno == EINTR { continue } else { return }
            }
        }
    }
}
#endif
