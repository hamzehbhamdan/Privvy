import Foundation
import Testing
@testable import MoneyCore

@Suite struct DeviceSyncPolicyTests {
    let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    func bundle(_ deviceID: String, _ role: DeviceRole, at seconds: TimeInterval) -> DeviceSyncBundle {
        DeviceSyncBundle(deviceID: deviceID, role: role, createdAt: t0.addingTimeInterval(seconds), owned: [:],
                         bank: BankData(), edits: [], removals: [])
    }

    // MARK: When sync may run

    @Test func demoDataNeverSyncs() {
        // Whatever the mode, a demo neither sends nor merges anything.
        for mode in DeviceSyncMode.allCases {
            #expect(!DeviceSyncPolicy.mayExchange(isDemo: true, mode: mode))
        }
        #expect(!DeviceSyncPolicy.mayExchange(isDemo: false, mode: .off))
        #expect(DeviceSyncPolicy.mayExchange(isDemo: false, mode: .iCloud))
        #expect(DeviceSyncPolicy.mayExchange(isDemo: false, mode: .nearby))

        // With sync on, the Mac's banks come from the iPhone: it never refreshes from Plaid itself.
        #expect(!DeviceSyncPolicy.macMayUsePlaid(mode: .iCloud))
        #expect(!DeviceSyncPolicy.macMayUsePlaid(mode: .nearby))
        #expect(DeviceSyncPolicy.macMayUsePlaid(mode: .off))
    }

    // MARK: Whose bundle is merged

    @Test func iCloudMergesOnlyTheBoundPeer() {
        var mac = DeviceSyncState(deviceID: "mac-1", role: .mac)
        let oldPhone = bundle("phone-old", .phone, at: 0)
        let newPhone = bundle("phone-new", .phone, at: 100)
        let ownCopy = bundle("mac-1", .mac, at: 200)
        let otherMac = bundle("mac-2", .mac, at: 300)

        // Not bound yet: the newest bundle from a device of the other kind. Never this device's own, never another Mac.
        let first = DeviceSyncPolicy.pickBundle([oldPhone, ownCopy, otherMac, newPhone], state: mac, newestWhenUnbound: true)
        #expect(first?.deviceID == "phone-new")
        // Nearby binds the first phone that got through, not the newest.
        let firstIn = DeviceSyncPolicy.pickBundle([oldPhone, newPhone], state: mac, newestWhenUnbound: false)
        #expect(firstIn?.deviceID == "phone-old")

        // Bound: only that device, its newest copy. Everything else is ignored, however new.
        mac.peerDeviceID = "phone-old"
        let older = bundle("phone-old", .phone, at: -50)
        let picked = DeviceSyncPolicy.pickBundle([older, newPhone, oldPhone], state: mac, newestWhenUnbound: true)
        #expect(picked?.deviceID == "phone-old" && picked?.createdAt == oldPhone.createdAt)
        #expect(DeviceSyncPolicy.pickBundle([newPhone, otherMac], state: mac, newestWhenUnbound: true) == nil)

        // A phone takes only a Mac's bundle.
        let phone = DeviceSyncState(deviceID: "phone-new", role: .phone)
        #expect(DeviceSyncPolicy.pickBundle([oldPhone, otherMac], state: phone, newestWhenUnbound: true)?.deviceID == "mac-2")
        #expect(DeviceSyncPolicy.pickBundle([oldPhone], state: phone, newestWhenUnbound: true) == nil)
    }

    @Test func nearbyAcceptsOnlyTheBoundPhone() {
        var gate = NearbyPeerGate()
        func admit(_ id: String, bound: String? = nil, at seconds: TimeInterval) -> Bool {
            gate.admit(id, boundPeer: bound, now: t0.addingTimeInterval(seconds))
        }
        // Before binding, one phone at a time: a second device holding the key can't get in while the first's
        // exchange is under way.
        let first = admit("phone-a", at: 0)
        let second = admit("phone-b", at: 10)
        let firstAgain = admit("phone-a", at: 20)
        #expect(first && !second && firstAgain)
        // If that exchange never finished, another phone may try once the hold has run out.
        let afterHold = admit("phone-b", at: 20 + NearbyPeerGate.holdFor + 1)
        #expect(afterHold)

        // Once bound, only that phone, ever.
        let bound = admit("phone-a", bound: "phone-a", at: 0)
        let stranger = admit("phone-b", bound: "phone-a", at: 10_000)
        #expect(bound && !stranger)

        // A new pairing (a new QR code) clears the hold.
        gate.reset()
        let afterReset = admit("phone-c", at: 30)
        #expect(afterReset)
    }

    // MARK: Retries

    @Test func retriesBackOffAndStop() {
        // Never a hot loop: each failed try waits longer, and after a few the phone waits for the app to open again.
        let waits = (1...6).map { DeviceSyncBackoff.delay(afterFailures: $0) }
        #expect(waits == [30, 120, 600, 600, 600, nil])
        #expect(DeviceSyncBackoff.delay(afterFailures: 0) == nil)
    }

    // MARK: When there's something to send

    @Test func sendsOnlyWhatTheOtherDeviceLacks() {
        let category = EditRecord(key: "category/food", value: Data("{}".utf8),
                                  stamp: SyncStamp(editedAt: t0, deviceID: "phone-1", valueHash: "aa"))
        var mine = DeviceSyncBundle(deviceID: "phone-1", role: .phone, createdAt: t0,
                                    owned: ["plaid-a": SyncStamp.baselineDate],
                                    bank: BankData(items: [Item(id: "plaid-a", institutionName: "Test Bank")]),
                                    edits: [category], removals: [])
        var view = DeviceSyncPeerView()
        #expect(view.needsSend(mine))
        view.sent(mine)

        // A newer bundle with nothing new in it isn't worth sending.
        mine.createdAt = t0.addingTimeInterval(60)
        #expect(!view.needsSend(mine))

        // Nor is a stamp this device took from the other one: it already has it.
        let rule = EditRecord(key: "rule/00000000-0000-4000-8000-000000000001", value: Data("{}".utf8),
                              stamp: SyncStamp(editedAt: t0.addingTimeInterval(5), deviceID: "mac-1", valueHash: "bb"))
        view.received(DeviceSyncBundle(deviceID: "mac-1", role: .mac, createdAt: t0, owned: [:], bank: BankData(),
                                       edits: [rule], removals: []))
        mine.edits.append(rule)
        #expect(!view.needsSend(mine))

        // A local edit, a bank change or a removal is.
        var edited = mine
        edited.edits[0].stamp = SyncStamp(editedAt: t0.addingTimeInterval(120), deviceID: "phone-1", valueHash: "cc")
        #expect(view.needsSend(edited))
        var refreshed = mine
        refreshed.bank.items[0].status = .loginRequired
        #expect(view.needsSend(refreshed))
        var removed = mine
        removed.removals = [ItemRemoval(itemID: "plaid-b", removedAt: t0, deviceID: "phone-1")]
        #expect(view.needsSend(removed))

        // Forgotten (a relaunch, a new pairing): everything goes again.
        view = DeviceSyncPeerView()
        #expect(view.needsSend(mine))
    }

    /// The Mac's listener keeps trying after a failed start, backing off to every 10 minutes; it never gives up.
    @Test func listenerRetriesBackOffAndNeverStop() {
        #expect(DeviceSyncBackoff.listenerDelay(afterFailures: 1) == 5)
        #expect(DeviceSyncBackoff.listenerDelay(afterFailures: 2) == 30)
        #expect(DeviceSyncBackoff.listenerDelay(afterFailures: 3) == 120)
        #expect(DeviceSyncBackoff.listenerDelay(afterFailures: 4) == 600)
        #expect(DeviceSyncBackoff.listenerDelay(afterFailures: 50) == 600)
        #expect(DeviceSyncBackoff.listenerDelay(afterFailures: 0) == 5)
    }

    /// Once bound, a bundle from another device of the other kind is flagged (the app says so and merges nothing);
    /// the bound device's, this device's own, one of the same kind, and anything before binding are not.
    @Test func bundleFromAnotherDeviceIsFlaggedOnlyOnceBound() {
        func bundle(_ id: String, _ role: DeviceRole) -> DeviceSyncBundle {
            DeviceSyncBundle(deviceID: id, role: role, createdAt: Date(timeIntervalSince1970: 1_800_000_000), owned: [:],
                             bank: BankData(), edits: [], removals: [])
        }
        var mac = DeviceSyncState(deviceID: "mac-1", role: .mac)
        #expect(!DeviceSyncPolicy.isFromAnotherDevice(bundle("phone-2", .phone), state: mac))
        mac.peerDeviceID = "phone-1"
        #expect(DeviceSyncPolicy.isFromAnotherDevice(bundle("phone-2", .phone), state: mac))
        #expect(!DeviceSyncPolicy.isFromAnotherDevice(bundle("phone-1", .phone), state: mac))
        #expect(!DeviceSyncPolicy.isFromAnotherDevice(bundle("mac-2", .mac), state: mac))
        #expect(!DeviceSyncPolicy.isFromAnotherDevice(bundle("mac-1", .mac), state: mac))
        #expect(DeviceSyncPolicy.pickBundle([bundle("phone-2", .phone)], state: mac, newestWhenUnbound: true) == nil)
    }

    // MARK: Pairing with another device (never a silent rebind)

    func synced(_ id: String, _ role: DeviceRole, with peer: String?, at seconds: TimeInterval = 0) -> DeviceSyncState {
        var s = DeviceSyncState(deviceID: id, role: role)
        s.firstSyncAt = t0.addingTimeInterval(seconds)
        s.peerDeviceID = peer
        return s
    }

    @Test func bindingADifferentPeerStartsAFreshFirstSync() {
        // Never synced: the first peer is a first sync anyway, nothing to start over, nothing to warn about.
        let fresh = DeviceSyncState(deviceID: "mac-1", role: .mac)
        #expect(!DeviceSyncPolicy.bindsAfresh(fresh, peer: "phone-1"))
        #expect(!DeviceSyncPolicy.hasPeerHistory(fresh))
        #expect(!DeviceSyncPolicy.startsOverBeforePairing(DeviceSyncState(deviceID: "phone-1", role: .phone), with: "mac-1"))

        // Bound (by iCloud or Nearby): the same device carries on; any other starts over.
        let mac = synced("mac-1", .mac, with: "phone-1")
        #expect(!DeviceSyncPolicy.bindsAfresh(mac, peer: "phone-1"))
        #expect(DeviceSyncPolicy.bindsAfresh(mac, peer: "phone-2"))
        let phone = synced("phone-1", .phone, with: "mac-1")
        #expect(!DeviceSyncPolicy.bindsAfresh(phone, peer: "mac-1"))
        #expect(DeviceSyncPolicy.bindsAfresh(phone, peer: "mac-2"))

        // A new code on the Mac lets the iPhone go but remembers it: the same iPhone carries on, another starts over.
        var letGo = mac
        letGo.letPeerGo()
        #expect(letGo.peerDeviceID == nil)
        #expect(letGo.lastPeerDeviceID == "phone-1")
        #expect(letGo.firstSyncAt == mac.firstSyncAt)
        #expect(!DeviceSyncPolicy.bindsAfresh(letGo, peer: "phone-1"))
        #expect(DeviceSyncPolicy.bindsAfresh(letGo, peer: "phone-2"))
        #expect(DeviceSyncPolicy.hasPeerHistory(letGo))
        // A second new code before anyone scanned still remembers the same iPhone.
        var again = letGo
        again.letPeerGo()
        #expect(again.lastPeerDeviceID == "phone-1")
        #expect(!DeviceSyncPolicy.bindsAfresh(again, peer: "phone-1"))

        // An older state that synced but doesn't name its peer: any iPhone starts over, and the Mac warns first.
        let unnamed = synced("mac-1", .mac, with: nil)
        #expect(DeviceSyncPolicy.bindsAfresh(unnamed, peer: "phone-1"))
        #expect(DeviceSyncPolicy.hasPeerHistory(unnamed))

        // The iPhone knows the Mac from its code: the same Mac carries on, another starts over.
        #expect(!DeviceSyncPolicy.startsOverBeforePairing(phone, with: "mac-1"))
        #expect(DeviceSyncPolicy.startsOverBeforePairing(phone, with: "mac-2"))
        #expect(DeviceSyncPolicy.startsOverBeforePairing(synced("phone-1", .phone, with: nil), with: "mac-1"))
    }

    // MARK: The other device starting over

    @Test func aNewSessionFromTheSamePeerMeansItStartedOver() {
        func bundle(from id: String, session: String?) -> DeviceSyncBundle {
            DeviceSyncBundle(deviceID: id, role: .phone, createdAt: t0, owned: [:], bank: BankData(), edits: [],
                             removals: [], sessionID: session)
        }
        var mac = synced("mac-1", .mac, with: "phone-1")
        mac.peerSessionID = "session-a"

        // The session last merged, or none (an older bundle): carries on.
        #expect(!DeviceSyncPolicy.peerStartedOver(mac, bundle: bundle(from: "phone-1", session: "session-a")))
        #expect(!DeviceSyncPolicy.peerStartedOver(mac, bundle: bundle(from: "phone-1", session: nil)))
        // Another session from the same iPhone (it turned sync off and on, unpaired or undid the first sync).
        #expect(DeviceSyncPolicy.peerStartedOver(mac, bundle: bundle(from: "phone-1", session: "session-b")))
        // The same after a new code let it go, which keeps the sessions as they are.
        var letGo = mac
        letGo.letPeerGo()
        #expect(letGo.peerSessionID == "session-a")
        #expect(letGo.sessionID == mac.sessionID)
        #expect(DeviceSyncPolicy.peerStartedOver(letGo, bundle: bundle(from: "phone-1", session: "session-b")))
        #expect(!DeviceSyncPolicy.peerStartedOver(letGo, bundle: bundle(from: "phone-1", session: "session-a")))
        // Another device is a rebind (`bindsAfresh`), not this.
        #expect(!DeviceSyncPolicy.peerStartedOver(mac, bundle: bundle(from: "phone-2", session: "session-b")))
        // No session merged yet (never synced, an older state, or this device just started over itself).
        var none = mac
        none.peerSessionID = nil
        #expect(!DeviceSyncPolicy.peerStartedOver(none, bundle: bundle(from: "phone-1", session: "session-b")))

        // Every fresh state has a session of its own, random and not the device's ID, and none merged yet.
        let a = DeviceSyncState(deviceID: "mac-1", role: .mac), b = DeviceSyncState(deviceID: "mac-1", role: .mac)
        #expect(a.sessionID != nil)
        #expect(a.sessionID != b.sessionID)
        #expect(a.sessionID != "mac-1")
        #expect(a.peerSessionID == nil)
    }

    // MARK: What a start-over keeps

    /// Turning sync off, unpairing, an undo, binding another device or following the other device's start-over: the
    /// records start over, but this device's own removals of what it owned stay, so they're still delivered. Its
    /// removals of the other device's data, the other device's removals and the stamps go. Who owns what stays: its
    /// own imports stay claimed (dated again at its next look at the store) and its copies of the other device's data
    /// stay received, except when it binds another device: then those copies are its own.
    @Test func startingOverKeepsOnlyTheOwnersOwnRemovals() {
        var s = synced("mac-1", .mac, with: "phone-1", at: 10)
        s.ownedImports = ["import:mine": t0, "import:kept": t0]
        s.receivedItemIDs = ["import:theirs", "plaid-x"]
        s.stamps.observe(["category/custom-a": Data("1".utf8)], parents: [], deviceID: "mac-1", now: t0, baseline: true)
        s.peerSessionID = "session-a"
        s.lastSyncAt = t0
        s.recordRemoval(itemID: "import:mine", now: t0)
        s.recordRemoval(itemID: "import:theirs", now: t0)
        s.removals["plaid-x"] = ItemRemoval(itemID: "plaid-x", removedAt: t0, deviceID: "phone-1", byOwner: true)
        s.removals["import:old"] = ItemRemoval(itemID: "import:old", removedAt: t0, deviceID: "mac-1")

        let fresh = s.startingOver()
        #expect(Array(fresh.removals.keys) == ["import:mine"])
        #expect(fresh.deviceID == "mac-1")
        #expect(fresh.role == .mac)
        #expect(fresh.sessionID != s.sessionID)
        #expect(fresh.stamps.stamps.isEmpty)
        #expect(fresh.ownedImports == ["import:kept": DeviceSyncState.claimToRenew])
        #expect(fresh.receivedItemIDs == ["import:theirs", "plaid-x"])
        #expect(fresh.receivedFrom == "phone-1")
        #expect(fresh.firstSyncAt == nil)
        #expect(fresh.lastSyncAt == nil)
        #expect(fresh.peerDeviceID == nil)
        #expect(fresh.peerSessionID == nil)

        let following = s.startingOverWithPeer()
        #expect(Array(following.removals.keys) == ["import:mine"])
        #expect(following.sessionID == s.sessionID)
        #expect(following.stamps.stamps.isEmpty)
        #expect(following.firstSyncAt == nil)
        #expect(following.ownedImports.keys.sorted() == ["import:kept"])
        #expect(following.receivedItemIDs == s.receivedItemIDs)

        // Another device: what came from the old one is this device's own now; its own claims stay.
        let another = s.startingOverForAnotherDevice()
        #expect(Array(another.removals.keys) == ["import:mine"])
        #expect(another.ownedImports.keys.sorted() == ["import:kept"])
        #expect(another.receivedItemIDs.isEmpty)
        #expect(another.receivedFrom == nil)
        // The kept claim is dated again at the next look at the store; a released copy is claimed then too.
        var renewed = another
        renewed.claimNewImports([Item(id: "import:kept", institutionName: "Kept"),
                                 Item(id: "import:theirs", institutionName: "Theirs")], now: t0.addingTimeInterval(60))
        #expect(renewed.ownedImports == ["import:kept": t0.addingTimeInterval(60), "import:theirs": t0.addingTimeInterval(60)])

        // Binding the device the copies came from keeps them its; any other device releases them.
        var same = fresh
        let releasedForTheSame = same.releaseCopies(notFrom: "phone-1")
        #expect(!releasedForTheSame)
        #expect(same.receivedItemIDs == ["import:theirs", "plaid-x"])
        let releasedForAnother = same.releaseCopies(notFrom: "phone-2")
        #expect(releasedForAnother)
        #expect(same.receivedItemIDs.isEmpty)

        // The iPhone's own bank removal stays too, whether marked or from before the mark was kept.
        var phone = synced("phone-1", .phone, with: "mac-1")
        phone.recordRemoval(itemID: "plaid-a", now: t0)
        phone.removals["plaid-b"] = ItemRemoval(itemID: "plaid-b", removedAt: t0, deviceID: "phone-1")
        #expect(Set(phone.startingOver().removals.keys) == ["plaid-a", "plaid-b"])
    }

    /// The Mac decides as it lets an iPhone's hello in: only a different iPhone than the one it synced with, or than
    /// the one its copies came from, changes the records before the reply.
    @Test func admittingDecidesOnlyForAnotherIPhone() {
        let bound = synced("mac-1", .mac, with: "phone-1", at: 10)
        #expect(!DeviceSyncPolicy.admitChangesRecords(bound, peer: "phone-1"))
        #expect(DeviceSyncPolicy.admitChangesRecords(bound, peer: "phone-2"))
        var letGo = bound
        letGo.letPeerGo()
        #expect(!DeviceSyncPolicy.admitChangesRecords(letGo, peer: "phone-1"))
        #expect(DeviceSyncPolicy.admitChangesRecords(letGo, peer: "phone-2"))

        // Turned off and on: no binding, but the copies it kept are still the old iPhone's.
        var off = bound
        off.receivedItemIDs = ["import:theirs"]
        off = off.startingOver()
        #expect(off.receivedFrom == "phone-1")
        #expect(!DeviceSyncPolicy.admitChangesRecords(off, peer: "phone-1"))
        #expect(DeviceSyncPolicy.admitChangesRecords(off, peer: "phone-2"))
        #expect(!DeviceSyncPolicy.admitChangesRecords(DeviceSyncState(deviceID: "mac-1", role: .mac), peer: "phone-2"))
    }
}
