import Foundation
import Testing
@testable import MoneyCore

/// The coordinator's steps one at a time, each from a known state to the next, on the simulation's devices (their
/// files, keyrings and clocks in memory).
@MainActor
struct DeviceSyncCoordinatorTests {
    /// A device that may lead and has no group starts one: its state is made with its engine ID, it gets an identity,
    /// and it's the only member and the main of epoch 1, with a signer and no recovery key, all in one keyring save.
    /// Run again, nothing changes. A device that can't hold the bank links makes its state and waits to be added.
    @Test func createGroupIfLeadingMakesTheLeaderTheMainOfANewGroup() throws {
        let time = SimTime()
        let phone = try SimDevice(label: "iPhone A", role: .phone, deviceID: "sim-iphone-a", time: time)
        #expect(phone.saved == nil)

        try phone.createGroupIfLeading()
        #expect(phone.saved?.deviceID == "sim-iphone-a")
        let k = try #require(try phone.keyring.load())
        let g = try #require(k.group)
        #expect(g.epoch == 1)
        #expect(g.mainID == k.identity.deviceID)
        #expect(g.members.map(\.deviceID) == [k.identity.deviceID])
        let me = try #require(g.members.first)
        #expect(me.engineID == "sim-iphone-a" && me.name == "iPhone A" && me.role == .phone)
        #expect(me.joinedAt == time.clock)
        #expect(g.recoveryKey == nil)
        #expect(k.signer != nil && k.recoveryMAC == nil && k.lastRecord != nil)
        #expect(phone.core.keyring?.group?.groupID == g.groupID)
        #expect(phone.identities == 1 && phone.signers == 1)

        try phone.createGroupIfLeading()
        #expect(try phone.keyring.load()?.group?.groupID == g.groupID)
        #expect(phone.identities == 1 && phone.signers == 1)

        let mac = try SimDevice(label: "Mac A", role: .mac, deviceID: "sim-mac-a", time: time)
        try mac.createGroupIfLeading()
        #expect(mac.saved?.deviceID == "sim-mac-a")
        #expect(try mac.keyring.load()?.group == nil)
        #expect(mac.identities == 0 && mac.signers == 0)
    }
}
