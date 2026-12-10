import CloudKit
import CryptoKit
import Foundation

/// How one device's sync bundle is laid out as CloudKit records, and how the other device puts it back together.
///
/// A device keeps one manifest (`"manifest-<deviceID>"`) and as many chunks (`"chunk-<deviceID>-<i>"`) as its latest
/// bundle needs, each overwritten by the next bundle. Every value is in `encryptedValues`, which CloudKit encrypts end
/// to end with keys from the person's iCloud Keychain, so Apple can't read any of it. There are no plain fields.
///
/// A bundle is put back together only when the manifest and every chunk of the manifest's generation are present and
/// the SHA-256 of the joined chunks matches the manifest's.
public enum ICloudChunks {
    public static let containerID = "iCloud.com.example.money"
    public static let zoneName = "DeviceSync"
    /// Under CloudKit's 1 MB record limit, with room for the other fields and the encryption overhead.
    public static let chunkBytes = 750_000

    static let manifestType = "SyncManifest"
    static let chunkType = "SyncChunk"
    static let manifestPrefix = "manifest-"
    static let chunkPrefix = "chunk-"
    /// More chunks than the largest bundle the codec accepts could fill: a manifest claiming more is refused at once.
    static let maxChunkCount = (DeviceSyncCodec.maxDecompressedBytes + chunkBytes - 1) / chunkBytes

    enum Field {
        static let generation = "generation"
        static let chunkCount = "chunkCount"
        static let sha256 = "sha256"
        static let role = "role"
        static let createdAt = "createdAt"
        static let index = "index"
        static let data = "data"
    }

    /// The sync zone in the person's private database.
    public static func zoneID() -> CKRecordZone.ID {
        CKRecordZone.ID(zoneName: zoneName, ownerName: CKCurrentUserDefaultName)
    }

    static func manifestName(deviceID: String) -> String { manifestPrefix + deviceID }
    static func chunkName(deviceID: String, index: Int) -> String { "\(chunkPrefix)\(deviceID)-\(index)" }

    static func chunkCount(forByteCount count: Int) -> Int { (count + chunkBytes - 1) / chunkBytes }

    // MARK: Writing

    /// The records for one bundle: its chunks in order, then the manifest. Sending them in this order means the other
    /// device never sees a manifest before the chunks it names.
    public static func records(for bundle: Data, deviceID: String, role: DeviceRole, generation: Int,
                               zoneID: CKRecordZone.ID, now: Date = Date()) -> [CKRecord] {
        let count = chunkCount(forByteCount: bundle.count)
        var out: [CKRecord] = []
        out.reserveCapacity(count + 1)
        for i in 0..<count {
            let start = bundle.startIndex + i * chunkBytes
            let end = min(start + chunkBytes, bundle.endIndex)
            let id = CKRecord.ID(recordName: chunkName(deviceID: deviceID, index: i), zoneID: zoneID)
            let chunk = CKRecord(recordType: chunkType, recordID: id)
            chunk.encryptedValues[Field.generation] = generation
            chunk.encryptedValues[Field.index] = i
            chunk.encryptedValues[Field.data] = Data(bundle[start..<end])
            out.append(chunk)
        }
        let id = CKRecord.ID(recordName: manifestName(deviceID: deviceID), zoneID: zoneID)
        let manifest = CKRecord(recordType: manifestType, recordID: id)
        manifest.encryptedValues[Field.generation] = generation
        manifest.encryptedValues[Field.chunkCount] = count
        manifest.encryptedValues[Field.sha256] = sha256(bundle)
        manifest.encryptedValues[Field.role] = role.rawValue
        manifest.encryptedValues[Field.createdAt] = now
        out.append(manifest)
        return out
    }

    // MARK: Reading

    /// Puts a device's bundle back together from its records, or nil unless the manifest names at least one chunk, every
    /// chunk of its generation is there and the SHA-256 matches. Records of other devices, other generations and
    /// leftover chunks past the manifest's count are ignored.
    public static func assemble(_ records: [CKRecord], deviceID: String) -> (generation: Int, data: Data)? {
        assemble(pieces: records.compactMap { piece(from: $0) }, deviceID: deviceID)
    }

    static func assemble(pieces: [ICloudPiece], deviceID: String) -> (generation: Int, data: Data)? {
        let mine = pieces.filter { $0.deviceID == deviceID }
        guard let manifest = mine.filter({ $0.kind == .manifest }).max(by: { $0.generation < $1.generation }),
              manifest.chunkCount > 0, manifest.chunkCount <= maxChunkCount else { return nil }
        var chunks: [Int: Data] = [:]
        for p in mine where p.kind == .chunk && p.generation == manifest.generation && p.index < manifest.chunkCount
            && p.data.count <= chunkBytes {
            chunks[p.index] = p.data
        }
        guard chunks.count == manifest.chunkCount else { return nil }
        var data = Data()
        data.reserveCapacity(chunks.values.reduce(0) { $0 + $1.count })
        for i in 0..<manifest.chunkCount {
            guard let chunk = chunks[i] else { return nil }
            data.append(chunk)
        }
        guard sha256(data) == manifest.sha256 else { return nil }
        return (manifest.generation, data)
    }

    /// One record's contents, read only from its encrypted values, or nil if it isn't a complete manifest or chunk.
    static func piece(from record: CKRecord) -> ICloudPiece? {
        let values = record.encryptedValues
        let name = record.recordID.recordName
        guard let generation: Int = values[Field.generation] else { return nil }
        switch record.recordType {
        case manifestType:
            guard name.hasPrefix(manifestPrefix), let device = owner(ofRecordName: name),
                  let count: Int = values[Field.chunkCount],
                  let hash: Data = values[Field.sha256], hash.count == SHA256.byteCount,
                  let roleName: String = values[Field.role], let role = DeviceRole(rawValue: roleName),
                  let createdAt: Date = values[Field.createdAt] else { return nil }
            return ICloudPiece(kind: .manifest, deviceID: device, generation: generation, chunkCount: count,
                               sha256: hash, role: role, createdAt: createdAt)
        case chunkType:
            guard let (device, index) = parseChunkName(name), let stored: Int = values[Field.index], stored == index,
                  let data: Data = values[Field.data] else { return nil }
            return ICloudPiece(kind: .chunk, deviceID: device, generation: generation, index: index, data: data)
        default:
            return nil
        }
    }

    /// The device a manifest or chunk record name belongs to. Device IDs may contain dashes: a chunk's index is
    /// whatever follows the last one.
    static func owner(ofRecordName name: String) -> String? {
        if name.hasPrefix(manifestPrefix) {
            let device = String(name.dropFirst(manifestPrefix.count))
            return device.isEmpty ? nil : device
        }
        return parseChunkName(name)?.deviceID
    }

    static func parseChunkName(_ name: String) -> (deviceID: String, index: Int)? {
        guard name.hasPrefix(chunkPrefix) else { return nil }
        let rest = name.dropFirst(chunkPrefix.count)
        guard let dash = rest.lastIndex(of: "-") else { return nil }
        let device = rest[..<dash]
        let digits = rest[rest.index(after: dash)...]
        guard !device.isEmpty, let index = Int(digits), index >= 0, String(index) == digits else { return nil }
        return (String(device), index)
    }

    /// Sort key for sending: chunk saves by index, then chunk deletions, then the manifest, then anything else.
    static func sendOrder(_ recordName: String, isSave: Bool) -> (Int, Int) {
        if let (_, index) = parseChunkName(recordName) { return (isSave ? 0 : 1, index) }
        if recordName.hasPrefix(manifestPrefix) { return (isSave ? 2 : 1, Int.max) }
        return (3, 0)
    }

    static func sha256(_ data: Data) -> Data {
        Data(SHA256.hash(data: data))
    }
}

/// A manifest or chunk as read from its record. This is also how the transport keeps the other device's records on
/// disk until a whole bundle is in. A field added later must be optional (synthesized decoding then treats it as
/// decode-if-present): otherwise an inbox written by an older version doesn't decode, and the transport starts over,
/// which is safe but refetches everything.
struct ICloudPiece: Codable, Sendable, Equatable {
    enum Kind: String, Codable, Sendable { case manifest, chunk }

    var kind: Kind
    var deviceID: String
    var generation: Int
    /// Chunks only.
    var index = 0
    var data = Data()
    /// Manifests only.
    var chunkCount = 0
    var sha256 = Data()
    var role: DeviceRole?
    var createdAt: Date?

    init(kind: Kind, deviceID: String, generation: Int, index: Int = 0, data: Data = Data(), chunkCount: Int = 0,
         sha256: Data = Data(), role: DeviceRole? = nil, createdAt: Date? = nil) {
        self.kind = kind
        self.deviceID = deviceID
        self.generation = generation
        self.index = index
        self.data = data
        self.chunkCount = chunkCount
        self.sha256 = sha256
        self.role = role
        self.createdAt = createdAt
    }

    var recordName: String {
        switch kind {
        case .manifest: ICloudChunks.manifestName(deviceID: deviceID)
        case .chunk: ICloudChunks.chunkName(deviceID: deviceID, index: index)
        }
    }
}
