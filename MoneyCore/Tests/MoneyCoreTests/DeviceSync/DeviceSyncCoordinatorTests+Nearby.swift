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
}
