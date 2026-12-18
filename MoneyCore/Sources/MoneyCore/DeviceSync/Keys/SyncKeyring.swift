import CryptoKit
import Foundation
import Security
import Synchronization

/// Everything sync keeps secret on a device, in one Keychain item: its identity, the signer and the recovery seals' MAC
/// key (both only on the main), the group once it has one, and, on the main, the newest epoch record it signed, kept so
/// it can publish it again after a crash. Prints as "‹redacted›".
///
/// Layout, big-endian:
/// - `"FSK2"` ‖ `02` ‖ deviceID[16] ‖ x-wing seed[32];
/// - a signer flag u8, then mldsa seed[32] ‖ ed25519[32] when set;
/// - a recovery-MAC flag u8, then the MAC key[32] when set (only with a signer);
/// - a group flag u8, then groupID[16] ‖ syncKey[32] ‖ epoch u32 ‖ mainID[16] ‖ the roster plaintext when set;
/// - a last-record flag u8, then `long(record)` when set.
public struct SyncKeyring: Sendable {
    static let magic = Data("FSK2".utf8)
    static let maxBytes = 512 * 1024
    static let recoveryMACBytes = 32

    public var identity: DeviceIdentity
    public var signer: MainSigner?
    /// On the main, while the recovery key is on: the recovery seals' MAC key (`RecoveryKey.macKey()`, 256 bits), so it
    /// can seal again every epoch without the recovery key itself. Only the main holds it: a keyring with it and no
    /// signer doesn't read back. A key of another size is a programming error.
    public var recoveryMAC: SymmetricKey?
    public var group: SyncGroup?
    /// The newest epoch record this main signed, as its bytes.
    public var lastRecord: Data?

    public init(identity: DeviceIdentity, signer: MainSigner? = nil, recoveryMAC: SymmetricKey? = nil,
                group: SyncGroup? = nil, lastRecord: Data? = nil) {
        self.identity = identity
        self.signer = signer
        self.recoveryMAC = recoveryMAC
        self.group = group
        self.lastRecord = lastRecord
    }

    public func encoded() -> Data {
        var w = SyncWireWriter()
        w.fixed(Self.magic, count: Self.magic.count)
        w.u8(SyncCrypto.formatVersion)
        w.fixed(identity.deviceID.bytes, count: SyncDeviceID.byteCount)
        w.fixed(identity.seed, count: DeviceIdentity.seedBytes)
        if let signer {
            w.u8(1)
            w.fixed(signer.mldsaSeed, count: MainSigner.seedBytes)
            w.fixed(signer.ed25519Key, count: MainSigner.seedBytes)
        } else {
            w.u8(0)
        }
        if let recoveryMAC {
            w.u8(1)
            w.fixed(recoveryMAC.withUnsafeBytes { Data($0) }, count: Self.recoveryMACBytes)
        } else {
            w.u8(0)
        }
        if let group {
            w.u8(1)
            w.fixed(group.groupID, count: SyncGroup.groupIDBytes)
            w.fixed(group.syncKey.withUnsafeBytes { Data($0) }, count: SyncGroup.syncKeyBytes)
            w.u32(group.epoch)
            w.fixed(group.mainID.bytes, count: SyncDeviceID.byteCount)
            group.roster.write(into: &w)
        } else {
            w.u8(0)
        }
        if let lastRecord {
            w.u8(1)
            w.long(lastRecord, max: EpochRecord.maxBytes)
        } else {
            w.u8(0)
        }
        return w.data
    }

    /// Parses strictly, and only then rebuilds the keys from their seeds. Over 512 KiB is refused before a byte is read;
    /// a version other than 2 is `.unsupportedVersion`; anything else off the layout (a flag other than 0 or 1, a
    /// recovery MAC key without a signer, a group whose main isn't a member, trailing bytes) is `.malformed`.
    public init(decoding data: Data) throws {
        var r = try SyncWireReader(data, maxBytes: Self.maxBytes)
        guard try r.fixed(count: Self.magic.count) == Self.magic else { throw DeviceSyncError.malformed }
        let version = try r.u8()
        guard version == SyncCrypto.formatVersion else { throw DeviceSyncError.unsupportedVersion(Int(version)) }
        let deviceID = try SyncDeviceID(bytes: r.fixed(count: SyncDeviceID.byteCount))
        let seed = try r.fixed(count: DeviceIdentity.seedBytes)

        var signerKeys: (mldsa: Data, ed25519: Data)?
        if try Self.flag(&r) {
            signerKeys = (try r.fixed(count: MainSigner.seedBytes), try r.fixed(count: MainSigner.seedBytes))
        }
        var recoveryMAC: Data?
        if try Self.flag(&r) {
            // Only the main holds it.
            guard signerKeys != nil else { throw DeviceSyncError.malformed }
            recoveryMAC = try r.fixed(count: Self.recoveryMACBytes)
        }
        var groupParts: (groupID: Data, syncKey: Data, epoch: UInt32, mainID: SyncDeviceID, roster: SyncRoster)?
        if try Self.flag(&r) {
            let groupID = try r.fixed(count: SyncGroup.groupIDBytes)
            let syncKey = try r.fixed(count: SyncGroup.syncKeyBytes)
            let epoch = try r.u32()
            let mainID = try SyncDeviceID(bytes: r.fixed(count: SyncDeviceID.byteCount))
            groupParts = (groupID, syncKey, epoch, mainID, try SyncRoster.read(from: &r))
        }
        var lastRecord: Data?
        if try Self.flag(&r) {
            lastRecord = try r.long(max: EpochRecord.maxBytes)
        }
        try r.finish()

        identity = try DeviceIdentity(deviceID: deviceID, seed: seed)
        signer = try signerKeys.map { try MainSigner(mldsaSeed: $0.mldsa, ed25519Key: $0.ed25519) }
        self.recoveryMAC = recoveryMAC.map { SymmetricKey(data: $0) }
        group = try groupParts.map {
            try SyncGroup(groupID: $0.groupID, syncKey: SymmetricKey(data: $0.syncKey), epoch: $0.epoch,
                          mainID: $0.mainID, roster: $0.roster)
        }
        self.lastRecord = lastRecord
    }

    private static func flag(_ r: inout SyncWireReader) throws -> Bool {
        switch try r.u8() {
        case 0: return false
        case 1: return true
        default: throw DeviceSyncError.malformed
        }
    }
}

extension SyncKeyring: CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    public var description: String { "‹redacted›" }
    public var debugDescription: String { "‹redacted›" }
    /// No children, so `dump` and debuggers that reflect show nothing of the keys.
    public var customMirror: Mirror { Mirror(self, children: [:]) }
}

/// Where a device keeps its keyring.
public protocol SyncKeyringStore: Sendable {
    /// The keyring, or nil when this device has none. A keyring that's there but can't be read yet (an iPhone not
    /// unlocked since it started) throws `DeviceSyncError.filesUnavailable`: never nil, which would read as "no group".
    func load() throws -> SyncKeyring?
    func save(_ keyring: SyncKeyring) throws
    func delete() throws
}

/// The keyring as one generic-password Keychain item, readable after first unlock, on this device only, never synced.
public struct KeychainSyncKeyringStore: SyncKeyringStore {
    public let service: String
    public let account: String

    public init(service: String = AppIdentity.main.named("devicesync"), account: String = "sync.keyring") {
        self.service = service
        self.account = account
    }

    private var query: [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecUseDataProtectionKeychain as String: true,
        ]
    }

    public func load() throws -> SyncKeyring? {
        var q = query
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var out: CFTypeRef?
        let status = SecItemCopyMatching(q as CFDictionary, &out)
        return try Self.keyring(status: status, data: out)
    }

    /// What a Keychain read means. Only "not found" is no keyring. An item that can't be read yet is
    /// `.filesUnavailable`, one that doesn't parse is `.malformed`, and any other status is `VaultError.keychain`.
    static func keyring(status: OSStatus, data: CFTypeRef?) throws -> SyncKeyring? {
        switch status {
        case errSecSuccess:
            guard let bytes = data as? Data else { throw DeviceSyncError.malformed }
            return try SyncKeyring(decoding: bytes)
        case errSecItemNotFound:
            return nil
        default:
            throw failure(status)
        }
    }

    /// Replaces the keyring in place, or adds it when there's none. It never deletes first, so a failed write leaves
    /// the old keyring rather than none.
    public func save(_ keyring: SyncKeyring) throws {
        let bytes = keyring.encoded()
        let updated = SecItemUpdate(query as CFDictionary, [kSecValueData as String: bytes] as CFDictionary)
        if updated == errSecSuccess { return }
        guard updated == errSecItemNotFound else { throw Self.failure(updated) }
        var add = query
        add[kSecValueData as String] = bytes
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        let added = SecItemAdd(add as CFDictionary, nil)
        guard added == errSecSuccess else { throw Self.failure(added) }
    }

    /// Deletes the keyring, and with it the first sync format's pairing item (`deleteOldPairing`), so Off, Leave and
    /// Delete all data leave none of sync's Keychain items.
    public func delete() throws {
        deleteOldPairing()
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw Self.failure(status) }
    }

    /// The account of the item the first sync format kept its Nearby pairing in (a pairing key and the Mac's service
    /// name), under this same service. Nothing reads it any more.
    public static let oldPairingAccount = "nearby.pairing"

    /// That item, by name.
    var oldPairingQuery: [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: Self.oldPairingAccount,
            kSecUseDataProtectionKeychain as String: true,
        ]
    }

    /// Deletes the first sync format's pairing item if it's there, by name, never reading it. Also tried at every
    /// launch but a demo's; one that can't be deleted yet (an iPhone not unlocked since it started) waits for the next.
    public func deleteOldPairing() {
        _ = SecItemDelete(oldPairingQuery as CFDictionary)
    }

    /// Not readable or writable yet (before the first unlock) is `.filesUnavailable`; anything else is the status.
    private static func failure(_ status: OSStatus) -> Error {
        status == errSecInteractionNotAllowed ? DeviceSyncError.filesUnavailable : VaultError.keychain(status)
    }
}

/// In memory, for tests, previews and the simulation. With `failLoads`, `load` throws `.filesUnavailable`, as the
/// Keychain does before the first unlock.
public final class MemorySyncKeyringStore: SyncKeyringStore {
    private struct State {
        var keyring: SyncKeyring?
        var failLoads: Bool
        var failSaves = false
        var failDeletes = false
    }

    private let state: Mutex<State>

    public init(_ keyring: SyncKeyring? = nil, failLoads: Bool = false) {
        state = Mutex(State(keyring: keyring, failLoads: failLoads))
    }

    public var failLoads: Bool {
        get { state.withLock { $0.failLoads } }
        set { state.withLock { $0.failLoads = newValue } }
    }

    /// Saves throw and keep nothing, as a Keychain that refused the write.
    public var failSaves: Bool {
        get { state.withLock { $0.failSaves } }
        set { state.withLock { $0.failSaves = newValue } }
    }

    public func load() throws -> SyncKeyring? {
        try state.withLock { s in
            if s.failLoads { throw DeviceSyncError.filesUnavailable }
            return s.keyring
        }
    }

    public func save(_ keyring: SyncKeyring) throws {
        try state.withLock { s in
            if s.failSaves { throw DeviceSyncError.filesUnavailable }
            s.keyring = keyring
        }
    }

    /// Deletes throw and keep the keyring, as a Keychain that refused the delete.
    public var failDeletes: Bool {
        get { state.withLock { $0.failDeletes } }
        set { state.withLock { $0.failDeletes = newValue } }
    }

    public func delete() throws {
        try state.withLock { s in
            if s.failDeletes { throw DeviceSyncError.filesUnavailable }
            s.keyring = nil
        }
    }
}
