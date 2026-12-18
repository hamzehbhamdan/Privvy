import Foundation

/// The Apple identifiers this build is signed with. Two values come from the build (Config/Shared.xcconfig, whose
/// placeholders a git-ignored Config/Local.xcconfig overrides), through each product's Info.plist: the iPhone app's
/// bundle ID and the team. Every other name is built from them here, the same way the entitlements build theirs, so
/// someone building with their own IDs gets their own App Groups, iCloud container and Keychain items.
///
/// Changing either value on an install strands its data: its Keychain items, App Group files and iCloud records are
/// found by these names.
public struct AppIdentity: Equatable, Sendable {
    /// The iPhone app's bundle ID, `$(APP_BASE_ID)`. The other products add `.mac`, `.widgets`, `.mac.widgets`, `.cli`.
    public let baseID: String
    /// The Apple Developer team ID, `$(DEVELOPMENT_TEAM)`.
    public let teamID: String

    public init(baseID: String, teamID: String) {
        self.baseID = baseID
        self.teamID = teamID
    }

    /// The Info.plist keys that carry the two values.
    public static let baseIDKey = "AppBaseIdentifier"
    public static let teamIDKey = "AppTeamIdentifier"

    /// What Config/Shared.xcconfig gives a build with no Config/Local.xcconfig; also what tests run with.
    public static let placeholder = AppIdentity(baseID: "com.example.money", teamID: "ABCDE12345")

    /// This process's identity, from its Info.plist (a command-line tool's is embedded in its binary). A test runner has
    /// none and gets the placeholder. An app or extension without the keys stops here rather than open another
    /// identity's Keychain items and containers, which would look like an install with no data.
    public static let main: AppIdentity = {
        if let identity = AppIdentity(infoDictionary: Bundle.main.infoDictionary) { return identity }
        let kind = Bundle.main.bundleURL.pathExtension
        if kind == "app" || kind == "appex" {
            fatalError("Info.plist has no \(AppIdentity.baseIDKey) or \(AppIdentity.teamIDKey): see Config/Shared.xcconfig")
        }
        return AppIdentity.placeholder
    }()

    /// The two values from an Info.plist, or nil when either is missing, empty or wasn't filled in by the build.
    public init?(infoDictionary: [String: Any]?) {
        guard let base = infoDictionary?[Self.baseIDKey] as? String,
              let team = infoDictionary?[Self.teamIDKey] as? String,
              !base.isEmpty, !team.isEmpty, !base.contains("$("), !team.contains("$(") else { return nil }
        self.init(baseID: base, teamID: team)
    }

    // Registered with Apple: each matches the entitlements, which build it from the same two values.

    /// The iPhone app and its widgets' App Group: `group.$(APP_BASE_ID)`.
    public var phoneAppGroup: String { "group.\(baseID)" }
    /// The Mac app and its widgets' App Group: `$(TeamIdentifierPrefix)$(APP_BASE_ID)`. macOS lets a sandboxed app into a
    /// `group.` container only when its profile lists it, and a team-prefixed one needs no profile.
    public var macAppGroup: String { "\(teamID).\(baseID)" }
    /// The CloudKit container sync uses: `iCloud.$(APP_BASE_ID)`.
    public var iCloudContainer: String { "iCloud.\(baseID)" }
    /// The Mac app's bundle ID and signing identifier.
    public var macAppID: String { "\(baseID).mac" }
    /// The `finances` command-line tool's signing identifier.
    public var cliID: String { "\(baseID).cli" }
    /// The App Group the Mac app and `finances` share; its container holds the socket: `$(TeamIdentifierPrefix)…cli`.
    public var cliAppGroup: String { "\(teamID).\(baseID).cli" }

    /// A name under the base ID for what isn't registered with Apple: Keychain services, defaults suites, queues.
    public func named(_ suffix: String) -> String { "\(baseID).\(suffix)" }
}
