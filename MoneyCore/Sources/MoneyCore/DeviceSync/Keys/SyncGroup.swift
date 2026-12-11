import CryptoKit
import Foundation

// MARK: Members

/// A member of a sync group, as the main device lists it in every epoch's roster. Nothing in it is secret.
public struct SyncMember: Equatable, Sendable {
    static let maxEngineIDBytes = 64
    static let maxNameBytes = 128

    public let deviceID: SyncDeviceID
    /// The sync engine's own ID (`DeviceSyncState.deviceID`), which every edit stamp carries: at most 64 UTF-8 bytes.
    public let engineID: String
    /// The name the person sees, such as "Jordan's MacBook Pro": at most 128 UTF-8 bytes.
    public let name: String
    public let role: DeviceRole
    /// Its X-Wing public key: 1216 bytes.
    public let publicKey: Data
    /// When it joined, in whole seconds.
    public let joinedAt: Date

    /// A member as the formats write it. A longer `name` is trimmed to 128 UTF-8 bytes (`trimmed`), never refused, and
    /// `joinedAt` is taken to whole seconds. An engine ID over 64 bytes is a programming error.
    public init(deviceID: SyncDeviceID, engineID: String, name: String, role: DeviceRole, publicKey: Data, joinedAt: Date) {
        precondition(engineID.utf8.count <= Self.maxEngineIDBytes, "An engine ID over its cap")
        self.deviceID = deviceID
        self.engineID = engineID
        self.name = Self.trimmed(name)
        self.role = role
        self.publicKey = Data(publicKey)
        self.joinedAt = SyncSeconds.whole(joinedAt)
    }

    /// `name` cut to at most 128 UTF-8 bytes between two characters, never inside one (a scalar, or an emoji made of
    /// several). A name that fits comes back as it is.
    public static func trimmed(_ name: String) -> String {
        guard name.utf8.count > maxNameBytes else { return name }
        var kept = "", bytes = 0
        for character in name {
            let size = character.utf8.count
            guard bytes + size <= maxNameBytes else { break }
            kept.append(character)
            bytes += size
        }
        return kept
    }
}

// MARK: The group

/// The group every member keeps: its ID, the current sync key and epoch, the members, and the main device, which alone
/// can change it. The main makes each new epoch (`create`, `adding`, `removing`, `rekeyed`, `closing`) as a signed
/// `EpochRecord`; the others follow with `accept`. "Main" is a role: nothing here asks which platform it is. Prints as
/// "‹redacted›".
public struct SyncGroup: Sendable {
    static let groupIDBytes = 16
    static let syncKeyBytes = 32
    static let maxMembers = 8
    static let serviceNameLength = 12
    static let crockford = Array("0123456789ABCDEFGHJKMNPQRSTVWXYZ".utf8)

    /// 16 random bytes, made with the group.
    public let groupID: Data
    /// 32 random bytes, new each epoch.
    public let syncKey: SymmetricKey
    public let epoch: UInt32
    /// 1…8 members, sorted by device ID. The main is one of them.
    public let members: [SyncMember]
    public let mainID: SyncDeviceID
    public let mainKey: MainPublicKey
    /// The recovery public key (X-Wing, 1216 bytes) while the recovery key is on.
    public let recoveryKey: Data?
    /// This epoch's Bonjour name: 12 random characters of Crockford's base32, new each epoch.
    public let serviceName: String

    public func member(_ id: SyncDeviceID) -> SyncMember? {
        members.first { $0.deviceID == id }
    }

    /// Another device may join only while the main is alone in the group. The spec says "while the group has no Mac",
    /// which is the same with an iPhone main; with a Mac main it would never let anyone in.
    public var mayAddDevice: Bool { members.count < 2 }
}

extension SyncGroup: Equatable {
    /// The same group at the same epoch with the same key (`SymmetricKey ==` is constant-time).
    public static func == (a: SyncGroup, b: SyncGroup) -> Bool {
        a.groupID == b.groupID && a.epoch == b.epoch && a.syncKey == b.syncKey
    }
}

extension SyncGroup {
    /// A group read back from a roster or the keyring, checked: a 16-byte ID, a 32-byte key, an epoch of at least 1, and
    /// the main among the members (the roster's reader already checked 1…8 members in device-ID order). Else
    /// `.malformed`.
    init(groupID: Data, syncKey: SymmetricKey, epoch: UInt32, mainID: SyncDeviceID, roster: SyncRoster) throws {
        guard groupID.count == Self.groupIDBytes, syncKey.bitCount == Self.syncKeyBytes * 8, epoch >= 1,
              roster.members.contains(where: { $0.deviceID == mainID })
        else { throw DeviceSyncError.malformed }
        self.init(groupID: Data(groupID), syncKey: syncKey, epoch: epoch, members: roster.members, mainID: mainID,
                  mainKey: roster.mainKey, recoveryKey: roster.recoveryKey, serviceName: roster.serviceName)
    }

    /// What the roster says about this group.
    var roster: SyncRoster {
        SyncRoster(serviceName: serviceName, mainKey: mainKey, recoveryKey: recoveryKey, members: members)
    }
}

// MARK: On the main device

extension SyncGroup {
    /// A new group with only `me`, the main, in it: epoch 1 and its record.
    public static func create(me: SyncMember, signer: MainSigner, now: Date) throws -> (SyncGroup, EpochRecord) {
        let group = SyncGroup(groupID: SyncCrypto.randomBytes(groupIDBytes), syncKey: newSyncKey(), epoch: 1,
                              members: [me], mainID: me.deviceID, mainKey: signer.publicKey, recoveryKey: nil,
                              serviceName: newServiceName(after: nil))
        return (group, try group.record(signer: signer, now: now))
    }

    /// The next epoch, with `m` in it. A member with the same device ID and key is replaced (a new scan of a device
    /// that's already in). A member's device ID with another key is `.forged`: a join never swaps a member's key, so
    /// no one takes over a device's place by claiming its ID. More than 8 members is `.malformed`.
    public func adding(_ m: SyncMember, signer: MainSigner, now: Date) throws -> (SyncGroup, EpochRecord) {
        if let existing = member(m.deviceID), existing.publicKey != m.publicKey { throw DeviceSyncError.forged }
        let others = members.filter { $0.deviceID != m.deviceID }
        guard others.count < Self.maxMembers else { throw DeviceSyncError.malformed }
        return try next(members: (others + [m]).sorted { $0.deviceID < $1.deviceID }, recoveryKey: recoveryKey,
                        signer: signer, now: now)
    }

    /// The next epoch, without `id`: its new key is never sealed to that device. The main can't remove itself (`closing`
    /// ends the group instead): `.malformed`. A device that isn't a member: `.notInGroup`.
    public func removing(_ id: SyncDeviceID, signer: MainSigner, now: Date) throws -> (SyncGroup, EpochRecord) {
        guard id != mainID else { throw DeviceSyncError.malformed }
        guard member(id) != nil else { throw DeviceSyncError.notInGroup }
        return try next(members: members.filter { $0.deviceID != id }, recoveryKey: recoveryKey, signer: signer, now: now)
    }

    /// The next epoch, with the same members and `recoveryKey` (an X-Wing public key, or nil for none): turning the
    /// recovery key on or off, or making a new one, is a full rekey. A key that isn't an X-Wing public key is
    /// `.malformed`.
    public func rekeyed(recoveryKey: Data?, signer: MainSigner, now: Date) throws -> (SyncGroup, EpochRecord) {
        if let recoveryKey { _ = try Self.recipient(recoveryKey) }
        return try next(members: members, recoveryKey: recoveryKey, signer: signer, now: now)
    }

    /// The record that closes the group (Off on the main): the next epoch, with no key and no members, signed.
    public func closing(signer: MainSigner, now: Date) throws -> EpochRecord {
        try EpochRecord(kind: .closed, groupID: groupID, epoch: nextEpoch(signer: signer), mainID: mainID, createdAt: now,
                        roster: nil, seals: [:], signer: signer)
    }

    /// The next epoch number. Only the main's own signer changes the group (members would refuse anything else as
    /// forged: `.forged`), and never past the last epoch number (`.malformed`).
    private func nextEpoch(signer: MainSigner) throws -> UInt32 {
        guard signer.publicKey == mainKey else { throw DeviceSyncError.forged }
        guard epoch < .max else { throw DeviceSyncError.malformed }
        return epoch + 1
    }

    /// The next epoch with these members: a new sync key, a new service name, and its record.
    private func next(members: [SyncMember], recoveryKey: Data?, signer: MainSigner,
                      now: Date) throws -> (SyncGroup, EpochRecord) {
        let group = SyncGroup(groupID: groupID, syncKey: Self.newSyncKey(), epoch: try nextEpoch(signer: signer),
                              members: members, mainID: mainID, mainKey: mainKey, recoveryKey: recoveryKey,
                              serviceName: Self.newServiceName(after: serviceName))
        return (group, try group.record(signer: signer, now: now))
    }

    /// This epoch's record: the sync key sealed to each member's X-Wing key (`info` = the header), the roster sealed
    /// under a key derived from it, and both signatures over all of it. A member key that isn't an X-Wing public key is
    /// `.malformed`.
    func record(signer: MainSigner, now: Date) throws -> EpochRecord {
        let createdAt = SyncSeconds.whole(now)
        let header = EpochRecord.headerBytes(kind: .members, groupID: groupID, epoch: epoch, mainID: mainID,
                                             createdAt: createdAt)
        let keyBytes = syncKey.withUnsafeBytes { Data($0) }
        var seals: [SyncDeviceID: HPKESealed] = [:]
        for m in members {
            let recipient = try Self.recipient(m.publicKey)
            do {
                seals[m.deviceID] = try SyncCrypto.seal(keyBytes, to: recipient, info: header, macKey: nil)
            } catch {
                throw DeviceSyncError.malformed
            }
        }
        var plain = SyncWireWriter()
        roster.write(into: &plain)
        let box = try AES.GCM.seal(plain.data, using: SyncCrypto.derive(syncKey, .rekey, context: header),
                                   authenticating: header)
        guard let sealedRoster = box.combined else { throw DeviceSyncError.malformed }
        return try EpochRecord(kind: .members, groupID: groupID, epoch: epoch, mainID: mainID, createdAt: createdAt,
                               roster: Data(sealedRoster), seals: seals, signer: signer)
    }

    /// An X-Wing public key of 1216 bytes, else `.malformed`.
    static func recipient(_ publicKey: Data) throws -> XWingMLKEM768X25519.PublicKey {
        guard publicKey.count == DeviceIdentity.publicKeyBytes,
              let key = try? XWingMLKEM768X25519.PublicKey(rawRepresentation: publicKey)
        else { throw DeviceSyncError.malformed }
        return key
    }

    static func newSyncKey() -> SymmetricKey {
        SymmetricKey(size: .bits256)
    }

    /// 12 random characters of Crockford's base32, each from 5 bits of a random byte, and never `previous`.
    static func newServiceName(after previous: String?) -> String {
        var name: String
        repeat {
            name = String(decoding: SyncCrypto.randomBytes(serviceNameLength).map { crockford[Int($0 & 0x1F)] },
                          as: UTF8.self)
        } while name == previous
        return name
    }

    static func isServiceName(_ bytes: Data) -> Bool {
        bytes.count == serviceNameLength && bytes.allSatisfy { crockford.contains($0) }
    }
}

// MARK: On a member

extension SyncGroup {
    /// What record `r` means for this device's `current` group. The checks run in this order:
    /// 1. and 2. It parsed strictly, at version 2: `EpochRecord(decoding:)` is the only way to get one from bytes.
    /// 3. Another group's record is `.ignored`.
    /// 4. So is one that isn't newer than `current`.
    /// 5. It must name the main this device knows and carry both of that main's signatures, else `.forged`.
    /// 6. A close is `.closed`.
    /// 7. No seal for this device is `.removed`.
    /// 8. A seal or roster this device can't open is `.removed` too: it can't follow the group any more.
    /// 9. The roster must agree, else `.forged`: the same main key, this device and the main among the members, and a
    ///    seal for every member and no one else.
    public static func accept(_ r: EpochRecord, current: SyncGroup, identity: DeviceIdentity) -> EpochOutcome {
        guard r.groupID == current.groupID else { return .ignored }
        guard r.epoch > current.epoch else { return .ignored }
        guard r.mainID == current.mainID, r.isSigned(by: current.mainKey) else { return .forged }
        guard r.kind == .members else { return .closed }
        switch opened(r, mainKey: current.mainKey, identity: identity) {
        case .group(let group): return .advanced(group)
        case .notSealed, .unopenable: return .removed
        case .inconsistent: return .forged
        }
    }

    /// The group a joining device gets from the record in its welcome, checked against the main key that came with it:
    /// both signatures (else `.forged`), a members record (else `.groupClosed`), a seal for this device that it can open
    /// (else `.notInGroup`), and a roster that agrees, as in `accept` (else `.forged`).
    public static func join(_ r: EpochRecord, mainKey: MainPublicKey, identity: DeviceIdentity) throws -> SyncGroup {
        guard r.isSigned(by: mainKey) else { throw DeviceSyncError.forged }
        guard r.kind == .members else { throw DeviceSyncError.groupClosed }
        switch opened(r, mainKey: mainKey, identity: identity) {
        case .group(let group): return group
        case .notSealed, .unopenable: throw DeviceSyncError.notInGroup
        case .inconsistent: throw DeviceSyncError.forged
        }
    }

    private enum Opened {
        case group(SyncGroup), notSealed, unopenable, inconsistent
    }

    /// Steps 7 to 9, for a members record whose signatures `mainKey` verified.
    private static func opened(_ r: EpochRecord, mainKey: MainPublicKey, identity: DeviceIdentity) -> Opened {
        guard let seal = r.seals[identity.deviceID] else { return .notSealed }
        let syncKey: SymmetricKey
        let plain: Data
        do {
            let keyBytes = try SyncCrypto.open(seal, with: identity.privateKey(), info: r.header, macKey: nil)
            guard keyBytes.count == syncKeyBytes else { return .unopenable }
            syncKey = SymmetricKey(data: keyBytes)
            plain = try r.openRoster(syncKey: syncKey)
        } catch {
            return .unopenable
        }
        guard let roster = try? SyncRoster(decoding: plain), roster.mainKey == mainKey,
              roster.members.contains(where: { $0.deviceID == identity.deviceID && $0.publicKey == identity.publicKey }),
              Set(roster.members.map(\.deviceID)) == Set(r.seals.keys),
              let group = try? SyncGroup(groupID: r.groupID, syncKey: syncKey, epoch: r.epoch, mainID: r.mainID,
                                         roster: roster)
        else { return .inconsistent }
        return .group(group)
    }
}

// MARK: Epoch records

/// What an epoch record says: a new membership with a new key, or the group closed.
public enum EpochKind: UInt8, Sendable {
    case members = 1, closed = 2
}

/// One epoch of a group, made and signed only by the main device.
///
/// Layout, big-endian:
/// - The header, 50 bytes: `"FSE2"` ‖ `02` ‖ kind u8 ‖ groupID[16] ‖ epoch u32 ‖ mainID[16] ‖ createdAt u64 (unix
///   seconds).
/// - A members record goes on with `long(roster)`, then a seal count u8 (1…8) and, for each member in device-ID order,
///   deviceID[16] ‖ enc[1120] ‖ ct[48].
/// - Then the signature: mldsa[3309] ‖ ed25519[64], over every byte before it.
///
/// The roster is AES-GCM (`combined`) under `derive(syncKey, .rekey, context: header)`, with the header as associated
/// data. Each seal is the 32-byte sync key, HPKE-sealed to the member's X-Wing key with `info` = the header.
public struct EpochRecord: Equatable, Sendable {
    static let magic = Data("FSE2".utf8)
    static let headerCount = 50
    static let maxBytes = 256 * 1024
    /// Room for the largest roster (8 members with the longest names, and the recovery key) and AES-GCM's nonce and tag.
    static let maxRosterBytes = 32 * 1024
    /// AES-GCM's nonce and tag: the least a sealed roster can be.
    static let minRosterBytes = 12 + 16
    static let encBytes = 1120
    /// The 32-byte sync key and HPKE's 16-byte tag.
    static let sealedKeyBytes = 48

    public let kind: EpochKind
    public let groupID: Data
    public let epoch: UInt32
    public let mainID: SyncDeviceID
    /// In whole seconds.
    public let createdAt: Date
    /// The first 50 bytes: every seal's `info`, and the roster's associated data.
    public let header: Data
    /// The sealed roster; nil when closed.
    public let roster: Data?
    /// The new sync key sealed to each member, by device ID; empty when closed.
    public let seals: [SyncDeviceID: HPKESealed]
    public let signature: HybridSignature
}

extension EpochRecord {
    /// A new record, signed by `signer`, with `createdAt` taken to whole seconds.
    init(kind: EpochKind, groupID: Data, epoch: UInt32, mainID: SyncDeviceID, createdAt: Date, roster: Data?,
         seals: [SyncDeviceID: HPKESealed], signer: MainSigner) throws {
        let createdAt = SyncSeconds.whole(createdAt)
        let header = Self.headerBytes(kind: kind, groupID: groupID, epoch: epoch, mainID: mainID, createdAt: createdAt)
        let signature = try signer.sign(Self.body(kind: kind, header: header, roster: roster, seals: seals))
        self.init(kind: kind, groupID: groupID, epoch: epoch, mainID: mainID, createdAt: createdAt, header: header,
                  roster: roster, seals: seals, signature: signature)
    }

    /// Parses strictly. Over 256 KiB is refused before a byte is read. A version other than 2 is `.unsupportedVersion`
    /// as soon as it's read, since a newer layout can't be parsed. Anything else off the layout (another magic or kind,
    /// a short field, a roster over its cap, 0 or over 8 seals, seals out of device-ID order or repeated, a time after
    /// 9999, trailing bytes) is `.malformed`. No signature is checked here: `SyncGroup.accept` and `join` do that.
    public init(decoding data: Data) throws {
        var r = try SyncWireReader(data, maxBytes: Self.maxBytes)
        guard try r.fixed(count: Self.magic.count) == Self.magic else { throw DeviceSyncError.malformed }
        let version = try r.u8()
        guard version == SyncCrypto.formatVersion else { throw DeviceSyncError.unsupportedVersion(Int(version)) }
        guard let kind = EpochKind(rawValue: try r.u8()) else { throw DeviceSyncError.malformed }
        let groupID = try r.fixed(count: SyncGroup.groupIDBytes)
        let epoch = try r.u32()
        let mainID = try SyncDeviceID(bytes: r.fixed(count: SyncDeviceID.byteCount))
        let createdAt = try SyncSeconds.date(r.u64())
        var roster: Data?
        var seals: [SyncDeviceID: HPKESealed] = [:]
        if kind == .members {
            let sealedRoster = try r.long(max: Self.maxRosterBytes)
            guard sealedRoster.count >= Self.minRosterBytes else { throw DeviceSyncError.malformed }
            roster = sealedRoster
            let count = Int(try r.u8())
            guard (1...SyncGroup.maxMembers).contains(count) else { throw DeviceSyncError.malformed }
            var previous: SyncDeviceID?
            for _ in 0..<count {
                let id = try SyncDeviceID(bytes: r.fixed(count: SyncDeviceID.byteCount))
                // Strictly rising: one way to write each record, and no device twice.
                if let previous, !(previous < id) { throw DeviceSyncError.malformed }
                seals[id] = HPKESealed(enc: try r.fixed(count: Self.encBytes),
                                       ciphertext: try r.fixed(count: Self.sealedKeyBytes), mac: nil)
                previous = id
            }
        }
        let signature = HybridSignature(mldsa: try r.fixed(count: HybridSignature.mldsaBytes),
                                        ed25519: try r.fixed(count: HybridSignature.ed25519Bytes))
        try r.finish()
        self.init(kind: kind, groupID: groupID, epoch: epoch, mainID: mainID, createdAt: createdAt,
                  header: Self.headerBytes(kind: kind, groupID: groupID, epoch: epoch, mainID: mainID,
                                           createdAt: createdAt),
                  roster: roster, seals: seals, signature: signature)
    }

    public func encoded() -> Data {
        var w = SyncWireWriter()
        w.fixed(signature.mldsa, count: HybridSignature.mldsaBytes)
        w.fixed(signature.ed25519, count: HybridSignature.ed25519Bytes)
        return signedBytes + w.data
    }

    /// The 50-byte header.
    static func headerBytes(kind: EpochKind, groupID: Data, epoch: UInt32, mainID: SyncDeviceID,
                            createdAt: Date) -> Data {
        var w = SyncWireWriter()
        w.fixed(magic, count: magic.count)
        w.u8(SyncCrypto.formatVersion)
        w.u8(kind.rawValue)
        w.fixed(groupID, count: SyncGroup.groupIDBytes)
        w.u32(epoch)
        w.fixed(mainID.bytes, count: SyncDeviceID.byteCount)
        w.u64(SyncSeconds.seconds(createdAt))
        return w.data
    }

    /// Every byte before the signature.
    static func body(kind: EpochKind, header: Data, roster: Data?, seals: [SyncDeviceID: HPKESealed]) -> Data {
        var w = SyncWireWriter()
        w.fixed(header, count: headerCount)
        if kind == .members {
            w.long(roster ?? Data(), max: maxRosterBytes)
            w.u8(UInt8(seals.count))
            for (id, seal) in seals.sorted(by: { $0.key < $1.key }) {
                w.fixed(id.bytes, count: SyncDeviceID.byteCount)
                w.fixed(seal.enc, count: encBytes)
                w.fixed(seal.ciphertext, count: sealedKeyBytes)
            }
        }
        return w.data
    }

    /// The bytes the signature covers.
    var signedBytes: Data {
        Self.body(kind: kind, header: header, roster: roster, seals: seals)
    }

    /// Both signatures verify against `key`.
    func isSigned(by key: MainPublicKey) -> Bool {
        key.isValid(signature, for: signedBytes)
    }

    /// The roster's plaintext, opened with `syncKey`: `.forged` when that isn't the key or a byte changed, `.malformed`
    /// for a close, which has none.
    func openRoster(syncKey: SymmetricKey) throws -> Data {
        guard kind == .members, let roster else { throw DeviceSyncError.malformed }
        do {
            let box = try AES.GCM.SealedBox(combined: roster)
            return Data(try AES.GCM.open(box, using: SyncCrypto.derive(syncKey, .rekey, context: header),
                                         authenticating: header))
        } catch {
            throw DeviceSyncError.forged
        }
    }

    /// The roster, opened with `syncKey` and parsed strictly. Members use `SyncGroup.accept`; this is for reading a
    /// record with a key that came from elsewhere.
    func roster(syncKey: SymmetricKey) throws -> SyncRoster {
        try SyncRoster(decoding: openRoster(syncKey: syncKey))
    }
}

/// What a record means for a member (`SyncGroup.accept`).
public enum EpochOutcome: Equatable, Sendable {
    /// A newer epoch this device is in: its new group.
    case advanced(SyncGroup)
    /// The main device closed the group: sync was turned off there.
    case closed
    /// A newer epoch this device isn't in, or can't open: it has to be added again.
    case removed
    /// Another group's record, or one that isn't newer: nothing to do.
    case ignored
    /// Not signed by the main this device knows, or not what that main signed: dropped.
    case forged
}

// MARK: The roster

/// The roster's plaintext, which the keyring also keeps for its group. Big-endian: `short(serviceName)` ‖ mldsa[1952]
/// ‖ ed25519[32] ‖ a recovery flag u8, then [1216] when set ‖ a member count u8 (1…8) ‖ for each member, in device-ID
/// order, deviceID[16] ‖ `short(engineID)` ‖ `string(name)` ‖ role u8 ‖ pub[1216] ‖ joinedAt u64.
struct SyncRoster: Sendable {
    var serviceName: String
    var mainKey: MainPublicKey
    var recoveryKey: Data?
    var members: [SyncMember]

    func write(into w: inout SyncWireWriter) {
        w.short(Data(serviceName.utf8), max: SyncGroup.serviceNameLength)
        w.fixed(mainKey.mldsa, count: MainPublicKey.mldsaBytes)
        w.fixed(mainKey.ed25519, count: MainPublicKey.ed25519Bytes)
        if let recoveryKey {
            w.u8(1)
            w.fixed(recoveryKey, count: DeviceIdentity.publicKeyBytes)
        } else {
            w.u8(0)
        }
        w.u8(UInt8(members.count))
        for m in members {
            w.fixed(m.deviceID.bytes, count: SyncDeviceID.byteCount)
            // `short(engineID)`: a u8 length and the UTF-8, which is what `string` writes for a cap under 256.
            w.string(m.engineID, maxBytes: SyncMember.maxEngineIDBytes)
            w.string(m.name, maxBytes: SyncMember.maxNameBytes)
            w.role(m.role)
            w.fixed(m.publicKey, count: DeviceIdentity.publicKeyBytes)
            w.u64(SyncSeconds.seconds(m.joinedAt))
        }
    }

    /// One roster from `r`, strictly: a 12-character Crockford service name, a recovery flag of 0 or 1, 1…8 members in
    /// strictly rising device-ID order, UTF-8 within its caps (a name over 128 bytes is refused, never trimmed), a known
    /// role and a time no later than 9999. Else `.malformed`.
    static func read(from r: inout SyncWireReader) throws -> SyncRoster {
        let name = try r.short(max: SyncGroup.serviceNameLength)
        guard SyncGroup.isServiceName(name) else { throw DeviceSyncError.malformed }
        let mainKey = MainPublicKey(mldsa: try r.fixed(count: MainPublicKey.mldsaBytes),
                                    ed25519: try r.fixed(count: MainPublicKey.ed25519Bytes))
        let recoveryKey: Data?
        switch try r.u8() {
        case 0: recoveryKey = nil
        case 1: recoveryKey = try r.fixed(count: DeviceIdentity.publicKeyBytes)
        default: throw DeviceSyncError.malformed
        }
        let count = Int(try r.u8())
        guard (1...SyncGroup.maxMembers).contains(count) else { throw DeviceSyncError.malformed }
        var members: [SyncMember] = []
        for _ in 0..<count {
            let id = try SyncDeviceID(bytes: r.fixed(count: SyncDeviceID.byteCount))
            if let last = members.last, !(last.deviceID < id) { throw DeviceSyncError.malformed }
            let engineID = try r.string(maxBytes: SyncMember.maxEngineIDBytes)
            let memberName = try r.string(maxBytes: SyncMember.maxNameBytes)
            let role = try r.role()
            let publicKey = try r.fixed(count: DeviceIdentity.publicKeyBytes)
            let joinedAt = try SyncSeconds.date(r.u64())
            members.append(SyncMember(deviceID: id, engineID: engineID, name: memberName, role: role,
                                      publicKey: publicKey, joinedAt: joinedAt))
        }
        return SyncRoster(serviceName: String(decoding: name, as: UTF8.self), mainKey: mainKey, recoveryKey: recoveryKey,
                          members: members)
    }
}

extension SyncRoster {
    /// A whole roster plaintext, with nothing after it.
    init(decoding plain: Data) throws {
        var r = try SyncWireReader(plain, maxBytes: EpochRecord.maxRosterBytes)
        self = try Self.read(from: &r)
        try r.finish()
    }
}

// MARK: Times

/// Times in the formats: whole unix seconds as a u64, up to the last second of 9999. A reader refuses anything later, so
/// every time it reads is exactly the time written again.
enum SyncSeconds {
    static let latest: UInt64 = 253_402_300_799

    /// `date` in whole seconds, rounded down, and held within 1970…9999.
    static func seconds(_ date: Date) -> UInt64 {
        let s = date.timeIntervalSince1970
        guard s.isFinite, s > 0 else { return 0 }
        guard s < Double(latest) else { return latest }
        return UInt64(s.rounded(.down))
    }

    static func date(_ seconds: UInt64) throws -> Date {
        guard seconds <= latest else { throw DeviceSyncError.malformed }
        return Date(timeIntervalSince1970: TimeInterval(seconds))
    }

    static func whole(_ date: Date) -> Date {
        Date(timeIntervalSince1970: TimeInterval(seconds(date)))
    }
}

// MARK: Redaction

extension SyncGroup: CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    public var description: String { "‹redacted›" }
    public var debugDescription: String { "‹redacted›" }
    /// No children, so `dump` and debuggers that reflect show nothing of the sync key.
    public var customMirror: Mirror { Mirror(self, children: [:]) }
}
