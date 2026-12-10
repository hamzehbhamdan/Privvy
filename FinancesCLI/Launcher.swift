// Finds the running Finances app's socket, starting the app hidden when it isn't running.
import AppKit
import Foundation
import MoneyCore

enum Launcher {
    static let unreachableMessage = "Couldn't reach Finances."
    static let updatedMessage = "Finances was updated while open. Quit and reopen it."
    /// errSecCSSignatureFailed-family status seen when the app was rebuilt while running.
    static let codeChangedStatus: OSStatus = -67034

    enum Outcome {
        case connected(CLIClientConnection)
        /// The app isn't running and this command doesn't start it.
        case notRunning
        case failed(CLIError)
    }

    private static let unreachable = CLIError(kind: .unavailable, message: unreachableMessage)

    static func connect(testProfile: Bool, mayLaunch: Bool) -> Outcome {
        guard let path = socketPath(testProfile: testProfile) else { return .failed(unreachable) }
        do { return .connected(try CLIClientConnection.connect(path: path)) } catch {
            guard error == .notFound || error == .refused else { return .failed(unreachable) }
            guard mayLaunch else { return .notRunning }
        }

        // Only the copy of finances inside Finances.app may start the app, and only if that app is genuine.
        guard let app = enclosingApp() else {
            return .failed(CLIError(kind: .unavailable, message: "This copy of finances isn't inside Finances.app."))
        }
        guard CLIPeer.checkStatic(at: app, requirement: CLINames.requirement(identifier: CLINames.appIdentifier)) == errSecSuccess else {
            return .failed(CLIError(kind: .unavailable, message: "This copy of finances isn't inside Finances.app."))
        }
        launch(app, testProfile: testProfile)

        let deadline = ContinuousClock.now + .seconds(20)
        while true {
            do { return .connected(try CLIClientConnection.connect(path: path)) } catch {
                guard error == .notFound || error == .refused else { return .failed(unreachable) }
            }
            if ContinuousClock.now >= deadline { return .failed(unreachable) }
            usleep(20_000)
        }
    }

    /// The socket in the App Group container (or where the container would be).
    static func socketPath(testProfile: Bool) -> String? {
        let container = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: CLINames.group)
            ?? FileManager.default.homeDirectoryForCurrentUser
                .appendingPathComponent("Library/Group Containers/\(CLINames.group)")
        return CLINames.socketPath(container: container, testProfile: testProfile)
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
    }

    /// Starts the app without showing it, waiting up to 5 s for the system to accept the request.
    private static func launch(_ app: URL, testProfile: Bool) {
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = false
        configuration.hides = true
        configuration.createsNewApplicationInstance = true
        configuration.addsToRecentItems = false
        if testProfile { configuration.arguments = ["-syncTestStore"] }
        let gate = Gate()
        NSWorkspace.shared.openApplication(at: app, configuration: configuration) { _, _ in gate.semaphore.signal() }
        _ = gate.semaphore.wait(timeout: .now() + 5)
    }
}
