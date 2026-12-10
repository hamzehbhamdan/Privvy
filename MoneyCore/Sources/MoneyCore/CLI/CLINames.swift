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
}
