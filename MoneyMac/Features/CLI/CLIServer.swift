// Starts the socket the `finances` command-line tool talks to, in every build and both profiles. It always listens,
// even while command-line access is off, so the tool can say why it was refused. The transport (CLITransport) checks
// each peer's code signature before a byte is read; CLIRequestHandler decides what each request gets.
import AppKit
import Foundation
import MoneyCore
import os

private let log = Logger(subsystem: AppIdentity.main.baseID, category: "cli")

@MainActor
enum CLIServer {
    /// Kept for the app's lifetime; stopped when Finances quits.
    private static var transport: CLIServerTransport?
    private static var terminateObserver: (any NSObjectProtocol)?

    /// Starts listening once. Never stops Finances from launching: if the socket can't be made, it logs a number and
    /// the app carries on without the command-line tool.
    static func start(app: AppModel, lock: AppLock) {
        guard transport == nil else { return }
        guard let container = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: CLINames.group)
        else {
            log.error("server not started: no group container code=\(-1, privacy: .public)")
            return
        }
        guard let path = CLINames.socketPath(container: container, testProfile: AppProfile.isSyncTest) else {
            log.error("server not started: socket path too long code=\(-2, privacy: .public)")
            return
        }
        let server = CLIServerTransport(socketPath: path, verifier: LoggingVerifier(),
                                        handler: CLIRequestHandler(app: app, lock: lock))
        do throws(CLITransportError) {
            try server.start()
        } catch {
            log.error("server not started: listen failed code=\(code(error), privacy: .public)")
            return
        }
        transport = server
        terminateObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated {
                transport?.stop()
                transport = nil
            }
        }
    }

    /// An Int for the log: the errno where there is one.
    private static func code(_ error: CLITransportError) -> Int {
        switch error {
        case .system(let errno): Int(errno)
        case .pathTooLong: -2
        case .notFound: -3
        case .refused: -4
        case .peerRejected: -5
        case .timedOut: -6
        case .closed: -7
        case .codec: -8
        }
    }
}

/// The gate is `CLICodeSigningVerifier` itself: the genuine `finances`, signed by the team, with the hardened runtime.
/// This only adds a log line when it refuses a peer, with numbers only: never the identifier, team or error text a
/// check also holds (`CLIPeerCheck.description`), and never the pid.
private struct LoggingVerifier: CLIPeerVerifier {
    let gate = CLICodeSigningVerifier(identifier: CLINames.cliIdentifier)

    func verify(socket fd: Int32) -> Bool {
        if gate.verify(socket: fd) { return true }
        // Checked again only to say why. The refusal above stands, whatever this finds.
        let check = CLIPeer.check(socket: fd, requirement: CLINames.requirement(identifier: gate.identifier))
        log.notice("""
            peer refused sockopt=\(Int(check.sockoptErrno), privacy: .public) \
            guest=\(Self.status(check.guestStatus), privacy: .public) \
            requirement=\(Self.status(check.requirementStatus), privacy: .public) \
            validity=\(Self.status(check.validityStatus), privacy: .public) \
            flags=\(check.codeFlags.map(Int.init) ?? -1, privacy: .public) \
            getTaskAllow=\(Self.flag(check.getTaskAllow), privacy: .public) \
            dyldVariables=\(Self.flag(check.allowsDyldVariables), privacy: .public) \
            noLibraryValidation=\(Self.flag(check.disablesLibraryValidation), privacy: .public)
            """)
        return false
    }

    /// The OSStatus, or 1 when the check stopped before this step (Security's own statuses are 0 or negative).
    private static func status(_ status: OSStatus?) -> Int { status.map(Int.init) ?? 1 }

    /// 1 or 0, or -1 when it wasn't read.
    private static func flag(_ value: Bool?) -> Int { value.map { $0 ? 1 : 0 } ?? -1 }
}
