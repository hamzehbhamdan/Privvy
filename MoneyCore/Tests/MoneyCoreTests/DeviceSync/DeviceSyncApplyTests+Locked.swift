import Foundation
import Testing
@testable import MoneyCore

/// A locked iPhone (final review I3): the place lists and statement formats live in files that can't be opened until
/// it's unlocked. The cycle runs anyway with those folders locked: nothing in them is read, sent, taken or stamped,
/// and their stamps are kept as they were (never forgotten, never marked deleted), so once the phone is unlocked a
/// newer edit made on the Mac meanwhile still wins. A first sync waits for an unlocked phone, so the undo copy is
/// never made without them.
extension DeviceSyncApplyTests {
    static let coffee = "placelist/coffee"

    /// The iPhone after a first sync with the Mac: one place list, and a setting.
    func syncedPhone(extras: [String: Data]) -> DeviceSyncState {
        var phone = DeviceSyncState(deviceID: "phone-1", role: .phone)
        DeviceSyncApply.observe(&phone, payload: phonePayload(note: "n"), extras: extras, now: Self.t0)
        phone.firstSyncAt = Self.t0
        phone.lastSyncAt = Self.t0
        phone.peerDeviceID = "mac-1"
        return phone
    }

    @Test func aLockedPhoneSyncsTheRestAndKeepsItsListStampsForTheUnlock() async throws {
        let before = [Self.coffee: Data("1".utf8), Self.monthsBack: Data("6".utf8)]
        let phoneState = syncedPhone(extras: before)
        let listStamp = try #require(phoneState.stamps.stamps[Self.coffee])
        let phone = FakeDevice(store: phonePayload(note: "n"), extras: before, state: phoneState)
        await phone.setLockedFolders(["placelist/"])

        // Locked, it sends what it can: nothing of the lists, and no list stamped as deleted.
        let sent = try await DeviceSyncApply.prepare(await phone.savedState, io: phone.io, now: t1)
        #expect(sent.state.stamps.stamps[Self.coffee] == listStamp)
        #expect(!sent.state.stamps.stamps.values.contains { $0.deleted })
        #expect(!sent.bundle.edits.contains { $0.key.hasPrefix("placelist/") })
        #expect(sent.bundle.edits.contains { $0.key == Self.monthsBack })

        // Meanwhile the Mac changed the list and a setting.
        var mac = DeviceSyncState(deviceID: "mac-1", role: .mac)
        DeviceSyncApply.observe(&mac, payload: phonePayload(note: "n"), extras: before, now: Self.t0)
        mac.firstSyncAt = Self.t0
        mac.peerDeviceID = "phone-1"
        let macNow = [Self.coffee: Data("2".utf8), Self.monthsBack: Data("12".utf8)]
        DeviceSyncApply.observe(&mac, payload: phonePayload(note: "n"), extras: macNow, now: t2)
        let macBundle = DeviceSyncBundle.make(payload: phonePayload(note: "n"), state: mac, extras: macNow, now: t2)

        // Merged while locked: the setting comes in; the list is left as it is, its stamp kept, and the merge says the
        // folder was locked (so the app merges this bundle again once it's unlocked).
        let locked = try await DeviceSyncApply.mergeAndApply(macBundle, state: await phone.savedState, io: phone.io, now: t3)
        guard case .merged(let merged) = locked else {
            Issue.record("expected a merge")
            return
        }
        #expect(merged.lockedFolders == ["placelist/"])
        #expect(await phone.extras[Self.monthsBack] == Data("12".utf8))
        #expect(await phone.extras[Self.coffee] == Data("1".utf8))
        #expect(await phone.savedState.stamps.stamps[Self.coffee] == listStamp)
        #expect(await phone.undoSaves == 0)

        // Unlocked: the same bundle merged again. The Mac's newer edit wins; the phone's old value isn't taken for a
        // new edit.
        await phone.setLockedFolders([])
        let open = try await DeviceSyncApply.mergeAndApply(macBundle, state: await phone.savedState, io: phone.io, now: t4)
        guard case .merged(let reopened) = open else {
            Issue.record("expected a merge")
            return
        }
        #expect(reopened.lockedFolders.isEmpty)
        #expect(await phone.extras[Self.coffee] == Data("2".utf8))
        let after = await phone.savedState.stamps.stamps[Self.coffee]
        #expect(after?.deviceID == "mac-1" && after?.editedAt == t2)
        let next = try await DeviceSyncApply.prepare(await phone.savedState, io: phone.io, now: t4.addingTimeInterval(10))
        #expect(next.bundle.edits.first { $0.key == Self.coffee }?.value == Data("2".utf8))
        #expect(next.bundle.edits.first { $0.key == Self.coffee }?.stamp.deviceID == "mac-1")
    }

    @Test func aFirstSyncWaitsForAnUnlockedPhone() async throws {
        let extras = [Self.coffee: Data("1".utf8)]
        let fresh = DeviceSyncState(deviceID: "phone-1", role: .phone)
        let phone = FakeDevice(store: phonePayload(note: "n"), extras: extras, state: fresh)
        await phone.setLockedFolders(["placelist/"])
        var mac = DeviceSyncState(deviceID: "mac-1", role: .mac)
        let macBundle = phoneBundle(macPayload(), state: &mac, extras: [:], now: Self.t0)

        await #expect(throws: DeviceSyncError.filesUnavailable) {
            _ = try await DeviceSyncApply.prepare(await phone.savedState, io: phone.io, now: t1)
        }
        await #expect(throws: DeviceSyncError.filesUnavailable) {
            _ = try await DeviceSyncApply.mergeAndApply(macBundle, state: await phone.savedState, io: phone.io, now: t1)
        }
        #expect(await phone.undoSaves == 0)
        #expect(await phone.storeWrites == 0)
        #expect(await phone.savedState.firstSyncAt == nil)
        #expect(await phone.savedState.stamps.stamps.isEmpty)

        // Unlocked, the first sync goes through, with its undo copy.
        await phone.setLockedFolders([])
        let result = try await DeviceSyncApply.mergeAndApply(macBundle, state: await phone.savedState, io: phone.io, now: t2)
        guard case .merged(let merged) = result else {
            Issue.record("expected a merge")
            return
        }
        #expect(merged.isFirstSync)
        #expect(await phone.undoSaves == 1)
    }

    /// An apply cut short is settled only once the phone is unlocked: settling it while locked would leave the lists'
    /// stamps describing nothing.
    @Test func anApplyCutShortWaitsForTheUnlock() async throws {
        let before = [Self.coffee: Data("1".utf8)]
        let phone = FakeDevice(store: phonePayload(note: "n"), extras: before, state: syncedPhone(extras: before))
        var mac = DeviceSyncState(deviceID: "mac-1", role: .mac)
        DeviceSyncApply.observe(&mac, payload: phonePayload(note: "n"), extras: before, now: Self.t0)
        mac.firstSyncAt = Self.t0
        var changed = phonePayload(note: "n")
        changed.transactions[1].note = "mac note"
        let macBundle = phoneBundle(changed, state: &mac, extras: before, now: t2)
        await phone.stop(at: .deleteJournal)
        _ = try? await DeviceSyncApply.mergeAndApply(macBundle, state: await phone.savedState, io: phone.io, now: t3)
        #expect(await phone.journal != nil)

        await phone.relaunch()
        await phone.setLockedFolders(["placelist/"])
        await #expect(throws: DeviceSyncError.filesUnavailable) {
            _ = try await DeviceSyncApply.recover(await phone.savedState, io: phone.io)
        }
        #expect(await phone.journal != nil)

        await phone.setLockedFolders([])
        let settled = try await DeviceSyncApply.recover(await phone.savedState, io: phone.io)
        #expect(await phone.journal == nil)
        #expect(settled.stamps.stamps[Self.coffee] != nil)
    }
}
