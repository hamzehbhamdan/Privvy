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

    /// Settings › Sync while the demo is on (`DeviceSyncSettingsRows`).
    public static let pausedForDemo = "Sync pauses during the demo and picks up when it ends."

    /// While folders of synced values kept outside the store can't be read on this `device`
    /// (`SyncExtras.unreadableFolders`): which isn't syncing, the place lists first. Nil when none.
    public static func unreadable(_ folders: Set<String>, device: String) -> String? {
        if folders.contains(DeviceSyncExtrasCodec.placeListPrefix) {
            return "Your place lists couldn't be read on this \(device), so they aren't syncing."
        }
        if folders.contains(DeviceSyncExtrasCodec.importFormatPrefix) {
            return "Your saved statement layouts couldn't be read on this \(device), so they aren't syncing."
        }
        if folders.contains(DeviceSyncExtrasCodec.askPrefix) {
            return "Your Ask conversations couldn't be read on this \(device), so they aren't syncing."
        }
        return nil
    }

    /// A recovery copy (its seals) that couldn't be deleted from iCloud yet (`ICloudOwedDeletes`).
    public static let oldRecoveryCopyLeftInICloud =
        "Finances couldn't remove your old recovery copy from iCloud yet. It will keep trying."
    /// This device's own copy left when it stopped using iCloud, that couldn't be deleted from iCloud yet
    /// (`ICloudOwedDeletes`).
    public static let oldDataLeftInICloud = "Finances couldn't remove your old synced data from iCloud yet. It will keep trying."
    /// A recovery copy owed for deletion in another iCloud account than the one signed in (`ICloudOwedDeletes`): only
    /// that account can delete it.
    public static let oldRecoveryCopyInAnotherAccount =
        "Your old recovery copy is still in another iCloud account. Sign back in to it here to remove it."
    /// This device's own copy owed for deletion in another iCloud account than the one signed in.
    public static let oldDataInAnotherAccount =
        "Your old synced data is still in another iCloud account. Sign back in to it here to remove it."

    /// A sentence for an error from pairing or syncing. `thisDevice` and `otherDevice` are "iPhone" or "Mac".
    public static func problem(for error: Error, during moment: Moment, thisDevice: String, otherDevice: String) -> String {
        if let e = error as? DeviceSyncError {
            switch e {
            case .malformed:
                return moment == .pairing ? "That isn't a pairing code from Finances on your \(otherDevice)."
                    : "Something from your \(otherDevice) couldn't be read. Try again."
            case .unsupportedVersion(let version):
                // Pairing: an old-format code (the older one) or a newer one (this device is the older one). Syncing:
                // a newer bundle from the other device can't say which device is older, so name both.
                guard moment == .pairing else { return "Update Finances on your iPhone and Mac so they can sync." }
                return version > Int(SyncCrypto.formatVersion) ? Keys.newerVersionCode(thisDevice: thisDevice)
                    : Keys.olderVersionCode
            case .connectionFailed, .timedOut:
                // Only the iPhone reaches out (Nearby), and the Mac listens only with Nearby on there. A pairing reaches
                // the Mac while it shows the code, in either mode: no Nearby advice then (final review, I6).
                guard otherDevice == "Mac" else { return "Your \(otherDevice) wasn't found. Open Finances on your \(otherDevice)." }
                if moment == .pairing { return "Your Mac wasn't found. Check that it still shows the code, then scan again." }
                return "Your Mac wasn't found. Open Finances on your Mac and check that Nearby is on in Settings \u{203A} Sync."
            case .noAnswer:
                return "Your \(otherDevice) didn't answer. If it shows a new pairing code, pair again."
            case .filesUnavailable:
                return "Unlock your \(thisDevice), then try again."
            case .forged:
                return moment == .pairing ? forgedPairing
                    : "Something from your \(otherDevice) didn't check out, so it was skipped."
            case .stale:
                return "Your \(otherDevice) sent an older copy, so it was skipped."
            case .codeUsed:
                return Keys.codeUsed
            case .codeExpired:
                return "That code expired. Show a new one."
            case .notInGroup:
                return Keys.needsAddingAgain(this: thisDevice)
            case .groupClosed:
                return Keys.turnedOff(on: otherDevice)
            case .setUpAgain:
                return Keys.setUpAgain(this: thisDevice)
            case .cancelled:
                return "Your \(otherDevice) didn't add this \(thisDevice)."
            case .wrongPair:
                return "Pair an iPhone with a Mac. One shows the code and the other scans it."
            }
        }
        if moment == .pairing, case VaultError.keychain = error {
            return "Couldn't save the pairing on this \(thisDevice). Try again."
        }
        return fallback
    }

    /// A pairing whose check failed: a forged join, or one changed on the way.
    static let forgedPairing = "That pairing didn't check out. Show a new code and scan it again."

    /// On the main, a join it refused without asking (`SyncGroupRules.addRefusal`): what the person does first. `role`
    /// is the joining device's. Said there instead of the guest's "Your … didn't add this …".
    public static func addRefusal(_ refusal: SyncGroupRules.AddRefusal, joining role: DeviceRole) -> String {
        let device = role == .phone ? "iPhone" : "Mac"
        switch refusal {
        case .full: return "Remove the device that stopped syncing first, then try again."
        case .clash: return "That \(device) is already in the group. Remove its old entry first, then try again."
        case .forged: return forgedPairing
        }
    }

    /// A statement for an account the other device added (`DeviceSyncPolicy.isPeersCopy`): it's imported there.
    public static func importRefusal(otherDevice: String) -> String {
        "Added on your \(otherDevice). Import its statements there."
    }

    /// A merge of what the other device sent that keeps failing (the store couldn't be written, or edits kept landing):
    /// said from the second failure in a row. Nil before then.
    public static func mergeProblem(afterFailures failures: Int, otherDevice: String) -> String? {
        failures >= 2 ? "Couldn't save what your \(otherDevice) sent. Sync will try again." : nil
    }

    /// The pill beside Sync's title: nil while off, "On" once there's something to sync with, "Not paired" while
    /// Nearby waits for a pairing, and "Not set up" while the section says sync has to be set up again (`setUpAgain`).
    public static func headerPill(mode: DeviceSyncMode, isPaired: Bool, setUpAgain: Bool = false) -> String? {
        switch mode {
        case .off: nil
        case _ where setUpAgain: "Not set up"
        case .nearby where !isPaired: "Not paired"
        case .nearby, .iCloud: "On"
        }
    }

    /// Delete all data stopped part way, after it turned sync off first: the message says so, so finding sync off (and
    /// with Nearby, the pairing gone) is no surprise.
    public static func deleteAllStopped(_ message: String, turnedSyncOff: Bool, otherDevice: String) -> String {
        guard turnedSyncOff else { return message }
        let ended = message.hasSuffix(".") || message.hasSuffix("!") || message.hasSuffix("?") ? message : message + "."
        return ended + " Sync with your \(otherDevice) was turned off."
    }

    /// Delete all data couldn't remove some banks (`DeviceSyncDeleteAll.failed`), so nothing else was deleted. A bank a
    /// sync was under way for is named apart: it only needs that sync to finish, not a connection.
    public static func banksNotDisconnected(_ outcome: DeviceSyncDeleteAll) -> String {
        let busy = outcome.failed.filter { outcome.syncing.contains($0.id) }.map(\.institutionName)
        let unreached = outcome.failed.filter { !outcome.syncing.contains($0.id) }.map(\.institutionName)
        var sentences: [String] = []
        if !unreached.isEmpty { sentences.append("Couldn't disconnect \(unreached.joined(separator: ", ")).") }
        if !busy.isEmpty { sentences.append("\(busy.joined(separator: ", ")) \(busy.count == 1 ? "was" : "were") syncing.") }
        sentences.append("Nothing was deleted.")
        switch (unreached.isEmpty, busy.isEmpty) {
        case (false, true): sentences.append("Try again when you're online.")
        case (true, false): sentences.append(busy.count == 1 ? "Try again when it finishes." : "Try again when they finish.")
        default: sentences.append("Try again when you're online and the sync has finished.")
        }
        return sentences.joined(separator: " ")
    }

    /// Delete all data's sheet, once sync has been set up here: what the other device does with this device's data the
    /// next time they sync. The iPhone's banks leave the Mac with them; the Mac's own statements leave the iPhone, and
    /// the iPhone keeps its banks.
    public static func deleteAllNote(thisDevice: String, syncWasSetUp: Bool) -> String? {
        guard syncWasSetUp else { return nil }
        return thisDevice == "Mac"
            ? "Your iPhone keeps its banks. It removes the statements imported here the next time they sync."
            : "Your Mac removes these banks too the next time they sync."
    }

    /// The Mac's "Turn off sync?" message, over its choice to keep or remove the banks that came from the iPhone. While
    /// sync has to be set up again it says to keep them: removing would also take the changes made here to those banks,
    /// which the first sync after On doesn't bring back.
    public static func macOffMessage(setUpAgain: Bool) -> String {
        let keeps = "Your iPhone keeps everything either way."
        return setUpAgain ? "To set sync up again, keep the data on this Mac. \(keeps)" : keeps
    }

    /// The status line's first part: "Synced 2 minutes ago", "Synced just now" or "Not synced yet".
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
