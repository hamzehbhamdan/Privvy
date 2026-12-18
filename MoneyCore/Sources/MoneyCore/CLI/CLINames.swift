// Names the Mac app and the `finances` command-line tool agree on: who may talk to whom, and where the socket is.
import Foundation

public enum CLINames {
    /// The team both sides are signed by (`AppIdentity`, from the build).
    public static let teamID = AppIdentity.main.teamID
    /// The Mac app's signing identifier (its bundle ID).
    public static let appIdentifier = AppIdentity.main.macAppID
    /// The command-line tool's signing identifier.
    public static let cliIdentifier = AppIdentity.main.cliID
    /// The App Group both sides are in; the socket lives in its container.
    public static let group = AppIdentity.main.cliAppGroup
    /// `sockaddr_un.sun_path` holds 104 bytes, the closing NUL included.
    public static let maxSocketPathBytes = 103

    public static func socketName(testProfile: Bool) -> String {
        testProfile ? "finances-test.sock" : "finances.sock"
    }

    /// A code requirement: signed by an Apple-issued certificate for this team, with this identifier.
    public static func requirement(identifier: String) -> String {
        "anchor apple generic and certificate leaf[subject.OU] = \"\(teamID)\" and identifier \"\(identifier)\""
    }

    /// The socket's path in the group container, or nil when it wouldn't fit in `sun_path`.
    public static func socketPath(container: URL, testProfile: Bool) -> String? {
        let path = container.appendingPathComponent(socketName(testProfile: testProfile)).path
        return path.utf8.count <= maxSocketPathBytes ? path : nil
    }

    /// `finances` holds this lock while it connects, starts Finances and waits for it, so two runs at once start
    /// Finances only once.
    public static func launchLockName(testProfile: Bool) -> String {
        testProfile ? "finances-test.launch.lock" : "finances.launch.lock"
    }

    /// Finances holds this lock for as long as it runs, so a second copy on the same profile quits at launch.
    public static func instanceLockName(testProfile: Bool) -> String {
        testProfile ? "finances-test.instance.lock" : "finances.instance.lock"
    }

    /// A lock file's path: beside the socket, in the group container.
    public static func lockPath(container: URL, name: String) -> String {
        container.appendingPathComponent(name).path
    }
}
