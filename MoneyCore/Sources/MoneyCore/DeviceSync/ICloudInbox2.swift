import Foundation

/// What the inbox lists once it's whole.
public enum ICloudReady: Equatable, Sendable {
    case epoch(Data)
    case bundle(manifest: Data, chunks: [UInt32: Data])
    case recovery(Data)
    case recoveryBanks(Data)
}

/// The v2 inbox: the other devices' sealed pieces that came in, kept until a caller consumes them, and the highest
/// (epoch, generation) accepted from each device (the rollback marks). It's kept on disk: CKSyncEngine fetches
/// incrementally, so pieces fetched before a quit don't come again.
///
/// It only lists. It doesn't know the group's epoch, so it never drops a listed bundle itself and never judges one:
/// the caller reads the header first (`BundleSeal.header(ofManifest:)`), applies the epoch record, then opens bundles.
/// Marks are keyed by the bundle's header, never by a CloudKit record name, and only ever rise: `remove(recordName:)`
/// (a record deleted on the server) leaves them alone, so deleting and re-uploading an old bundle can't roll anyone
/// back.
struct ICloudInbox2: Codable, Sendable {
    static let formatVersion = 2

    /// By record name; a newer copy of a record replaces the older one.
    private(set) var pieces: [String: ICloudPiece2] = [:]
    /// `"<group hex>-<device hex>"` to the highest mark accepted from that device in that group.
    private(set) var accepted: [String: SyncMark] = [:]

    init() {}

    // MARK: Pieces

    /// The most payload bytes held at once: two full bundles' worth of chunks.
    static let maxPayloadBytes = 2 * BundleSeal.maxChunks * ICloudRecords2.maxChunkBytes

    /// The payload bytes held.
    var payloadBytes: Int { pieces.values.reduce(0) { $0 + Self.payloadCount($1) } }

    private static func payloadCount(_ p: ICloudPiece2) -> Int {
        switch p {
        case .manifest(_, _, let d), .chunk(_, _, _, let d), .epoch(_, let d), .recovery(_, let d),
             .recoveryBanks(_, let d): d.count
        case .legacy: 0
        }
    }

    /// Keeps a piece. A legacy record is never kept. Returns false only when the piece was refused because keeping it
    /// would put the held payload over `maxPayloadBytes`: it isn't stored and nothing held is evicted (a newer copy of a
    /// record held replaces it, so it counts only the difference). Callers call `prune` after applying an epoch and on
    /// each fetch, which is what keeps this from refusing a real piece.
    @discardableResult
    mutating func receive(_ piece: ICloudPiece2) -> Bool {
        if case .legacy = piece { return true }
        let replaced = pieces[piece.recordName].map(Self.payloadCount) ?? 0
        guard payloadBytes - replaced + Self.payloadCount(piece) <= Self.maxPayloadBytes else { return false }
        pieces[piece.recordName] = piece
        return true
    }

    /// Drops every manifest and chunk that isn't from `group` and one of `members`, and every epoch, recovery and
    /// recovery-banks piece of another group. Never touches `accepted`: marks are never evicted.
    mutating func prune(keeping group: Data, members: Set<SyncDeviceID>) {
        let g = ICloudRecords2.hex(group)
        let devices = Set(members.map(\.hex))
        pieces = pieces.filter { _, p in
            switch p {
            case .manifest(let pg, let d, _), .chunk(let pg, let d, _, _): pg == g && devices.contains(d)
            case .epoch(let pg, _), .recovery(let pg, _), .recoveryBanks(let pg, _): pg == g
            case .legacy: false
            }
        }
    }

    /// The same marks and no pieces: what a wipe of the transport's books keeps, since marks never go down.
    func keepingMarksOnly() -> ICloudInbox2 {
        var out = ICloudInbox2()
        out.accepted = accepted
        return out
    }

    /// Drops the pieces of one bundle (its manifest and chunks 0 up to `chunkCount`), once it was merged or refused.
    /// Never changes `accepted`.
    mutating func consume(group: String, device: String, chunkCount: UInt32) {
        pieces[ICloudRecords2.manifestName(group: group, device: device)] = nil
        for i in 0..<chunkCount { pieces[ICloudRecords2.chunkName(group: group, device: device, index: i)] = nil }
    }

    /// A record deleted on the server. Never changes `accepted`.
    mutating func remove(recordName: String) {
        pieces[recordName] = nil
    }

    // MARK: Marks

    static func markKey(group: String, device: String) -> String { "\(group)-\(device)" }

    private static func markKey(_ h: BundleHeader) -> String {
        markKey(group: ICloudRecords2.hex(h.groupID), device: h.deviceID.hex)
    }

    /// The mark to pass to `BundleSeal.open` for this header's group and device, if one is held.
    func mark(for h: BundleHeader) -> SyncMark? { accepted[Self.markKey(h)] }

    /// Raises the mark for the header's group and device to the header's. Never lowers it.
    mutating func accept(_ h: BundleHeader) {
        let key = Self.markKey(h)
        if let held = accepted[key], !(h.mark > held) { return }
        accepted[key] = h.mark
    }

    // MARK: Listing

    /// What's ready: epoch records first, then whole bundles, then the recovery records. A bundle is listed only when
    /// its manifest parses and chunks 0 up to its chunk count are all here, and only those chunks are handed over:
    /// leftovers at higher indexes from an earlier, longer bundle of the same device are left out.
    func ready() -> [ICloudReady] { entries().map(\.ready) }

    /// The same, for one group (32 lowercase hex characters).
    func ready(group: String) -> [ICloudReady] { entries().filter { $0.group == group }.map(\.ready) }

    /// The format of a manifest of `group` that this version can't read, if there's one: `ready` leaves it out.
    func newerFormat(group: String) -> Int? {
        for case .manifest(group, _, let payload) in pieces.values {
            do {
                _ = try BundleSeal.header(ofManifest: payload)
            } catch DeviceSyncError.unsupportedVersion(let v) {
                return v
            } catch {}
        }
        return nil
    }

    private func entries() -> [(group: String, ready: ICloudReady)] {
        var epochs: [(String, ICloudReady)] = []
        var bundles: [(String, ICloudReady)] = []
        var recoveries: [(String, ICloudReady)] = []
        var banks: [(String, ICloudReady)] = []
        for name in pieces.keys.sorted() {
            switch pieces[name] {
            case .epoch(let g, let payload): epochs.append((g, .epoch(payload)))
            case .recovery(let g, let payload): recoveries.append((g, .recovery(payload)))
            case .recoveryBanks(let g, let payload): banks.append((g, .recoveryBanks(payload)))
            case .manifest(let g, let d, let payload):
                if let ready = bundle(group: g, device: d, manifest: payload) { bundles.append((g, ready)) }
            case .chunk, .legacy, nil: break
            }
        }
        return (epochs + bundles + recoveries + banks).map { (group: $0.0, ready: $0.1) }
    }

    private func bundle(group: String, device: String, manifest: Data) -> ICloudReady? {
        guard let header = try? BundleSeal.header(ofManifest: manifest),
              ICloudRecords2.hex(header.groupID) == group, header.deviceID.hex == device else { return nil }
        var chunks: [UInt32: Data] = [:]
        for i in 0..<header.chunkCount {
            let name = ICloudRecords2.chunkName(group: group, device: device, index: i)
            guard case .chunk(_, _, _, let payload)? = pieces[name] else { return nil }
            chunks[i] = payload
        }
        return .bundle(manifest: manifest, chunks: chunks)
    }
}

extension ICloudInbox2 {
    /// A version-2 file decodes strictly: both keys must be there. A v1 file has no `version`, but has v1's own keys
    /// (`pieces` and `delivered`) and reads as empty; the next save overwrites it. Anything else (another version, a
    /// plist that isn't either) throws, so the file reads as corrupt and is never taken for "no marks".
    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init()
        if container.contains(.version) {
            guard try container.decode(Int.self, forKey: .version) == Self.formatVersion else {
                throw DecodingError.dataCorruptedError(forKey: .version, in: container,
                                                       debugDescription: "unsupported version")
            }
            pieces = try container.decode([String: ICloudPiece2].self, forKey: .pieces)
            accepted = try container.decode([String: SyncMark].self, forKey: .accepted)
        } else if !(container.contains(.pieces) && container.contains(.delivered)) {
            throw DecodingError.dataCorruptedError(forKey: .version, in: container, debugDescription: "not an inbox")
        }
    }

    func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(Self.formatVersion, forKey: .version)
        try container.encode(pieces, forKey: .pieces)
        try container.encode(accepted, forKey: .accepted)
    }

    private enum CodingKeys: String, CodingKey { case version, pieces, accepted, delivered }
}
