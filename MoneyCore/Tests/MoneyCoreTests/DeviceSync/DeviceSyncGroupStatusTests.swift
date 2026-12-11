import Foundation
import Testing
@testable import MoneyCore

/// What state sync is in and what it may do (design §9, §11): pure rules the screens read.
@Suite struct DeviceSyncGroupStatusTests {
    let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    struct Failure: Error {}

    /// An iPhone main alone, then with a Mac: `alone` and `joined` are the same group before and after.
    func groups() throws -> (phone: DeviceSyncKeysTests.Device, mac: DeviceSyncKeysTests.Device,
                             alone: SyncKeyring, joined: SyncKeyring, member: SyncKeyring) {
        let phone = try DeviceSyncKeysTests.device("Jordan's iPhone", .phone)
        let mac = try DeviceSyncKeysTests.device("Jordan's MacBook Pro", .mac)
        let signer = try MainSigner.make()
        let (g1, _) = try SyncGroup.create(me: phone.member, signer: signer, now: t0)
        let (g2, _) = try g1.adding(mac.member, signer: signer, now: t0 + 60)
        return (phone, mac,
                SyncKeyring(identity: phone.identity, signer: signer, group: g1),
                SyncKeyring(identity: phone.identity, signer: signer, group: g2),
                SyncKeyring(identity: mac.identity, group: g2))
    }

    func status(_ mode: DeviceSyncMode = .nearby, _ keyring: Result<SyncKeyring?, Error>, legacy: Bool = false,
                notice: GroupNotice? = nil, mayLead: Bool = false) -> SyncGroupStatus {
        SyncGroupRules.status(mode: mode, keyring: keyring, legacy: legacy, notice: notice, mayLead: mayLead)
    }

    @Test func unreadableKeyringIsUnavailable() {
        for mode in [DeviceSyncMode.iCloud, .nearby] {
            for lead in [true, false] {
                for legacy in [true, false] {
                    #expect(status(mode, .failure(Failure()), legacy: legacy, mayLead: lead) == .unavailable)
                    #expect(status(mode, .failure(DeviceSyncError.filesUnavailable), legacy: legacy, mayLead: lead)
                        == .unavailable)
                }
            }
        }
        #expect(status(.off, .failure(Failure())) == .off)
    }

    @Test func legacyDeviceNeedsNewScan() throws {
        let g = try groups()
        // A Mac with a legacy pairing and no keyring.
        #expect(status(.nearby, .success(nil), legacy: true, mayLead: false) == .needsNewScan)
        // An iPhone with legacy state and a group of one.
        #expect(status(.nearby, .success(g.alone), legacy: true, mayLead: true) == .needsNewScan)
        // A fresh Mac: nothing to upgrade, so it waits to join.
        #expect(status(.nearby, .success(nil), legacy: false, mayLead: false) == .waitingToJoin)
        // A legacy iPhone with no group yet (it can lead) also needs the scan.
        #expect(status(.iCloud, .success(nil), legacy: true, mayLead: true) == .needsNewScan)
        // Once there are two members it's joined, whatever is left of the old pairing.
        #expect(status(.nearby, .success(g.joined), legacy: true, mayLead: true) == .joined)
        #expect(status(.nearby, .success(g.member), legacy: true, mayLead: false) == .joined)
    }

    @Test func aFreshDeviceThatMayLeadIsAlone() throws {
        let g = try groups()
        #expect(status(.iCloud, .success(nil), mayLead: true) == .alone)
        #expect(status(.nearby, .success(g.alone), mayLead: true) == .alone)
        #expect(status(.nearby, .success(g.joined), mayLead: true) == .joined)
        #expect(status(.nearby, .success(g.member), mayLead: false) == .joined)
    }

    @Test func noticePersists() throws {
        let g = try groups()
        for keyring in [Result<SyncKeyring?, Error>.success(nil), .success(g.alone), .success(g.joined)] {
            #expect(status(.nearby, keyring, notice: .closed, mayLead: true) == .closed)
            #expect(status(.iCloud, keyring, notice: .removed, mayLead: false) == .removed)
            #expect(status(.off, keyring, notice: .closed) == .off)
        }
        // A notice never hides an unreadable keyring.
        #expect(status(.nearby, .failure(Failure()), notice: .closed) == .unavailable)
    }

    @Test func offIsOffWhateverElse() throws {
        let g = try groups()
        #expect(status(.off, .success(g.joined), legacy: true, notice: .removed, mayLead: true) == .off)
    }

    @Test func uploadRules() {
        typealias R = SyncGroupRules
        #expect(R.mayUpload(.alone, mode: .iCloud))
        #expect(!R.mayUpload(.alone, mode: .nearby))
        #expect(R.mayUpload(.joined, mode: .iCloud) && R.mayUpload(.joined, mode: .nearby))
        for mode in DeviceSyncMode.allCases {
            #expect(!R.mayUpload(.needsNewScan, mode: mode))
            for s in [SyncGroupStatus.off, .unavailable, .waitingToJoin, .removed, .closed] {
                #expect(!R.mayUpload(s, mode: mode))
            }
        }
        #expect(R.mayExchange(.joined))
        for s in [SyncGroupStatus.off, .unavailable, .needsNewScan, .waitingToJoin, .alone, .removed, .closed] {
            #expect(!R.mayExchange(s))
        }
    }

    @Test func mayLeadIsARoleNotAPlatform() throws {
        let g = try groups()
        // A Mac that can hold bank links and has no group may lead.
        #expect(SyncGroupRules.mayLead(canHoldBankLinks: true, keyring: nil))
        #expect(!SyncGroupRules.mayLead(canHoldBankLinks: false, keyring: nil))
        // An iPhone that's a member of a Mac-led group may not, even though it can hold bank links.
        let mac = try DeviceSyncKeysTests.device("Mac", .mac)
        let phone = try DeviceSyncKeysTests.device("iPhone", .phone)
        let signer = try MainSigner.make()
        let (m1, _) = try SyncGroup.create(me: mac.member, signer: signer, now: t0)
        let (m2, _) = try m1.adding(phone.member, signer: signer, now: t0 + 60)
        let macLed = SyncKeyring(identity: mac.identity, signer: signer, group: m1)
        let phoneMember = SyncKeyring(identity: phone.identity, group: m2)
        #expect(!SyncGroupRules.mayLead(canHoldBankLinks: true, keyring: phoneMember))
        #expect(SyncGroupRules.mayLead(canHoldBankLinks: false, keyring: macLed))
        // And the usual way round.
        #expect(SyncGroupRules.mayLead(canHoldBankLinks: true, keyring: g.alone))
        #expect(!SyncGroupRules.mayLead(canHoldBankLinks: false, keyring: g.member))
        // A keyring with no group is a device with no group.
        let bare = SyncKeyring(identity: phone.identity)
        #expect(SyncGroupRules.mayLead(canHoldBankLinks: true, keyring: bare))
    }

    @Test func afterJoinKeepsSameEngineID() throws {
        let g = try groups()
        var state = DeviceSyncState(deviceID: "phone-1", role: .phone)
        state.peerDeviceID = g.mac.member.engineID
        state.firstSyncAt = t0
        // The scanner (it didn't show the code): the same device carries on, another starts over.
        #expect(SyncGroupRules.afterJoin(state: state, other: g.mac.member, showed: false) == .keep)
        let other = try DeviceSyncKeysTests.device("Another Mac", .mac)
        #expect(SyncGroupRules.afterJoin(state: state, other: other.member, showed: false) == .startOver)
        // Never synced: nothing to start over.
        let fresh = DeviceSyncState(deviceID: "phone-2", role: .phone)
        #expect(SyncGroupRules.afterJoin(state: fresh, other: other.member, showed: false) == .keep)
        // The shower: the same device is kept, another lets the old one go.
        var macState = DeviceSyncState(deviceID: "mac-1", role: .mac)
        macState.peerDeviceID = g.phone.member.engineID
        #expect(SyncGroupRules.afterJoin(state: macState, other: g.phone.member, showed: true) == .keep)
        #expect(SyncGroupRules.afterJoin(state: macState, other: other.member, showed: true) == .letPeerGo)
        #expect(SyncGroupRules.afterJoin(state: DeviceSyncState(deviceID: "mac-2", role: .mac), other: other.member,
                                         showed: true) == .keep)
    }

    @Test func mainRefusesWithoutAskingOnlyWhatItCantAdd() throws {
        let g = try groups()
        let alone = try #require(g.alone.group), two = try #require(g.joined.group)
        func refusal(_ m: SyncMember, _ group: SyncGroup) -> SyncGroupRules.AddRefusal? {
            SyncGroupRules.addRefusal(m, to: group)
        }
        func copy(_ m: SyncMember, engineID: String? = nil, role: DeviceRole? = nil, key: Data? = nil) -> SyncMember {
            SyncMember(deviceID: m.deviceID, engineID: engineID ?? m.engineID, name: "Renamed", role: role ?? m.role,
                       publicKey: key ?? m.publicKey, joinedAt: t0 + 600)
        }
        // A new device with room for it, and the same device scanning again (even with no room, and renamed): asked.
        #expect(refusal(g.mac.member, alone) == nil)
        #expect(refusal(g.mac.member, two) == nil && refusal(copy(g.mac.member), two) == nil)

        // Another device when the group is full: the one that stopped syncing is removed first.
        let another = try DeviceSyncKeysTests.device("Another Mac", .mac)
        #expect(refusal(another.member, two) == .full)

        // A member's device ID with another key: refused, full or not, before anything else.
        let key = try DeviceIdentity.make().publicKey
        #expect(refusal(copy(g.mac.member, key: key), two) == .forged)
        #expect(refusal(copy(g.mac.member, engineID: "other", key: key), two) == .forged)
        #expect(refusal(copy(g.phone.member, key: key), alone) == .forged)

        // The same device under another entry: its own entry with another engine ID or role, or another member's
        // engine ID (after a restore). That entry is removed first, so it wins over a full group.
        #expect(refusal(copy(g.mac.member, engineID: "another engine"), two) == .clash)
        #expect(refusal(copy(g.mac.member, role: .phone), two) == .clash)
        let restored = SyncMember(deviceID: another.id, engineID: g.mac.member.engineID, name: "Mac", role: .mac,
                                  publicKey: another.identity.publicKey, joinedAt: t0)
        #expect(refusal(restored, two) == .clash)
        let sharesMain = SyncMember(deviceID: another.id, engineID: g.phone.member.engineID, name: "Mac", role: .mac,
                                    publicKey: another.identity.publicKey, joinedAt: t0)
        #expect(refusal(sharesMain, alone) == .clash)
    }

    // MARK: Upgrade

    @Test func legacyIsAPairingOrAPeerWithoutAGroup() throws {
        typealias U = DeviceSyncUpgrade
        #expect(U.isLegacy(state: nil, hasLegacyPairing: true, hasGroup: false))
        #expect(U.isLegacy(state: nil, hasLegacyPairing: true, hasGroup: true))
        #expect(!U.isLegacy(state: nil, hasLegacyPairing: false, hasGroup: false))
        let fresh = DeviceSyncState(deviceID: "d", role: .mac)
        #expect(!U.isLegacy(state: fresh, hasLegacyPairing: false, hasGroup: false))
        var bound = fresh
        bound.peerDeviceID = "x"
        var letGo = fresh
        letGo.lastPeerDeviceID = "x"
        for s in [bound, letGo] {
            // A peer and no group: the old way.
            #expect(U.isLegacy(state: s, hasLegacyPairing: false, hasGroup: false))
            // A peer and a group: only a pairing still held makes it legacy.
            #expect(!U.isLegacy(state: s, hasLegacyPairing: false, hasGroup: true))
            #expect(U.isLegacy(state: s, hasLegacyPairing: true, hasGroup: true))
        }
    }

    /// The main device removes its only other member: a group of one, peer history left, no old pairing. It's alone,
    /// and iCloud keeps uploading.
    @Test func mainAloneAfterRemovalStillUploads() throws {
        let g = try groups()
        var state = DeviceSyncState(deviceID: "phone-1", role: .phone)
        state.peerDeviceID = g.mac.member.engineID
        let legacy = DeviceSyncUpgrade.isLegacy(state: state, hasLegacyPairing: false, hasGroup: g.alone.group != nil)
        #expect(!legacy)
        let s = status(.iCloud, .success(g.alone), legacy: legacy, mayLead: true)
        #expect(s == .alone)
        #expect(SyncGroupRules.mayUpload(s, mode: .iCloud))
        // With the old pairing still held, the same device needs the scan.
        #expect(DeviceSyncUpgrade.isLegacy(state: state, hasLegacyPairing: true, hasGroup: true))
    }

    // MARK: iCloud's epoch record (Task 16, carries 7, 8 and 20)

    /// Carry 7 and 8: a record this device put there or saw that's gone means the group was deleted; never there means
    /// the main publishes it and a member waits. Another group's memory counts as never seen.
    @Test func epochPresenceRemembersOnlyThisGroup() {
        #expect(SyncGroupRules.epochPresence(.there, seenIn: nil, groupHex: "aa") == .present)
        #expect(SyncGroupRules.epochPresence(.there, seenIn: "bb", groupHex: "aa") == .present)
        #expect(SyncGroupRules.epochPresence(.absent, seenIn: "aa", groupHex: "aa") == .deleted)
        #expect(SyncGroupRules.epochPresence(.absent, seenIn: "bb", groupHex: "aa") == .neverSeen)
        #expect(SyncGroupRules.epochPresence(.absent, seenIn: nil, groupHex: "aa") == .neverSeen)
    }

    /// Task 16, fix round 1 (I1): what the transport doesn't know yet (books not loaded, a sign-out, the refetch after a
    /// reset) is never "deleted": no rule closes the group on it, the main doesn't republish into it, and a device that
    /// put the record there or saw it looks it up before writing.
    @Test func anUnknownRecordNeverClosesTheGroup() {
        for seen in [nil, "aa", "bb"] as [String?] {
            #expect(SyncGroupRules.epochPresence(.unknown, seenIn: seen, groupHex: "aa") == .unknown)
            let before = SyncGroupRules.beforeWriting(heard: nil, record: .unknown, seenIn: seen, groupHex: "aa")
            #expect(before != .closed)
            #expect(before == (seen == "aa" ? .lookUp : .write))
            for held in [nil, 1, 3, 9] as [UInt32?] {
                for own in [false, true] {
                    #expect(!SyncGroupRules.mainRepublishes(.unknown, heldEpoch: held, groupEpoch: 3, publishedThisRun: own))
                }
            }
        }
    }

    /// Carry 7: the main republishes an older or never-seen record, never a deleted one, and not its own save confirmed
    /// this run (CKSyncEngine doesn't fetch it back).
    @Test func theMainRepublishesOlderOrNeverSeenButNeverADeletedRecord() {
        func republishes(_ p: SyncGroupRules.EpochPresence, held: UInt32?, own: Bool = false) -> Bool {
            SyncGroupRules.mainRepublishes(p, heldEpoch: held, groupEpoch: 3, publishedThisRun: own)
        }
        #expect(republishes(.present, held: 2))
        #expect(!republishes(.present, held: 3))
        #expect(!republishes(.present, held: 4))
        #expect(republishes(.present, held: nil))
        #expect(!republishes(.present, held: 2, own: true))
        #expect(!republishes(.present, held: nil, own: true))
        #expect(republishes(.neverSeen, held: nil))
        #expect(!republishes(.deleted, held: nil))
        #expect(!republishes(.deleted, held: 2))
    }

    /// Task 16's pre-review fix: before writing into its group, a device looks up an epoch record it knows of but hasn't
    /// heard of since the last fetch began or its last upload; one known gone closes the group; one never there nor
    /// seen is written to (the main publishes it, a member waits).
    @Test func beforeWritingALostRecordIsLookedUp() {
        func check(heard: Bool?, _ record: EpochRecordPresence, seen: String?) -> SyncGroupRules.BeforeWriting {
            SyncGroupRules.beforeWriting(heard: heard, record: record, seenIn: seen, groupHex: "aa")
        }
        // Heard there since the last fetch began or upload: written to.
        #expect(check(heard: true, .there, seen: "aa") == .write)
        #expect(check(heard: true, .unknown, seen: "aa") == .write)
        // Not heard: a record known there is looked up; one confirmed gone though seen closes; never there is written.
        #expect(check(heard: nil, .there, seen: "aa") == .lookUp)
        #expect(check(heard: nil, .there, seen: nil) == .lookUp)
        #expect(check(heard: nil, .absent, seen: "aa") == .closed)
        #expect(check(heard: nil, .absent, seen: nil) == .write)
        #expect(check(heard: nil, .absent, seen: "bb") == .write)
        // Heard deleted (a tombstone, a look-up's "not found"): closed if this device put it there or saw it.
        #expect(check(heard: false, .absent, seen: "aa") == .closed)
        #expect(check(heard: false, .unknown, seen: "aa") == .closed)
        #expect(check(heard: false, .absent, seen: nil) == .write)
    }

    /// Carry 20: a keyring whose last record is its group's close (Off couldn't delete it) is never resumed; the
    /// group's own members record, or a close of another group, isn't one.
    @Test func aKeyringEndingInItsOwnCloseIsOver() throws {
        let phone = try DeviceSyncKeysTests.device("Jordan's iPhone", .phone)
        let signer = try MainSigner.make()
        let (g, created) = try SyncGroup.create(me: phone.member, signer: signer, now: t0)
        var k = SyncKeyring(identity: phone.identity, signer: signer, group: g, lastRecord: created.encoded())
        #expect(!SyncGroupRules.endsInItsClose(k))
        k.lastRecord = try g.closing(signer: signer, now: t0 + 60).encoded()
        #expect(SyncGroupRules.endsInItsClose(k))
        let (other, _) = try SyncGroup.create(me: phone.member, signer: signer, now: t0)
        k.lastRecord = try other.closing(signer: signer, now: t0 + 60).encoded()
        #expect(!SyncGroupRules.endsInItsClose(k))
        k.lastRecord = Data("not a record".utf8)
        #expect(!SyncGroupRules.endsInItsClose(k))
        #expect(!SyncGroupRules.endsInItsClose(SyncKeyring(identity: phone.identity)))
    }

    // MARK: The state file

    @Test func groupNoticeRoundTripsAndOldFilesLoad() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("devicesync-notice-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent(DeviceSyncFiles.stateName)

        var state = DeviceSyncState(deviceID: "phone-1", role: .phone)
        #expect(state.groupNotice == nil)
        try state.save(to: url)
        #expect(DeviceSyncState.load(from: url)?.groupNotice == nil)
        state.groupNotice = .removed
        try state.save(to: url)
        #expect(DeviceSyncState.load(from: url)?.groupNotice == .removed)

        // An unknown value reads as no notice; the rest of the state still loads.
        var json = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        let key = try #require(json.keys.first { $0.lowercased().contains("groupnotice") })
        json[key] = "somethingNewer"
        try JSONSerialization.data(withJSONObject: json).write(to: url)
        let loaded = try #require(DeviceSyncState.load(from: url))
        #expect(loaded.groupNotice == nil && loaded.deviceID == "phone-1")

        // A file from before the notice existed has no such key.
        json[key] = nil
        try JSONSerialization.data(withJSONObject: json).write(to: url)
        #expect(DeviceSyncState.load(from: url)?.groupNotice == nil)
    }
}
