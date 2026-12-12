// Finds the running Finances app's socket, starting the app hidden when it isn't running. Two locks beside the socket
// keep that to one copy per profile: `finances` holds the launch lock while it connects, starts Finances and waits for
// it, so two runs at once start it only once; and Finances holds the instance lock for as long as it runs, so a copy
// that's running but not answering is reported instead of joined by another.
import AppKit
import Foundation
import MoneyCore

enum Launcher {
    static let unreachableMessage = "Couldn't reach Finances."
    static let notAnsweringMessage = "Finances is running but not answering. Quit it and open it again."
    static let updatedMessage = "Finances was updated while open. Quit and reopen it."
    /// errSecCSSignatureFailed-family status seen when the app was rebuilt while running.
    static let codeChangedStatus: OSStatus = -67034

    /// How long a Finances this tool started gets to answer.
    static let launchWait: Duration = .seconds(20)
    /// How long a Finances that is already starting (it holds its instance lock) gets to answer.
    static let startingWait: Duration = .seconds(10)
    /// How long to wait for another `finances` that is starting Finances.
    static let launchLockWait: Duration = .seconds(30)

    enum Outcome {
        /// `fresh`: nothing was listening at first, so the Finances reached started since this tool last looked.
        case connected(CLIClientConnection, fresh: Bool)
        /// The app isn't running and this command doesn't start it.
        case notRunning
        case failed(CLIError)
    }

    private static let unreachable = CLIError(kind: .unavailable, message: unreachableMessage)
    private static let notAnswering = CLIError(kind: .unavailable, message: notAnsweringMessage)
    private static let notInside = CLIError(kind: .unavailable, message: "This copy of finances isn't inside Finances.app.")

    static func connect(testProfile: Bool, mayLaunch: Bool) -> Outcome {
        let container = groupContainer()
        guard let path = CLINames.socketPath(container: container, testProfile: testProfile) else {
            return .failed(unreachable)
        }
        let instanceLock = CLINames.lockPath(container: container, name: CLINames.instanceLockName(testProfile: testProfile))
        switch attempt(path) {
        case .connected(let c): return .connected(c, fresh: false)
        case .failed: return .failed(unreachable)
        case .absent: break
        }
        // `lock` never starts the app. Not running means already locked; running but not answering doesn't.
        guard mayLaunch else { return CLIFileLock.isHeld(path: instanceLock) ? .failed(notAnswering) : .notRunning }

        // One launch at a time on this profile: wait for any other `finances` that is starting Finances, then look
        // again. If the lock can't be had, go on without it; Finances' own instance lock still keeps it to one copy.
        let launchLock = CLIFileLock.acquire(
            path: CLINames.lockPath(container: container, name: CLINames.launchLockName(testProfile: testProfile)),
            waitingUntil: .now + launchLockWait)
        defer { if case .acquired(let lock) = launchLock { lock.release() } }
        switch attempt(path) {
        case .connected(let c): return .connected(c, fresh: true)
        case .failed: return .failed(unreachable)
        case .absent: break
        }

        // Finances holds its instance lock but doesn't answer: it may be starting (opened by hand, or by a `finances`
        // whose wait ran out), so give it a moment. Starting another copy would only see it quit at launch.
        if CLIFileLock.isHeld(path: instanceLock) {
            switch poll(path, until: .now + startingWait, instanceLock: instanceLock) {
            case .connected(let c): return .connected(c, fresh: true)
            case .failed: return .failed(unreachable)
            case .timedOut: return .failed(notAnswering)
            case .gone: break   // It quit meanwhile: start it again below.
            }
        }

        // Only the copy of finances inside Finances.app may start the app, and only if that app is genuine.
        guard let app = enclosingApp() else { return .failed(notInside) }
        guard CLIPeer.checkStatic(at: app, requirement: CLINames.requirement(identifier: CLINames.appIdentifier))
            == errSecSuccess else { return .failed(notInside) }
        guard launch(app, testProfile: testProfile) else { return .failed(unreachable) }
        switch poll(path, until: .now + launchWait, instanceLock: nil) {
        case .connected(let c): return .connected(c, fresh: true)
        case .failed, .gone: return .failed(unreachable)
        case .timedOut: return .failed(CLIFileLock.isHeld(path: instanceLock) ? notAnswering : unreachable)
        }
    }

    private enum Attempt {
        case connected(CLIClientConnection)
        /// Nothing listening: no socket file, or nobody accepting on it.
        case absent
        case failed
    }

    private static func attempt(_ path: String) -> Attempt {
        do { return .connected(try CLIClientConnection.connect(path: path)) } catch {
            return error == .notFound || error == .refused ? .absent : .failed
        }
    }

    private enum Poll {
        case connected(CLIClientConnection)
        /// Something other than "nothing listening" went wrong.
        case failed
        /// No Finances holds the instance lock any more.
        case gone
        case timedOut
    }

    /// Tries the socket until `deadline`. Given `instanceLock`, it also stops as soon as no Finances holds it.
    private static func poll(_ path: String, until deadline: ContinuousClock.Instant, instanceLock: String?) -> Poll {
        while true {
            switch attempt(path) {
            case .connected(let c): return .connected(c)
            case .failed: return .failed
            case .absent: break
            }
            if let instanceLock, !CLIFileLock.isHeld(path: instanceLock) { return .gone }
            if ContinuousClock.now >= deadline { return .timedOut }
            usleep(instanceLock == nil ? 20_000 : 50_000)
        }
    }

    /// The App Group container, where the socket and the lock files are (or where it would be).
    static func groupContainer() -> URL {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: CLINames.group)
            ?? FileManager.default.homeDirectoryForCurrentUser
                .appendingPathComponent("Library/Group Containers/\(CLINames.group)")
    }

    /// `Finances.app`, two folders above `Contents/Helpers/finances`; nil if this tool isn't laid out that way.
    static func enclosingApp() -> URL? {
        guard let exe = Bundle.main.executableURL?.resolvingSymlinksInPath() else { return nil }
        let helpers = exe.deletingLastPathComponent()
        let contents = helpers.deletingLastPathComponent()
        let app = contents.deletingLastPathComponent()
        guard helpers.lastPathComponent == "Helpers", contents.lastPathComponent == "Contents",
              app.pathExtension == "app" else { return nil }
        return app
    }

    private final class Gate: @unchecked Sendable {
        let semaphore = DispatchSemaphore(value: 0)
        /// Written before `semaphore` is signalled, read only after the wait for it succeeded.
        var failed = false
    }

    /// Starts the app without showing it, waiting up to 5 s for the system to take the request. False only when the
    /// system said it couldn't, so the tool doesn't wait for an app that isn't coming.
    private static func launch(_ app: URL, testProfile: Bool) -> Bool {
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = false
        configuration.hides = true
        configuration.createsNewApplicationInstance = true
        configuration.addsToRecentItems = false
        if testProfile { configuration.arguments = ["-syncTestStore"] }
        let gate = Gate()
        NSWorkspace.shared.openApplication(at: app, configuration: configuration) { _, error in
            gate.failed = error != nil
            gate.semaphore.signal()
        }
        guard gate.semaphore.wait(timeout: .now() + 5) == .success else { return true }
        return !gate.failed
    }
}
