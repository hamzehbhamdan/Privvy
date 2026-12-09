import Foundation
import Testing
@testable import MoneyCore

/// What Settings › Sync says: short plain sentences, never jargon, IDs or keys.
@Suite struct DeviceSyncWordingTests {
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    let english = Locale(identifier: "en_US")

    static let jargon = ["TLS", "PSK", "CloudKit", "bundle", "Bonjour", "Keychain", "error", "Error", "code -", "OSStatus",
                         "nil", "FINSYNC"]

    func isPlainSentence(_ s: String) -> Bool {
        !s.isEmpty && s.count <= 90 && s.first?.isUppercase == true && s.hasSuffix(".")
            && !Self.jargon.contains { s.contains($0) } && !s.contains { $0.isNumber }
    }

    static let everyError: [DeviceSyncError] = [.malformed, .unsupportedVersion(2), .connectionFailed, .timedOut,
                                                .filesUnavailable]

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
        #expect(phone(DeviceSyncError.connectionFailed) == "Your Mac wasn't found. Open Finances on your Mac.")
        #expect(phone(DeviceSyncError.timedOut) == "Your Mac wasn't found. Open Finances on your Mac.")
        #expect(phone(DeviceSyncError.unsupportedVersion(9)) == "Update Finances on your iPhone and Mac so they can sync.")
        #expect(phone(DeviceSyncError.filesUnavailable) == "Unlock your iPhone, then try again.")
        #expect(phone(DeviceSyncError.malformed, .pairing) == "That isn't a pairing code from Finances on your Mac.")
        #expect(phone(DeviceSyncError.malformed) == "Something from your Mac couldn't be read. Try again.")
        // The pairing couldn't be kept on this device.
        #expect(phone(VaultError.keychain(-25_299), .pairing) == "Couldn't save the pairing on this iPhone. Try again.")
        #expect(isPlainSentence(phone(VaultError.keychain(-25_299), .pairing)))

        // On the Mac the other device is the iPhone.
        let mac = DeviceSyncWording.problem(for: DeviceSyncError.connectionFailed, during: .syncing, thisDevice: "Mac",
                                            otherDevice: "iPhone")
        #expect(mac == "Your iPhone wasn't found. Open Finances on your iPhone.")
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
}
