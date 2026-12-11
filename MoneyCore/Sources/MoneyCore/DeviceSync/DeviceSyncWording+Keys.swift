import Foundation

extension DeviceSyncWording {
    /// The sentences the encryption screens say (design §12), word for word. `device` and `this` are "iPhone" or "Mac".
    /// The ones `problem(for:)` also says are one wording: it calls these.
    public enum Keys {
        public static let encryptedNote = "Encrypted on your devices with a key only your devices have. Apple can't read it."

        public static func addPrompt(name: String) -> String { "Add '\(name)'?" }

        public static func waiting(for device: String) -> String { "Waiting for your \(device) to confirm\u{2026}" }

        public static let joined = "Joined. Syncing\u{2026}"

        /// "Works once · 1:52 left": minutes, then seconds to two digits. Never below 0:00.
        public static func worksOnce(secondsLeft: Int) -> String {
            let s = max(0, secondsLeft)
            return "Works once \u{00B7} \(s / 60):\(String(format: "%02d", s % 60)) left"
        }

        public static let codeExpired = "Code expired \u{00B7} Show a new code"

        public static let codeUsed = "That code was already used. Show a new one."

        public static let olderVersionCode = "That code is from an older version of Finances. Update both devices."

        /// A pairing code with a newer prefix: this device is the older one.
        public static func newerVersionCode(thisDevice: String) -> String {
            "That code is from a newer version of Finances. Update Finances on this \(thisDevice)."
        }

        /// Only where the app knows the other device is the older one (from a legacy sighting).
        public static func update(device: String) -> String { "Update Finances on your \(device)." }

        public static func removePrompt(name: String) -> String {
            "Remove '\(name)'? It won't get anything synced from now on. It keeps what it already has."
        }

        public static func addOrRemoveOnMain(device: String) -> String {
            "Add or remove devices on your \(device), the main device."
        }

        public static let needsNewScan = "Sync needs one new scan for the new encryption."

        public static let recoveryWarning = "Anyone with this key can read your synced data in iCloud. With your Plaid keys too, they could reach your banks. Save it in your password manager or print it."

        public static let unreadableOldCopy = "Your old synced copy in iCloud can't be read without the old devices. Delete it?"

        public static let oldCopyStillThere = "Your old synced copy is still in iCloud. Delete it now?"

        public static func turnedOff(on device: String) -> String { "Sync was turned off on your \(device)." }

        public static func needsAddingAgain(this device: String) -> String { "This \(device) needs to be added again." }

        public static let wrongRecoveryKey = "That key doesn't match. Check it and try again."

        public static let confirmLastGroup = "Type the last group of four to confirm."

        public static let restoreTitle = "Restore with recovery key"

        /// On a device showing a join code, over it: the other device (`device`, "iPhone") scans it.
        public static func scanThis(onYour device: String) -> String { "Scan this with Finances on your \(device)." }

        /// The iCloud choice's line under "Works anywhere. ".
        public static let iCloudChoiceDetail = "Works anywhere. " + encryptedNote

        /// The info text's last sentence, about iCloud.
        public static let iCloudInfo = "iCloud works anywhere, encrypted on your devices with a key only your devices have. Apple can't read it."

        /// After a restore: the key that was used opened a group that's gone, so a new one is offered.
        public static let newRecoveryKeyOffer = "Make a new recovery key so you can restore again."

        /// On the iPhone's scanner: where the code is. The Mac's button reads "Pair iPhone…", or "Pair again" while it
        /// needs one new scan: the scanner can't tell which, so it names both.
        public static let scannerInstruction = "On your Mac, choose Pair iPhone or Pair again in Settings \u{203A} Sync. Point this camera at its code."

        /// While a restore imports.
        public static let restoring = "Restoring\u{2026}"

        // MARK: While the recovery key is on (final review, I5)

        /// The footer while the recovery key is on: the key opens the iCloud copy too, and it isn't a device.
        public static let encryptedNoteWithRecovery =
            "Encrypted on your devices. Only your devices and your recovery key can open it. Apple can't read it."

        /// The footer: `encryptedNote` (design §12) with the recovery key off, `encryptedNoteWithRecovery` with it on.
        public static func encryptedNote(recoveryOn: Bool) -> String {
            recoveryOn ? encryptedNoteWithRecovery : encryptedNote
        }

        /// The iCloud choice's line, as the footer says it.
        public static func iCloudChoiceDetail(recoveryOn: Bool) -> String {
            "Works anywhere. " + encryptedNote(recoveryOn: recoveryOn)
        }

        /// The info text's last sentence, as the footer says it.
        public static func iCloudInfo(recoveryOn: Bool) -> String {
            recoveryOn ? "iCloud works anywhere, encrypted on your devices. Only your devices and your recovery key can open it. Apple can't read it."
                : iCloudInfo
        }

        // MARK: Bank sign-ins (final review, C1)

        /// Where the bank sign-ins and Plaid keys are, on a device that knows whether the recovery key is on: with it
        /// on, the main puts each bank's sign-in in iCloud, sealed to the recovery key (design §8). The Plaid keys never
        /// leave. `device` is how the line names this one ("phone", "Mac").
        public static func signIns(recoveryOn: Bool, this device: String) -> String {
            recoveryOn ? "Plaid keys never leave this \(device). Bank sign-ins also go to iCloud, sealed to your recovery key."
                : "Bank sign-ins and Plaid keys never leave this \(device)."
        }

        /// The same on the Mac, which can't tell whether the iPhone's recovery key is on (with sync off it has no group).
        public static let signInsOnIPhone =
            "Plaid keys stay on your iPhone. Bank sign-ins do too, unless the recovery key is on: then a copy sealed to it goes to iCloud."

        /// The privacy line's first sentence: true with sync on too, when the data goes to the other device.
        public static func dataStays(this device: String) -> String {
            "Your data stays on this \(device) unless you turn on sync."
        }

        // MARK: Restore (final review, I7 and minor 10)

        /// Above the restore's field: the import replaces this device's data with the old main's (the banks it had a
        /// sealed sign-in for stay linked; the rest relink).
        public static func restoreReplaces(this device: String) -> String {
            "This replaces your data on this \(device) with your copy from iCloud."
        }

        /// Asked before a restore over data already on this device. Its buttons: "Replace" and "Cancel".
        public static func replacePrompt(this device: String) -> String { "Replace what's on this \(device)?" }

        /// A restore with no iCloud account signed in.
        public static let restoreSignIn = "Sign in to iCloud, then try again."

        /// A restore whose copy was closed (sync turned off on its main) or whose epoch record is gone from iCloud.
        public static let restoreCopyClosed =
            "Sync was turned off for that copy, or it was removed from iCloud. It can't be restored."

        /// A restore that found no copy of the old main's data it could open. `device` is the old main's kind.
        public static func restoreNoMainCopy(device: String) -> String {
            "Your old \(device)'s data isn't in iCloud, so it can't be restored."
        }

        /// A restore asked for where it isn't offered any more (a bank linked here, a group, a keyring not readable).
        public static func restoreUnavailable(this device: String) -> String {
            "Restore isn't available on this \(device) right now."
        }

        /// A restore whose recovery seals and epoch record are of different epochs: the newer one of the two isn't saved
        /// yet (final review, I4). Only the old main saves them, so it's what to open. `device` is the old main's kind.
        public static func restorePartlySaved(device: String) -> String {
            "The copy in iCloud was only partly saved. If your old \(device) works, open Finances on it, then try again."
        }

        // MARK: The recovery row (final review, I4)

        /// The recovery key's state, in the Sync section and on its screen: on, but "not saved to iCloud yet" until
        /// iCloud confirmed this epoch's recovery seals.
        public static func recoveryState(on: Bool, saved: Bool) -> String {
            guard on else { return "Off" }
            return saved ? "On" : "On \u{00B7} not saved to iCloud yet"
        }

        /// iCloud didn't answer.
        public static let iCloudUnreachable = "Couldn't reach iCloud. Try again later."

        // MARK: Off on the main (final review, minor 7)

        /// What "Turn off sync?" says on the main, true to what Off does there (`leaveGroup`): the group closes, so a
        /// device it added stops getting changes; with the recovery key on, its seals are deleted (owed until iCloud
        /// confirms), and a closed group can't be restored. Nil when neither applies: no question then.
        public static func turnOffMainNote(otherAdded: Bool, recoveryOn: Bool, this device: String,
                                           other: String) -> String? {
            var said: [String] = []
            if otherAdded { said.append("Your \(other) stops getting changes from this \(device).") }
            if recoveryOn { said.append("Your recovery key stops working, and its copy in iCloud is deleted.") }
            return said.isEmpty ? nil : said.joined(separator: " ")
        }

        // MARK: The join code (final review, minor 17)

        /// In place of a code that couldn't be drawn.
        public static let codeNotShown = "Couldn't show the code. Close this and try again."

        /// Under the Mac's code.
        public static let keepOpenWhileJoining =
            "Keep this Mac's Finances open while your iPhone connects. Show this code only to your own iPhone."
    }
}
