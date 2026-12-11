import CloudKit
import Foundation

/// One v2 record as read: its group and device from its name, and its sealed payload. Nothing in it is plaintext.
public enum ICloudPiece2: Codable, Equatable, Sendable {
    case manifest(group: String, device: String, payload: Data)
    case chunk(group: String, device: String, index: UInt32, payload: Data)
    case epoch(group: String, payload: Data)
    case recovery(group: String, payload: Data)
    case recoveryBanks(group: String, payload: Data)
    /// A v1 manifest or chunk, known by its name only. Never read: it's there to be deleted.
    case legacy(recordName: String)

    /// The record this piece came from.
    public var recordName: String {
        switch self {
        case .manifest(let g, let d, _): ICloudRecords2.manifestName(group: g, device: d)
        case .chunk(let g, let d, let i, _): ICloudRecords2.chunkName(group: g, device: d, index: i)
        case .epoch(let g, _): ICloudRecords2.epochPrefix + g
        case .recovery(let g, _): ICloudRecords2.recoveryPrefix + g
        case .recoveryBanks(let g, _): ICloudRecords2.recoveryBanksPrefix + g
        case .legacy(let name): name
        }
    }

    /// The group's hex ID, or nil for a legacy record.
    public var group: String? {
        switch self {
        case .manifest(let g, _, _), .chunk(let g, _, _, _), .epoch(let g, _), .recovery(let g, _),
             .recoveryBanks(let g, _): g
        case .legacy: nil
        }
    }
}

/// How the iCloud copy is laid out as CloudKit records, version 2 (design §6). Every record has one field,
/// `encryptedValues["payload"]`, holding bytes that `BundleSeal`, `EpochRecord` or the recovery seal already sealed.
/// Names are lowercase hex only (`m2-<group>-<device>`, `c2-<group>-<device>-<i>`, `e2-<group>`, `r2-<group>`,
/// `rb2-<group>`): they carry no engine ID, device name or model. The v1 types stay readable as names only, so they can
/// be deleted; their fields are never decoded.
public enum ICloudRecords2 {
    public static let manifestType = "SyncManifest2"
    public static let chunkType = "SyncChunk2"
    public static let epochType = "SyncEpoch"
    public static let recoveryType = "SyncRecovery"
    public static let recoveryBanksType = "SyncRecoveryBanks"
    /// The v1 types: deletion only.
    public static let legacyManifestType = "SyncManifest"
    public static let legacyChunkType = "SyncChunk"

    public static let payloadKey = "payload"

    static let manifestPrefix = "m2-"
    static let chunkPrefix = "c2-"
    static let epochPrefix = "e2-"
    static let recoveryPrefix = "r2-"
    static let recoveryBanksPrefix = "rb2-"

    /// Payload caps by type, each read before the payload is kept.
    /// - Manifest: 174 bytes at version 2; read up to 64 KiB so a newer, longer one reaches the version check.
    /// - Chunk: `BundleSeal.chunkBytes` of plaintext is 750,000, but a bundle may use chunks up to 1,000,000 plus the
    ///   4-byte index and 16-byte tag.
    /// - Epoch: `EpochRecord`'s own cap, 256 KiB.
    /// - Recovery (the sync key sealed to the recovery public key): a few KiB, 4 KiB.
    /// - Recovery banks (each bank's login sealed to the recovery public key): 512 KiB, under CloudKit's 1 MB.
    public static let maxManifestBytes = BundleSeal.maxManifestReadBytes
    public static let maxChunkBytes = 1_000_020
    public static let maxEpochBytes = 256 * 1024
    public static let maxRecoveryBytes = 4 * 1024
    public static let maxRecoveryBanksBytes = 512 * 1024

    static let groupHexCount = 32
    static let deviceHexCount = 32

    // MARK: Names

    static func hex(_ data: Data) -> String { data.map { String(format: "%02x", $0) }.joined() }

    static func manifestName(group: String, device: String) -> String { "\(manifestPrefix)\(group)-\(device)" }
    static func chunkName(group: String, device: String, index: UInt32) -> String {
        "\(chunkPrefix)\(group)-\(device)-\(index)"
    }

    /// What a v2 record name says, parsed strictly: the prefix, lowercase hex of the right length, a canonical index.
    enum ParsedName: Equatable {
        case manifest(group: String, device: String)
        case chunk(group: String, device: String, index: UInt32)
        case epoch(group: String)
        case recovery(group: String)
        case recoveryBanks(group: String)

        var group: String {
            switch self {
            case .manifest(let g, _), .chunk(let g, _, _), .epoch(let g), .recovery(let g), .recoveryBanks(let g): g
            }
        }
    }

    static func isHex(_ s: Substring, count: Int) -> Bool {
        s.utf8.count == count && s.utf8.allSatisfy { ($0 >= 0x30 && $0 <= 0x39) || ($0 >= 0x61 && $0 <= 0x66) }
    }

    static func parse(name: String) -> ParsedName? {
        func only(_ prefix: String) -> Substring? {
            name.hasPrefix(prefix) ? name.dropFirst(prefix.count) : nil
        }
        // "rb2-" and "r2-" share no prefix, and neither does "c2-" or "m2-" with another.
        if let rest = only(manifestPrefix) {
            let parts = rest.split(separator: "-", omittingEmptySubsequences: false)
            guard parts.count == 2, isHex(parts[0], count: groupHexCount), isHex(parts[1], count: deviceHexCount)
            else { return nil }
            return .manifest(group: String(parts[0]), device: String(parts[1]))
        }
        if let rest = only(chunkPrefix) {
            let parts = rest.split(separator: "-", omittingEmptySubsequences: false)
            guard parts.count == 3, isHex(parts[0], count: groupHexCount), isHex(parts[1], count: deviceHexCount),
                  let index = UInt32(parts[2]), index < UInt32(BundleSeal.maxChunks), String(index) == parts[2]
            else { return nil }
            return .chunk(group: String(parts[0]), device: String(parts[1]), index: index)
        }
        for (prefix, make) in [(epochPrefix, ParsedName.epoch), (recoveryPrefix, ParsedName.recovery),
                               (recoveryBanksPrefix, ParsedName.recoveryBanks)] as [(String, (String) -> ParsedName)] {
            if let rest = only(prefix) {
                guard isHex(rest, count: groupHexCount) else { return nil }
                return make(String(rest))
            }
        }
        return nil
    }

    /// The v2 record names among `names` whose group is `group` (32 lowercase hex characters). A name that doesn't parse
    /// is never matched, and no name matches by containing the group somewhere.
    public static func recordNames(ofGroup group: String, among names: [String]) -> [String] {
        names.filter { parse(name: $0)?.group == group }
    }

    // MARK: Writing

    /// The records for one sealed bundle: the chunks in order, then the manifest, so a reader never sees a manifest
    /// before the chunks it names.
    public static func records(for sealed: SealedBundle, zoneID: CKRecordZone.ID) -> [CKRecord] {
        let group = hex(sealed.header.groupID)
        let device = sealed.header.deviceID.hex
        var out: [CKRecord] = []
        out.reserveCapacity(sealed.chunks.count + 1)
        for (i, chunk) in sealed.chunks.enumerated() {
            out.append(make(chunkType, chunkName(group: group, device: device, index: UInt32(i)), chunk, zoneID))
        }
        out.append(make(manifestType, manifestName(group: group, device: device), sealed.manifest, zoneID))
        return out
    }

    /// An epoch's sealed record (`EpochRecord.encoded()`), one per group.
    public static func record(epoch: Data, groupID: Data, zoneID: CKRecordZone.ID) -> CKRecord {
        make(epochType, epochPrefix + hex(groupID), epoch, zoneID)
    }

    /// The sync key sealed to the recovery public key, one per group.
    public static func record(recovery: Data, groupID: Data, zoneID: CKRecordZone.ID) -> CKRecord {
        make(recoveryType, recoveryPrefix + hex(groupID), recovery, zoneID)
    }

    /// The bank logins sealed to the recovery public key, one per group.
    public static func record(recoveryBanks: Data, groupID: Data, zoneID: CKRecordZone.ID) -> CKRecord {
        make(recoveryBanksType, recoveryBanksPrefix + hex(groupID), recoveryBanks, zoneID)
    }

    /// `fresh`'s payload on top of `base`, the last known server copy of the same record (its ID, type and change tag
    /// only), so saving it updates that copy. With no base, or one of another record, it's a copy of `fresh` with no
    /// server metadata (the server's copy is gone). The payload was sealed when a builder above made `fresh`: this only
    /// moves it, and a record without one is returned as it is.
    public static func rebased(_ fresh: CKRecord, onto base: CKRecord?) -> CKRecord {
        guard let payload = payload(of: fresh) else { return fresh }
        guard let record = base, record.recordID == fresh.recordID, record.recordType == fresh.recordType else {
            return make(fresh.recordType, fresh.recordID.recordName, payload, fresh.recordID.zoneID)
        }
        record.encryptedValues[payloadKey] = payload
        return record
    }

    private static func make(_ type: String, _ name: String, _ payload: Data, _ zoneID: CKRecordZone.ID) -> CKRecord {
        let record = CKRecord(recordType: type, recordID: CKRecord.ID(recordName: name, zoneID: zoneID))
        record.encryptedValues[payloadKey] = payload
        return record
    }

    // MARK: Reading

    /// The sealed payload a record holds, as is: for the transport to tell which copy of its own record the server
    /// confirmed. Never opened.
    static func payload(of r: CKRecord) -> Data? {
        r.encryptedValues[payloadKey]
    }

    /// What a record holds, or nil for an unknown type, a name that doesn't parse, a name that doesn't fit its type, or
    /// a payload that's missing, empty or over its type's cap. The v1 types are `.legacy` without a field read.
    public static func piece(from r: CKRecord) -> ICloudPiece2? {
        let name = r.recordID.recordName
        if r.recordType == legacyManifestType || r.recordType == legacyChunkType { return .legacy(recordName: name) }
        guard let parsed = parse(name: name) else { return nil }
        let cap: Int
        switch (r.recordType, parsed) {
        case (manifestType, .manifest): cap = maxManifestBytes
        case (chunkType, .chunk): cap = maxChunkBytes
        case (epochType, .epoch): cap = maxEpochBytes
        case (recoveryType, .recovery): cap = maxRecoveryBytes
        case (recoveryBanksType, .recoveryBanks): cap = maxRecoveryBanksBytes
        default: return nil
        }
        guard let payload: Data = r.encryptedValues[payloadKey], !payload.isEmpty, payload.count <= cap else {
            return nil
        }
        switch parsed {
        case .manifest(let g, let d): return .manifest(group: g, device: d, payload: payload)
        case .chunk(let g, let d, let i): return .chunk(group: g, device: d, index: i, payload: payload)
        case .epoch(let g): return .epoch(group: g, payload: payload)
        case .recovery(let g): return .recovery(group: g, payload: payload)
        case .recoveryBanks(let g): return .recoveryBanks(group: g, payload: payload)
        }
    }
}
