import Foundation
import Testing
@testable import MoneyCore

/// The coordinator's group steps the app runs as the person asks: Remove, the recovery key and the restore with it.
extension DeviceSyncCoordinatorTests {
    /// A queue that never runs a cycle, so what a step asks for stays pending to be read.
    static func idleQueue(_ d: SimDevice) -> DeviceSyncCycleQueue {
        let q = DeviceSyncCycleQueue(gate: d.core.gate, canRun: { false }, cycle: { _ in })
        d.core.cycles = q
        return q
    }

    /// Remove on the main: a new epoch without the member, saved, then published in iCloud with a send asked for. On a
    /// member it's the main's to do, and nothing changes; the main itself, or a device not in the group, is nothing to
    /// remove.
    @Test func removeMemberSavesAnEpochWithoutItThenPublishesIt() async throws {
        let world = try await DeviceSyncSimulationTests.groupWorld(.iCloud)
        let (phone, mac) = (world.phone, world.mac)
        let before = try #require(world.group(phone))
        let queue = Self.idleQueue(phone)

        #expect(try await mac.core.removeMember(world.identity(phone)) == .notMain)
        #expect(try await phone.core.removeMember(world.identity(phone)) == .nothing)
        #expect(try await phone.core.removeMember(SyncDeviceID(bytes: Data(repeating: 9, count: 16))) == .nothing)
        #expect(world.group(phone) == before && world.group(mac) == before && queue.pending.isEmpty)

        #expect(try await phone.core.removeMember(world.identity(mac)) == .removed)
        let after = try #require(world.group(phone))
        #expect(after.epoch == before.epoch + 1 && after.member(world.identity(mac)) == nil)
        let record = try EpochRecord(decoding: try #require(try phone.keyring.load()?.lastRecord))
        #expect(record.epoch == after.epoch && record.kind == .members)
        #expect(world.cloud.epoch(of: after.groupID) == after.epoch)
        #expect(queue.pending.send && !phone.core.gate.isBusy)
    }

    /// The recovery key on the main in iCloud: a key made and shown changes nothing until its last group of four is
    /// typed back; then the group is rekeyed with it, the new epoch's seals go up and a send is asked for. A wrong last
    /// group changes nothing. Off is a rekey without it, its seals owed for deletion and gone. A member makes no key,
    /// and has nothing to turn off.
    @Test func recoveryKeyChangesTheGroupOnlyOnceConfirmed() async throws {
        let world = try await DeviceSyncSimulationTests.groupWorld(.iCloud)
        let (phone, mac) = (world.phone, world.mac)
        let before = try #require(world.group(phone))
        let queue = Self.idleQueue(phone)
        #expect(throws: DeviceSyncError.notInGroup) { try mac.core.makeRecoveryKey() }

        let key = try phone.core.makeRecoveryKey()
        let wrong = String(key.lastGroup.reversed()) == key.lastGroup ? "ZZZZ" : String(key.lastGroup.reversed())
        #expect(try await !phone.core.confirmRecovery(lastGroup: wrong))
        #expect(world.group(phone) == before && queue.pending.isEmpty && phone.core.pendingRecoveryKey != nil)

        #expect(try await phone.core.confirmRecovery(lastGroup: key.lastGroup))
        let on = try #require(world.group(phone))
        let publicKey = try key.publicKey()
        #expect(on.epoch == before.epoch + 1 && on.recoveryKey == publicKey)
        #expect(try phone.keyring.load()?.recoveryMAC != nil && phone.core.pendingRecoveryKey == nil)
        #expect(phone.core.state?.recoverySealsSaved == DeviceSyncCoordinator.epochName(on))
        #expect(world.cloud.epoch(of: on.groupID) == on.epoch && world.cloud.recovery(of: on.groupID) != nil)
        #expect(queue.pending.send)
        await #expect(throws: DeviceSyncError.notInGroup) { try await phone.core.confirmRecovery(lastGroup: key.lastGroup) }

        let macGroup = world.group(mac)
        await mac.core.turnOffRecovery()
        #expect(world.group(mac) == macGroup)
        phone.heard = []
        await phone.core.turnOffRecovery()
        let off = try #require(world.group(phone))
        #expect(off.epoch == on.epoch + 1 && off.recoveryKey == nil)
        #expect(try phone.keyring.load()?.recoveryMAC == nil)
        #expect(world.cloud.recovery(of: off.groupID) == nil && phone.saved?.iCloudOwed.isEmpty == true)
        #expect(world.cloud.epoch(of: off.groupID) == off.epoch && !phone.core.gate.isBusy)
    }

    /// A restore on a new iPhone, from Off: never with a bank linked here, in a demo, or over a group, and a key that
    /// opens no seal in iCloud changes nothing, and the transport made for it stops. The right key puts the old main's
    /// data and records here (its engine ID carried on), turns iCloud on (its transport kept), merges the Mac's bundle
    /// as the first sync and starts a new group with this device as its main, published; the old group stays in
    /// iCloud. The import's progress shows only while it runs.
    @Test func restoreTakesOverTheOldMainThenStartsANewGroup() async throws {
        let world = try await DeviceSyncSimulationTests.groupWorld(.iCloud)
        let key = try await world.turnOnRecovery()
        try await world.roundTrip()
        let lost = world.phone
        let old = try #require(world.group(lost))
        let device = try SimDevice(label: "iPhone B", role: .phone, deviceID: "sim-phone-b", time: world.time)
        try await device.bootstrap()
        device.setWorld(world)

        device.hasBanksLinkedHere = true
        await #expect(throws: DeviceSyncError.notInGroup) { try await device.core.restore(with: key) }
        device.hasBanksLinkedHere = false
        device.isDemo = true
        await #expect(throws: DeviceSyncError.notInGroup) { try await device.core.restore(with: key) }
        device.isDemo = false
        #expect(device.iCloudStops == 0)
        await #expect(throws: DeviceSyncError.forged) { try await device.core.restore(with: try RecoveryKey.make()) }
        #expect(device.mode == .off && device.saved == nil && world.group(device) == nil && device.inbox.isEmpty)
        #expect(device.iCloudStops == 1)

        let (plan, oldGroup) = try await device.core.restore(with: key)
        #expect(oldGroup == old.groupID && plan.relink.isEmpty)
        #expect(device.saved?.deviceID == lost.deviceID && device.saved?.sessionID != nil)
        #expect(Set(try await device.export().transactions.map(\.id)) == Set(try await lost.export().transactions.map(\.id)))
        #expect(device.mode == .iCloud && device.keptMode == .iCloud && device.core.iCloudRun.fetched)
        #expect(device.iCloudStops == 1)
        #expect(device.saved?.peerDeviceID == world.mac.deviceID && device.saved?.peerBundleAt != nil && device.inbox.isEmpty)
        let new = try #require(world.group(device))
        #expect(new.groupID != old.groupID && new.mainID == world.identity(device) && new.recoveryKey == nil)
        #expect(world.cloud.epoch(of: new.groupID) == new.epoch && world.cloud.epoch(of: old.groupID) == old.epoch)
        #expect(device.core.restoreProgress == nil && !device.core.gate.isBusy && device.takeFailures().isEmpty)
        await #expect(throws: DeviceSyncError.notInGroup) { try await device.core.restore(with: key) }
    }
}
