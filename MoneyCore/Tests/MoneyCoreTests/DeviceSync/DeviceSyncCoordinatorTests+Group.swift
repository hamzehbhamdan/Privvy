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
}
