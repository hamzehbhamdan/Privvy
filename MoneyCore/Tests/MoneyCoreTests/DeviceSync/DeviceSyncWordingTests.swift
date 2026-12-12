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
                                                .notInGroup, .groupClosed, .setUpAgain, .cancelled, .wrongPair]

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
        // Pairing (final review, I6): the Mac listens for a code it shows whatever the mode, so no Nearby advice (in
        // iCloud mode there's no Nearby to turn on): what to check is that it still shows the code.
        let codeNotFound = "Your Mac wasn't found. Check that it still shows the code, then scan again."
        #expect(phone(DeviceSyncError.connectionFailed, .pairing) == codeNotFound)
        #expect(phone(DeviceSyncError.timedOut, .pairing) == codeNotFound)
        #expect(!codeNotFound.contains("Nearby") && isPlainSentence(codeNotFound))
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
        #expect(say(.setUpAgain) == "Sync on this iPhone has to be set up again. Turn sync off and on again.")
        #expect(say(.setUpAgain, on: "Mac") == "Sync on this Mac has to be set up again. Turn sync off and on again.")
        #expect(say(.cancelled, .pairing) == "Your Mac didn't add this iPhone.")
        #expect(say(.wrongPair, .pairing) == "Pair an iPhone with a Mac. One shows the code and the other scans it.")
        #expect(say(.unsupportedVersion(1), .pairing, on: "Mac")
            == "That code is from an older version of Finances. Update both devices.")
        #expect(say(.unsupportedVersion(3), on: "Mac") == "Update Finances on your iPhone and Mac so they can sync.")
    }

    /// The main's own line for a join it refused without asking: what to do first, never the guest's "didn't add".
    @Test func addRefusalsSayWhatToDoFirst() {
        func say(_ r: SyncGroupRules.AddRefusal, _ role: DeviceRole = .mac) -> String {
            DeviceSyncWording.addRefusal(r, joining: role)
        }
        #expect(say(.full) == "Remove the device that stopped syncing first, then try again.")
        #expect(say(.clash) == "That Mac is already in the group. Remove its old entry first, then try again.")
        #expect(say(.clash, .phone) == "That iPhone is already in the group. Remove its old entry first, then try again.")
        #expect(say(.forged) == DeviceSyncWording.problem(for: DeviceSyncError.forged, during: .pairing,
                                                          thisDevice: "iPhone", otherDevice: "Mac"))
        for r in SyncGroupRules.AddRefusal.allCases {
            for role in [DeviceRole.phone, .mac] {
                let s = say(r, role)
                #expect(isPlainSentence(s), "\(r): \(s)")
                #expect(!s.contains("didn't add"), "\(r): \(s)")
            }
        }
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

    /// While the section says sync has to be set up again, the pill says it isn't set up, in either mode, never
    /// "Not paired" or "On". Off still shows none.
    @Test func theHeaderPillMatchesSetUpAgain() {
        for mode in [DeviceSyncMode.nearby, .iCloud] {
            #expect(DeviceSyncWording.headerPill(mode: mode, isPaired: false, setUpAgain: true) == "Not set up")
        }
        #expect(DeviceSyncWording.headerPill(mode: .off, isPaired: false, setUpAgain: true) == nil)
        #expect(DeviceSyncWording.headerPill(mode: .nearby, isPaired: false, setUpAgain: false) == "Not paired")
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

    // MARK: The encryption screens' strings (design §12)

    @Test func keysStringsAreExact() {
        typealias K = DeviceSyncWording.Keys
        #expect(K.encryptedNote == "Encrypted on your devices with a key only your devices have. Apple can't read it.")
        #expect(K.addPrompt(name: "Jordan's MacBook Pro") == "Add 'Jordan's MacBook Pro'?")
        #expect(K.waiting(for: "iPhone") == "Waiting for your iPhone to confirm\u{2026}")
        #expect(K.joined == "Joined. Syncing\u{2026}")
        #expect(K.worksOnce(secondsLeft: 112) == "Works once \u{00B7} 1:52 left")
        #expect(K.worksOnce(secondsLeft: 5) == "Works once \u{00B7} 0:05 left")
        #expect(K.worksOnce(secondsLeft: 0) == "Works once \u{00B7} 0:00 left")
        #expect(K.worksOnce(secondsLeft: 600) == "Works once \u{00B7} 10:00 left")
        #expect(K.worksOnce(secondsLeft: -3) == "Works once \u{00B7} 0:00 left")
        #expect(K.codeExpired == "Code expired \u{00B7} Show a new code")
        #expect(K.codeUsed == "That code was already used. Show a new one.")
        #expect(K.olderVersionCode == "That code is from an older version of Finances. Update both devices.")
        #expect(K.newerVersionCode(thisDevice: "Mac") == "That code is from a newer version of Finances. Update Finances on this Mac.")
        #expect(K.removePrompt(name: "Jordan's MacBook Pro")
            == "Remove 'Jordan's MacBook Pro'? It won't get anything synced from now on. It keeps what it already has.")
        #expect(K.addOrRemoveOnMain(device: "iPhone") == "Add or remove devices on your iPhone, the main device.")
        #expect(K.setUpAgain(this: "Mac") == "Sync on this Mac has to be set up again. Turn sync off and on again.")
        #expect(K.recoveryWarning == "Anyone with this key can read your synced data in iCloud. With your Plaid keys too, they could reach your banks. Save it in your password manager or print it.")
        #expect(K.unreadableOldCopy == "Your old synced copy in iCloud can't be read without the old devices. Delete it?")
        #expect(K.oldCopyStillThere == "Your old synced copy is still in iCloud. Delete it now?")
        #expect(K.turnedOff(on: "iPhone") == "Sync was turned off on your iPhone.")
        #expect(K.needsAddingAgain(this: "Mac") == "This Mac needs to be added again.")
        #expect(K.wrongRecoveryKey == "That key doesn't match. Check it and try again.")
        #expect(K.confirmLastGroup == "Type the last group of four to confirm.")
        #expect(K.restoreTitle == "Restore with recovery key")
        #expect(K.scanThis(onYour: "iPhone") == "Scan this with Finances on your iPhone.")
        #expect(K.iCloudChoiceDetail == "Works anywhere. Encrypted on your devices with a key only your devices have. Apple can't read it.")
        #expect(K.iCloudInfo == "iCloud works anywhere, encrypted on your devices with a key only your devices have. Apple can't read it.")
        #expect(K.newRecoveryKeyOffer == "Make a new recovery key so you can restore again.")
        // The Mac's button reads "Pair iPhone…".
        #expect(K.scannerInstruction
            == "On your Mac, choose Pair iPhone in Settings \u{203A} Sync. Point this camera at its code.")
        #expect(K.restoring == "Restoring\u{2026}")
        for s in [K.scanThis(onYour: "Mac"), K.newRecoveryKeyOffer, K.scannerInstruction] { #expect(isPlainSentence(s), "\(s)") }
    }

    @Test func newSentencesArePlain() {
        typealias K = DeviceSyncWording.Keys
        for s in [K.needsAddingAgain(this: "Mac"), K.wrongRecoveryKey, K.codeUsed, K.olderVersionCode,
                  K.setUpAgain(this: "iPhone"), K.turnedOff(on: "iPhone"), K.newerVersionCode(thisDevice: "iPhone"),
                  DeviceSyncWording.oldRecoveryCopyLeftInICloud, DeviceSyncWording.oldDataLeftInICloud,
                  DeviceSyncWording.oldRecoveryCopyInAnotherAccount, DeviceSyncWording.oldDataInAnotherAccount,
                  DeviceSyncWording.macOffMessage(setUpAgain: true)] {
            // `isPlainSentence` rejects digits; none of these has one.
            #expect(isPlainSentence(s), "\(s)")
        }
    }

    /// The Mac's Off message says to keep the data only while sync has to be set up again.
    @Test func theMacsOffMessageSaysToKeepTheDataToSetUpAgain() {
        #expect(DeviceSyncWording.macOffMessage(setUpAgain: false) == "Your iPhone keeps everything either way.")
        #expect(DeviceSyncWording.macOffMessage(setUpAgain: true)
            == "To set sync up again, keep the data on this Mac. Your iPhone keeps everything either way.")
    }

    /// Task 16, fix round 1: iCloud deletes still owed after a few tries are said plainly, with no ID or code.
    @Test func owedDeleteLinesAreExact() {
        #expect(DeviceSyncWording.oldRecoveryCopyLeftInICloud
            == "Finances couldn't remove your old recovery copy from iCloud yet. It will keep trying.")
        #expect(DeviceSyncWording.oldDataLeftInICloud
            == "Finances couldn't remove your old synced data from iCloud yet. It will keep trying.")
        // Q2: what waits in another account says what to do.
        #expect(DeviceSyncWording.oldRecoveryCopyInAnotherAccount
            == "Your old recovery copy is still in another iCloud account. Sign back in to it here to remove it.")
        #expect(DeviceSyncWording.oldDataInAnotherAccount
            == "Your old synced data is still in another iCloud account. Sign back in to it here to remove it.")
    }

    /// The repeated sentences are one wording: `problem(for:)` says what `Keys` says.
    @Test func keysMatchTheErrorSentences() {
        typealias K = DeviceSyncWording.Keys
        func say(_ e: DeviceSyncError, _ m: DeviceSyncWording.Moment = .syncing) -> String {
            DeviceSyncWording.problem(for: e, during: m, thisDevice: "iPhone", otherDevice: "Mac")
        }
        #expect(say(.codeUsed) == K.codeUsed)
        #expect(say(.setUpAgain) == K.setUpAgain(this: "iPhone"))
        #expect(say(.notInGroup) == K.needsAddingAgain(this: "iPhone"))
        #expect(say(.groupClosed) == K.turnedOff(on: "Mac"))
        #expect(say(.unsupportedVersion(1), .pairing) == K.olderVersionCode)
        #expect(say(.unsupportedVersion(2), .pairing) == K.olderVersionCode)
    }

    /// A code from a newer Finances says so, and to update this device; an older one still says to update both.
    @Test func newerPairingCodeSaysUpdateThisDevice() {
        func say(_ n: Int, this: String = "iPhone", other: String = "Mac") -> String {
            DeviceSyncWording.problem(for: DeviceSyncError.unsupportedVersion(n), during: .pairing, thisDevice: this,
                                      otherDevice: other)
        }
        #expect(say(3) == "That code is from a newer version of Finances. Update Finances on this iPhone.")
        #expect(say(9, this: "Mac", other: "iPhone") == "That code is from a newer version of Finances. Update Finances on this Mac.")
        #expect(say(1) == "That code is from an older version of Finances. Update both devices.")
        #expect(say(2) == "That code is from an older version of Finances. Update both devices.")
        // Syncing still can't say which device is older.
        #expect(DeviceSyncWording.problem(for: DeviceSyncError.unsupportedVersion(3), during: .syncing,
                                          thisDevice: "iPhone", otherDevice: "Mac")
            == "Update Finances on your iPhone and Mac so they can sync.")
    }

    // MARK: Final review fix wave (2026-12-11)

    /// The sentences of a line, each with its full stop.
    func sentences(_ s: String) -> [String] {
        let parts = s.components(separatedBy: ". ")
        return parts.enumerated().map { i, part in i < parts.count - 1 ? part + "." : part }
    }

    /// I5: while the recovery key is on, the encryption line says the recovery key opens the iCloud copy too, never
    /// "a key only your devices have". Off, it's design §12's line, word for word.
    @Test func theEncryptionLineNamesTheRecoveryKeyWhileItsOn() {
        typealias K = DeviceSyncWording.Keys
        let on = "Encrypted on your devices. Only your devices and your recovery key can open it. Apple can't read it."
        #expect(K.encryptedNoteWithRecovery == on)
        #expect(K.encryptedNote(recoveryOn: true) == on)
        #expect(K.encryptedNote(recoveryOn: false) == K.encryptedNote)
        #expect(K.iCloudChoiceDetail(recoveryOn: true) == "Works anywhere. " + on)
        #expect(K.iCloudChoiceDetail(recoveryOn: false) == K.iCloudChoiceDetail)
        #expect(K.iCloudInfo(recoveryOn: true)
            == "iCloud works anywhere, encrypted on your devices. Only your devices and your recovery key can open it. Apple can't read it.")
        #expect(K.iCloudInfo(recoveryOn: false) == K.iCloudInfo)
        #expect(isPlainSentence(on))
        for s in [K.encryptedNote(recoveryOn: true), K.iCloudChoiceDetail(recoveryOn: true), K.iCloudInfo(recoveryOn: true)] {
            #expect(!s.contains("only your devices have"), "\(s)")
            #expect(s.hasSuffix("Apple can't read it."))
        }
    }

    /// C1: no line says the bank sign-ins never leave while the recovery key is on, as the main then puts them in
    /// iCloud, sealed to the key. The Plaid keys never leave either way. The Mac can't tell whether the key is on, so its
    /// line says when they go. Each sentence is plain.
    @Test func bankSignInsAreSaidToGoToICloudOnlyWithTheRecoveryKey() {
        typealias K = DeviceSyncWording.Keys
        #expect(K.signIns(recoveryOn: false, this: "phone") == "Bank sign-ins and Plaid keys never leave this phone.")
        #expect(K.signIns(recoveryOn: true, this: "phone")
            == "Plaid keys never leave this phone. Bank sign-ins also go to iCloud, sealed to your recovery key.")
        #expect(K.signIns(recoveryOn: true, this: "Mac")
            == "Plaid keys never leave this Mac. Bank sign-ins also go to iCloud, sealed to your recovery key.")
        #expect(K.signInsOnIPhone
            == "Plaid keys stay on your iPhone. Bank sign-ins do too, unless the recovery key is on: then a copy sealed to it goes to iCloud.")
        #expect(K.dataStays(this: "phone") == "Your data stays on this phone unless you turn on sync.")
        #expect(K.dataStays(this: "Mac") == "Your data stays on this Mac unless you turn on sync.")
        #expect(!K.signIns(recoveryOn: true, this: "phone").contains("sign-ins and Plaid keys never leave"))
        let lines = [K.signIns(recoveryOn: false, this: "phone"), K.signIns(recoveryOn: true, this: "phone"),
                     K.signInsOnIPhone, K.dataStays(this: "Mac")]
        for s in lines.flatMap(sentences) { #expect(isPlainSentence(s), "\(s)") }
    }

    /// I7 and minor 10: the restore says what it replaces, asks first when there's something to replace, and says why
    /// it stopped in a sentence of its own, never the general "Couldn't sync".
    @Test func theRestoreSaysWhatItReplacesAndWhyItStopped() {
        typealias K = DeviceSyncWording.Keys
        #expect(K.restoreReplaces(this: "iPhone") == "This replaces your data on this iPhone with your copy from iCloud.")
        #expect(K.replacePrompt(this: "iPhone") == "Replace what's on this iPhone?")
        #expect(K.restoreSignIn == "Sign in to iCloud, then try again.")
        #expect(K.restoreCopyClosed == "Sync was turned off for that copy, or it was removed from iCloud. It can't be restored.")
        #expect(K.restoreNoMainCopy(device: "iPhone") == "Your old iPhone's data isn't in iCloud, so it can't be restored.")
        #expect(K.restoreUnavailable(this: "iPhone") == "Restore isn't available on this iPhone right now.")
        #expect(K.iCloudUnreachable == "Couldn't reach iCloud. Try again later.")
        let said = [K.restoreReplaces(this: "iPhone"), K.restoreSignIn, K.restoreCopyClosed,
                    K.restoreNoMainCopy(device: "iPhone"), K.restoreUnavailable(this: "iPhone"), K.iCloudUnreachable]
        for s in said {
            #expect(isPlainSentence(s), "\(s)")
            #expect(s != DeviceSyncWording.fallback && s != K.wrongRecoveryKey)
        }
    }

    /// I4: the recovery row says the key is on but not saved to iCloud until the current epoch's seals are confirmed,
    /// and a restore whose seals and epoch record don't match yet says so, never "That key doesn't match".
    @Test func theRecoveryKeySaysWhenItIsntSavedYet() {
        typealias K = DeviceSyncWording.Keys
        #expect(K.recoveryState(on: false, saved: false) == "Off")
        #expect(K.recoveryState(on: false, saved: true) == "Off")
        #expect(K.recoveryState(on: true, saved: true) == "On")
        #expect(K.recoveryState(on: true, saved: false) == "On \u{00B7} not saved to iCloud yet")
        let partly = K.restorePartlySaved(device: "iPhone")
        #expect(partly == "The copy in iCloud was only partly saved. If your old iPhone works, open Finances on it, then try again.")
        #expect(partly != K.wrongRecoveryKey && partly != DeviceSyncWording.fallback)
        for s in sentences(partly) { #expect(isPlainSentence(s), "\(s)") }
    }

    /// Minor 7: Off on the main says what happens, and only what's true: the other device stops getting changes once
    /// it has been added, and a recovery key on stops working, its iCloud copy deleted. Nothing to say: no question.
    @Test func offOnTheMainSaysWhatHappens() {
        typealias K = DeviceSyncWording.Keys
        #expect(K.turnOffMainNote(otherAdded: false, recoveryOn: false, this: "iPhone", other: "Mac") == nil)
        #expect(K.turnOffMainNote(otherAdded: true, recoveryOn: false, this: "iPhone", other: "Mac")
            == "Your Mac stops getting changes from this iPhone.")
        #expect(K.turnOffMainNote(otherAdded: false, recoveryOn: true, this: "iPhone", other: "Mac")
            == "Your recovery key stops working, and its copy in iCloud is deleted.")
        let both = K.turnOffMainNote(otherAdded: true, recoveryOn: true, this: "iPhone", other: "Mac")
        #expect(both == "Your Mac stops getting changes from this iPhone. Your recovery key stops working, and its copy in iCloud is deleted.")
        for s in sentences(both ?? "") { #expect(isPlainSentence(s), "\(s)") }
    }

    /// Minor 17: the code that couldn't be drawn says so, and the Mac's code sheet says to keep Finances open.
    @Test func theJoinCodeLinesAreSpecific() {
        typealias K = DeviceSyncWording.Keys
        #expect(K.codeNotShown == "Couldn't show the code. Close this and try again.")
        #expect(K.keepOpenWhileJoining
            == "Keep this Mac's Finances open while your iPhone connects. Show this code only to your own iPhone.")
        for s in [K.codeNotShown, K.keepOpenWhileJoining] {
            #expect(isPlainSentence(s), "\(s)")
            #expect(s != DeviceSyncWording.fallback)
        }
    }

    /// A join code with a newer prefix is a newer version, never "not a pairing code".
    /// While a folder can't be read here, the line names it (the place lists first); a locked one says nothing.
    @Test func unreadableFoldersAreNamedPlaceListsFirst() {
        let lists = DeviceSyncExtrasCodec.placeListPrefix, formats = DeviceSyncExtrasCodec.importFormatPrefix
        #expect(DeviceSyncWording.unreadable([], device: "iPhone") == nil)
        #expect(DeviceSyncWording.unreadable([formats], device: "Mac")
                    == "Your saved statement layouts couldn't be read on this Mac, so they aren't syncing.")
        #expect(DeviceSyncWording.unreadable([lists, formats], device: "iPhone")
                    == "Your place lists couldn't be read on this iPhone, so they aren't syncing.")
        let read = SyncExtras(unknownFolders: [lists], lockedFolders: [formats])
        #expect(read.unreadableFolders == [lists])
    }

    @Test func newerJoinCodeIsUnsupportedVersion() {
        #expect(throws: DeviceSyncError.unsupportedVersion(3)) { try JoinCode.parse("FINSYNC3:AAAA") }
        #expect(throws: DeviceSyncError.unsupportedVersion(12)) { try JoinCode.parse("FINSYNC12:whatever") }
        #expect(throws: DeviceSyncError.unsupportedVersion(1)) { try JoinCode.parse("FINSYNC1:AAAA") }
        #expect(throws: DeviceSyncError.malformed) { try JoinCode.parse("FINSYNC0:AAAA") }
        #expect(throws: DeviceSyncError.malformed) { try JoinCode.parse("FINSYNC03:AAAA") }
        #expect(throws: DeviceSyncError.malformed) { try JoinCode.parse("FINSYNCX:AAAA") }
        #expect(throws: DeviceSyncError.malformed) { try JoinCode.parse("FINSYNC3") }
    }

    /// Settings › Sync's lines under the mode choices, in every case, as both screens showed them: the demo says only
    /// that sync pauses; on, the status line and the devices; off, what stopped it; the iCloud cleanup line and Undo
    /// first sync whenever they're there, but never in the demo. The Mac leaves the section out with nothing to show.
    @Test(arguments: [false, true], [false, true])
    func settingsRowsShowWhatBothScreensShowed(isDemo: Bool, isOn: Bool) {
        let problems: [String?] = [nil, "Couldn't turn on sync."]
        let cleanups: [String?] = [nil, DeviceSyncWording.oldDataLeftInICloud]
        for problem in problems { for cleanup in cleanups { for canUndo in [false, true] {
            let rows = DeviceSyncSettingsRows(isDemo: isDemo, isOn: isOn, problem: problem, cleanupLine: cleanup,
                                              canUndoFirstSync: canUndo)
            let status: DeviceSyncSettingsRows.Status? =
                if isDemo { .demo } else if isOn { .on } else if let problem { .problem(problem) } else { nil }
            #expect(rows.status == status)
            #expect(rows.cleanupLine == (isDemo ? nil : cleanup))
            #expect(rows.showsDevices == (isOn && !isDemo))
            #expect(rows.offersUndo == (canUndo && !isDemo))
            #expect(rows.isEmpty == !(isDemo || isOn || canUndo || cleanup != nil || problem != nil))
        } } }
    }
}
