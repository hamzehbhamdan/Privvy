import Foundation
import Synchronization
import Testing
@testable import MoneyCore

/// The coordinator's cycle, its steps in order, from a known state to the next.
extension DeviceSyncCoordinatorTests {
    /// A cycle runs only while one may. It reads a keyring that couldn't be read first. Bundles held for the unlock stay
    /// held while a folder is locked; once none is, they go back in the queue and the same cycle merges them.
    @Test func runCycleReadsTheKeyringThenMergesWhatWasHeldOnceUnlocked() async throws {
        let (phone, first) = try await Self.bundleFromTheMac()
        let merge = DeviceSyncWork(merge: true)
        phone.core.queue(first)
        guard case .merged = await phone.core.runCycle(merge) else {
            Issue.record("the first sync wasn't merged")
            return
        }
        var bundle = first
        bundle.createdAt = first.createdAt.addingTimeInterval(60)
        phone.lockedFolders = ["placelist/"]
        phone.core.queue(bundle)
        guard case .merged = await phone.core.runCycle(merge) else {
            Issue.record("not merged while locked")
            return
        }
        #expect(phone.inbox.isEmpty && phone.core.heldForUnlock.count == 1)
        guard case .nothing = await phone.core.runCycle(merge) else {
            Issue.record("merged again while still locked")
            return
        }
        #expect(phone.core.heldForUnlock.count == 1)

        phone.lockedFolders = []
        phone.appMayRunCycle = false
        guard case .nothing = await phone.core.runCycle(merge) else {
            Issue.record("ran while a cycle may not")
            return
        }
        #expect(phone.core.heldForUnlock.count == 1)
        phone.appMayRunCycle = true

        phone.core.keyringRead = .failure(DeviceSyncError.filesUnavailable)
        phone.heard = []
        guard case .merged(_, let remote, let taken) = await phone.core.runCycle(merge) else {
            Issue.record("the held bundle wasn't merged after the unlock")
            return
        }
        #expect(remote.createdAt == bundle.createdAt && taken == 1)
        #expect(phone.inbox.isEmpty && phone.core.heldForUnlock.isEmpty)
        #expect(phone.core.keyringIsRead && phone.heard.prefix(2) == [.groupWasChanged, .listenerRestarted])
    }

    /// The transport's step comes only with an exchange or a send asked for. The iPhone's Nearby exchange that fails
    /// is the screen's to word and merges nothing; the Mac's exchange starts its listener on the group's keys. In
    /// iCloud a merge alone neither fetches nor uploads; an exchange does both.
    @Test func runCycleTakesTheTransportStepOnlyWhenAskedTo() async throws {
        let world = try await DeviceSyncSimulationTests.groupWorld(.nearby)
        let phone = world.phone, mac = world.mac
        phone.exchanged = nil
        await phone.core.runCycle(DeviceSyncWork(merge: true))
        #expect(phone.exchanged == nil)
        // No Mac to reach: the exchange fails as a dropped connection.
        guard case .nothing = await phone.core.runCycle(DeviceSyncWork(exchange: true)) else {
            Issue.record("merged after a failed exchange")
            return
        }
        guard case .failure(let error)? = phone.exchanged else {
            Issue.record("the failure wasn't heard")
            return
        }
        #expect(error is SimDropped && phone.inbox.isEmpty)

        mac.stopListener()
        await mac.core.runCycle(DeviceSyncWork(send: true))
        #expect(mac.listenerKeys == nil)
        await mac.core.runCycle(DeviceSyncWork(exchange: true))
        let g = try #require(mac.core.keyring?.group)
        #expect(mac.listenerKeys?.psk == NearbySessionKeys(group: g).psk)

        let cloudWorld = try await DeviceSyncSimulationTests.groupWorld(.iCloud)
        let other = cloudWorld.mac
        let groupID = try #require(cloudWorld.group(other)).groupID
        try await cloudWorld.relaunch(other)
        let txn = try #require(try await other.export().transactions.first)
        try await other.store.setTransactionNote(id: txn.id, note: "a note the iPhone hasn't seen")
        func uploads() -> [BundleHeader] {
            cloudWorld.cloud.bundles(of: groupID).map(\.header).filter { $0.deviceID == cloudWorld.identity(other) }
        }
        let before = uploads()
        await other.core.runCycle(DeviceSyncWork(merge: true))
        #expect(!other.core.iCloudRun.fetched && uploads() == before)
        await other.core.runCycle(DeviceSyncWork(exchange: true))
        #expect(other.core.iCloudRun.fetched && uploads() != before)
    }

    /// A removal made in the app while a cycle holds the gate and merges, after the cycle took its snapshot, is saved
    /// at once and goes back on top of what the merge commits: neither the removal nor the merge is lost.
    @Test func aRemovalMadeDuringAMergeIsKeptOnTopOfItsCommit() async throws {
        let (phone, bundle) = try await Self.bundleFromTheMac()
        phone.core.queue(bundle)
        let savedMidway = Mutex<DeviceSyncState?>(nil)
        phone.setMergeAttempt {
            await phone.core.recordRemoval(itemID: "item-gone")
            let saved = await phone.saved
            savedMidway.withLock { $0 = saved }
        }
        #expect(await phone.core.gate.enter())
        let outcome = await phone.core.runCycle(DeviceSyncWork(merge: true))
        phone.core.gate.leave()
        guard case .merged = outcome else {
            Issue.record("not merged")
            return
        }
        let midway = savedMidway.withLock { $0 }
        #expect(midway?.removals["item-gone"] != nil && midway?.firstSyncAt == nil)
        for s in [phone.core.state, phone.saved] {
            #expect(s?.removals["item-gone"]?.byOwner == true && s?.firstSyncAt != nil)
        }
    }

    /// What arrived waits in the coordinator until a merge is done with it. A delivery that waits for its merge (the
    /// Mac's Nearby session) is told once: when its bundle is merged, held for the unlock, or let go. Letting go keeps
    /// what the named senders sent, queued or held.
    @Test func theInboxTellsEachDeliveryOnceItsDoneWith() async throws {
        let (phone, first) = try await Self.bundleFromTheMac()
        var told: [String] = []
        phone.core.queue(first, done: { told.append("first") })
        guard case .merged = await phone.core.mergeArrived() else {
            Issue.record("not merged")
            return
        }
        #expect(told == ["first"] && phone.inbox.isEmpty)

        var later = first
        later.createdAt = first.createdAt.addingTimeInterval(60)
        phone.lockedFolders = ["placelist/"]
        phone.core.queue(later, done: { told.append("held") })
        guard case .merged = await phone.core.mergeArrived() else {
            Issue.record("not merged while locked")
            return
        }
        #expect(told == ["first", "held"] && phone.inbox.isEmpty && phone.core.heldForUnlock.count == 1)

        var stray = later
        stray.deviceID = "sim-mac-b"
        phone.core.queue(stray, done: { told.append("stray") })
        phone.core.dropInbox(except: [first.deviceID])
        #expect(told == ["first", "held", "stray"] && phone.inbox.isEmpty && phone.core.heldForUnlock.count == 1)
        phone.core.dropInbox(except: [])
        #expect(told.count == 3 && phone.core.heldForUnlock.isEmpty)
    }
}
