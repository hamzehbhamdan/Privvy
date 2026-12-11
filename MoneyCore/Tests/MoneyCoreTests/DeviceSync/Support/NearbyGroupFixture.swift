import CryptoKit
import Foundation
@testable import MoneyCore

/// Identities made once for every Nearby test: an X-Wing key per device is the slow part of a group, and no test needs a
/// fresh one. Nothing here is secret; it is all made for tests.
enum NearbyFixtureParts {
    struct Parts: Sendable {
        let phone: SyncMember
        let mac: SyncMember
        /// A second iPhone-role member, for the key-layer tests of a group of three.
        let third: SyncMember
        let mainKey: MainPublicKey
    }

    static let parts: Parts = {
        func member(_ role: DeviceRole, _ engineID: String) -> SyncMember {
            // swiftlint:disable:next force_try
            let identity = try! DeviceIdentity.make()
            return SyncMember(deviceID: identity.deviceID, engineID: engineID, name: engineID, role: role,
                              publicKey: identity.publicKey, joinedAt: Date(timeIntervalSince1970: 1_800_000_000))
        }
        // swiftlint:disable:next force_try
        return Parts(phone: member(.phone, "phone-engine"), mac: member(.mac, "mac-engine"),
                     third: member(.phone, "third-engine"), mainKey: try! MainSigner.make().publicKey)
    }()
}

extension SyncGroup {
    /// A valid group of one member (the main) with exactly this sync key and epoch, built with the internal initializer.
    static func fixture(syncKey: Data, epoch: UInt32) throws -> SyncGroup {
        let parts = NearbyFixtureParts.parts
        return SyncGroup(groupID: Data(repeating: 0x10, count: 16), syncKey: SymmetricKey(data: syncKey), epoch: epoch,
                         members: [parts.phone], mainID: parts.phone.deviceID, mainKey: parts.mainKey, recoveryKey: nil,
                         serviceName: "ABCDEFGHJKMN")
    }
}

/// A group of an iPhone and a Mac (and, when asked, a third member) at one epoch, with the keys and hellos Nearby
/// uses, and ways to make the groups a wrong peer would hold.
struct NearbyDuo: Sendable {
    let group: SyncGroup
    let phone = NearbyFixtureParts.parts.phone
    let mac = NearbyFixtureParts.parts.mac
    let third = NearbyFixtureParts.parts.third

    var keys: NearbySessionKeys { NearbySessionKeys(group: group) }
    var phoneHello: NearbySessionHello { Self.hello(phone) }
    var macHello: NearbySessionHello { Self.hello(mac) }
    var thirdHello: NearbySessionHello { Self.hello(third) }

    static func hello(_ member: SyncMember) -> NearbySessionHello {
        NearbySessionHello(deviceID: member.deviceID, engineID: member.engineID, role: member.role)
    }

    /// The iPhone is the main. A group with `withThird` has three members.
    static func make(epoch: UInt32 = 3, syncKey: Data = NearbyDuo.randomKey(), groupID: Data = NearbyDuo.randomID(),
                     serviceName: String = "ABCDEFGHJKMN", withThird: Bool = false) -> NearbyDuo {
        let parts = NearbyFixtureParts.parts
        let members = ([parts.phone, parts.mac] + (withThird ? [parts.third] : [])).sorted { $0.deviceID < $1.deviceID }
        return NearbyDuo(group: SyncGroup(groupID: groupID, syncKey: SymmetricKey(data: syncKey), epoch: epoch,
                                          members: members, mainID: parts.phone.deviceID, mainKey: parts.mainKey,
                                          recoveryKey: nil, serviceName: serviceName))
    }

    /// The same group and members at another epoch, with another key (a rekey) or the same one.
    func at(epoch: UInt32, syncKey: Data? = nil) -> NearbyDuo {
        NearbyDuo(group: SyncGroup(groupID: group.groupID,
                                   syncKey: syncKey.map { SymmetricKey(data: $0) } ?? group.syncKey, epoch: epoch,
                                   members: group.members, mainID: group.mainID, mainKey: group.mainKey,
                                   recoveryKey: nil, serviceName: group.serviceName))
    }

    /// Another group with the same members: its own ID, key and service name.
    func otherGroup() -> NearbyDuo {
        .make(epoch: group.epoch, serviceName: "MNKJHGFEDCBA", withThird: group.members.count == 3)
    }

    static func randomKey() -> Data { Data((0..<32).map { _ in UInt8.random(in: 0...255) }) }
    static func randomID() -> Data { Data((0..<16).map { _ in UInt8.random(in: 0...255) }) }
}
