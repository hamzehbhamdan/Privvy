import CryptoKit
import Foundation
import Security
import Testing
@testable import MoneyCore

/// The trust model: each device's identity key, the main device's hybrid signer, the group and the signed epoch records
/// only the main can make, and the keyring that keeps them on the device. "Main" is a role, never a platform.
@Suite struct DeviceSyncKeysTests {
    let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    /// A device: its identity, and the member it joins as.
    struct Device {
        let identity: DeviceIdentity
        let member: SyncMember
        var id: SyncDeviceID { identity.deviceID }
    }

    static func device(_ name: String, _ role: DeviceRole) throws -> Device {
        let identity = try DeviceIdentity.make()
        let member = SyncMember(deviceID: identity.deviceID, engineID: UUID().uuidString, name: name, role: role,
                                publicKey: identity.publicKey, joinedAt: Date(timeIntervalSince1970: 1_800_000_000))
        return Device(identity: identity, member: member)
    }

    /// The record as its bytes and back, as every other device receives it.
    static func delivered(_ record: EpochRecord) throws -> EpochRecord {
        try EpochRecord(decoding: record.encoded())
    }

    /// The record's bytes before the signature, signed again by `signer`: what a member forging a record would send.
    static func resigned(_ record: EpochRecord, by signer: MainSigner) throws -> EpochRecord {
        try resigned(record.encoded(), by: signer)
    }

    static func resigned(_ bytes: Data, by signer: MainSigner) throws -> EpochRecord {
        let body = Data(bytes.prefix(bytes.count - 3309 - 64))
        let s = try signer.sign(body)
        return try EpochRecord(decoding: body + s.mldsa + s.ed25519)
    }

    static func flipped(_ data: Data, at index: Int) -> Data {
        var bytes = [UInt8](data)
        bytes[index] ^= 0x01
        return Data(bytes)
    }

    /// A main (`a`, the iPhone) and a member (`b`, the Mac) at epoch 2: what most tests start from.
    struct Pair {
        let a: Device, b: Device
        let signer: MainSigner
        let a2: SyncGroup, r2: EpochRecord
        let b2: SyncGroup
    }

    func pair() throws -> Pair {
        let a = try Self.device("Jordan's iPhone", .phone), b = try Self.device("Jordan's MacBook Pro", .mac)
        let signer = try MainSigner.make()
        let (a1, _) = try SyncGroup.create(me: a.member, signer: signer, now: t0)
        let (a2, r2) = try a1.adding(b.member, signer: signer, now: t0 + 60)
        let b2 = try SyncGroup.join(Self.delivered(r2), mainKey: signer.publicKey, identity: b.identity)
        return Pair(a: a, b: b, signer: signer, a2: a2, r2: r2, b2: b2)
    }

    // MARK: Known answer

    @Test func epochHeaderKnownAnswer() throws {
        let r = try EpochRecord.headerBytes(kind: .members, groupID: Data(repeating: 0x10, count: 16), epoch: 7,
                                            mainID: SyncDeviceID(bytes: Data(repeating: 0x20, count: 16)),
                                            createdAt: Date(timeIntervalSince1970: 1_800_000_000))
        #expect(r.hex == "4653453202" + "01" + String(repeating: "10", count: 16) + "00000007"
                       + String(repeating: "20", count: 16) + "000000006b49d200")
    }

    // MARK: Device IDs, keys and signatures

    @Test func deviceIDIsSixteenOpaqueBytes() throws {
        let a = SyncDeviceID.random(), b = SyncDeviceID.random()
        #expect(a.bytes.count == 16 && a != b)
        #expect(a.hex.count == 32 && a.hex.allSatisfy { "0123456789abcdef".contains($0) })
        #expect(throws: DeviceSyncError.malformed) { try SyncDeviceID(bytes: Data(count: 15)) }
        #expect(throws: DeviceSyncError.malformed) { try SyncDeviceID(bytes: Data(count: 17)) }

        // Ordered byte by byte, as the group sorts its members.
        let low = try SyncDeviceID(bytes: Data(repeating: 0x00, count: 15) + [0xFF])
        let high = try SyncDeviceID(bytes: Data([0x01]) + Data(repeating: 0x00, count: 15))
        #expect(low < high && !(high < low))
        #expect(low.hex == String(repeating: "00", count: 15) + "ff")
        // A slice reads as its own 16 bytes.
        let slice = Data(0..<32).suffix(16)
        #expect(try SyncDeviceID(bytes: slice) == SyncDeviceID(bytes: Data(16..<32)))
    }

    @Test func deviceIdentitySeedRoundTrip() throws {
        let identity = try DeviceIdentity.make()
        #expect(identity.publicKey.count == 1216)
        #expect(identity.seed.count == 32)
        #expect(try identity.privateKey().publicKey.rawRepresentation == identity.publicKey)

        let back = try SyncKeyring(decoding: SyncKeyring(identity: identity).encoded()).identity
        #expect(back.deviceID == identity.deviceID)
        #expect(back.publicKey == identity.publicKey)
        #expect(back.publicKey.count == 1216)

        // The key it rebuilds from the seed opens what was sealed to the original.
        let info = Data("identity test".utf8)
        let sealed = try SyncCrypto.seal(Data("hello".utf8), to: identity.privateKey().publicKey, info: info, macKey: nil)
        #expect(try SyncCrypto.open(sealed, with: back.privateKey(), info: info, macKey: nil) == Data("hello".utf8))

        // Two identities never share a device ID or a key.
        let other = try DeviceIdentity.make()
        #expect(other.deviceID != identity.deviceID && other.publicKey != identity.publicKey)
    }

    @Test func hybridSignatureNeedsBoth() throws {
        let signer = try MainSigner.make()
        let key = signer.publicKey
        #expect(key.mldsa.count == 1952 && key.ed25519.count == 32)
        let message = Data("epoch 7".utf8)
        let s = try signer.sign(message)
        #expect(s.mldsa.count == 3309 && s.ed25519.count == 64)
        #expect(key.isValid(s, for: message))

        // A valid ML-DSA signature with a corrupted Ed25519 one, and the other way round: both invalid.
        #expect(!key.isValid(HybridSignature(mldsa: s.mldsa, ed25519: Self.flipped(s.ed25519, at: 10)), for: message))
        #expect(!key.isValid(HybridSignature(mldsa: Self.flipped(s.mldsa, at: 100), ed25519: s.ed25519), for: message))

        // Half of it from another signer is no better.
        let o = try MainSigner.make().sign(message)
        #expect(!key.isValid(HybridSignature(mldsa: s.mldsa, ed25519: o.ed25519), for: message))
        #expect(!key.isValid(HybridSignature(mldsa: o.mldsa, ed25519: s.ed25519), for: message))

        // Another message, a short signature or a short key never verify.
        #expect(!key.isValid(s, for: Data("epoch 8".utf8)))
        #expect(!key.isValid(HybridSignature(mldsa: Data(s.mldsa.prefix(3308)), ed25519: s.ed25519), for: message))
        #expect(!key.isValid(HybridSignature(mldsa: s.mldsa, ed25519: Data(s.ed25519.prefix(63))), for: message))
        #expect(!MainPublicKey(mldsa: key.mldsa, ed25519: Data(key.ed25519.prefix(31))).isValid(s, for: message))

        // A signer rebuilt from its seeds has the same key and still signs.
        let back = try #require(try SyncKeyring(decoding: SyncKeyring(identity: DeviceIdentity.make(), signer: signer)
            .encoded()).signer)
        #expect(back.publicKey == key)
        #expect(key.isValid(try back.sign(message), for: message))
    }

    // MARK: Members

    @Test func memberNameIsTrimmedAtACharacterBoundary() throws {
        let identity = try DeviceIdentity.make()
        let long = String(repeating: "Jordan’s 👨‍👩‍👧‍👦 MacBook Pro 🇯🇴 ", count: 6)
        #expect(long.utf8.count > 128)
        let m = SyncMember(deviceID: identity.deviceID, engineID: "engine", name: long, role: .mac,
                           publicKey: identity.publicKey, joinedAt: t0)
        #expect(m.name.utf8.count <= 128)
        #expect(!m.name.isEmpty && long.hasPrefix(m.name))
        // Cut between characters, as late as fits: the next whole character wouldn't have.
        let next = long[long.index(long.startIndex, offsetBy: m.name.count)]
        #expect(m.name.utf8.count + String(next).utf8.count > 128)
        #expect(SyncMember.trimmed(long) == m.name)

        // A name that fits is kept as it is, and so is one of exactly 128 bytes.
        #expect(SyncMember.trimmed("Jordan's iPhone") == "Jordan's iPhone")
        let exact = String(repeating: "é", count: 64)
        #expect(exact.utf8.count == 128 && SyncMember.trimmed(exact) == exact)

        // Times are whole seconds.
        let late = SyncMember(deviceID: identity.deviceID, engineID: "engine", name: "Mac", role: .mac,
                              publicKey: identity.publicKey, joinedAt: t0 + 0.9)
        #expect(late.joinedAt == t0)

        // The trimmed member travels: the group writes it, and the other device reads the same name.
        let signer = try MainSigner.make()
        let main = try Self.device("iPhone", .phone)
        let (g1, _) = try SyncGroup.create(me: main.member, signer: signer, now: t0)
        let (g2, r2) = try g1.adding(m, signer: signer, now: t0 + 0.5)
        #expect(r2.createdAt == t0)
        let joined = try SyncGroup.join(Self.delivered(r2), mainKey: signer.publicKey, identity: identity)
        #expect(joined.member(identity.deviceID)?.name == m.name)
        #expect(joined.members == g2.members)
    }

    @Test func nameOverTheCapIsRefusedByTheReader() throws {
        let main = try Self.device("iPhone", .phone)
        let name = String(repeating: "n", count: 128)
        let me = SyncMember(deviceID: main.id, engineID: "engine", name: name, role: .phone,
                            publicKey: main.identity.publicKey, joinedAt: t0)
        let (group, _) = try SyncGroup.create(me: me, signer: MainSigner.make(), now: t0)
        let bytes = SyncKeyring(identity: main.identity, group: group).encoded()
        #expect(try SyncKeyring(decoding: bytes).group?.members == [me])

        // The same keyring with a name one byte over: refused, never trimmed on the way in.
        let field = Data([128]) + Data(name.utf8)
        let range = try #require(bytes.range(of: field))
        var longer = bytes
        longer.replaceSubrange(range, with: Data([129]) + Data(name.utf8) + Data("n".utf8))
        #expect(throws: DeviceSyncError.malformed) { try SyncKeyring(decoding: longer) }
    }

    // MARK: Making and changing the group

    @Test func createMakesEpochOneWithMainOnly() throws {
        let phone = try Self.device("Jordan's iPhone", .phone)
        let signer = try MainSigner.make()
        let (group, record) = try SyncGroup.create(me: phone.member, signer: signer, now: t0)
        #expect(group.epoch == 1)
        #expect(group.members == [phone.member])
        #expect(group.mayAddDevice)
        #expect(group.mainID == phone.id && group.mainKey == signer.publicKey)
        #expect(group.groupID.count == 16 && group.syncKey.bitCount == 256)
        #expect(group.recoveryKey == nil)
        #expect(group.member(phone.id) == phone.member && group.member(.random()) == nil)
        let crockford = Set("0123456789ABCDEFGHJKMNPQRSTVWXYZ")
        #expect(group.serviceName.count == 12 && group.serviceName.allSatisfy { crockford.contains($0) })

        // Its record: epoch 1 of this group, sealed to the main alone, in whole seconds.
        #expect(record.kind == .members && record.epoch == 1 && record.groupID == group.groupID)
        #expect(record.mainID == group.mainID && record.createdAt == t0)
        #expect(Set(record.seals.keys) == [phone.id])
        #expect(record.header == EpochRecord.headerBytes(kind: .members, groupID: group.groupID, epoch: 1,
                                                         mainID: phone.id, createdAt: t0))
        #expect(try Self.delivered(record) == record)

        // The main reads its own record back, so the copy its keyring keeps for republishing stays usable.
        let own = try SyncGroup.join(Self.delivered(record), mainKey: signer.publicKey, identity: phone.identity)
        #expect(own == group && own.members == group.members && own.serviceName == group.serviceName)

        // Two groups never share an ID, a key or a name.
        let (again, _) = try SyncGroup.create(me: phone.member, signer: signer, now: t0)
        #expect(again.groupID != group.groupID && again.syncKey != group.syncKey)
        #expect(again.serviceName != group.serviceName)
    }

    @Test func addingSealsToEveryMember() throws {
        let p = try pair()
        #expect(p.r2.epoch == 2 && p.a2.epoch == 2)
        #expect(p.r2.seals.count == 2)
        #expect(Set(p.r2.seals.keys) == [p.a.id, p.b.id])
        #expect(p.a2.members == [p.a.member, p.b.member].sorted { $0.deviceID < $1.deviceID })

        // The Mac's join gives the same key, members and service name.
        #expect(p.b2.syncKey == p.a2.syncKey)
        #expect(p.b2.members == p.a2.members)
        #expect(p.b2.serviceName == p.a2.serviceName)
        #expect(p.b2 == p.a2 && p.b2.groupID == p.a2.groupID)
        #expect(p.b2.mainID == p.a.id && p.b2.mainKey == p.signer.publicKey && p.b2.recoveryKey == nil)
        #expect(p.a2.mayAddDevice == false && p.b2.mayAddDevice == false)

        // A device that's already in is replaced (a new scan under the same device ID): still two members.
        let renamed = SyncMember(deviceID: p.b.id, engineID: p.b.member.engineID, name: "Studio Mac", role: .mac,
                                 publicKey: p.b.identity.publicKey, joinedAt: t0 + 120)
        let (a3, r3) = try p.a2.adding(renamed, signer: p.signer, now: t0 + 120)
        #expect(a3.members.count == 2 && a3.member(p.b.id) == renamed)
        #expect(r3.seals.count == 2)
        #expect(SyncGroup.accept(try Self.delivered(r3), current: p.b2, identity: p.b.identity) == .advanced(a3))
    }

    @Test func everyEpochHasNewKeyAndServiceName() throws {
        let p = try pair()
        let (a1, _) = try SyncGroup.create(me: p.a.member, signer: p.signer, now: t0)
        let (a2, _) = try a1.adding(p.b.member, signer: p.signer, now: t0 + 1)
        let (a3, _) = try a2.removing(p.b.id, signer: p.signer, now: t0 + 2)
        let recovery = try XWingMLKEM768X25519.PrivateKey.generate().publicKey.rawRepresentation
        let (a4, _) = try a3.rekeyed(recoveryKey: recovery, signer: p.signer, now: t0 + 3)
        let (a5, _) = try a4.rekeyed(recoveryKey: nil, signer: p.signer, now: t0 + 4)
        let chain = [a1, a2, a3, a4, a5]
        for (old, new) in zip(chain, chain.dropFirst()) {
            #expect(new.epoch == old.epoch + 1)
            #expect(new.groupID == old.groupID && new.mainID == old.mainID && new.mainKey == old.mainKey)
            #expect(new.syncKey != old.syncKey)
            #expect(new.serviceName != old.serviceName)
        }
        #expect(a3.members == [p.a.member])
        #expect(a4.recoveryKey == recovery && a5.recoveryKey == nil && a4.members == a3.members)
        // Every key and name is new, not only different from the one before.
        #expect(Set(chain.map(\.serviceName)).count == chain.count)
        #expect(Set(chain.map { $0.syncKey.withUnsafeBytes { Data($0) } }).count == chain.count)
    }

    @Test func mainRefusesChangesTheGroupCantTake() throws {
        let phone = try Self.device("iPhone", .phone), mac = try Self.device("Mac", .mac)
        let signer = try MainSigner.make()
        let (group, _) = try SyncGroup.create(me: phone.member, signer: signer, now: t0)

        // Only the main's own signer changes the group.
        let other = try MainSigner.make()
        #expect(throws: DeviceSyncError.forged) { try group.adding(mac.member, signer: other, now: t0) }
        #expect(throws: DeviceSyncError.forged) { try group.rekeyed(recoveryKey: nil, signer: other, now: t0) }
        #expect(throws: DeviceSyncError.forged) { try group.closing(signer: other, now: t0) }

        // The main can't remove itself (it closes the group instead), or a device that isn't in it.
        #expect(throws: DeviceSyncError.malformed) { try group.removing(phone.id, signer: signer, now: t0) }
        #expect(throws: DeviceSyncError.notInGroup) { try group.removing(mac.id, signer: signer, now: t0) }

        // Keys must be X-Wing public keys.
        #expect(throws: DeviceSyncError.malformed) {
            try group.rekeyed(recoveryKey: Data(count: 32), signer: signer, now: t0)
        }
        let keyless = SyncMember(deviceID: mac.id, engineID: "engine", name: "Mac", role: .mac, publicKey: Data(count: 32),
                                 joinedAt: t0)
        #expect(throws: DeviceSyncError.malformed) { try group.adding(keyless, signer: signer, now: t0) }

        // Eight members at most; replacing one of the eight is still fine.
        var full = group
        for i in 1...7 { full = try full.adding(Self.device("Mac \(i)", .mac).member, signer: signer, now: t0).0 }
        #expect(full.members.count == 8)
        #expect(throws: DeviceSyncError.malformed) { try full.adding(mac.member, signer: signer, now: t0) }
        let last = try #require(full.members.last)
        #expect(try full.adding(last, signer: signer, now: t0).0.members.count == 8)
    }

    @Test func addingRefusesSameDeviceWithAnotherKey() throws {
        let p = try pair()
        // A join claiming the Mac's device ID with a key of its own: refused, and the Mac keeps its place and key.
        let impostor = try DeviceIdentity.make().publicKey
        let claimed = SyncMember(deviceID: p.b.id, engineID: p.b.member.engineID, name: p.b.member.name, role: .mac,
                                 publicKey: impostor, joinedAt: t0 + 120)
        #expect(throws: DeviceSyncError.forged) { try p.a2.adding(claimed, signer: p.signer, now: t0 + 120) }
        // The main's own ID with another key too: nothing replaces the main.
        let main = SyncMember(deviceID: p.a.id, engineID: p.a.member.engineID, name: p.a.member.name, role: .phone,
                              publicKey: impostor, joinedAt: t0 + 120)
        #expect(throws: DeviceSyncError.forged) { try p.a2.adding(main, signer: p.signer, now: t0 + 120) }
        #expect(p.a2.member(p.b.id)?.publicKey == p.b.identity.publicKey && p.a2.epoch == 2)

        // The same device again, with its own key, is still replaced (a new scan): same members, one epoch on.
        let again = SyncMember(deviceID: p.b.id, engineID: p.b.member.engineID, name: p.b.member.name, role: .mac,
                               publicKey: p.b.identity.publicKey, joinedAt: t0 + 120)
        let (a3, _) = try p.a2.adding(again, signer: p.signer, now: t0 + 120)
        #expect(a3.epoch == 3 && a3.members.map(\.deviceID) == p.a2.members.map(\.deviceID))
        #expect(a3.member(p.b.id)?.publicKey == p.b.identity.publicKey)
    }

    // MARK: Members accepting epochs

    @Test func threeMemberRemoveLocksOutRemoved() throws {
        let p = try pair()
        let c = try Self.device("Office Mac", .mac)
        let (a3, r3) = try p.a2.adding(c.member, signer: p.signer, now: t0 + 120)
        let c3 = try SyncGroup.join(Self.delivered(r3), mainKey: p.signer.publicKey, identity: c.identity)
        let b3Outcome = SyncGroup.accept(try Self.delivered(r3), current: p.b2, identity: p.b.identity)
        #expect(b3Outcome == .advanced(a3))
        guard case .advanced(let b3) = b3Outcome else { return }
        #expect(c3 == a3 && b3.members.count == 3 && c3.members == a3.members)

        let (a4, r4) = try a3.removing(c.id, signer: p.signer, now: t0 + 180)
        let delivered = try Self.delivered(r4)
        let b4Outcome = SyncGroup.accept(delivered, current: b3, identity: p.b.identity)
        #expect(b4Outcome == .advanced(a4))
        if case .advanced(let b4) = b4Outcome {
            #expect(b4.syncKey == a4.syncKey && b4.member(c.id) == nil && b4.members.count == 2)
        }
        #expect(SyncGroup.accept(delivered, current: c3, identity: c.identity) == .removed)

        // C's key opens none of the new record's seals, and its old sync key doesn't open the roster.
        #expect(delivered.seals[c.id] == nil && delivered.seals.count == 2)
        let cKey = try c.identity.privateKey()
        for seal in delivered.seals.values {
            #expect(throws: DeviceSyncError.forged) {
                try SyncCrypto.open(seal, with: cKey, info: delivered.header, macKey: nil)
            }
        }
        #expect(throws: DeviceSyncError.forged) { try delivered.roster(syncKey: c3.syncKey) }
        #expect(try delivered.roster(syncKey: a4.syncKey).members == a4.members)
        #expect(a4.syncKey != c3.syncKey)

        // A close after the removal reaches C as a close: it's checked before C looks for its seal.
        let closed = try a4.closing(signer: p.signer, now: t0 + 240)
        #expect(SyncGroup.accept(try Self.delivered(closed), current: c3, identity: c.identity) == .closed)
    }

    @Test func memberThatMissedAnEpochCatchesUp() throws {
        let p = try pair()
        // Two rekeys while B is away.
        let (a3, _) = try p.a2.rekeyed(recoveryKey: nil, signer: p.signer, now: t0 + 120)
        let (a4, r4) = try a3.rekeyed(recoveryKey: nil, signer: p.signer, now: t0 + 180)
        let outcome = SyncGroup.accept(try Self.delivered(r4), current: p.b2, identity: p.b.identity)
        #expect(outcome == .advanced(a4))
        if case .advanced(let b4) = outcome {
            #expect(b4.epoch == 4 && b4.members == a4.members && b4.serviceName == a4.serviceName)
        }

        // Removed at 3 and added again at 4 under the same device ID: B still catches up.
        let (x3, _) = try p.a2.removing(p.b.id, signer: p.signer, now: t0 + 120)
        let (x4, rx4) = try x3.adding(p.b.member, signer: p.signer, now: t0 + 180)
        #expect(SyncGroup.accept(try Self.delivered(rx4), current: p.b2, identity: p.b.identity) == .advanced(x4))

        // Removed at 3 and not added again: B is out.
        let (_, ry4) = try x3.rekeyed(recoveryKey: nil, signer: p.signer, now: t0 + 180)
        #expect(SyncGroup.accept(try Self.delivered(ry4), current: p.b2, identity: p.b.identity) == .removed)
    }

    @Test func epochSignedOnlyByMain() throws {
        let p = try pair()
        let (a3, r3) = try p.a2.rekeyed(recoveryKey: nil, signer: p.signer, now: t0 + 120)
        let forger = try MainSigner.make()

        // The main's next record, signed again by a member with a signer of its own.
        #expect(SyncGroup.accept(try Self.resigned(r3, by: forger), current: p.b2, identity: p.b.identity) == .forged)

        // Half a signature doesn't do: the main's ML-DSA with the forger's Ed25519, and the other way round.
        let genuine = try Self.delivered(r3)
        let body = Data(r3.encoded().prefix(r3.encoded().count - 3373))
        let f = try forger.sign(body)
        for halves in [HybridSignature(mldsa: genuine.signature.mldsa, ed25519: f.ed25519),
                       HybridSignature(mldsa: f.mldsa, ed25519: genuine.signature.ed25519)] {
            let mixed = try EpochRecord(decoding: body + halves.mldsa + halves.ed25519)
            #expect(SyncGroup.accept(mixed, current: p.b2, identity: p.b.identity) == .forged)
        }

        // One changed byte before the signature (the creation time here) is forged.
        var changed = r3.encoded()
        changed[47] ^= 0x01
        #expect(SyncGroup.accept(try EpochRecord(decoding: changed), current: p.b2, identity: p.b.identity) == .forged)

        // A record naming the forger's device as main, signed by it: forged.
        var usurped = r3.encoded()
        usurped.replaceSubrange(26..<42, with: p.b.id.bytes)
        #expect(SyncGroup.accept(try Self.resigned(usurped, by: forger), current: p.b2, identity: p.b.identity) == .forged)

        // Joining checks the same signature.
        #expect(throws: DeviceSyncError.forged) {
            try SyncGroup.join(Self.resigned(r3, by: forger), mainKey: p.signer.publicKey, identity: p.b.identity)
        }

        // The genuine record is accepted.
        #expect(SyncGroup.accept(genuine, current: p.b2, identity: p.b.identity) == .advanced(a3))
    }

    @Test func rosterThatDisagreesWithTheMainIsForged() throws {
        let p = try pair()
        // Records the main really signed, but whose sealed roster says something else (a bug, never an attacker:
        // only the main can sign). The last check catches them.
        let otherMain = try MainSigner.make().publicKey
        let wrongKey = SyncGroup(groupID: p.a2.groupID, syncKey: SymmetricKey(size: .bits256), epoch: 3,
                                 members: p.a2.members, mainID: p.a.id, mainKey: otherMain, recoveryKey: nil,
                                 serviceName: "ABCDEFGHJKMN")
        let mainMissing = SyncGroup(groupID: p.a2.groupID, syncKey: SymmetricKey(size: .bits256), epoch: 3,
                                    members: [p.b.member], mainID: p.a.id, mainKey: p.signer.publicKey,
                                    recoveryKey: nil, serviceName: "ABCDEFGHJKMN")
        for group in [wrongKey, mainMissing] {
            let record = try Self.delivered(group.record(signer: p.signer, now: t0 + 120))
            #expect(p.signer.publicKey.isValid(record.signature, for: record.signedBytes))
            #expect(SyncGroup.accept(record, current: p.b2, identity: p.b.identity) == .forged)
            #expect(throws: DeviceSyncError.forged) {
                try SyncGroup.join(record, mainKey: p.signer.publicKey, identity: p.b.identity)
            }
        }
    }

    @Test func olderOrEqualEpochIsIgnored() throws {
        let p = try pair()
        let (_, r3) = try p.a2.rekeyed(recoveryKey: nil, signer: p.signer, now: t0 + 120)
        guard case .advanced(let b3) = SyncGroup.accept(try Self.delivered(r3), current: p.b2, identity: p.b.identity)
        else { Issue.record("epoch 3 wasn't accepted"); return }

        #expect(SyncGroup.accept(try Self.delivered(r3), current: b3, identity: p.b.identity) == .ignored)
        #expect(SyncGroup.accept(try Self.delivered(p.r2), current: b3, identity: p.b.identity) == .ignored)
        // The epoch is checked before the signature: an old record signed by anyone is ignored, never counted forged.
        let forger = try MainSigner.make()
        #expect(SyncGroup.accept(try Self.resigned(p.r2, by: forger), current: b3, identity: p.b.identity) == .ignored)
        // An old close closes nothing.
        let oldClose = try p.a2.closing(signer: p.signer, now: t0 + 120)
        #expect(oldClose.epoch == 3)
        #expect(SyncGroup.accept(try Self.delivered(oldClose), current: b3, identity: p.b.identity) == .ignored)
    }

    @Test func otherGroupsRecordIsIgnored() throws {
        let p = try pair()
        // Another group with the same main and members, at a higher epoch.
        let (o1, _) = try SyncGroup.create(me: p.a.member, signer: p.signer, now: t0)
        let (o2, _) = try o1.adding(p.b.member, signer: p.signer, now: t0 + 1)
        let (_, o3) = try o2.rekeyed(recoveryKey: nil, signer: p.signer, now: t0 + 2)
        #expect(o3.groupID != p.b2.groupID && o3.epoch > p.b2.epoch)
        #expect(SyncGroup.accept(try Self.delivered(o3), current: p.b2, identity: p.b.identity) == .ignored)
        // The group is checked before the signature.
        let forger = try MainSigner.make()
        #expect(SyncGroup.accept(try Self.resigned(o3, by: forger), current: p.b2, identity: p.b.identity) == .ignored)
        // Its close doesn't close this group.
        let close = try o2.closing(signer: p.signer, now: t0 + 3)
        #expect(SyncGroup.accept(try Self.delivered(close), current: p.b2, identity: p.b.identity) == .ignored)
    }

    @Test func closedRecordClosesGroup() throws {
        let p = try pair()
        let closed = try p.a2.closing(signer: p.signer, now: t0 + 120)
        #expect(closed.kind == .closed && closed.epoch == 3 && closed.groupID == p.a2.groupID)
        #expect(closed.roster == nil && closed.seals.isEmpty)
        #expect(closed.encoded().count == 50 + 3309 + 64)
        let delivered = try Self.delivered(closed)
        #expect(delivered == closed)
        #expect(SyncGroup.accept(delivered, current: p.b2, identity: p.b.identity) == .closed)

        // A close signed by anyone else is forged: a member can't shut the group.
        let forger = try MainSigner.make()
        #expect(SyncGroup.accept(try Self.resigned(closed, by: forger), current: p.b2, identity: p.b.identity) == .forged)
        // Nobody joins a closed group.
        #expect(throws: DeviceSyncError.groupClosed) {
            try SyncGroup.join(delivered, mainKey: p.signer.publicKey, identity: p.b.identity)
        }
    }

    @Test func macMainGroupWorks() throws {
        let mac = try Self.device("Mac mini", .mac), phone = try Self.device("iPhone", .phone)
        let signer = try MainSigner.make()
        let (m1, _) = try SyncGroup.create(me: mac.member, signer: signer, now: t0)
        #expect(m1.mainID == mac.id && m1.member(m1.mainID)?.role == .mac && m1.mayAddDevice)

        let (m2, r2) = try m1.adding(phone.member, signer: signer, now: t0 + 60)
        let p2 = try SyncGroup.join(Self.delivered(r2), mainKey: signer.publicKey, identity: phone.identity)
        #expect(p2 == m2 && p2.members == m2.members && p2.mainID == mac.id)
        #expect(p2.member(phone.id)?.role == .phone && p2.member(mac.id)?.role == .mac)
        #expect(!m2.mayAddDevice)

        let (m3, r3) = try m2.rekeyed(recoveryKey: nil, signer: signer, now: t0 + 120)
        let outcome = SyncGroup.accept(try Self.delivered(r3), current: p2, identity: phone.identity)
        #expect(outcome == .advanced(m3))
        guard case .advanced(let p3) = outcome else { return }

        // Off on the Mac closes the group for the iPhone.
        let closed = try m3.closing(signer: signer, now: t0 + 180)
        #expect(SyncGroup.accept(try Self.delivered(closed), current: p3, identity: phone.identity) == .closed)
    }

    // MARK: The keyring

    @Test func keyringRoundTrip() throws {
        let p = try pair()
        let recovery = try XWingMLKEM768X25519.PrivateKey.generate().publicKey.rawRepresentation
        let (a3, r3) = try p.a2.rekeyed(recoveryKey: recovery, signer: p.signer, now: t0 + 120)
        let keyring = SyncKeyring(identity: p.a.identity, signer: p.signer, group: a3, lastRecord: r3.encoded())
        let bytes = keyring.encoded()
        #expect(bytes.prefix(5) == Data("FSK2".utf8) + [2])
        #expect(bytes.count < SyncKeyring.maxBytes)

        let back = try SyncKeyring(decoding: bytes)
        #expect(back.identity.deviceID == p.a.id)
        #expect(back.identity.publicKey == p.a.identity.publicKey)
        #expect(back.identity.seed == p.a.identity.seed)
        let signer = try #require(back.signer)
        #expect(signer.publicKey == p.signer.publicKey)
        #expect(signer.mldsaSeed == p.signer.mldsaSeed && signer.ed25519Key == p.signer.ed25519Key)
        let g = try #require(back.group)
        #expect(g.groupID == a3.groupID)
        #expect(g.syncKey == a3.syncKey)
        #expect(g.epoch == a3.epoch)
        #expect(g.members == a3.members)
        #expect(g.mainID == a3.mainID)
        #expect(g.mainKey == a3.mainKey)
        #expect(g.recoveryKey == recovery)
        #expect(g.serviceName == a3.serviceName)
        #expect(back.lastRecord == r3.encoded())
        #expect(back.recoveryMAC == nil)
        #expect(back.encoded() == bytes)

        // What it rebuilt still works: the decoded signer makes the next epoch for the decoded group.
        let (a4, r4) = try g.rekeyed(recoveryKey: nil, signer: signer, now: t0 + 180)
        #expect(SyncGroup.accept(try Self.delivered(r4), current: p.b2, identity: p.b.identity) == .advanced(a4))

        // A member's keyring (no signer, no record kept) and a fresh one (only the identity).
        let member = try SyncKeyring(decoding: SyncKeyring(identity: p.b.identity, group: p.b2).encoded())
        #expect(member.signer == nil && member.lastRecord == nil && member.recoveryMAC == nil)
        #expect(member.group == p.b2 && member.group?.members == p.b2.members)
        #expect(member.group?.serviceName == p.b2.serviceName && member.group?.recoveryKey == nil)
        let fresh = try SyncKeyring(decoding: SyncKeyring(identity: p.b.identity).encoded())
        #expect(fresh.group == nil && fresh.signer == nil && fresh.identity.deviceID == p.b.id)
    }

    /// The main keeps the recovery seals' MAC key (from the recovery seed) beside its signer, so it can seal again
    /// every epoch without the recovery key itself.
    @Test func keyringRoundTripWithRecoveryMAC() throws {
        let p = try pair()
        let recovery = try RecoveryKey.make()
        let (a3, r3) = try p.a2.rekeyed(recoveryKey: recovery.publicKey(), signer: p.signer, now: t0 + 120)
        let keyring = SyncKeyring(identity: p.a.identity, signer: p.signer, recoveryMAC: recovery.macKey(), group: a3,
                                  lastRecord: r3.encoded())
        let bytes = keyring.encoded()
        // Right after the signer: its flag at 53, the two seeds, then the MAC key's flag and its 32 bytes.
        #expect(bytes[53] == 1)
        #expect(bytes[118] == 1)
        #expect(Data(bytes[119..<151]) == recovery.macKey().withUnsafeBytes { Data($0) })
        #expect(bytes.count == SyncKeyring(identity: p.a.identity, signer: p.signer, group: a3,
                                           lastRecord: r3.encoded()).encoded().count + 32)

        let back = try SyncKeyring(decoding: bytes)
        let mac = try #require(back.recoveryMAC)
        #expect(mac == recovery.macKey())
        #expect(back.signer?.publicKey == p.signer.publicKey && back.group == a3 && back.lastRecord == r3.encoded())
        #expect(back.encoded() == bytes)
        // The kept MAC key seals what the recovery key opens.
        let g = try #require(back.group)
        #expect(try SyncRecoverySeal.open(SyncRecoverySeal.seal(g, macKey: mac), key: recovery).syncKey == a3.syncKey)
    }

    /// Only the main holds the MAC key: a keyring with one and no signer isn't one this app writes.
    @Test func keyringRecoveryMACWithoutSignerIsMalformed() throws {
        let p = try pair()
        let mac = try RecoveryKey.make().macKey()
        let memberWithMAC = SyncKeyring(identity: p.b.identity, recoveryMAC: mac, group: p.b2).encoded()
        #expect(throws: DeviceSyncError.malformed) { try SyncKeyring(decoding: memberWithMAC) }
        let freshWithMAC = SyncKeyring(identity: p.b.identity, recoveryMAC: mac).encoded()
        #expect(throws: DeviceSyncError.malformed) { try SyncKeyring(decoding: freshWithMAC) }

        // The flag is 0 or 1. With no signer, it's the byte after the signer's flag.
        let member = SyncKeyring(identity: p.b.identity, group: p.b2).encoded()
        #expect(member[53] == 0 && member[54] == 0)
        #expect(try SyncKeyring(decoding: member).recoveryMAC == nil)
        var two = [UInt8](member)
        two[54] = 2
        #expect(throws: DeviceSyncError.malformed) { try SyncKeyring(decoding: Data(two)) }
    }

    @Test func keyringUnreadableIsNotNoGroup() throws {
        #expect(throws: DeviceSyncError.filesUnavailable) { try MemorySyncKeyringStore(failLoads: true).load() }

        // A store holding a group that can't be read right now throws: it never says "no keyring".
        let p = try pair()
        let store = MemorySyncKeyringStore()
        #expect(try store.load() == nil)
        try store.save(SyncKeyring(identity: p.b.identity, group: p.b2))
        store.failLoads = true
        #expect(throws: DeviceSyncError.filesUnavailable) { try store.load() }
        store.failLoads = false
        #expect(try store.load()?.group == p.b2)
        try store.delete()
        #expect(try store.load() == nil)

        // The Keychain store's reading of each status: only "not found" is no keyring.
        #expect(try KeychainSyncKeyringStore.keyring(status: errSecItemNotFound, data: nil) == nil)
        #expect(throws: DeviceSyncError.filesUnavailable) {
            try KeychainSyncKeyringStore.keyring(status: errSecInteractionNotAllowed, data: nil)
        }
        #expect(throws: DeviceSyncError.malformed) {
            try KeychainSyncKeyringStore.keyring(status: errSecSuccess, data: Data("not a keyring".utf8) as CFData)
        }
        #expect(throws: DeviceSyncError.malformed) { try KeychainSyncKeyringStore.keyring(status: errSecSuccess, data: nil) }
        #expect(throws: VaultError.keychain(errSecAuthFailed)) {
            try KeychainSyncKeyringStore.keyring(status: errSecAuthFailed, data: nil)
        }
        let saved = SyncKeyring(identity: p.b.identity, group: p.b2).encoded()
        #expect(try KeychainSyncKeyringStore.keyring(status: errSecSuccess, data: saved as CFData)?.group == p.b2)

        // Its item: the sync service and its own account, never the account of the pairing item an older version of
        // Finances kept under the same service.
        let keychain = KeychainSyncKeyringStore()
        #expect(keychain.service == "com.example.money.devicesync" && keychain.account == "sync.keyring")
        #expect(keychain.account != "nearby.pairing")
        // That old item is deleted by its own name, under the same service, in each profile: never the keyring's.
        let profiles = [DeviceSyncTestProfile.real, DeviceSyncTestProfile(arguments: ["-syncTestStore"], debugBuild: true)]
        let services = ["com.example.money.devicesync", "com.example.money.devicesync.synctest"]
        for (profile, service) in zip(profiles, services) {
            let q = profile.keyringStore().oldPairingQuery
            #expect(q[kSecAttrService as String] as? String == service)
            #expect(q[kSecAttrAccount as String] as? String == "nearby.pairing")
            #expect(q[kSecClass as String] as? String == kSecClassGenericPassword as String)
            #expect(q[kSecReturnData as String] == nil && q[kSecMatchLimit as String] == nil)
        }
    }

    // MARK: Redaction and fuzzing

    @Test func keyTypesPrintNothingSecret() throws {
        let p = try pair()
        let mac = SymmetricKey(size: .bits256)
        let keyring = SyncKeyring(identity: p.a.identity, signer: p.signer, recoveryMAC: mac, group: p.a2,
                                  lastRecord: p.r2.encoded())
        let secrets = [p.a.identity.seed, p.signer.mldsaSeed, p.signer.ed25519Key, p.a2.syncKey.withUnsafeBytes { Data($0) },
                       mac.withUnsafeBytes { Data($0) }]
        #expect(secrets.allSatisfy { $0.count == 32 })
        let needles = secrets.flatMap { [$0.hex, $0.hex.uppercased(), $0.base64EncodedString()] }

        let values: [Any] = [p.a.identity, p.signer, p.a2, keyring]
        for value in values {
            var dumped = ""
            dump(value, to: &dumped)
            #expect("\(value)" == "‹redacted›")
            #expect(String(reflecting: value) == "‹redacted›")
            for text in ["\(value)", String(reflecting: value), String(describing: value), dumped] {
                for needle in needles { #expect(!text.contains(needle)) }
            }
        }
        // Inside an optional, a collection or an outcome too.
        let wrapped = [String(describing: Optional(keyring)), "\([p.a2])", String(reflecting: EpochOutcome.advanced(p.a2))]
        for text in wrapped {
            for needle in needles { #expect(!text.contains(needle)) }
        }
    }

    @Test func fuzzEpochRecordParser() throws {
        let p = try pair()
        let (_, r3) = try p.a2.rekeyed(recoveryKey: nil, signer: p.signer, now: t0 + 120)
        let valid = r3.encoded()
        #expect(try EpochRecord(decoding: valid).encoded() == valid)
        let closed = try p.a2.closing(signer: p.signer, now: t0 + 120).encoded()

        let seed: UInt64 = 0xE90C_4F22
        #expect(SyncFuzz.mutations(of: valid, seed: seed, count: 10) == SyncFuzz.mutations(of: valid, seed: seed, count: 10))
        let batches = [(valid, SyncFuzz.mutations(of: valid, seed: seed, count: 3_000)),
                       (closed, SyncFuzz.mutations(of: closed, seed: seed + 1, count: 500))]
        var parsed = 0, refused = 0
        for (original, mutations) in batches {
            for (i, bytes) in mutations.enumerated() {
                do {
                    let record = try EpochRecord(decoding: bytes)
                    // Whatever parses is exactly what it says: written again, it's the same bytes.
                    #expect(record.encoded() == bytes, "mutation \(i)")
                    // And a changed record never moves a member on, closes its group or locks it out.
                    if bytes != original {
                        let outcome = SyncGroup.accept(record, current: p.b2, identity: p.b.identity)
                        #expect(outcome == .ignored || outcome == .forged, "mutation \(i)")
                    }
                    parsed += 1
                } catch let error as DeviceSyncError {
                    if case .unsupportedVersion = error {} else { #expect(error == .malformed, "mutation \(i)") }
                    refused += 1
                }
            }
        }
        // Both happen, so the fuzz reaches past the first field.
        #expect(parsed > 0 && refused > 0)

        // Over the cap: refused before parsing. The same bytes at the cap get as far as the version.
        var over = Data("FSE2".utf8) + [3]
        over.append(Data(count: EpochRecord.maxBytes + 1 - over.count))
        #expect(throws: DeviceSyncError.malformed) { try EpochRecord(decoding: over) }
        #expect(throws: DeviceSyncError.unsupportedVersion(3)) {
            try EpochRecord(decoding: Data(over.prefix(EpochRecord.maxBytes)))
        }
    }

    @Test func fuzzKeyringParser() throws {
        let p = try pair()
        let recovery = try RecoveryKey.make()
        let (a3, r3) = try p.a2.rekeyed(recoveryKey: recovery.publicKey(), signer: p.signer, now: t0 + 120)
        let valid = SyncKeyring(identity: p.a.identity, signer: p.signer, recoveryMAC: recovery.macKey(), group: a3,
                                lastRecord: r3.encoded()).encoded()
        #expect(try SyncKeyring(decoding: valid).encoded() == valid)

        let mutations = SyncFuzz.mutations(of: valid, seed: 0x4B_E7_21_9C, count: 3_000)
        var parsed = 0, refused = 0
        for (i, bytes) in mutations.enumerated() {
            do {
                #expect(try SyncKeyring(decoding: bytes).encoded() == bytes, "mutation \(i)")
                parsed += 1
            } catch let error as DeviceSyncError {
                if case .unsupportedVersion = error {} else { #expect(error == .malformed, "mutation \(i)") }
                refused += 1
            }
        }
        #expect(parsed > 0 && refused > 0)

        var over = Data("FSK2".utf8) + [3]
        over.append(Data(count: SyncKeyring.maxBytes + 1 - over.count))
        #expect(throws: DeviceSyncError.malformed) { try SyncKeyring(decoding: over) }
        #expect(throws: DeviceSyncError.unsupportedVersion(3)) {
            try SyncKeyring(decoding: Data(over.prefix(SyncKeyring.maxBytes)))
        }
    }
}
