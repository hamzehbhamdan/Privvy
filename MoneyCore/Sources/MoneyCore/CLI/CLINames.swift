// Names the Mac app and the `finances` command-line tool agree on: who may talk to whom, and where the socket is.
import Foundation

public enum CLINames {
    public static let teamID = "ABCDE12345"
    /// The Mac app's signing identifier (its bundle ID).
    public static let appIdentifier = "com.example.money.mac"
    /// The command-line tool's signing identifier.
    public static let cliIdentifier = "com.example.money.cli"
    /// The App Group both sides are in; the socket lives in its container.
    public static let group = "\(teamID).com.example.money.cli"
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

    /// The Darwin notification Finances posts when the command line's lock changes (an unlock, a lock, the unlock
    /// running out), so an open session asks for `status` at once. It carries nothing but its name, and says nothing
    /// `status` doesn't.
    public static func lockNotice(testProfile: Bool) -> String {
        testProfile ? "\(group).test.lock-changed" : "\(group).lock-changed"
    }

    /// A lock file's path: beside the socket, in the group container.
    public static func lockPath(container: URL, name: String) -> String {
        container.appendingPathComponent(name).path
    }
}
