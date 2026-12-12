import Foundation
import Testing
@testable import MoneyCore

/// The coordinator's iCloud steps, each from a known state to the next, over the simulation's transport.
extension DeviceSyncCoordinatorTests {
    /// Before anything goes into the group in iCloud, its epoch record must still be there. Not heard of since the last
    /// fetch began, it's looked up: there, it's heard from then on; gone, the group closes. A look-up that fails closes
    /// nothing. Once a notice says sync stopped, nothing is asked.
    @Test func groupStillInICloudLooksTheRecordUpUnlessHeard() async throws {
        let world = try await DeviceSyncSimulationTests.groupWorld(.iCloud)
        let mac = world.mac
        let g = try #require(world.group(mac))
        _ = try await mac.iCloud.fetchNow()
        #expect(mac.iCloud.epochRecordHeard(groupID: g.groupID) == nil)

        mac.iCloud.world = nil
        #expect(await !mac.core.groupStillInICloud(mac.iCloud))
        #expect(mac.saved?.groupNotice == nil)
        mac.iCloud.world = world
        #expect(await mac.core.groupStillInICloud(mac.iCloud))
        #expect(mac.iCloud.epochRecordHeard(groupID: g.groupID) == true)

        // Deleted while CKSyncEngine refetched from the start on its own: no deletion reported, the record looked up.
        world.deleteOldCopy(g.groupID)
        try mac.iCloud.refetchFromScratch()
        #expect(mac.iCloud.epochRecordPresence(groupID: g.groupID) == .there)
        #expect(await !mac.core.groupStillInICloud(mac.iCloud))
        #expect(mac.saved?.groupNotice == .closed && mac.iCloud.epochRecordHeard(groupID: g.groupID) == false)
        mac.heard = []
        #expect(await !mac.core.groupStillInICloud(mac.iCloud) && mac.heard.isEmpty)
    }

    /// After a fetch, the group's epoch record first: there, it's remembered as seen, every piece not of the group goes,
    /// and a newer epoch is followed. Not known yet (no fetch finished since the transport started), nothing is decided;
    /// gone from a full fetch though it was seen, the group closes.
    @Test func applyICloudEpochsFollowsTheGroupAndStopsOnceItsGone() async throws {
        let world = try await DeviceSyncSimulationTests.groupWorld(.iCloud)
        let (phone, mac) = (world.phone, world.mac)
        let g = try #require(world.group(mac))
        let other = Data(repeating: 7, count: 16)
        world.cloud.publish(epoch: Data([1]), group: other)
        try await world.rekey(phone)
        _ = try await mac.iCloud.fetchNow()
        #expect(mac.core.applyICloudEpochs(mac.iCloud))
        #expect(world.group(mac)?.epoch == g.epoch + 1 && mac.core.state?.epochSeenIn == ICloudRecords2.hex(g.groupID))
        #expect(mac.iCloud.books.inbox.pieces.keys.allSatisfy { !$0.contains(ICloudRecords2.hex(other)) })

        world.deleteOldCopy(g.groupID)
        mac.iCloud.forgetAll()
        #expect(mac.iCloud.epochRecordPresence(groupID: g.groupID) == .unknown)
        #expect(mac.core.applyICloudEpochs(mac.iCloud) && mac.core.state?.groupNotice == nil)
        _ = try await mac.iCloud.fetchNow()
        #expect(!mac.core.applyICloudEpochs(mac.iCloud) && mac.core.state?.groupNotice == .closed)
    }

    /// The main's last epoch record goes up, remembered with the group as seen, and with the recovery key on the seals
    /// follow and the state says they're saved. Never from a member, and never once a notice stopped sync.
    @Test func publishEpochPutsTheMainsRecordUpThenItsSeals() async throws {
        let world = try await DeviceSyncSimulationTests.groupWorld(.iCloud)
        let (phone, mac) = (world.phone, world.mac)
        _ = try await world.turnOnRecovery()
        try await world.rekey(phone, publish: false)
        let g = try #require(world.group(phone))
        await mac.core.publishEpoch(mac.iCloud)
        #expect(world.cloud.epoch(of: g.groupID) == g.epoch - 1)

        let queue = Self.idleQueue(phone)
        _ = queue.exchangeFailed()
        await phone.core.publishEpoch(phone.iCloud)
        let name = DeviceSyncCoordinator.epochName(g)
        #expect(world.cloud.epoch(of: g.groupID) == g.epoch && phone.core.state?.recoverySealsSaved == name)
        #expect(phone.core.iCloudRun.epochPublishedIn == name && phone.core.iCloudRun.sealsPublishedIn == name)
        #expect(phone.core.state?.epochSeenIn == ICloudRecords2.hex(g.groupID))
        #expect(queue.failures == 0)

        try await world.rekey(phone, publish: false)
        phone.core.saveNotice(.closed)
        await phone.core.publishEpoch(phone.iCloud)
        #expect(world.cloud.epoch(of: g.groupID) == g.epoch)
    }

    /// A bank change says the seals aren't saved until both go up again; one that can't go up is tried again after the
    /// backoff. A delete owed for this group's seals in this account is withdrawn before new ones go up.
    @Test func recoverySealsGoUpTogetherOrAreTriedAgain() async throws {
        let world = try await DeviceSyncSimulationTests.groupWorld(.iCloud)
        let phone = world.phone
        _ = try await world.turnOnRecovery()
        let g = try #require(world.group(phone))
        let (name, hex) = (DeviceSyncCoordinator.epochName(g), ICloudRecords2.hex(g.groupID))
        let banks = world.cloud.recoveryBanks(of: g.groupID)

        phone.iCloud.world = nil
        let queue = Self.idleQueue(phone)
        await phone.core.bankLoginsChanged()
        #expect(phone.core.state?.recoverySealsSaved == nil && phone.core.iCloudRun.sealsPublishedIn == nil)
        #expect(queue.failures == 1 && phone.takeFailures().count == 1)

        phone.iCloud.world = world
        phone.core.changeOutside { $0.iCloudOwed.owe(.recoverySeals, hex, in: SimWorld.account) }
        try await world.linkBank()
        #expect(phone.core.state?.recoverySealsSaved == name && phone.core.iCloudRun.sealsPublishedIn == name)
        #expect(phone.core.state?.iCloudOwed.recoverySeals.contains(hex) == false)
        #expect(world.cloud.recoveryBanks(of: g.groupID) != banks && world.cloud.recovery(of: g.groupID) != nil)
    }

    /// The main puts its epoch record back when iCloud's is older, once; with the recovery key off, a seal of the group
    /// still there is owed for deletion. Never from a member.
    @Test func republishIfNeededPutsBackAnOlderRecordAndOwesStraySeals() async throws {
        let world = try await DeviceSyncSimulationTests.groupWorld(.iCloud)
        let (phone, mac) = (world.phone, world.mac)
        try await world.rekey(phone, publish: false)
        let g = try #require(world.group(phone))
        world.cloud.put(.recovery(group: ICloudRecords2.hex(g.groupID), payload: Data([1])))
        _ = try await phone.iCloud.fetchNow()
        _ = try await mac.iCloud.fetchNow()
        mac.heard = []
        await mac.core.republishIfNeeded(mac.iCloud)
        #expect(world.cloud.epoch(of: g.groupID) == g.epoch - 1 && mac.heard.isEmpty)

        phone.heard = []
        await phone.core.republishIfNeeded(phone.iCloud)
        #expect(world.cloud.epoch(of: g.groupID) == g.epoch && world.cloud.recovery(of: g.groupID) != nil)
        await phone.core.republishIfNeeded(phone.iCloud)
        #expect(world.cloud.recovery(of: g.groupID) == nil && phone.saved?.iCloudOwed.isEmpty == true)
    }

    /// The bundle goes up when the other device lacks something in it, or the epoch moved since the last upload (a
    /// rekey), and counts as sent; nothing new and the same epoch, nothing goes. An upload replaces this device's own
    /// bundles owed for deletion in this account, so that delete is withdrawn.
    @Test func uploadThroughICloudSendsOnlyWhatsNewOrUnderANewKey() async throws {
        let world = try await DeviceSyncSimulationTests.groupWorld(.iCloud)
        let phone = world.phone
        let (me, gid) = (world.identity(phone), try #require(world.group(phone)).groupID)
        func upload() -> BundleHeader? { world.cloud.bundles(of: gid).map(\.header).first { $0.deviceID == me } }
        await phone.core.uploadThroughICloud(phone.iCloud)
        let before = try #require(upload())
        await phone.core.uploadThroughICloud(phone.iCloud)
        #expect(upload() == before)

        let txn = try #require(try await phone.export().transactions.first)
        try await phone.store.setTransactionNote(id: txn.id, note: "a note the Mac hasn't seen")
        phone.core.changeOutside { $0.iCloudOwed.owe(.ownBundles, me.hex, in: SimWorld.account) }
        await phone.core.uploadThroughICloud(phone.iCloud)
        let edited = try #require(upload())
        #expect(edited.generation > before.generation)
        #expect(phone.core.state?.iCloudOwed.ownBundleDevices.contains(me.hex) == false)
        #expect(phone.core.iCloudRun.uploadedIn == world.group(phone).map(DeviceSyncCoordinator.epochName))

        try await world.rekey(phone)
        await phone.core.uploadThroughICloud(phone.iCloud)
        #expect(upload()?.epoch == world.group(phone)?.epoch)
    }

    /// The other device's bundle opens after its mark and is queued with its header, and isn't opened again while
    /// queued; merged, its mark rises and its pieces go. A manifest in a newer format says to update, until a bundle
    /// opens again. One that doesn't open is consumed, refused.
    @Test func takeICloudBundlesQueuesTheMembersAndRefusesTheRest() async throws {
        let world = try await DeviceSyncSimulationTests.groupWorld(.iCloud)
        let (phone, mac) = (world.phone, world.mac)
        let g = try #require(world.group(mac))
        let txn = try #require(try await phone.export().transactions.first)
        try await phone.store.setTransactionNote(id: txn.id, note: "a note the Mac hasn't seen")
        await phone.core.uploadThroughICloud(phone.iCloud)
        world.cloud.bumpVersion(ofManifestFrom: world.identity(phone), group: g.groupID, to: 3)
        _ = try await mac.iCloud.fetchNow()
        await mac.core.takeICloudBundles(mac.iCloud)
        mac.core.noteICloudVersions(mac.iCloud)
        #expect(mac.inbox.isEmpty && mac.problem == .unsupportedVersion(3))

        try await phone.store.setTransactionNote(id: txn.id, note: "another note the Mac hasn't seen")
        await phone.core.uploadThroughICloud(phone.iCloud)
        _ = try await mac.iCloud.fetchNow()
        let header = try #require(world.cloud.bundles(of: g.groupID).first { $0.header.deviceID == world.identity(phone) })
            .header
        await mac.core.takeICloudBundles(mac.iCloud)
        await mac.core.takeICloudBundles(mac.iCloud)
        #expect(mac.core.inbox.map(\.header) == [header] && mac.problem == nil)
        _ = await mac.core.mergeArrived()
        #expect(mac.inbox.isEmpty && mac.iCloud.mark(for: header) == header.mark)
        #expect(!mac.iCloud.ready(group: g.groupID).contains { if case .bundle = $0 { true } else { false } })

        let refused = world.refused
        try await phone.store.setTransactionNote(id: txn.id, note: "a third note")
        await phone.core.uploadThroughICloud(phone.iCloud)
        let sent = try #require(world.cloud.bundles(of: g.groupID).first { $0.header.deviceID == world.identity(phone) })
        var damaged = try #require(sent.chunks[0])
        damaged[damaged.startIndex] ^= 1
        world.cloud.put(.chunk(group: ICloudRecords2.hex(g.groupID), device: world.identity(phone).hex, index: 0,
                               payload: damaged))
        _ = try await mac.iCloud.fetchNow()
        await mac.core.takeICloudBundles(mac.iCloud)
        #expect(mac.inbox.isEmpty && world.refused == refused + 1)
    }

    /// After a reset the whole zone comes back, this device's own bundle included: it's skipped, never consumed. One
    /// sealed under the group's key by a device that isn't a member (a device removed since, say) is refused and
    /// consumed.
    @Test func takeICloudBundlesSkipsItsOwnAndRefusesANonMembers() async throws {
        let world = try await DeviceSyncSimulationTests.groupWorld(.iCloud)
        let mac = world.mac
        let g = try #require(world.group(mac))
        let outsider = try SyncDeviceID(bytes: Data(repeating: 9, count: SyncDeviceID.byteCount))
        let theirs = DeviceSyncBundle(deviceID: "sim-outsider", role: .phone, createdAt: world.now(mac), owned: [:],
                                      bank: BankData(), edits: [], removals: [])
        world.cloud.upload(try BundleSeal.seal(try DeviceSyncCodec.encode(theirs), group: g, me: outsider, role: .phone,
                                               generation: 1), delayed: false)
        func waiting() -> Set<SyncDeviceID> {
            Set(mac.iCloud.ready(group: g.groupID).compactMap {
                guard case .bundle(let manifest, _) = $0 else { return nil }
                return try? BundleSeal.header(ofManifest: manifest).deviceID
            })
        }
        mac.iCloud.forgetAll()
        _ = try await mac.iCloud.fetchNow()
        #expect(waiting().isSuperset(of: [world.identity(mac), outsider]))
        let refused = world.refused
        await mac.core.takeICloudBundles(mac.iCloud)
        #expect(!mac.inbox.contains { $0.deviceID == mac.deviceID || $0.deviceID == theirs.deviceID })
        #expect(waiting().contains(world.identity(mac)) && !waiting().contains(outsider) && world.refused > refused)
    }

    /// A member's bundle this device won't take (from a device of the other kind it isn't bound to) is called a stray,
    /// consumed and not queued.
    @Test func takeICloudBundlesConsumesAStrayMembersBundle() async throws {
        let world = try await DeviceSyncSimulationTests.groupWorld(.iCloud)
        let (phone, mac) = (world.phone, world.mac)
        let g = try #require(world.group(mac))
        let txn = try #require(try await phone.export().transactions.first)
        try await phone.store.setTransactionNote(id: txn.id, note: "a note the Mac hasn't seen")
        await phone.core.uploadThroughICloud(phone.iCloud)
        _ = try await mac.iCloud.fetchNow()
        func phonesWaiting() -> Bool {
            mac.iCloud.ready(group: g.groupID).contains {
                guard case .bundle(let manifest, _) = $0 else { return false }
                return (try? BundleSeal.header(ofManifest: manifest).deviceID) == world.identity(phone)
            }
        }
        #expect(phonesWaiting())
        var s = mac.loadState()
        s.peerDeviceID = "sim-iphone-other"
        mac.saveState(s)
        mac.heard = []
        let refused = world.refused
        await mac.core.takeICloudBundles(mac.iCloud)
        #expect(mac.inbox.isEmpty && !phonesWaiting() && world.refused == refused + 1)
        #expect(mac.heard.contains(.strayBundleIgnored))
    }

    /// A member's bundle of a newer epoch than this device holds waits for that epoch's record: not opened, not
    /// consumed. Once the record is applied, it opens and is queued.
    @Test func takeICloudBundlesWaitsForANewerEpoch() async throws {
        let world = try await DeviceSyncSimulationTests.groupWorld(.iCloud)
        let (phone, mac) = (world.phone, world.mac)
        let g = try #require(world.group(mac))
        try await world.rekey(phone)
        let txn = try #require(try await phone.export().transactions.first)
        try await phone.store.setTransactionNote(id: txn.id, note: "a note the Mac hasn't seen")
        await phone.core.uploadThroughICloud(phone.iCloud)
        _ = try await mac.iCloud.fetchNow()
        let refused = world.refused
        await mac.core.takeICloudBundles(mac.iCloud)
        #expect(mac.inbox.isEmpty && world.refused == refused && world.group(mac)?.epoch == g.epoch)
        #expect(mac.iCloud.ready(group: g.groupID).contains { if case .bundle = $0 { true } else { false } })
        #expect(mac.core.applyICloudEpochs(mac.iCloud) && world.group(mac)?.epoch == g.epoch + 1)
        await mac.core.takeICloudBundles(mac.iCloud)
        #expect(mac.inbox.map(\.deviceID) == [phone.deviceID] && world.refused == refused)
    }

    /// A cycle fetches first when an exchange is asked for, and goes on only once this transport has fetched: in a run
    /// that hasn't, a cycle without an exchange does nothing, and a fetch that fails stops the cycle. Then this
    /// device's bundle goes up and the other device's is queued. The first fetch that goes through learns the account
    /// deletes are owed in.
    @Test func sendThroughICloudGoesOnOnlyAfterAFetch() async throws {
        let world = try await DeviceSyncSimulationTests.groupWorld(.iCloud)
        let (phone, mac) = (world.phone, world.mac)
        let g = try #require(world.group(mac))
        try await world.relaunch(mac)
        let txn = try #require(try await phone.export().transactions.first)
        try await phone.store.setTransactionNote(id: txn.id, note: "a note the Mac hasn't seen")
        try await mac.store.setTransactionNote(id: txn.id, note: "a note the iPhone hasn't seen")
        #expect(await phone.core.sendThroughICloud(phone.iCloud, DeviceSyncWork(send: true)))
        // The Mac has something to send, and its run hasn't fetched: nothing goes up.
        func macsUploads() -> [BundleHeader] {
            world.cloud.bundles(of: g.groupID).map(\.header).filter { $0.deviceID == world.identity(mac) }
        }
        let uploaded = macsUploads()
        #expect(await !mac.core.sendThroughICloud(mac.iCloud, DeviceSyncWork(send: true)))
        #expect(mac.inbox.isEmpty && !mac.core.iCloudRun.fetched && macsUploads() == uploaded)

        mac.iCloud.world = nil
        mac.heard = []
        #expect(await !mac.core.sendThroughICloud(mac.iCloud, DeviceSyncWork(exchange: true)))
        #expect(mac.heard == [.failed(.fetch)] && mac.takeFailures().count == 1 && !mac.core.iCloudRun.fetched)
        mac.iCloud.world = world
        mac.core.changeOutside { $0.iCloudOwed = ICloudOwedDeletes() }
        #expect(await mac.core.sendThroughICloud(mac.iCloud, DeviceSyncWork(exchange: true)))
        #expect(mac.core.iCloudRun.fetched && mac.inbox.count == 1)
        #expect(mac.core.state?.iCloudOwed.lastAccount == SimWorld.account)
    }

    /// The deletes owed in this account, and those owed in no known account, are tried each on its own, and each goes
    /// once iCloud confirms it; what's owed in another account is left, and this device's own bundle stays while it's in
    /// iCloud (its next upload replaces it). While iCloud refuses deletes they stay and the try counts, and a transport
    /// that stopped meanwhile confirms nothing.
    @Test func settleICloudDeletesTakesWhatsOwedHereEachOnItsOwn() async throws {
        typealias Item = ICloudOwedDeletes.Item
        let world = try await DeviceSyncSimulationTests.groupWorld(.iCloud)
        _ = try await world.turnOnRecovery()
        try await world.roundTrip()
        let phone = world.phone
        let g = try #require(world.group(phone))
        let here = SimWorld.account
        let seals = Item(kind: .recoverySeals, id: ICloudRecords2.hex(g.groupID), account: here)
        let own = Item(kind: .ownBundles, id: try #require(phone.core.keyring?.identity.deviceID.hex), account: here)
        let notAGroup = Item(kind: .recoverySeals, id: "not a group", account: nil)
        let elsewhere = Item(kind: .recoverySeals, id: ICloudRecords2.hex(Data(repeating: 7, count: 16)),
                             account: "another account")
        phone.core.changeOutside { s in
            for i in [seals, own, notAGroup, elsewhere] { s.iCloudOwed.owe(i.kind, i.id, in: i.account) }
        }
        try #require(world.cloud.recovery(of: g.groupID) != nil)

        world.cloud.failingDeletes = true
        await phone.core.settleICloudDeletes()
        #expect(phone.core.state?.iCloudOwed.items == [seals, own, elsewhere])
        #expect(phone.core.state?.iCloudOwed.failedTries == 1 && phone.core.state?.iCloudOwed.elsewhere == [.recoverySeals])
        #expect(world.cloud.recovery(of: g.groupID) != nil)

        world.cloud.failingDeletes = false
        phone.iCloudStopped = true
        await phone.core.settleICloudDeletes()
        #expect(world.cloud.recovery(of: g.groupID) == nil && world.cloud.recoveryBanks(of: g.groupID) == nil)
        #expect(phone.core.state?.iCloudOwed.items == [seals, own, elsewhere], "confirmed by a transport that stopped")
        phone.iCloudStopped = false
        await phone.core.settleICloudDeletes()
        #expect(phone.core.state?.iCloudOwed.items == [own, elsewhere])
        #expect(phone.core.state?.iCloudOwed.failedTries == 0)
        #expect(world.cloud.bundles(of: g.groupID).contains { $0.header.deviceID.hex == own.id })
    }

    /// An activation or a cycle tries the deletes owed at most once a minute; just owed, a launch or a sign-in tries
    /// them at once. In a demo nothing is tried.
    @Test func settleICloudDeletesWaitsAMinuteUnlessAskedNow() async throws {
        let world = try await DeviceSyncSimulationTests.groupWorld(.iCloud)
        let phone = world.phone
        let hex = ICloudRecords2.hex(try #require(world.group(phone)).groupID)
        phone.core.changeOutside { $0.iCloudOwed.owe(.recoverySeals, hex, in: SimWorld.account) }
        world.cloud.failingDeletes = true
        let tries = { phone.core.state?.iCloudOwed.failedTries ?? -1 }
        phone.isDemo = true
        await phone.core.settleICloudDeletes()
        #expect(tries() == 0)
        phone.isDemo = false

        await phone.core.settleICloudDeletes(now: false)
        #expect(tries() == 1)
        world.advance(59)
        await phone.core.settleICloudDeletes(now: false)
        #expect(tries() == 1)
        await phone.core.settleICloudDeletes()
        #expect(tries() == 2)
        world.advance(60)
        await phone.core.settleICloudDeletes(now: false)
        #expect(tries() == 3 && !phone.core.settlingDeletes && phone.core.settleTriedAt == phone.core.environment.now())
    }

    /// A transport made only for the deletes owed (none was running) stops after the try, with sync off and nothing
    /// holding the gate. One that something holding the gate may have taken meanwhile (a restore, a turn on) is kept,
    /// and so is one that was already running, or one made in iCloud mode.
    @Test func settleICloudDeletesStopsOnlyATransportItMadeOutsideICloud() async throws {
        let world = try await DeviceSyncSimulationTests.groupWorld(.iCloud)
        let phone = world.phone
        let hex = ICloudRecords2.hex(try #require(world.group(phone)).groupID)
        phone.core.changeOutside { $0.iCloudOwed.owe(.recoverySeals, hex, in: SimWorld.account) }
        phone.iCloudStopped = true
        await phone.core.settleICloudDeletes(now: true)
        #expect(phone.iCloudStops == 0)

        phone.setMode(.off)
        #expect(await phone.core.gate.enter())
        await phone.core.settleICloudDeletes(now: true)
        phone.core.gate.leave()
        #expect(phone.iCloudStops == 0)
        await phone.core.settleICloudDeletes(now: true)
        #expect(phone.iCloudStops == 1)

        phone.iCloudStopped = false
        await phone.core.settleICloudDeletes(now: true)
        #expect(phone.iCloudStops == 1 && phone.core.state?.iCloudOwed.isEmpty == true)
    }
}
