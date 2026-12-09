import Foundation
import Testing
@testable import MoneyCore

/// Delete all data on the iPhone: each bank is removed at Plaid (which deletes it from the store) before the rest.
/// The records must still hold an owner's removal of every bank, or the Mac keeps its copies for good.
@Suite struct DeviceSyncDeleteAllTests {
    let t = Date(timeIntervalSince1970: 1_800_000_000)

    func phoneWithTwoBanksAndAnImport() async throws -> (StoreActor, DeviceSyncState) {
        let store = StoreActor(modelContainer: try MoneyContainer.make(inMemory: true))
        try await store.bootstrap()
        for (id, name) in [("bank-a", "Test Bank"), ("bank-b", "Test Credit Union")] {
            try await store.upsertItem(Item(id: id, institutionID: "ins_\(id)", institutionName: name, status: .ok))
        }
        try await store.upsertItem(Item(id: "import:phone-1", institutionID: "", institutionName: "Test Statement", status: .ok))
        var state = DeviceSyncState(deviceID: "phone-1", role: .phone)
        state.removals["bank-old"] = ItemRemoval(itemID: "bank-old", removedAt: t, deviceID: "phone-1", byOwner: true)
        return (store, state)
    }

    @Test func banksRemovedAtPlaidStillGetTheirOwnersRemoval() async throws {
        let (store, state) = try await phoneWithTwoBanksAndAnImport()
        let banks = try await store.loadItems().filter { !$0.isImported }
        // As `SyncEngine.removeItem`: the bank leaves the store as it's removed at Plaid.
        let outcome = try await DeviceSyncDeleteAll.run(store: store, banks: banks) { try await store.deleteItem(id: $0) }

        #expect(outcome.deletedEverything)
        #expect(Set(outcome.held.map(\.id)) == ["bank-a", "bank-b", "import:phone-1"])
        #expect(try await store.loadItems().isEmpty)
        let after = outcome.syncState(from: state, now: t.addingTimeInterval(60))
        #expect(Set(after.removals.keys) == ["bank-a", "bank-b", "import:phone-1", "bank-old"])
        #expect(after.removals.values.allSatisfy { $0.isByOwner && $0.deviceID == "phone-1" })
    }

    /// A bank that can't be removed stops it: nothing else is deleted, and the bank removed before it still gets its
    /// owner's removal (it's gone from the store and from Plaid).
    @Test func aBankThatCantBeRemovedStopsItAndTheOnesRemovedAreRecorded() async throws {
        let (store, state) = try await phoneWithTwoBanksAndAnImport()
        let banks = try await store.loadItems().filter { !$0.isImported }.sorted { $0.id < $1.id }
        struct Offline: Error {}
        let outcome = try await DeviceSyncDeleteAll.run(store: store, banks: banks) { id in
            guard id == "bank-a" else { throw Offline() }
            try await store.deleteItem(id: id)
        }

        #expect(!outcome.deletedEverything)
        #expect(outcome.removed == ["bank-a"] && outcome.failed.map(\.id) == ["bank-b"])
        #expect(Set(try await store.loadItems().map(\.id)) == ["bank-b", "import:phone-1"])
        let after = outcome.syncState(from: state, now: t.addingTimeInterval(60))
        #expect(Set(after.removals.keys) == ["bank-a", "bank-old"])
        #expect(after.removals["bank-a"]?.isByOwner == true)
        #expect(after.sessionID == state.sessionID)
    }
}
