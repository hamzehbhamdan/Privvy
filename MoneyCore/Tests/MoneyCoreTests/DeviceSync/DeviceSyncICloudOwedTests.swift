import Foundation
import Testing
@testable import MoneyCore

/// Task 16, fix round 1 (I2, I3, Q1, Q2): the iCloud deletes a device still owes (a group's recovery seals, an engine's
/// records from before the update) are kept in its state until iCloud confirms each, through a mode switch and Off.
/// Each is owed in an account and is tried, and confirmed, only there; the person is told at once when it waits in
/// another account, and after a few failed tries otherwise.
@Suite struct DeviceSyncICloudOwedTests {
    typealias Item = ICloudOwedDeletes.Item
    static let group = String(repeating: "a", count: 32)
    static let other = String(repeating: "b", count: 32)
    static let engine = "11111111-2222-3333-4444-555555555555"

    /// Owed on failure, kept until confirmed: a failed try keeps both and counts; a confirmed delete (or a record found
    /// already gone, which the transport counts as confirmed) takes only its own item.
    @Test func aDeleteStaysOwedUntilConfirmed() {
        var owed = ICloudOwedDeletes()
        #expect(owed.isEmpty && owed.line == nil)
        owed.owe(.recoverySeals, Self.group, in: "A")
        owed.owe(.legacyRecords, Self.engine, in: "A")
        #expect(!owed.isEmpty)
        owed.tryFailed()
        #expect(owed.recoverySeals == [Self.group] && owed.legacyEngines == [Self.engine])
        #expect(owed.failedTries == 1)
        owed.confirmed(Item(kind: .legacyRecords, id: Self.engine, account: "A"))
        #expect(owed.legacyEngines.isEmpty && owed.recoverySeals == [Self.group])
        #expect(owed.failedTries == 0, "a confirmed delete starts the count again")
        owed.confirmed(Item(kind: .recoverySeals, id: Self.other, account: "A"))
        #expect(owed.recoverySeals == [Self.group], "another group's confirmation isn't this one's")
        owed.confirmed(Item(kind: .recoverySeals, id: Self.group, account: "A"))
        #expect(owed.isEmpty && owed == ICloudOwedDeletes())
    }

    /// After a few failed tries in a row the person is told, in a plain line, the recovery copy first; nothing is said
    /// before then, nor once nothing is owed.
    @Test func thePersonIsToldAfterAFewFailedTries() {
        var owed = ICloudOwedDeletes()
        owed.owe(.legacyRecords, Self.engine, in: "A")
        for _ in 1..<ICloudOwedDeletes.tellAfter { owed.tryFailed() }
        #expect(owed.line == nil)
        owed.tryFailed()
        #expect(owed.line == DeviceSyncWording.oldDataLeftInICloud)
        owed.owe(.recoverySeals, Self.group, in: "A")
        #expect(owed.line == DeviceSyncWording.oldRecoveryCopyLeftInICloud)
        for item in owed.items { owed.confirmed(item) }
        #expect(owed.line == nil)
    }

    /// Q2: an item owed in account A is tried, and confirmed, only in A. Signed in to B, it isn't even tried, B's "not
    /// there" never confirms it, it stays owed, and the person is told at once to sign back in to it (retrying won't
    /// help). Back in A, it goes.
    @Test func anItemOwedInOneAccountIsNeverConfirmedByAnother() {
        var owed = ICloudOwedDeletes()
        owed.owe(.recoverySeals, Self.group, in: "A")
        let item = Item(kind: .recoverySeals, id: Self.group, account: "A")
        #expect(owed.toTry(in: "B").isEmpty)
        #expect(!ICloudOwedDeletes.confirms(item, in: "B", found: false))
        #expect(!ICloudOwedDeletes.confirms(item, in: "B", found: true))
        #expect(owed.items == [item])
        #expect(owed.line == DeviceSyncWording.oldRecoveryCopyInAnotherAccount)

        owed.owe(.legacyRecords, Self.engine, in: "B")
        #expect(owed.toTry(in: "B") == [Item(kind: .legacyRecords, id: Self.engine, account: "B")])
        #expect(owed.line == DeviceSyncWording.oldRecoveryCopyInAnotherAccount, "the recovery copy first")

        #expect(owed.toTry(in: "A") == [item])
        #expect(owed.line == DeviceSyncWording.oldDataInAnotherAccount)
        #expect(ICloudOwedDeletes.confirms(item, in: "A", found: false), "gone in its own account counts")
        owed.confirmed(item)
        #expect(owed.recoverySeals.isEmpty && owed.legacyEngines == [Self.engine])
    }

    /// Q2: an item owed in no known account is tried in whichever account is signed in, but a "not found" there never
    /// confirms it: it stays owed, and the account never becomes its own. Only records found and deleted there do.
    @Test func anItemOwedInNoKnownAccountIsNotDroppedByNotFound() {
        var owed = ICloudOwedDeletes()
        owed.owe(.legacyRecords, Self.engine, in: nil)
        let item = Item(kind: .legacyRecords, id: Self.engine, account: nil)
        #expect(owed.toTry(in: "B") == [item])
        #expect(!ICloudOwedDeletes.confirms(item, in: "B", found: false))
        owed.tryFailed()
        #expect(owed.items == [item], "a newly reached account adopted it")
        #expect(owed.toTry(in: "C") == [item], "still owed in no known account")
        #expect(ICloudOwedDeletes.confirms(item, in: "C", found: true))
        owed.confirmed(item)
        #expect(owed.isEmpty)
    }

    /// Owed with no account named (no switch or sign-out), the caller passes the one this device last synced in; that
    /// account changes only when it's used.
    @Test func theAccountSyncedInIsKept() {
        var owed = ICloudOwedDeletes()
        #expect(owed.lastAccount == nil)
        owed.usedAccount("A")
        owed.owe(.recoverySeals, Self.group, in: owed.lastAccount)
        #expect(owed.items.first?.account == "A")
        owed.usedAccount("B")
        #expect(owed.items.first?.account == "A", "a later account doesn't move what's owed")
        for item in owed.items { owed.confirmed(item) }
        #expect(owed.lastAccount == "B", "the account synced in outlives the list")
    }

    /// The key turned on again for the same group in this account: the seals owed there from when it was off aren't
    /// deleted (they'd take the new ones, under the same record names). Seals owed in another account still go.
    @Test func aRecoveryKeyOnAgainWithdrawsItsSealDelete() {
        var owed = ICloudOwedDeletes()
        owed.owe(.recoverySeals, Self.group, in: "A")
        owed.owe(.recoverySeals, Self.group, in: "old")
        owed.owe(.recoverySeals, Self.other, in: "A")
        owed.withdraw(sealsOf: Self.group, in: "A")
        #expect(owed.items == [Item(kind: .recoverySeals, id: Self.group, account: "old"),
                               Item(kind: .recoverySeals, id: Self.other, account: "A")])
        owed.withdraw(sealsOf: Self.other, in: "A")
        owed.withdraw(sealsOf: Self.group, in: "old")
        #expect(owed.isEmpty)
    }

    /// Kept across a mode switch (the state isn't reset), Off and every other start-over, and through a save; an older
    /// state file has none, and a value that doesn't read is left empty without failing the file.
    @Test func theOwedListOutlivesOffAndReadsLeniently() throws {
        var state = DeviceSyncState(deviceID: Self.engine, role: .phone)
        #expect(state.iCloudOwed.isEmpty)
        let older = try JSONEncoder().encode(state)
        #expect(!String(decoding: older, as: UTF8.self).contains("iCloudOwed"), "nothing owed writes nothing")
        #expect(try JSONDecoder().decode(DeviceSyncState.self, from: older).iCloudOwed.isEmpty)

        state.iCloudOwed.usedAccount("A")
        state.iCloudOwed.owe(.recoverySeals, Self.group, in: "old")
        state.iCloudOwed.owe(.legacyRecords, Self.engine, in: nil)
        _ = state.iCloudOwed.toTry(in: "A")
        state.iCloudOwed.tryFailed()
        let saved = try JSONDecoder().decode(DeviceSyncState.self, from: try JSONEncoder().encode(state))
        #expect(saved.iCloudOwed == state.iCloudOwed)
        #expect(saved.iCloudOwed.elsewhere == [.recoverySeals])
        #expect(state.startingOver().iCloudOwed == state.iCloudOwed, "Off keeps what it owes")
        #expect(state.startingOverWithPeer().iCloudOwed == state.iCloudOwed)
        #expect(state.startingOverForAnotherDevice().iCloudOwed == state.iCloudOwed)

        // A newer or damaged value: read as nothing owed, and the rest of the file still loads.
        var json = try #require(try JSONSerialization.jsonObject(with: try JSONEncoder().encode(state)) as? [String: Any])
        let key = try #require(json.keys.first { $0.hasPrefix("iCloudOwed") })
        for odd in ["a newer shape", ["items": [1, 2], "failedTries": "three"]] as [Any] {
            json[key] = odd
            let data = try JSONSerialization.data(withJSONObject: json)
            guard case .loaded(let read) = DeviceSyncState.classify({ data }) else {
                Issue.record("an odd owed list failed the state file")
                continue
            }
            #expect(read.deviceID == Self.engine)
            #expect(read.iCloudOwed.isEmpty && read.iCloudOwed.failedTries == 0)
        }
        // One item of a kind from a newer version is skipped; the others are kept.
        var owedJSON = try #require(try JSONSerialization.jsonObject(with: try JSONEncoder().encode(state.iCloudOwed))
            as? [String: Any])
        var items = try #require(owedJSON["items"] as? [Any])
        items.append(["kind": "somethingNewer", "id": "x"])
        owedJSON["items"] = items
        let read = try JSONDecoder().decode(ICloudOwedDeletes.self,
                                            from: try JSONSerialization.data(withJSONObject: owedJSON))
        #expect(read.items == state.iCloudOwed.items)
    }
}
