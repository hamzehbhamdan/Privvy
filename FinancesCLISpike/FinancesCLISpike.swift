// SPIKE (cli-spike): a throwaway command-line tool that proves the CLI can reach the running Mac app over a local
// socket in an App Group container, that each side checks the other's signature, that the app can be started hidden,
// and who shows the Touch ID prompt. It asks only `ping`, `status` and `unlock`. Not Phase 1: see docs/cli-scope.md.
import AppKit
import CoreGraphics
import Darwin
import Foundation
import LocalAuthentication
import MoneyCore
import Security

@main
@MainActor
struct FinancesCLISpike {
    static let usage = """
        usage: finances-spike (ping | status | unlock) [--launch] [--hide] [--group GROUP | --socket PATH] [-v]
               finances-spike la-check
          --launch   start the sync test app hidden when it isn't running, then ask
          --hide     with --launch: also ask NSWorkspace to hide it
          --group    the App Group whose container holds the socket (default: the first in this tool's entitlement)
          --socket   another socket path, to show the CLI refusing a server that isn't Finances
        """

    static var verbose = false

    static func main() async {
        var args = Array(CommandLine.arguments.dropFirst())
        func flag(_ name: String) -> Bool {
            guard let i = args.firstIndex(of: name) else { return false }
            args.remove(at: i)
            return true
        }
        func option(_ name: String) -> String? {
            guard let i = args.firstIndex(of: name), i + 1 < args.count else { return nil }
            let value = args[i + 1]
            args.removeSubrange(i...(i + 1))
            return value
        }
        verbose = flag("-v")
        let launch = flag("--launch")
        let hide = flag("--hide")
        let groupOption = option("--group")
        let socketOption = option("--socket")
        guard args.count == 1 else { fail(64, usage) }

        let request: CLISpikeRequest
        switch args[0] {
        case "ping": request = .ping
        case "status": request = .status
        case "unlock": request = .unlock
        case "la-check": laCheck(); exit(0)
        default: fail(64, usage)
        }

        let groups = ownGroups()
        debug("own application-groups entitlement: \(groups)")
        guard let group = groupOption ?? groups.first else {
            fail(2, "this build claims no App Group; pass --group")
        }
        let path = socketOption ?? socketPath(group: group)
        debug("socket: \(path) (\(path.utf8.count) bytes)")

        let started = ContinuousClock.now
        var connection = connect(path: path)
        if case .failure(let err) = connection, launch, err == ENOENT || err == ECONNREFUSED {
            let launchedAt = ContinuousClock.now
            let app = await launchTestApp(hide: hide)
            let launchReturned = launchedAt.duration(to: .now)
            debug("openApplication returned after \(ms(launchReturned)) (pid \(app.processIdentifier))")
            let deadline = ContinuousClock.now + .seconds(20)
            repeat {
                try? await Task.sleep(for: .milliseconds(20))
                connection = connect(path: path)
            } while !connection.isSuccess && ContinuousClock.now < deadline
            debug("socket answered connect after \(ms(launchedAt.duration(to: .now))) from launch")
            if case .success(let fd) = connection {
                let answer = exchange(fd, request: request, timeout: 5)
                print("launch → \(answer): \(ms(launchedAt.duration(to: .now))) from openApplication")
                await reportWindows(of: app)
                exit(answer == .pong || request != .ping ? 0 : 4)
            }
        }
        switch connection {
        case .failure(let err):
            fail(2, "can't reach Finances at \(path): \(String(cString: strerror(err.code))) (errno \(err.code))")
        case .success(let fd):
            let answer = exchange(fd, request: request, timeout: request == .unlock ? 55 : 5)
            print(describe(answer))
            debug("total \(ms(started.duration(to: .now)))")
            exit(0)
        }
    }

    // MARK: - Socket

    static func socketPath(group: String) -> String {
        let container: URL
        if let url = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group) {
            container = url
            debug("containerURL(forSecurityApplicationGroupIdentifier:) → \(url.path)")
        } else {
            container = URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Group Containers/\(group)")
            debug("containerURL(forSecurityApplicationGroupIdentifier:) → nil; using \(container.path)")
        }
        guard let path = CLISpikeNames.socketPath(container: container) else { fail(2, "socket path too long") }
        return path
    }

    static func connect(path: String) -> Result<Int32, Errno> {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return .failure(Errno(errno)) }
        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8)
        withUnsafeMutableBytes(of: &addr.sun_path) { raw in
            raw.copyBytes(from: bytes)
            raw[bytes.count] = 0
        }
        addr.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        let result = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard result == 0 else {
            let err = errno
            close(fd)
            return .failure(Errno(err))
        }
        return .success(fd)
    }

    /// Checks the server's signature from the connection, then sends one request and reads one answer.
    static func exchange(_ fd: Int32, request: CLISpikeRequest, timeout seconds: Int) -> CLISpikeResponse {
        defer { close(fd) }
        var one: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
        var timeout = timeval(tv_sec: seconds, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))

        let checkStart = ContinuousClock.now
        let check = CLISpikePeer.check(socket: fd, requirement: CLISpikeNames.requirement(identifier: CLISpikeNames.appIdentifier))
        debug("server check (\(ms(checkStart.duration(to: .now)))): \(check)")
        guard check.passed else { fail(3, "the process on the socket isn't Finances; not talking to it") }

        let exchangeStart = ContinuousClock.now
        guard let frame = try? CLISpikeCodec.frame(request), write(fd, frame) else {
            fail(4, "refused: Finances closed the connection without answering (errno \(errno) on send)")
        }
        do {
            let body = try CLISpikeCodec.readBody { try read(fd, exactly: $0) }
            let answer = try CLISpikeCodec.response(from: body)
            debug("round trip \(ms(exchangeStart.duration(to: .now)))")
            return answer
        } catch CLISpikeCodecError.truncated {
            fail(4, "refused: Finances closed the connection without answering (\(ms(exchangeStart.duration(to: .now))))")
        } catch {
            fail(4, "bad answer: \(error)")
        }
    }

    static func read(_ fd: Int32, exactly count: Int) throws -> Data {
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

    static func write(_ fd: Int32, _ data: Data) -> Bool {
        data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
            var sent = 0
            while sent < raw.count {
                let n = Darwin.write(fd, raw.baseAddress! + sent, raw.count - sent)
                if n > 0 { sent += n } else if n < 0, errno == EINTR { continue } else { return false }
            }
            return true
        }
    }

    // MARK: - Launch

    /// Starts the Debug sync test app beside this tool, hidden, with `-syncTestStore`. Refuses when any Finances is
    /// already running, and when the app beside it isn't signed as Finances by the team.
    static func launchTestApp(hide: Bool) async -> NSRunningApplication {
        let running = NSRunningApplication.runningApplications(withBundleIdentifier: CLISpikeNames.appIdentifier)
        guard running.isEmpty else {
            fail(5, "Finances is running (pid \(running.map(\.processIdentifier))) but its socket didn't answer; not launching another")
        }
        guard let exe = Bundle.main.executableURL?.resolvingSymlinksInPath() else { fail(5, "can't find this tool") }
        // Inside the app (Finances.app/Contents/Helpers/finances-spike) or beside it in the build folder.
        let dir = exe.deletingLastPathComponent()
        let appURL = dir.path.hasSuffix("/Finances.app/Contents/Helpers")
            ? dir.deletingLastPathComponent().deletingLastPathComponent()
            : dir.appendingPathComponent("Finances.app")
        guard appURL.path.hasSuffix("/.build/DerivedDataMac/Build/Products/Debug/Finances.app") else {
            fail(5, "the spike launches only the Debug build in .build/DerivedDataMac (found \(appURL.path))")
        }
        let status = CLISpikePeer.checkStatic(at: appURL, requirement: CLISpikeNames.requirement(identifier: CLISpikeNames.appIdentifier))
        guard status == errSecSuccess else { fail(5, "\(appURL.path) isn't signed as Finances (OSStatus \(status))") }
        let config = NSWorkspace.OpenConfiguration()
        config.activates = false
        config.hides = hide
        config.addsToRecentItems = false
        config.createsNewApplicationInstance = true
        config.arguments = [DeviceSyncTestProfile.storeArgument]
        debug("launching \(appURL.path) activates=false hides=\(hide) arguments=\(config.arguments)")
        do {
            return try await NSWorkspace.shared.openApplication(at: appURL, configuration: config)
        } catch {
            fail(5, "couldn't start Finances: \(error)")
        }
    }

    /// Whether the launched app put a window on screen, and whether it became the active app.
    static func reportWindows(of app: NSRunningApplication) async {
        for wait in [0, 1_000, 3_000] {
            if wait > 0 { try? await Task.sleep(for: .milliseconds(wait)) }
            let all = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
            let mine = all.filter { ($0[kCGWindowOwnerPID as String] as? Int32) == app.processIdentifier }
            let shapes = mine.map { w -> String in
                let b = w[kCGWindowBounds as String] as? [String: Any] ?? [:]
                return "layer \(w[kCGWindowLayer as String] ?? "?") \(b["Width"] ?? "?")x\(b["Height"] ?? "?")"
            }
            let front = NSWorkspace.shared.frontmostApplication?.localizedName ?? "?"
            print("  +\(wait)ms: on-screen windows \(mine.count) \(shapes) · active \(app.isActive) · hidden \(app.isHidden) · frontmost app \(front)")
        }
    }

    // MARK: - LocalAuthentication from the CLI (looked at, never evaluated)

    static func laCheck() {
        let context = LAContext()
        var bioError: NSError?
        let bio = context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: &bioError)
        var ownerError: NSError?
        let owner = context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &ownerError)
        print("canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics) = \(bio) error=\(bioError.map { "\($0.domain) \($0.code)" } ?? "nil") biometryType=\(context.biometryType.rawValue)")
        print("canEvaluatePolicy(.deviceOwnerAuthentication) = \(owner) error=\(ownerError.map { "\($0.domain) \($0.code)" } ?? "nil")")
    }

    // MARK: - Helpers

    /// The groups this tool's own signature claims (`com.apple.security.application-groups`).
    static func ownGroups() -> [String] {
        guard let task = SecTaskCreateFromSelf(nil) else { return [] }
        let value = SecTaskCopyValueForEntitlement(task, "com.apple.security.application-groups" as CFString, nil)
        return value as? [String] ?? []
    }

    static func describe(_ response: CLISpikeResponse) -> String {
        switch response {
        case .pong: "pong"
        case .status(let locked): locked ? "locked" : "unlocked"
        case .unlock(let result): "unlock: \(result.rawValue)"
        case .refused: "refused"
        }
    }

    static func ms(_ d: Duration) -> String {
        let c = d.components
        return String(format: "%.1f ms", Double(c.seconds) * 1_000 + Double(c.attoseconds) / 1e15)
    }

    static func debug(_ line: @autoclosure () -> String) {
        if verbose { FileHandle.standardError.write(Data(("· " + line() + "\n").utf8)) }
    }

    static func fail(_ code: Int32, _ message: String) -> Never {
        FileHandle.standardError.write(Data((message + "\n").utf8))
        exit(code)
    }
}

struct Errno: Error, Equatable {
    let code: Int32
    init(_ code: Int32) { self.code = code }
    static func == (lhs: Errno, rhs: Int32) -> Bool { lhs.code == rhs }
}

extension Result {
    var isSuccess: Bool { if case .success = self { true } else { false } }
}
