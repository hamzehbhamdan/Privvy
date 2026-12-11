import Foundation
import Testing
@testable import MoneyCore

/// The rulings carried over from the Task 9 review, each pinned by a scripted two-device run.
extension DeviceSyncSimulationTests {
    /// Some of everything on both devices, synced on `mode`.
    static func syncedWorld(_ mode: DeviceSyncMode, seed: UInt64 = 11) async throws -> SimWorld {
        let world = try await SimWorld(seed: seed, faults: .none)
        try await world.linkBank()
        try await world.importNew(world.mac)
        try await world.importNew(world.phone)
        try await world.pairBoth(mode)
        for _ in 0..<2 { try await world.roundTrip() }
        return world
    }

    static func itemIDs(_ p: BackupPayload) -> Set<String> { Set(p.items.map(\.id)) }

    /// Delete all data on one device (sync goes off with it), then sync again: the deleting device's banks and imports
    /// are gone from the other one too, through its owner removals; the other device's own data comes back to it; both
    /// hold the same, and neither started over more than once.
    @Test(arguments: [DeviceSyncMode.nearby, .iCloud], [DeviceRole.phone, .mac])
    func deleteAllDataOnEitherSideThenRepairingConverges(mode: DeviceSyncMode, side: DeviceRole) async throws {
        let world = try await Self.syncedWorld(mode)
        let deleting = side == .phone ? world.phone : world.mac, other = world.other(deleting)
        let deletingOwns = Self.itemIDs(try await deleting.export()).filter {
            side == .phone ? $0.hasPrefix("plaid-") || $0.hasPrefix("import:iphone") : $0.hasPrefix("import:mac")
        }
        let otherOwns = Self.itemIDs(try await other.export()).subtracting(deletingOwns)
        try #require(!deletingOwns.isEmpty && !otherOwns.isEmpty)

        await world.markEvent()
        try await world.deleteAllData(deleting)
        try await world.afterStep()
        try await world.quiesce()
        try await world.checkConverged()

        let p = try await world.phone.export(), m = try await world.mac.export()
        #expect(Self.itemIDs(p).isDisjoint(with: deletingOwns), "\(world.log.suffix(30).joined(separator: "\n"))")
        #expect(Self.itemIDs(m).isDisjoint(with: deletingOwns))
        #expect(Self.itemIDs(p).isSuperset(of: otherOwns))
        #expect(Self.itemIDs(m).isSuperset(of: otherOwns))
    }

    /// After Delete all data the sync records hold the device's ID and its owner removals, nothing else: on the
    /// iPhone every bank and statement it imported, on the Mac its statements; never the other device's copies.
    @Test(arguments: [DeviceRole.phone, .mac])
    func deleteAllDataKeepsOnlyOwnerRemovals(side: DeviceRole) async throws {
        for syncOn in [true, false] {
            let world = try await Self.syncedWorld(.nearby, seed: syncOn ? 12 : 13)
            let d = side == .phone ? world.phone : world.mac
            if !syncOn { try await world.turnOff(d, removeSyncedBanks: false) }
            let held = Self.itemIDs(try await d.export())
            let before = try #require(await d.saved)
            let owned = held.filter { side == .phone ? !before.receivedItemIDs.contains($0) : $0.hasPrefix("import:mac") }

            try await world.deleteAllData(d)

            let after = try #require(await d.saved)
            #expect(after.deviceID == d.deviceID && after.role == side)
            #expect(Set(after.removals.keys) == owned, "sync \(syncOn ? "on" : "off")")
            #expect(after.removals.values.allSatisfy { $0.isByOwner && $0.deviceID == d.deviceID })
            #expect(after.stamps.stamps.isEmpty)
            #expect(after.ownedImports.isEmpty && after.receivedItemIDs.isEmpty && after.receivedFrom == nil)
            #expect(after.peerDeviceID == nil && after.lastPeerDeviceID == nil && after.peerSessionID == nil)
            #expect(after.firstSyncAt == nil && after.lastSyncAt == nil)
            #expect(after.sessionID != before.sessionID)
        }
    }

    /// The same, on the records alone: old owner removals stay, the other device's removals and non-owner ones go.
    @Test func deleteAllDataRecordsKeepOldOwnerRemovalsOnly() {
        let t = Date(timeIntervalSince1970: 1_800_000_000)
        var s = DeviceSyncState(deviceID: "phone-1", role: .phone)
        s.ownedImports = ["import:p-1": t]
        s.receivedItemIDs = ["import:m-1"]
        s.receivedFrom = "mac-1"
        s.peerDeviceID = "mac-1"
        s.firstSyncAt = t
        s.removals = [
            "plaid-old": ItemRemoval(itemID: "plaid-old", removedAt: t, deviceID: "phone-1", byOwner: true),
            "import:m-0": ItemRemoval(itemID: "import:m-0", removedAt: t, deviceID: "phone-1", byOwner: false),
            "import:m-2": ItemRemoval(itemID: "import:m-2", removedAt: t, deviceID: "mac-1", byOwner: true),
        ]
        let items = [Item(id: "plaid-1", institutionName: "Test Bank"), Item(id: "import:p-1", institutionName: "Test Statement"),
                     Item(id: "import:m-1", institutionName: "Test Statement"), Item(id: "import:p-2", institutionName: "Test Statement")]
        let after = s.afterDeletingAllData(items: items, now: t.addingTimeInterval(60))
        #expect(Set(after.removals.keys) == ["plaid-old", "plaid-1", "import:p-1", "import:p-2"])
        #expect(after.removals.values.allSatisfy { $0.isByOwner })
        #expect(after.receivedItemIDs.isEmpty && after.ownedImports.isEmpty && after.peerDeviceID == nil && after.firstSyncAt == nil)

        var mac = DeviceSyncState(deviceID: "mac-1", role: .mac)
        mac.ownedImports = ["import:m-1": t]
        mac.receivedItemIDs = ["plaid-1", "import:p-1"]
        mac.receivedFrom = "phone-1"
        #expect(Set(mac.afterDeletingAllData(items: items, now: t).removals.keys) == ["import:m-1", "import:p-2"])
    }

    /// m-a: an iPhone that scans another Mac's code (sync was off, so nothing starts over) makes what it received from
    /// the old Mac its own as it pairs, before its first bundle to the new Mac, so that bundle already carries them.
    @Test func phonePairingAnotherMacReleasesTheOldMacsCopiesBeforeItsFirstBundle() async throws {
        let world = try await Self.syncedWorld(.nearby)
        let oldImports = Set(try await world.phone.export().items.map(\.id).filter { $0.hasPrefix("import:mac-a") })
        try #require(!oldImports.isEmpty)
        try await world.turnOff(world.phone, removeSyncedBanks: false)
        try await world.turnOff(world.mac, removeSyncedBanks: false)
        await world.markEvent()
        world.mac = world.macs[1]
        try await world.turnOn(world.mac, .nearby)
        await world.newCode(world.mac)
        try await world.scan(world.phone, world.mac)

        let first = try await world.build(world.phone).bundle
        #expect(oldImports.isSubset(of: Set(first.owned.keys)), "the first bundle to Mac B leaves out Mac A's statements")
        #expect(await world.phone.saved?.receivedItemIDs.isDisjoint(with: oldImports) == true)
        try await world.quiesce()
        try await world.checkConverged()
        #expect(oldImports.isSubset(of: Set(try await world.mac.export().items.map(\.id))))
    }

    /// m-c on groups: a second iPhone never gets as far as the Mac's gate, so the race m-c pinned (an iPhone let in
    /// while the Mac was free, waiting its turn while the Mac bound another) can't happen. A code works once: iPhone B's
    /// scan of the code iPhone A already spent is refused with `.codeUsed`. And a device not in the group's roster can't
    /// open a Nearby session: iPhone B's exchange is refused before the Mac's listener lets anyone in or makes them
    /// wait. The Mac stays bound to iPhone A. (`admissionIsDecidedAgainAfterTheWait` still pins the gate's own rule.)
    @Test func aSecondPhoneWithASpentCodeNeverReachesTheMacsGate() async throws {
        let world = try await Self.syncedWorld(.nearby)
        let phoneB = world.phones[1]
        await world.newCode(world.mac)
        #expect(try await world.scan(world.phone, world.mac), "iPhone A didn't spend the code")
        try await world.turnOn(phoneB, .nearby)
        await phoneB.setProblem(nil)
        let joined = try await world.scan(phoneB, world.mac)
        #expect(!joined)
        #expect(await phoneB.problem == .codeUsed, "iPhone B's scan of a spent code")
        await world.markEvent()

        let roster = try #require(world.group(world.mac))
        #expect(roster.member(world.identity(phoneB)) == nil, "iPhone B is in the Mac's group")
        #expect(!(await world.nearbyReachable(phoneB, world.mac)), "iPhone B can open a session with the Mac")
        var waited = false
        let wentThrough = try await world.nearbyExchange(phoneB, world.mac, duringWait: { waited = true })
        #expect(!wentThrough, "iPhone B's exchange with the Mac went through")
        #expect(!waited, "iPhone B reached the Mac's gate")
        #expect(await world.mac.saved?.peerDeviceID == world.phone.deviceID)
        try await world.checkStartOvers()
    }

    /// m-d: copies kept in a state saved before their origin was (`receivedFrom` nil, no peer named) are from an
    /// unknown device: binding any device makes them this one's own, as binding another than their origin would.
    @Test func copiesFromAnUnknownDeviceAreReleasedOnAnyBind() async throws {
        var legacy = DeviceSyncState(deviceID: "mac-1", role: .mac)
        legacy.receivedItemIDs = ["plaid-1", "import:p-1"]
        legacy.firstSyncAt = nil
        #expect(DeviceSyncPolicy.admitChangesRecords(legacy, peer: "phone-2"))
        var bound = legacy
        bound.peerDeviceID = "phone-1"
        #expect(!DeviceSyncPolicy.admitChangesRecords(bound, peer: "phone-1"), "the device it's bound to is their origin")

        // Through the merge: the copies are let go as the phone binds; its own come back as received from it.
        let world = try await SimWorld(seed: 21, faults: .none)
        try await world.linkBank()
        try await world.pairBoth(.nearby)
        try await world.roundTrip()
        var s = try #require(await world.mac.saved)
        let fromPhone = s.receivedItemIDs
        s.receivedItemIDs.insert("import:legacy-1")
        s.receivedFrom = nil
        s.peerDeviceID = nil
        s.lastPeerDeviceID = nil
        s.firstSyncAt = nil
        await world.mac.saveState(s)
        await world.markEvent()
        try await world.roundTrip()
        let after = try #require(await world.mac.saved)
        #expect(!after.receivedItemIDs.contains("import:legacy-1"))
        #expect(after.receivedItemIDs == fromPhone && after.receivedFrom == world.phone.deviceID)
    }

    /// NEW-1 on iCloud: a Mac that showed a new code and then moved to iCloud, where a different iPhone joins it (the
    /// join lets its old iPhone go), starts over once as it binds that iPhone; the iPhone starts over once too (its
    /// first sync), not a second time as the Mac's start-over reaches it. Either device may go first.
    @Test(arguments: [true, false])
    func macLetGoThenSwitchedToICloudStartsOverOnceWithADifferentIPhone(macFirst: Bool) async throws {
        let world = try await Self.syncedWorld(.nearby)
        await world.markEvent()
        await world.newCode(world.mac)
        try await world.turnOn(world.mac, .iCloud)
        try await world.turnOff(world.phone, removeSyncedBanks: false)
        world.phone = world.phones[1]
        try await world.linkBank()
        try await world.turnOn(world.phone, .iCloud)
        // On groups iCloud carries bundles only within the group, so iPhone B joins first (a Mac's cycle before that
        // uploads into iPhone A's old group, which iPhone B can't read). Then either device goes first: its bundle is
        // the only one in the group's iCloud when the other's first cycle comes.
        #expect(try await world.pairUp(), "iPhone B didn't join the Mac")
        let g = try #require(world.group(world.phone))
        let first = macFirst ? world.mac : world.phone
        try await world.iCloudCycle(first)
        #expect(Set(world.cloud.bundles(of: g.groupID).map(\.header.deviceID)) == [world.identity(first)])
        try await world.afterStep()
        try await world.quiesce()
        try await world.checkConverged()
        #expect(await world.phone.firstSyncs == 1)
        #expect(await world.phone.saved?.peerDeviceID == world.mac.deviceID)
        #expect(await world.mac.saved?.peerDeviceID == world.phone.deviceID)
    }

    /// A statement imported, with sync off, into an account the other device added would land in that device's copy,
    /// which its next bundle replaces: the rows would be gone without a word. So it's refused on or off, while the
    /// copy is still the other device's, with the words the app shows with sync on.
    @Test(arguments: [DeviceRole.phone, .mac], [true, false])
    func importIntoThePeersAccountWhileOffIsNeverSilentlyLost(side: DeviceRole, syncOn: Bool) async throws {
        let world = try await Self.syncedWorld(.nearby)
        let d = side == .phone ? world.phone : world.mac
        let p = try await d.export()
        let theirs = try #require(p.accounts.first { $0.itemID.hasPrefix("import:\(world.tag(world.other(d)))") })
        if !syncOn { try await world.turnOff(d, removeSyncedBanks: false) }

        let rows = [ParsedRow(id: 0, day: DayKey(2026, 11, 30), description: "Test Coffee", amountCents: 4_200)]
        let allowed = await world.mayImport(d, intoItem: theirs.itemID)
        if allowed {
            try await world.addImportedRows(rows, to: theirs, closing: 9_900, lastDay: DayKey(2026, 11, 30), on: d,
                                            existing: Set(p.transactions.map(\.id)))
        }
        let imported = Set(try await d.export().transactions.filter { $0.accountID == theirs.id }.map(\.id))
            .subtracting(p.transactions.map(\.id))
        try await world.quiesce()
        try await world.checkConverged()
        let kept = Set(try await d.export().transactions.map(\.id))
        #expect(!allowed, "\(d.label) took a statement into the other device's account with sync \(syncOn ? "on" : "off")")
        #expect(imported.isSubset(of: kept), "the statement imported into \(theirs.id) was lost without a word")
        #expect(DeviceSyncWording.importRefusal(otherDevice: side == .phone ? "Mac" : "iPhone")
                == "Added on your \(side == .phone ? "Mac" : "iPhone"). Import its statements there.")
    }

    /// m-c, the decision alone: the Mac's answer to a hello, asked on arrival and again after the wait.
    @Test func admissionIsDecidedAgainAfterTheWait() {
        let t = Date(timeIntervalSince1970: 1_800_000_000)
        var gate = NearbyPeerGate()
        var mac = DeviceSyncState(deviceID: "mac-1", role: .mac)
        mac.lastPeerDeviceID = "phone-1"
        mac.firstSyncAt = t
        #expect(gate.admission("phone-2", state: mac, now: t) == .decide)
        #expect(gate.admission("phone-1", state: mac, now: t) == .refuse, "phone-2 holds the place")
        // phone-2 waited past its hold; phone-1 came in and bound the Mac meanwhile.
        let later = t.addingTimeInterval(NearbyPeerGate.holdFor + 1)
        #expect(gate.admission("phone-1", state: mac, now: later) == .letIn)
        var bound = mac
        bound.peerDeviceID = "phone-1"
        #expect(gate.admission("phone-2", state: bound, now: later) == .refuse)
        #expect(gate.admission("phone-1", state: bound, now: later) == .letIn)
    }
}
