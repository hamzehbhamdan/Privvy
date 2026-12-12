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
}
