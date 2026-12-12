import Foundation
import Testing
@testable import MoneyCore

/// What the coordinator does once a merge went through, from a known state to the next.
extension DeviceSyncCoordinatorTests {
    /// Merged, and the merge changed something: the app reloads first, with the bundles taken still waiting; then the
    /// bundle counts as received (its stamps are what the other device has) and the bundles taken go. A later merge
    /// that changed nothing doesn't reload, and one that met locked folders (an iPhone before its first unlock) holds
    /// the bundles taken for a merge again after the unlock instead.
    @Test func aMergeReloadsFirstThenLetsTheBundlesGoOrHoldsThemForTheUnlock() async throws {
        let (phone, bundle) = try await Self.bundleFromTheMac()
        phone.core.queue(bundle)
        phone.core.queue(bundle)
        guard case .merged(let merged, _, let taken) = await phone.core.mergeArrived() else {
            Issue.record("not merged")
            return
        }
        #expect(merged.changed && taken == 2)
        #expect(phone.inboxAtReload == [2] && phone.inbox.isEmpty && phone.core.heldForUnlock.isEmpty)
        try #require(!bundle.edits.isEmpty)
        let probe = DeviceSyncBundle(deviceID: "sim-iphone-a", role: .phone, createdAt: bundle.createdAt, owned: [:],
                                     bank: BankData(), edits: bundle.edits, removals: bundle.removals)
        var bare = probe
        bare.edits = []
        bare.removals = []
        var seen = phone.peerView, fresh = DeviceSyncPeerView()
        seen.sent(bare)
        fresh.sent(bare)
        #expect(!seen.needsSend(probe) && fresh.needsSend(probe))

        phone.lockedFolders = ["placelist/"]
        var later = bundle
        later.createdAt = bundle.createdAt.addingTimeInterval(60)
        phone.core.queue(later)
        guard case .merged(let held, _, _) = await phone.core.mergeArrived() else {
            Issue.record("not merged while locked")
            return
        }
        #expect(held.lockedFolders == ["placelist/"] && !held.changed)
        #expect(phone.inboxAtReload == [2] && phone.inbox.isEmpty)
        #expect(phone.core.heldForUnlock.map(\.bundle.createdAt) == [later.createdAt])
    }
}
