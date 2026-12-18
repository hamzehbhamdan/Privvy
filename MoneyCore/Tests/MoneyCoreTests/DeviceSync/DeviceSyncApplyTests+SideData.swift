import Foundation
import Testing
@testable import MoneyCore

/// Every kind of synced value kept outside the store (the shared settings, dismissed suggestions, place lists, saved
/// statement formats) reads the one way: a value, absent, or unreadable (`SyncExtras`: a folder unknown, or locked on
/// a locked iPhone). Whatever the kind, and however its source can't be read (gone, damaged, locked), nothing of it is
/// stamped deleted or sent, nothing the other device sends is written into it, and the other device keeps all of it.
/// Read again, each kind's edits travel as before.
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
                              openingKey: nil, accountID: nil, createdAt: t0)],
        ask: sideAsk(conversation: "05", message: "06", words: "test coffee last month", kind: "spendOn")))

    /// Every kind edited: each value changed, and one key of each kind replaced by another.
    static let everySideDataEdited: [String: Data] = DeviceSyncExtrasCodec.encode(.init(
        settings: .init(backfillPrices: false, compareSP500: true, monthsBack: 12),
        dismissed: ["test bakery"],
        placeLists: ["bakery": .init(title: "Bakery", decisions: ["test bakery": true])],
        templates: [template("02", "Test Bank Savings")],
        layouts: [ValueLayout(id: uuid("04"), name: "Test Pension", markers: ["test pension"], closingKey: "closing value",
                              openingKey: nil, accountID: nil, createdAt: t0)],
        ask: sideAsk(conversation: "07", message: "08", words: "test bakery this year", kind: "topStores")))

    /// An Ask conversation with one question, a learned wording and a rejection.
    static func sideAsk(conversation: String, message: String, words: String, kind: String) -> AskConversations {
        var a = AskConversations()
        a.append(AskChatMessage(id: uuid(message), from: .person, at: t0, text: "How much at test coffee?", turn: "person"),
                 to: uuid(conversation))
        a.learned.learn(words, kind: QuestionKind.named(kind)!, at: t0)
        a.learned.reject(words, kind: QuestionKind.named("spendTotal")!, at: t0)
        return a
    }

    /// How a source can't be read: its values gone or damaged (unknown), or not opened while the phone is locked.
    enum Unreadable: CaseIterable { case gone, damaged, locked }

    /// `kind`'s values on a device whose source of them can't be read: none, or bytes that don't decode.
    static func unreadable(_ kind: String, _ how: Unreadable, in all: [String: Data]) -> [String: Data] {
        var here = all
        for key in all.keys where key.hasPrefix(kind) {
            here[key] = how == .damaged ? Data("{".utf8) : nil
        }
        return here
    }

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
        let here = Self.unreadable(kind, how, in: all)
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

    /// The other way: the Mac edits the kind, and the iPhone that can't read it merges. Nothing is written into the
    /// kind there, the iPhone's next bundle takes nothing of it back (no deletion), and the Mac keeps its edit.
    @Test(arguments: sideDataKinds, Unreadable.allCases)
    func anUnreadableKindTakesNothingInAndSendsNothingBack(kind: String, how: Unreadable) async throws {
        let all = Self.everySideData
        var edited = all.filter { !$0.key.hasPrefix(kind) }
        edited.merge(Self.everySideDataEdited.filter { $0.key.hasPrefix(kind) }) { _, new in new }
        let mac = FakeDevice(store: phonePayload(note: "n"), extras: edited, state: syncedMac(extras: all))
        let sent = try await DeviceSyncApply.prepare(await mac.savedState, io: mac.io, now: t1)
        #expect(sent.bundle.edits.contains { $0.key.hasPrefix(kind) })

        // Locked, the values are kept but can't be read: `FakeDevice` hides them.
        let here = how == .locked ? all : Self.unreadable(kind, how, in: all)
        let phone = FakeDevice(store: phonePayload(note: "n"), extras: here, state: syncedPhone(extras: all))
        if how == .locked { await phone.setLockedFolders([kind]) } else { await phone.setUnknownFolders([kind]) }
        _ = try merged(try await DeviceSyncApply.mergeAndApply(sent.bundle, state: await phone.savedState, io: phone.io,
                                                               now: t2))
        #expect(await phone.extras == here)

        let back = try await DeviceSyncApply.prepare(await phone.savedState, io: phone.io, now: t3)
        #expect(!back.state.stamps.stamps.contains { $0.key.hasPrefix(kind) && $0.value.deleted })
        #expect(!back.bundle.edits.contains { $0.key.hasPrefix(kind) })
        _ = try merged(try await DeviceSyncApply.mergeAndApply(back.bundle, state: await mac.savedState, io: mac.io,
                                                               now: t3))
        #expect(await mac.extras == edited)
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
