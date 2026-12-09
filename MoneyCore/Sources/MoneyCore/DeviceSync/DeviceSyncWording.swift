import Foundation

/// What Settings › Sync says, in short plain sentences: when it last synced, and what went wrong in words the person
/// can act on. Never jargon, IDs, keys or error codes.
public enum DeviceSyncWording {
    /// What the person was doing when it went wrong.
    public enum Moment: Sendable {
        /// Scanning or pasting the Mac's code.
        case pairing
        case syncing
    }

    /// For anything without a sentence of its own.
    public static let fallback = "Couldn't sync. Try again later."

    /// A sentence for an error from pairing or syncing. `thisDevice` and `otherDevice` are "iPhone" or "Mac".
    public static func problem(for error: Error, during moment: Moment, thisDevice: String, otherDevice: String) -> String {
        if let e = error as? DeviceSyncError {
            switch e {
            case .malformed:
                return moment == .pairing ? "That isn't a pairing code from Finances on your \(otherDevice)."
                    : "Something from your \(otherDevice) couldn't be read. Try again."
            case .unsupportedVersion:
                return "Update Finances on your iPhone and Mac so they can sync."
            case .connectionFailed, .timedOut:
                return "Your \(otherDevice) wasn't found. Open Finances on your \(otherDevice)."
            case .filesUnavailable:
                return "Unlock your \(thisDevice), then try again."
            }
        }
        if moment == .pairing, case VaultError.keychain = error {
            return "Couldn't save the pairing on this \(thisDevice). Try again."
        }
        return fallback
    }

    /// The status line's first part: "Synced 2 minutes ago", "Synced just now" or "Not synced yet".
    /// A statement for an account the other device added (`DeviceSyncPolicy.isPeersCopy`): it's imported there.
    public static func importRefusal(otherDevice: String) -> String {
        "Added on your \(otherDevice). Import its statements there."
    }

    public static func lastSynced(_ date: Date?, now: Date, locale: Locale = .current) -> String {
        guard let date else { return "Not synced yet" }
        if now.timeIntervalSince(date) < 60 { return "Synced just now" }
        let f = RelativeDateTimeFormatter()
        f.locale = locale
        f.unitsStyle = .full
        f.dateTimeStyle = .numeric
        return "Synced " + f.localizedString(for: date, relativeTo: now)
    }
}
