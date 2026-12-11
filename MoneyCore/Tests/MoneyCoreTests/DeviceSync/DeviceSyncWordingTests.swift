import Foundation
import Testing
@testable import MoneyCore

/// What Settings › Sync says: short plain sentences, never jargon, IDs or keys.
@Suite struct DeviceSyncWordingTests {
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    let english = Locale(identifier: "en_US")

    static let jargon = ["TLS", "PSK", "CloudKit", "bundle", "Bonjour", "Keychain", "error", "Error", "code -", "OSStatus",
                         "nil", "FINSYNC"]

    /// Short: the longest, at 96 characters, is "Your Mac wasn't found…", which names where to look on the Mac.
    func isPlainSentence(_ s: String) -> Bool {
        !s.isEmpty && s.count <= 100 && s.first?.isUppercase == true && s.hasSuffix(".")
            && !Self.jargon.contains { s.contains($0) } && !s.contains { $0.isNumber }
    }

    static let everyError: [DeviceSyncError] = [.malformed, .unsupportedVersion(2), .connectionFailed, .timedOut,
                                                .noAnswer, .filesUnavailable, .forged, .stale, .codeUsed, .codeExpired,
                                                .notInGroup, .groupClosed, .needsNewScan, .cancelled, .wrongPair]

    @Test func everySyncErrorHasAShortPlainSentence() {
        for moment in [DeviceSyncWording.Moment.pairing, .syncing] {
            for device in [("iPhone", "Mac"), ("Mac", "iPhone")] {
                for error in Self.everyError {
                    let s = DeviceSyncWording.problem(for: error, during: moment, thisDevice: device.0, otherDevice: device.1)
                    #expect(isPlainSentence(s), "\(error) \(moment): \(s)")
                    #expect(s != DeviceSyncWording.fallback, "\(error) has its own sentence")
                }
            }
        }
    }

    @Test func sentencesSayWhatToDo() {
        func phone(_ e: Error, _ m: DeviceSyncWording.Moment = .syncing) -> String {
            DeviceSyncWording.problem(for: e, during: m, thisDevice: "iPhone", otherDevice: "Mac")
        }
        // The Mac wasn't found at all (F2): where to look, since Finances may be open there with Nearby off.
        let notFound = "Your Mac wasn't found. Open Finances on your Mac and check that Nearby is on in Settings \u{203A} Sync."
        #expect(phone(DeviceSyncError.connectionFailed) == notFound)
        #expect(phone(DeviceSyncError.timedOut) == notFound)
        // It was found but no session finished (F1): a stale pairing code is the likely cause.
        #expect(phone(DeviceSyncError.noAnswer) == "Your Mac didn't answer. If it shows a new pairing code, pair again.")
        // A newer bundle from the other device can't say which one is older, so the sentence names both.
        #expect(phone(DeviceSyncError.unsupportedVersion(9)) == "Update Finances on your iPhone and Mac so they can sync.")
        #expect(phone(DeviceSyncError.unsupportedVersion(1), .pairing)
            == "That code is from an older version of Finances. Update both devices.")
        #expect(phone(DeviceSyncError.filesUnavailable) == "Unlock your iPhone, then try again.")
        #expect(phone(DeviceSyncError.malformed, .pairing) == "That isn't a pairing code from Finances on your Mac.")
        #expect(phone(DeviceSyncError.malformed) == "Something from your Mac couldn't be read. Try again.")
        // The pairing couldn't be kept on this device.
        #expect(phone(VaultError.keychain(-25_299), .pairing) == "Couldn't save the pairing on this iPhone. Try again.")
        #expect(isPlainSentence(phone(VaultError.keychain(-25_299), .pairing)))

        // On the Mac the other device is the iPhone, and its wording is as it was (only the iPhone connects).
        let mac = DeviceSyncWording.problem(for: DeviceSyncError.connectionFailed, during: .syncing, thisDevice: "Mac",
                                            otherDevice: "iPhone")
        #expect(mac == "Your iPhone wasn't found. Open Finances on your iPhone.")
    }

    /// The sync-encryption sentences (design §12 and its edge cases), from each side.
    @Test func encryptionErrorsSayWhatToDo() {
        func say(_ e: DeviceSyncError, _ m: DeviceSyncWording.Moment = .syncing, on this: String = "iPhone") -> String {
            DeviceSyncWording.problem(for: e, during: m, thisDevice: this, otherDevice: this == "iPhone" ? "Mac" : "iPhone")
        }
        #expect(say(.forged, .pairing) == "That pairing didn't check out. Show a new code and scan it again.")
        #expect(say(.forged) == "Something from your Mac didn't check out, so it was skipped.")
        #expect(say(.forged, on: "Mac") == "Something from your iPhone didn't check out, so it was skipped.")
        #expect(say(.stale) == "Your Mac sent an older copy, so it was skipped.")
        #expect(say(.codeUsed, .pairing) == "That code was already used. Show a new one.")
        #expect(say(.codeExpired, .pairing) == "That code expired. Show a new one.")
        #expect(say(.notInGroup) == "This iPhone needs to be added again.")
        #expect(say(.notInGroup, on: "Mac") == "This Mac needs to be added again.")
        #expect(say(.groupClosed, on: "Mac") == "Sync was turned off on your iPhone.")
        #expect(say(.needsNewScan) == "Sync needs one new scan for the new encryption.")
        #expect(say(.cancelled, .pairing) == "Your Mac didn't add this iPhone.")
        #expect(say(.wrongPair, .pairing) == "Pair an iPhone with a Mac. One shows the code and the other scans it.")
        #expect(say(.unsupportedVersion(1), .pairing, on: "Mac")
            == "That code is from an older version of Finances. Update both devices.")
        #expect(say(.unsupportedVersion(3), on: "Mac") == "Update Finances on your iPhone and Mac so they can sync.")
    }

    @Test func unknownErrorsGetTheGeneralSentence() {
        struct Odd: Error {}
        let unknown: [Error] = [Odd(), NSError(domain: NSOSStatusErrorDomain, code: -34_018), CancellationError(),
                                VaultError.corruptValue, URLError(.notConnectedToInternet)]
        for e in unknown {
            for moment in [DeviceSyncWording.Moment.pairing, .syncing] where !(e is VaultError && moment == .pairing) {
                #expect(DeviceSyncWording.problem(for: e, during: moment, thisDevice: "iPhone", otherDevice: "Mac")
                    == "Couldn't sync. Try again later.")
            }
        }
        #expect(isPlainSentence(DeviceSyncWording.fallback))
    }

    // MARK: The status line

    @Test func statusLineSaysWhenItLastSynced() {
        func line(_ ago: TimeInterval?) -> String {
            DeviceSyncWording.lastSynced(ago.map { now.addingTimeInterval(-$0) }, now: now, locale: english)
        }
        #expect(line(nil) == "Not synced yet")
        #expect(line(0) == "Synced just now")
        #expect(line(45) == "Synced just now")
        // A clock a little ahead on the other device never reads as the future.
        #expect(line(-30) == "Synced just now")
        #expect(line(120) == "Synced 2 minutes ago")
        #expect(line(3 * 3600) == "Synced 3 hours ago")
        #expect(line(2 * 86_400) == "Synced 2 days ago")
    }

    // MARK: Final fix wave

    /// A merge that keeps failing (m3) is said after the second failure in a row, not the first.
    @Test func theMergeProblemIsSaidAfterTheSecondFailureInARow() {
        #expect(DeviceSyncWording.mergeProblem(afterFailures: 0, otherDevice: "Mac") == nil)
        #expect(DeviceSyncWording.mergeProblem(afterFailures: 1, otherDevice: "Mac") == nil)
        let mac = DeviceSyncWording.mergeProblem(afterFailures: 2, otherDevice: "Mac")
        #expect(mac == "Couldn't save what your Mac sent. Sync will try again.")
        #expect(mac.map(isPlainSentence) == true)
        #expect(DeviceSyncWording.mergeProblem(afterFailures: 7, otherDevice: "iPhone")
            == "Couldn't save what your iPhone sent. Sync will try again.")
    }

    /// The header pill (F4): "On" only once there's something to sync with. Nearby without a pairing says so.
    @Test func theHeaderPillSaysOnOnlyWhenPaired() {
        #expect(DeviceSyncWording.headerPill(mode: .off, isPaired: false) == nil)
        #expect(DeviceSyncWording.headerPill(mode: .off, isPaired: true) == nil)
        #expect(DeviceSyncWording.headerPill(mode: .nearby, isPaired: false) == "Not paired")
        #expect(DeviceSyncWording.headerPill(mode: .nearby, isPaired: true) == "On")
        #expect(DeviceSyncWording.headerPill(mode: .iCloud, isPaired: false) == "On")
    }

    /// A Delete all data that stopped part way after it turned sync off says so (m4); one that hadn't, doesn't.
    @Test func aStoppedDeleteAllSaysSyncWasTurnedOff() {
        let stopped = "Couldn't disconnect Test Bank. Nothing was deleted. Try again when you're online."
        #expect(DeviceSyncWording.deleteAllStopped(stopped, turnedSyncOff: false, otherDevice: "Mac") == stopped)
        #expect(DeviceSyncWording.deleteAllStopped(stopped, turnedSyncOff: true, otherDevice: "Mac")
            == stopped + " Sync with your Mac was turned off.")
        #expect(DeviceSyncWording.deleteAllStopped("Couldn't delete everything.", turnedSyncOff: true, otherDevice: "iPhone")
            == "Couldn't delete everything. Sync with your iPhone was turned off.")
        // A reason the system gave without a full stop still reads as two sentences.
        #expect(DeviceSyncWording.deleteAllStopped("Couldn't delete everything: the disk is full", turnedSyncOff: true,
                                                   otherDevice: "Mac")
            == "Couldn't delete everything: the disk is full. Sync with your Mac was turned off.")
    }

    /// Delete all data's sheet (m6): once sync has been on, it says what the other device does with this one's data.
    @Test func deleteAllSaysWhatTheOtherDeviceDoes() {
        #expect(DeviceSyncWording.deleteAllNote(thisDevice: "iPhone", syncWasSetUp: false) == nil)
        #expect(DeviceSyncWording.deleteAllNote(thisDevice: "Mac", syncWasSetUp: false) == nil)
        let phone = DeviceSyncWording.deleteAllNote(thisDevice: "iPhone", syncWasSetUp: true)
        #expect(phone == "Your Mac removes these banks too the next time they sync.")
        let mac = DeviceSyncWording.deleteAllNote(thisDevice: "Mac", syncWasSetUp: true)
        #expect(mac == "Your iPhone keeps its banks. It removes the statements imported here the next time they sync.")
        for s in [phone, mac].compactMap({ $0 }) { #expect(s.count <= 120 && !Self.jargon.contains { s.contains($0) }) }
    }
}
