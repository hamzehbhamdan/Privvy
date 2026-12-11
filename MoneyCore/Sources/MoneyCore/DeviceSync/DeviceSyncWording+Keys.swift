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

        /// On the iPhone's scanner: where the code is.
        public static let scannerInstruction = "On your Mac, choose Pair iPhone in Settings \u{203A} Sync, then point this camera at its code."

        /// While a restore imports.
        public static let restoring = "Restoring\u{2026}"
    }
}
