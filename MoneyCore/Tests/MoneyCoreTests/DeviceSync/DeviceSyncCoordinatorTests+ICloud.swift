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
}
