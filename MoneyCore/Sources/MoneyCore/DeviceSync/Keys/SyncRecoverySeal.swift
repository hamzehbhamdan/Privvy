import CryptoKit
import Foundation

// MARK: The recovered group

/// What the recovery key opens from a `SyncRecovery` record: the group's ID, its epoch and sync key at the time of the
/// seal, and its main device's ID and signing key, which check that epoch's record. Prints as "‹redacted›".
public struct RecoveredGroup: Sendable {
    public let groupID: Data
    public let epoch: UInt32
    public let syncKey: SymmetricKey
    public let mainID: SyncDeviceID
    public let mainKey: MainPublicKey
}

// MARK: The sync key's seal

/// The `SyncRecovery` payload (design §8): the group's sync key and main key, HPKE-sealed to the recovery public key.
/// The main device makes one every epoch while the recovery key is on, replacing the last.
///
/// Layout, big-endian, 3225 bytes: the header `"FSR2"` ‖ `02` ‖ groupID[16] ‖ epoch u32 (25 bytes), then enc[1120] ‖
/// ct[2048] ‖ mac[32]. The plaintext is syncKey[32] ‖ mainID[16] ‖ mldsa[1952] ‖ ed25519[32]. HPKE's `info` is
/// `finsync/v2/recovery` ‖ the header. The MAC is HMAC-SHA256 over `info ‖ enc ‖ ct` under `RecoveryKey.macKey()`:
/// anyone can seal to the recovery public key, which every member has seen, but only the recovery key and the main
/// (which keeps the MAC key) can make a seal that opens. Only the recovery key opens one.
public enum SyncRecoverySeal {
    static let magic = Data("FSR2".utf8)
    static let encBytes = 1120
    static let macBytes = 32
    static let plaintextBytes = SyncGroup.syncKeyBytes + SyncDeviceID.byteCount + MainPublicKey.mldsaBytes
        + MainPublicKey.ed25519Bytes
    /// The plaintext and HPKE's 16-byte tag: 2048 bytes.
    static let ciphertextBytes = plaintextBytes + 16
    static let payloadBytes = RecoveryHeader.byteCount + encBytes + ciphertextBytes + macBytes

    /// The seal of `g`'s current sync key and main key, to its recovery public key, with a MAC under `macKey` (the
    /// recovery key's `macKey()`, which the main keeps). A group without a recovery key, or with one that isn't an
    /// X-Wing public key, or a MAC key that isn't 256 bits, is `.malformed`.
    public static func seal(_ g: SyncGroup, macKey: SymmetricKey) throws -> Data {
        guard let recoveryPublicKey = g.recoveryKey, macKey.bitCount == macBytes * 8 else {
            throw DeviceSyncError.malformed
        }
        let recipient = try SyncGroup.recipient(recoveryPublicKey)
        let header = try RecoveryHeader(magic: magic, groupID: g.groupID, epoch: g.epoch)
        var plain = SyncWireWriter()
        plain.fixed(g.syncKey.withUnsafeBytes { Data($0) }, count: SyncGroup.syncKeyBytes)
        plain.fixed(g.mainID.bytes, count: SyncDeviceID.byteCount)
        plain.fixed(g.mainKey.mldsa, count: MainPublicKey.mldsaBytes)
        plain.fixed(g.mainKey.ed25519, count: MainPublicKey.ed25519Bytes)
        let sealed: HPKESealed
        do {
            sealed = try SyncCrypto.seal(plain.data, to: recipient, info: header.info, macKey: macKey)
        } catch {
            throw DeviceSyncError.malformed
        }
        guard let mac = sealed.mac else { throw DeviceSyncError.malformed }
        var w = SyncWireWriter()
        w.fixed(header.encoded, count: RecoveryHeader.byteCount)
        w.fixed(sealed.enc, count: encBytes)
        w.fixed(sealed.ciphertext, count: ciphertextBytes)
        w.fixed(mac, count: macBytes)
        return w.data
    }

    /// Opens a payload with the recovery key. It's parsed strictly first: anything but exactly 3225 bytes, another
    /// magic, or epoch 0 is `.malformed`, and a version other than 2 is `.unsupportedVersion` as soon as it's read.
    /// Then the MAC, before HPKE is touched: one the recovery key's MAC key didn't make is `.forged`. Then the seal:
    /// another key, or any changed byte, is `.forged`. A plaintext off its layout is `.malformed`.
    public static func open(_ payload: Data, key: RecoveryKey) throws -> RecoveredGroup {
        var r = try SyncWireReader(payload, maxBytes: payloadBytes)
        let header = try RecoveryHeader.read(from: &r, magic: magic)
        let sealed = HPKESealed(enc: try r.fixed(count: encBytes), ciphertext: try r.fixed(count: ciphertextBytes),
                                mac: try r.fixed(count: macBytes))
        try r.finish()

        let plain = try SyncCrypto.open(sealed, with: key.privateKey(), info: header.info, macKey: key.macKey())
        var p = try SyncWireReader(plain, maxBytes: plaintextBytes)
        let syncKey = SymmetricKey(data: try p.fixed(count: SyncGroup.syncKeyBytes))
        let mainID = try SyncDeviceID(bytes: p.fixed(count: SyncDeviceID.byteCount))
        let mainKey = MainPublicKey(mldsa: try p.fixed(count: MainPublicKey.mldsaBytes),
                                    ed25519: try p.fixed(count: MainPublicKey.ed25519Bytes))
        try p.finish()
        return RecoveredGroup(groupID: header.groupID, epoch: header.epoch, syncKey: syncKey, mainID: mainID,
                              mainKey: mainKey)
    }
}

// MARK: The header

/// The 25 bytes both recovery seals start with: magic[4] ‖ `02` ‖ groupID[16] ‖ epoch u32. `"FSR2"` is the sync key's
/// seal, `"FSRB"` the bank logins'. The header follows `finsync/v2/recovery` in HPKE's `info` (`recovery` is the one
/// label used as an HPKE `info` prefix rather than in HKDF), and the MAC covers that `info`, so neither seal (nor its
/// MAC) passes as the other, or under another group or epoch. Nothing in it is secret.
struct RecoveryHeader: Equatable, Sendable {
    static let byteCount = 25

    let magic: Data
    let groupID: Data
    let epoch: UInt32

    /// A header to write: a 16-byte group ID and an epoch of at least 1, else `.malformed`.
    init(magic: Data, groupID: Data, epoch: UInt32) throws {
        guard groupID.count == SyncGroup.groupIDBytes, epoch >= 1 else { throw DeviceSyncError.malformed }
        self.magic = magic
        self.groupID = Data(groupID)
        self.epoch = epoch
    }

    var encoded: Data {
        var w = SyncWireWriter()
        w.fixed(magic, count: 4)
        w.u8(SyncCrypto.formatVersion)
        w.fixed(groupID, count: SyncGroup.groupIDBytes)
        w.u32(epoch)
        return w.data
    }

    /// HPKE's `info`: `finsync/v2/recovery` ‖ the header.
    var info: Data { SyncCrypto.Label.recovery.info + encoded }

    /// One header from `r`. The magic first (another is `.malformed`), then the version: anything but 2 is
    /// `.unsupportedVersion` as soon as it's read, since a newer layout can't be parsed. Then a short field, or epoch 0,
    /// is `.malformed`.
    static func read(from r: inout SyncWireReader, magic: Data) throws -> RecoveryHeader {
        guard try r.fixed(count: magic.count) == magic else { throw DeviceSyncError.malformed }
        let version = try r.u8()
        guard version == SyncCrypto.formatVersion else { throw DeviceSyncError.unsupportedVersion(Int(version)) }
        let groupID = try r.fixed(count: SyncGroup.groupIDBytes)
        return try RecoveryHeader(magic: magic, groupID: groupID, epoch: try r.u32())
    }
}

// MARK: Redaction

extension RecoveredGroup: CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    public var description: String { "‹redacted›" }
    public var debugDescription: String { "‹redacted›" }
    /// No children, so `dump` and debuggers that reflect show nothing of the sync key.
    public var customMirror: Mirror { Mirror(self, children: [:]) }
}
