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

    /// A bank whose sync is under way (the background refresh holds its claim) refuses its removal, as
    /// `SyncEngine.removeItem` does: nothing else is deleted, and the message says it was syncing, not that it couldn't
    /// be reached.
    @Test func aBankThatIsSyncingStopsItAndSaysSo() async throws {
        let (store, _) = try await phoneWithTwoBanksAndAnImport()
        let banks = try await store.loadItems().filter { !$0.isImported }.sorted { $0.id < $1.id }
        #expect(await store.beginItemSync("bank-b", mode: .light) == nil)
        let outcome = try await DeviceSyncDeleteAll.run(store: store, banks: banks) { id in
            if let holder = await store.beginItemSync(id, mode: .full) { throw SyncError.alreadySyncing(background: holder == .light) }
            defer { Task { await store.endItemSync(id) } }
            try await store.deleteItem(id: id)
        }

        #expect(!outcome.deletedEverything)
        #expect(outcome.removed == ["bank-a"] && outcome.failed.map(\.id) == ["bank-b"] && outcome.syncing == ["bank-b"])
        #expect(Set(try await store.loadItems().map(\.id)) == ["bank-b", "import:phone-1"])
        #expect(DeviceSyncWording.banksNotDisconnected(outcome)
            == "Test Credit Union was syncing. Nothing was deleted. Try again when it finishes.")
    }

    /// What Delete all data says when banks are left: unreachable, syncing, or both.
    @Test func banksLeftAreNamedByWhy() {
        let a = Item(id: "bank-a", institutionName: "Test Bank"), b = Item(id: "bank-b", institutionName: "Test Credit Union")
        func outcome(_ failed: [Item], syncing: Set<String>) -> DeviceSyncDeleteAll {
            DeviceSyncDeleteAll(held: [a, b], removed: [], failed: failed, syncing: syncing, storeError: nil)
        }
        #expect(DeviceSyncWording.banksNotDisconnected(outcome([a, b], syncing: []))
            == "Couldn't disconnect Test Bank, Test Credit Union. Nothing was deleted. Try again when you're online.")
        #expect(DeviceSyncWording.banksNotDisconnected(outcome([a, b], syncing: ["bank-a", "bank-b"]))
            == "Test Bank, Test Credit Union were syncing. Nothing was deleted. Try again when they finish.")
        #expect(DeviceSyncWording.banksNotDisconnected(outcome([a, b], syncing: ["bank-b"]))
            == "Couldn't disconnect Test Bank. Test Credit Union was syncing. Nothing was deleted. "
            + "Try again when you're online and the sync has finished.")
    }

    /// A bank this device has no sign-in for (final review I2): the iPhone's banks on a Mac whose sync was turned off,
    /// or on one that was undone. They're local copies: deleted from the store with the rest, never removed at Plaid,
    /// so Delete all data works with no Plaid keys on the Mac. A bank linked here is still removed at Plaid first.
    @Test func banksWithoutASignInHereAreLocalCopiesDeletedWithTheRest() async throws {
        let store = StoreActor(modelContainer: try MoneyContainer.make(inMemory: true))
        try await store.bootstrap()
        for (id, name) in [("bank-a", "Test Bank"), ("bank-b", "Test Credit Union"), ("bank-mine", "Test Savings")] {
            try await store.upsertItem(Item(id: id, institutionID: "ins_\(id)", institutionName: name, status: .ok))
        }
        try await store.upsertItem(Item(id: "import:mac-1", institutionID: "", institutionName: "Test Statement", status: .ok))
        let items = try await store.loadItems()

        // A Mac with sync off and no Plaid keys: the iPhone's copies have no sign-in here.
        #expect(DeviceSyncDeleteAll.banksToDisconnect(items, linkedHere: { _ in false }).isEmpty)
        let none = try await DeviceSyncDeleteAll.run(store: store, banks: []) { _ in
            Issue.record("nothing should be removed at Plaid")
        }
        #expect(none.deletedEverything)
        #expect(try await store.loadItems().isEmpty)

        // One linked here: only that one is removed at Plaid; imports never are.
        let linked = DeviceSyncDeleteAll.banksToDisconnect(items, linkedHere: { $0 == "bank-mine" })
        #expect(linked.map(\.id) == ["bank-mine"])
    }
}
