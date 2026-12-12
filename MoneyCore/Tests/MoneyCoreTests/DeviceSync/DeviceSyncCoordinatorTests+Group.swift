import Foundation
import Testing
@testable import MoneyCore

/// The coordinator's group steps the app runs as the person asks: Remove and the recovery key.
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
        #expect(phone.heard.contains(.recoverySealsOwed) && world.cloud.recovery(of: off.groupID) == nil)
        #expect(world.cloud.epoch(of: off.groupID) == off.epoch && !phone.core.gate.isBusy)
    }
}
