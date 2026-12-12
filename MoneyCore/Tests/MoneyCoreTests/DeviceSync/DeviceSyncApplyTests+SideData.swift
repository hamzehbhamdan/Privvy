import Foundation
import Testing
@testable import MoneyCore

/// Every kind of synced value kept outside the store (the shared settings, dismissed suggestions, place lists, saved
/// statement formats) reads the one way: a value, absent, or unreadable (`SyncExtras`: a folder unknown, or locked on
/// a locked iPhone). Whatever the kind, and however its source can't be read (gone, damaged, locked), nothing of it is
/// stamped deleted or sent, and the other device keeps all of it. Read again, each kind's edits travel as before.
extension DeviceSyncApplyTests {
    /// The prefix each kind's keys start with: the shared settings, then the folders.
    static let sideDataKinds = ["setting/"] + EditKeys.extraFolders

    /// One of every kind, as the app's `collect` would hand it over.
    static let everySideData: [String: Data] = DeviceSyncExtrasCodec.encode(.init(
        settings: .init(backfillPrices: true, compareSP500: false, monthsBack: 6),
        dismissed: ["test coffee"],
        placeLists: ["coffee": .init(title: "Coffee", decisions: ["test coffee": true, "test bakery": false])],
        templates: [template("01", "Test Bank Checking")],
        layouts: [ValueLayout(id: uuid("03"), name: "Test Retirement", markers: ["test plan"], closingKey: "ending balance",
                              openingKey: nil, accountID: nil, createdAt: t0)]))

    /// How a source can't be read: its values gone or damaged (unknown), or not opened while the phone is locked.
    enum Unreadable: CaseIterable { case gone, damaged, locked }

    @Test func everyKindOfSideDataIsCovered() {
        // Each value belongs to one kind, and every kind has a value here, so the tests below cover them all.
        let kinds = Self.everySideData.keys.map { key in Self.sideDataKinds.filter { key.hasPrefix($0) } }
        #expect(kinds.allSatisfy { $0.count == 1 })
        #expect(Set(kinds.flatMap(\.self)) == Set(Self.sideDataKinds))
        #expect(Self.everySideData.keys.allSatisfy(EditKeys.isAllowedExtra))
    }

    @Test(arguments: sideDataKinds, Unreadable.allCases)
    func anUnreadableKindIsNeverDeletedOnEitherDevice(kind: String, how: Unreadable) async throws {
        let all = Self.everySideData
        let theirs = all.filter { $0.key.hasPrefix(kind) }
        var here = all
        switch how {
        case .gone, .locked: for key in theirs.keys { here[key] = nil }
        case .damaged: for key in theirs.keys { here[key] = Data("{".utf8) }
        }
        let phone = FakeDevice(store: phonePayload(note: "n"), extras: here, state: syncedPhone(extras: all))
        if how == .locked { await phone.setLockedFolders([kind]) } else { await phone.setUnknownFolders([kind]) }

        let sent = try await DeviceSyncApply.prepare(await phone.savedState, io: phone.io, now: t1)
        #expect(!sent.state.stamps.stamps.contains { $0.key.hasPrefix(kind) && $0.value.deleted })
        #expect(!sent.bundle.edits.contains { $0.key.hasPrefix(kind) })

        let mac = FakeDevice(store: phonePayload(note: "n"), extras: all, state: syncedMac(extras: all))
        _ = try merged(try await DeviceSyncApply.mergeAndApply(sent.bundle, state: await mac.savedState, io: mac.io,
                                                               now: t2))
        #expect(await mac.extras == all)
    }

    @Test(arguments: sideDataKinds)
    func eachKindRoundTripsAndItsEditsTravel(kind: String) async throws {
        let all = Self.everySideData
        // The codec gives back the bytes it made, so collecting right after applying changes nothing.
        let theirs = all.filter { $0.key.hasPrefix(kind) }
        #expect(DeviceSyncExtrasCodec.encode(DeviceSyncExtrasCodec.decode(theirs)) == theirs)

        // The iPhone drops this kind's values: the Mac drops them too.
        let phone = FakeDevice(store: phonePayload(note: "n"), extras: all.filter { !$0.key.hasPrefix(kind) },
                               state: syncedPhone(extras: all))
        let sent = try await DeviceSyncApply.prepare(await phone.savedState, io: phone.io, now: t1)
        #expect(Set(sent.bundle.edits.filter { $0.key.hasPrefix(kind) }.map(\.key)) == Set(theirs.keys))
        let mac = FakeDevice(store: phonePayload(note: "n"), extras: all, state: syncedMac(extras: all))
        _ = try merged(try await DeviceSyncApply.mergeAndApply(sent.bundle, state: await mac.savedState, io: mac.io,
                                                               now: t2))
        #expect(await mac.extras == all.filter { !$0.key.hasPrefix(kind) })
    }
}
