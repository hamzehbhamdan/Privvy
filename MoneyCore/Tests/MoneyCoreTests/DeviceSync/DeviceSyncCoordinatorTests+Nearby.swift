import Foundation
import Testing
@testable import MoneyCore

/// The coordinator's Nearby steps, each from a known state to the next.
extension DeviceSyncCoordinatorTests {
    /// The Mac takes the iPhone's bundle over Nearby only under the engine ID and role its hello names, from a member
    /// of its group, joined, and once bound only from that device. One that doesn't decode is dropped; one from a newer
    /// version is dropped and says to update. With sync off nothing is taken.
    @Test func receiveFromPhoneTakesOnlyTheBoundMembersBundle() async throws {
        let world = try await DeviceSyncSimulationTests.groupWorld(.nearby)
        let (phone, mac) = (world.phone, world.mac)
        let data = try await world.build(phone).data
        let hello = NearbySessionHello(deviceID: world.identity(phone), engineID: phone.deviceID, role: .phone)
        let bundle = try #require(await mac.core.receiveFromPhone(hello, data))
        #expect(bundle.deviceID == phone.deviceID && bundle.role == .phone)

        let otherEngine = NearbySessionHello(deviceID: world.identity(phone), engineID: "sim-iphone-b", role: .phone)
        #expect(await mac.core.receiveFromPhone(otherEngine, data) == nil)
        var stranger = bundle
        stranger.deviceID = "sim-iphone-b"
        #expect(!mac.core.takesNearbyBundle(stranger))

        #expect(await mac.core.receiveFromPhone(hello, Data("not a bundle".utf8)) == nil && mac.problem == nil)
        var newer = data
        newer[DeviceSyncCodec.magic.count] = 9
        #expect(await mac.core.receiveFromPhone(hello, newer) == nil && mac.problem == .unsupportedVersion(9))

        let bound = mac.core.state?.peerDeviceID
        #expect(bound == phone.deviceID)
        mac.core.changeOutside { $0.peerDeviceID = "sim-iphone-b" }
        #expect(!mac.core.takesNearbyBundle(bundle))
        mac.core.changeOutside { $0.peerDeviceID = bound }
        #expect(mac.core.takesNearbyBundle(bundle))
        mac.setMode(.off)
        #expect(!mac.core.takesNearbyBundle(bundle))
    }

    /// The Mac lets in the iPhone it's bound to at once, without the gate, and turns away any other, and any device
    /// that isn't an iPhone. Let go by a new code (and no iPhone holding its place), another iPhone is decided behind
    /// the gate: one that bound the Mac while it waited turns it away. With nothing in its way, its binding is decided before the reply: the records
    /// start over for it, saved.
    @Test func admitPhoneLetsInTheBoundPhoneAndDecidesAnotherBehindTheGate() async throws {
        let world = try await DeviceSyncSimulationTests.groupWorld(.nearby)
        let (phone, mac) = (world.phone, world.mac)
        let id = world.identity(phone)
        let bound = NearbySessionHello(deviceID: id, engineID: phone.deviceID, role: .phone)
        let other = NearbySessionHello(deviceID: id, engineID: "sim-iphone-b", role: .phone)
        let session = mac.core.state?.sessionID
        #expect(await mac.core.admitPhone(bound))
        #expect(!(await mac.core.admitPhone(other)))
        #expect(!(await mac.core.admitPhone(NearbySessionHello(deviceID: id, engineID: phone.deviceID, role: .mac))))
        #expect(mac.core.state?.sessionID == session && !mac.core.gate.isBusy)

        mac.core.changeOutside { $0.peerDeviceID = nil }
        mac.core.peerGate.reset()
        #expect(await mac.core.gate.enter())
        let waiting = Task { await mac.core.admitPhone(other) }
        for _ in 0..<1000 where mac.core.gate.waitingCount == 0 { await Task.yield() }
        #expect(mac.core.gate.waitingCount == 1)
        mac.core.changeOutside { $0.peerDeviceID = phone.deviceID }
        mac.core.gate.leave()
        #expect(!(await waiting.value))
        #expect(mac.core.state?.peerDeviceID == phone.deviceID && mac.core.state?.sessionID == session)

        mac.core.changeOutside { $0.peerDeviceID = nil }
        mac.core.peerGate.reset()
        #expect(await mac.core.admitPhone(other))
        #expect(mac.core.state?.sessionID != session && !mac.core.gate.isBusy)
        #expect(same(mac.core.state, mac.saved))
    }

    /// The Mac's reply is its bundle, made in turn behind a running cycle, with its state committed (memory and file
    /// alike) and the bundle handed to the cycle host. A session cancelled while it waits, or sync off, makes nothing.
    @Test func macOutgoingMakesTheReplyInTurnWithTheCycles() async throws {
        let world = try await DeviceSyncSimulationTests.groupWorld(.nearby)
        let mac = world.mac
        #expect(await mac.core.gate.enter())
        let reply = Task { await mac.core.macOutgoing() }
        for _ in 0..<1000 where mac.core.gate.waitingCount == 0 { await Task.yield() }
        #expect(mac.core.gate.waitingCount == 1)
        let writes = mac.version(.state)
        mac.core.gate.leave()
        let data = await reply.value
        #expect(try DeviceSyncCodec.decode(data).deviceID == mac.deviceID)
        #expect(mac.version(.state) > writes && same(mac.core.state, mac.saved) && !mac.core.gate.isBusy)
        #expect(world.built[mac.deviceID]?.last == data)

        #expect(await mac.core.gate.enter())
        let cancelled = Task { await mac.core.macOutgoing() }
        for _ in 0..<1000 where mac.core.gate.waitingCount == 0 { await Task.yield() }
        cancelled.cancel()
        #expect(await cancelled.value.isEmpty)
        mac.core.gate.leave()

        mac.setMode(.off)
        let before = mac.version(.state)
        #expect(await mac.core.macOutgoing().isEmpty && mac.version(.state) == before)
    }
}
