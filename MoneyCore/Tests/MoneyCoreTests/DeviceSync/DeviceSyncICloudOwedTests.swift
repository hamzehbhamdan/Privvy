import Foundation
import Testing
@testable import MoneyCore

/// Task 16, fix round 1 (I2, I3, Q1): the iCloud deletes a device still owes (a group's recovery seals, an engine's
/// records from before the update) are kept in its state until iCloud confirms each, through a mode switch and Off,
/// tried only in the account they were owed in, and the person is told after a few failed tries.
@Suite struct DeviceSyncICloudOwedTests {
    static let group = String(repeating: "a", count: 32)
    static let other = String(repeating: "b", count: 32)
    static let engine = "11111111-2222-3333-4444-555555555555"

    /// Owed on failure, kept until confirmed: a failed try keeps both and counts; a confirmed delete (or a record found
    /// already gone, which the transport counts as confirmed) takes only its own item.
    @Test func aDeleteStaysOwedUntilConfirmed() {
        var owed = ICloudOwedDeletes()
        #expect(owed.isEmpty && owed.line == nil)
        owed.owe(sealsOf: Self.group)
        owed.owe(legacyOf: Self.engine)
        #expect(!owed.isEmpty)
        owed.tryFailed()
        #expect(owed.recoverySeals == [Self.group] && owed.legacyEngines == [Self.engine])
        #expect(owed.failedTries == 1)
        owed.deleted(legacyOf: Self.engine)
        #expect(owed.legacyEngines.isEmpty && owed.recoverySeals == [Self.group])
        #expect(owed.failedTries == 0, "a confirmed delete starts the count again")
        owed.deleted(sealsOf: Self.other)
        #expect(owed.recoverySeals == [Self.group], "another group's confirmation isn't this one's")
        owed.deleted(sealsOf: Self.group)
        #expect(owed.isEmpty && owed == ICloudOwedDeletes())
    }

    /// After a few failed tries in a row the person is told, in a plain line, the recovery copy first; nothing is said
    /// before then, nor once nothing is owed.
    @Test func thePersonIsToldAfterAFewFailedTries() {
        var owed = ICloudOwedDeletes()
        owed.owe(legacyOf: Self.engine)
        for _ in 1..<ICloudOwedDeletes.tellAfter { owed.tryFailed() }
        #expect(owed.line == nil)
        owed.tryFailed()
        #expect(owed.line == DeviceSyncWording.oldDataLeftInICloud)
        owed.owe(sealsOf: Self.group)
        #expect(owed.line == DeviceSyncWording.oldRecoveryCopyLeftInICloud)
        owed.deleted(sealsOf: Self.group)
        owed.deleted(legacyOf: Self.engine)
        #expect(owed.line == nil)
    }

    /// The deletes belong to the account they were owed in: the first account they're tried in becomes theirs (or the
    /// one switched from, named at once), another is never asked (it would answer "not there" for records it never
    /// held), and once none is owed, the account is forgotten.
    @Test func deletesAreTriedOnlyInTheirAccount() {
        var owed = ICloudOwedDeletes()
        let empty = owed.mayTry(in: "A")
        #expect(!empty && owed.account == nil, "nothing owed: nothing to try, and no account named")
        owed.owe(sealsOf: Self.group)
        let first = owed.mayTry(in: "A")
        #expect(first && owed.account == "A")
        let another = owed.mayTry(in: "B")
        #expect(!another)
        let again = owed.mayTry(in: "A")
        #expect(again)
        owed.deleted(sealsOf: Self.group)
        #expect(owed.account == nil)

        // An account switch: what Off owes is the old account's, though the new one is signed in when it's tried.
        var switched = ICloudOwedDeletes()
        switched.owe(sealsOf: Self.group)
        switched.owed(in: "old")
        let inNew = switched.mayTry(in: "new")
        #expect(!inNew && switched.account == "old")
        switched.owed(in: "new")
        #expect(switched.account == "old", "an account once named stays theirs")
    }

    /// The key turned on again for the same group: the seals owed from when it was off aren't deleted (they'd take the
    /// new ones, under the same record names).
    @Test func aRecoveryKeyOnAgainWithdrawsItsSealDelete() {
        var owed = ICloudOwedDeletes()
        owed.owe(sealsOf: Self.group)
        owed.owe(sealsOf: Self.other)
        owed.withdraw(sealsOf: Self.group)
        #expect(owed.recoverySeals == [Self.other])
        owed.withdraw(sealsOf: Self.other)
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

        state.iCloudOwed.owe(sealsOf: Self.group)
        state.iCloudOwed.owe(legacyOf: Self.engine)
        _ = state.iCloudOwed.mayTry(in: "A")
        state.iCloudOwed.tryFailed()
        let saved = try JSONDecoder().decode(DeviceSyncState.self, from: try JSONEncoder().encode(state))
        #expect(saved.iCloudOwed == state.iCloudOwed)
        #expect(state.startingOver().iCloudOwed == state.iCloudOwed, "Off keeps what it owes")
        #expect(state.startingOverWithPeer().iCloudOwed == state.iCloudOwed)
        #expect(state.startingOverForAnotherDevice().iCloudOwed == state.iCloudOwed)

        // A newer or damaged value: read as nothing owed, and the rest of the file still loads.
        var json = try #require(try JSONSerialization.jsonObject(with: try JSONEncoder().encode(state)) as? [String: Any])
        let key = try #require(json.keys.first { $0.hasPrefix("iCloudOwed") })
        for odd in ["a newer shape", ["recoverySeals": [1, 2], "failedTries": "three"]] as [Any] {
            json[key] = odd
            let data = try JSONSerialization.data(withJSONObject: json)
            guard case .loaded(let read) = DeviceSyncState.classify({ data }) else {
                Issue.record("an odd owed list failed the state file")
                continue
            }
            #expect(read.deviceID == Self.engine)
            #expect(read.iCloudOwed.recoverySeals.isEmpty && read.iCloudOwed.failedTries == 0)
        }
    }
}
