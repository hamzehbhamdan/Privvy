import CryptoKit
import Foundation

// MARK: The header

/// What a sealed bundle says about itself in the clear: whose it is, under which epoch and generation, and how many
/// chunks it has. It's the associated data of the manifest and of every chunk, so no byte of it can change unnoticed.
/// Nothing in it is secret.
///
/// Layout, big-endian, 86 bytes: `"FSB2"` ‖ `02` ‖ groupID[16] ‖ epoch u32 ‖ deviceID[16] ‖ role u8 ‖ generation u64 ‖
/// salt[32] ‖ chunkCount u32 (1…128).
public struct BundleHeader: Equatable, Sendable {
    static let magic = Data("FSB2".utf8)
    static let byteCount = 86
    static let saltBytes = 32

    public let groupID: Data
    public let epoch: UInt32
    public let deviceID: SyncDeviceID
    public let role: DeviceRole
    public let generation: UInt64
    /// 32 random bytes, new for every bundle: the salt of its key.
    public let salt: Data
    /// 1…128.
    public let chunkCount: UInt32

    /// A header as `BundleSeal.seal` makes it. A field of the wrong length, or a chunk count outside 1…128, is a
    /// programming error.
    init(groupID: Data, epoch: UInt32, deviceID: SyncDeviceID, role: DeviceRole, generation: UInt64, salt: Data,
         chunkCount: UInt32) {
        precondition(groupID.count == SyncGroup.groupIDBytes && salt.count == Self.saltBytes,
                     "A header field of the wrong length")
        precondition((1...UInt32(BundleSeal.maxChunks)).contains(chunkCount), "A chunk count out of range")
        self.groupID = Data(groupID)
        self.epoch = epoch
        self.deviceID = deviceID
        self.role = role
        self.generation = generation
        self.salt = Data(salt)
        self.chunkCount = chunkCount
    }

    /// Exactly 86 bytes, parsed strictly as `read` does, with nothing after them.
    public init(decoding data: Data) throws {
        var r = try SyncWireReader(data, maxBytes: Self.byteCount)
        self = try Self.read(from: &r)
        try r.finish()
    }

    public var encoded: Data {
        var w = SyncWireWriter()
        w.fixed(Self.magic, count: Self.magic.count)
        w.u8(SyncCrypto.formatVersion)
        w.fixed(groupID, count: SyncGroup.groupIDBytes)
        w.u32(epoch)
        w.fixed(deviceID.bytes, count: SyncDeviceID.byteCount)
        w.role(role)
        w.u64(generation)
        w.fixed(salt, count: Self.saltBytes)
        w.u32(chunkCount)
        return w.data
    }

    /// Where this bundle sits in its sender's order: what the rollback mark is compared with.
    public var mark: SyncMark { SyncMark(epoch: epoch, generation: generation) }

    /// One header from `r`. The magic first (another is `.malformed`), then the version: anything but 2 is
    /// `.unsupportedVersion` as soon as it's read, since a newer layout can't be parsed. Then the fields: a short one,
    /// a role that isn't 0 or 1, or a chunk count outside 1…128 is `.malformed`.
    static func read(from r: inout SyncWireReader) throws -> BundleHeader {
        guard try r.fixed(count: magic.count) == magic else { throw DeviceSyncError.malformed }
        let version = try r.u8()
        guard version == SyncCrypto.formatVersion else { throw DeviceSyncError.unsupportedVersion(Int(version)) }
        let groupID = try r.fixed(count: SyncGroup.groupIDBytes)
        let epoch = try r.u32()
        let deviceID = try SyncDeviceID(bytes: r.fixed(count: SyncDeviceID.byteCount))
        let role = try r.role()
        let generation = try r.u64()
        let salt = try r.fixed(count: saltBytes)
        let chunkCount = try r.u32()
        guard (1...UInt32(BundleSeal.maxChunks)).contains(chunkCount) else { throw DeviceSyncError.malformed }
        return BundleHeader(groupID: groupID, epoch: epoch, deviceID: deviceID, role: role, generation: generation,
                            salt: salt, chunkCount: chunkCount)
    }
}

// MARK: The mark

/// How far a sender's bundles have got: its epoch, then its generation within that epoch, compared in that order. A
/// device keeps the highest mark it accepted from each member and opens only bundles past it, so no one who can write
/// the private database (Apple, or a removed device still signed in) can replay an older bundle.
public struct SyncMark: Codable, Comparable, Sendable {
    public let epoch: UInt32
    public let generation: UInt64

    public init(epoch: UInt32, generation: UInt64) {
        self.epoch = epoch
        self.generation = generation
    }

    public static func < (a: SyncMark, b: SyncMark) -> Bool {
        (a.epoch, a.generation) < (b.epoch, b.generation)
    }
}

// MARK: A sealed bundle

/// One sealed bundle, ready for upload: its header, the manifest and the chunks in index order. It holds only the
/// header, ciphertext and the key commitment, which is one-way from the key: nothing in it is secret, so it needs no
/// redaction.
public struct SealedBundle: Sendable {
    public let header: BundleHeader
    /// header ‖ commitment[32] ‖ body ct[40] ‖ tag[16]: 174 bytes.
    public let manifest: Data
    /// Each one index u32 ‖ ct ‖ tag[16], at index 0, 1, … in order.
    public let chunks: [Data]
}

// MARK: Sealing and opening

/// The iCloud copy's seal (design §6). Each bundle gets its own key, from the group's sync key, a fresh salt and its
/// sender, epoch and generation; the manifest carries a commitment to that key, which is compared before anything is
/// decrypted. The header is the associated data of the manifest and of every chunk, and each chunk's nonce and
/// associated data carry its index and whether it's the last, so chunks can't be swapped, reordered, dropped or cut
/// short. The epoch in the header picks the key: there's never trial decryption.
///
/// - The bundle key is HKDF-SHA256(sync key, salt, info: `finsync/v2/bundle` ‖ deviceID ‖ epoch u32 ‖ generation u64),
///   and the commitment HKDF-SHA256(bundle key, info: `finsync/v2/commit`).
/// - The manifest's body is the plaintext's SHA-256[32] ‖ its length u64, sealed with AES-256-GCM under the nonce
///   11 zero bytes ‖ 02, with the header as associated data.
/// - A chunk is sealed under the nonce index (11 bytes, big-endian) ‖ 01 for the last chunk, else 00, with
///   header ‖ index u32 ‖ last u8 as associated data. No chunk's nonce ends in 02, so it never meets the manifest's.
public enum BundleSeal {
    /// Under CloudKit's 1 MB record limit, with room for the other fields and the encryption overhead.
    public static let chunkBytes = 750_000
    public static let maxChunks = 128
    /// The most plaintext one chunk may hold: CloudKit's record limit. A chunk over it is refused before it's opened.
    static let maxChunkBytes = 1_000_000

    static let commitmentBytes = 32
    static let shaBytes = 32
    /// The plaintext's SHA-256 and its length u64.
    static let bodyBytes = shaBytes + 8
    static let tagBytes = 16
    static let indexBytes = 4
    /// header ‖ commitment ‖ body ct ‖ tag: 174 bytes.
    static let manifestBytes = BundleHeader.byteCount + commitmentBytes + bodyBytes + tagBytes
    /// The most of a manifest read before its version is known: a newer one may be longer, and over this is `.malformed`.
    static let maxManifestReadBytes = 64 * 1024
    /// 11 zero bytes ‖ 02.
    static let manifestNonce = Data(count: 11) + [0x02]

    /// Seals `plaintext` as this device's bundle under the group's current epoch: `chunkBytes` to a chunk (an empty
    /// plaintext is one empty last chunk). One that would need more than 128 chunks is `.malformed`, refused before any
    /// key is made. A chunk size outside 1…1,000,000 is a programming error.
    public static func seal(_ plaintext: Data, group: SyncGroup, me: SyncDeviceID, role: DeviceRole, generation: UInt64,
                            chunkBytes: Int = chunkBytes) throws -> SealedBundle {
        precondition((1...maxChunkBytes).contains(chunkBytes), "A chunk size out of range")
        let count = max(1, (plaintext.count + chunkBytes - 1) / chunkBytes)
        guard count <= maxChunks else { throw DeviceSyncError.malformed }

        let header = BundleHeader(groupID: group.groupID, epoch: group.epoch, deviceID: me, role: role,
                                  generation: generation, salt: SyncCrypto.randomBytes(BundleHeader.saltBytes),
                                  chunkCount: UInt32(count))
        let headerBytes = header.encoded
        let key = bundleKey(syncKey: group.syncKey, salt: header.salt, deviceID: me.bytes, epoch: header.epoch,
                            generation: generation)
        let manifest = try sealManifest(header: header, key: key, body: body(of: plaintext))
        var chunks: [Data] = []
        chunks.reserveCapacity(count)
        for i in 0..<count {
            let start = plaintext.startIndex + i * chunkBytes
            let end = min(start + chunkBytes, plaintext.endIndex)
            chunks.append(try sealChunk(plaintext[start..<end], index: UInt32(i), last: i == count - 1, key: key,
                                        header: headerBytes))
        }
        return SealedBundle(header: header, manifest: manifest, chunks: chunks)
    }

    /// The header of a manifest, parsed strictly and nothing more: no key is used and no group is consulted. It reads
    /// the whole manifest (over 64 KiB is refused before a byte is read; then the magic, then the version, as
    /// `BundleHeader.read`, so a newer, longer manifest is `.unsupportedVersion`; then exactly 174 bytes, the commitment,
    /// body and tag, with nothing after). Callers use it to read
    /// the epoch before `open`, so a bundle from a newer epoch than theirs waits for that epoch's record instead of
    /// being consumed.
    public static func header(ofManifest manifest: Data) throws -> BundleHeader {
        try Manifest(decoding: manifest).header
    }

    /// Opens a bundle for `group`, checking in this order, with no trial decryption:
    /// 1. A strict parse of the manifest, at version 2 (`.malformed`, or `.unsupportedVersion`).
    /// 2. The group's ID, else `.notInGroup`.
    /// 3. The group's current epoch, else `.stale`. (A newer epoch is stale here too; `header(ofManifest:)` lets the
    ///    caller hold it instead.)
    /// 4. A sender that's a member with the role the header says, else `.forged`.
    /// 5. A mark past `mark` (when there is one), else `.stale`.
    /// 6. The commitment to the key the header names, compared in constant time, else `.forged`. Nothing is decrypted
    ///    before this.
    /// 7. The manifest's body opens, else `.forged`.
    /// 8. Exactly `chunkCount` chunks, at indexes 0 up to it, each naming its own index and opening under its own
    ///    nonce, else `.forged`.
    /// 9. The plaintext's SHA-256 and length match the body's, else `.malformed`.
    public static func open(manifest: Data, chunks: [UInt32: Data], group: SyncGroup,
                            after mark: SyncMark?) throws -> (plaintext: Data, header: BundleHeader) {
        let parsed = try Manifest(decoding: manifest)
        let header = parsed.header
        guard header.groupID == group.groupID else { throw DeviceSyncError.notInGroup }
        guard header.epoch == group.epoch else { throw DeviceSyncError.stale }
        guard let sender = group.member(header.deviceID), sender.role == header.role else {
            throw DeviceSyncError.forged
        }
        if let mark, !(header.mark > mark) { throw DeviceSyncError.stale }

        let key = bundleKey(syncKey: group.syncKey, salt: header.salt, deviceID: header.deviceID.bytes,
                            epoch: header.epoch, generation: header.generation)
        // `SymmetricKey ==` compares in constant time.
        guard SymmetricKey(data: parsed.commitment) == SyncCrypto.derive(key, .commit) else {
            throw DeviceSyncError.forged
        }

        // The parse is strict, so these are exactly the 86 bytes received.
        let headerBytes = header.encoded
        var body = try SyncWireReader(opened(parsed.body, tag: parsed.tag, key: key, nonce: manifestNonce,
                                             aad: headerBytes),
                                      maxBytes: bodyBytes)
        let sha256 = try body.fixed(count: shaBytes)
        let length = try body.u64()
        try body.finish()

        let count = header.chunkCount
        guard chunks.count == Int(count), chunks.keys.allSatisfy({ $0 < count }) else { throw DeviceSyncError.forged }
        var plaintext = Data()
        for i in 0..<count {
            guard let payload = chunks[i] else { throw DeviceSyncError.forged }
            plaintext.append(try openChunk(payload, index: i, last: i == count - 1, key: key, header: headerBytes))
        }

        guard UInt64(plaintext.count) == length, Data(SHA256.hash(data: plaintext)) == sha256 else {
            throw DeviceSyncError.malformed
        }
        return (plaintext, header)
    }

    // MARK: The pieces

    /// HKDF-SHA256(syncKey, salt, info: `finsync/v2/bundle` ‖ deviceID[16] ‖ epoch u32 ‖ generation u64).
    static func bundleKey(syncKey: SymmetricKey, salt: Data, deviceID: Data, epoch: UInt32,
                          generation: UInt64) -> SymmetricKey {
        var context = SyncWireWriter()
        context.fixed(deviceID, count: SyncDeviceID.byteCount)
        context.u32(epoch)
        context.u64(generation)
        return SyncCrypto.derive(syncKey, .bundle, context: context.data, salt: salt)
    }

    /// The manifest's body: the plaintext's SHA-256[32] ‖ its length u64.
    static func body(of plaintext: Data) -> Data {
        var w = SyncWireWriter()
        w.fixed(Data(SHA256.hash(data: plaintext)), count: shaBytes)
        w.u64(UInt64(plaintext.count))
        return w.data
    }

    /// header ‖ commitment ‖ the 40-byte `body` sealed under the manifest's nonce, with the header as associated data.
    static func sealManifest(header: BundleHeader, key: SymmetricKey, body: Data) throws -> Data {
        let headerBytes = header.encoded
        let box = try sealed(body, key: key, nonce: manifestNonce, aad: headerBytes)
        var w = SyncWireWriter()
        w.fixed(headerBytes, count: BundleHeader.byteCount)
        w.fixed(SyncCrypto.derive(key, .commit).withUnsafeBytes { Data($0) }, count: commitmentBytes)
        w.fixed(Data(box.ciphertext), count: bodyBytes)
        w.fixed(Data(box.tag), count: tagBytes)
        return w.data
    }

    /// Chunk `index`'s nonce: the index as 11 big-endian bytes ‖ 01 when it's the last, else 00.
    static func chunkNonce(index: UInt32, last: Bool) -> Data {
        var w = SyncWireWriter()
        w.fixed(Data(count: 11 - indexBytes), count: 11 - indexBytes)
        w.u32(index)
        w.u8(last ? 1 : 0)
        return w.data
    }

    /// Chunk `index`'s associated data: header ‖ index u32 ‖ last u8.
    static func chunkAAD(header: Data, index: UInt32, last: Bool) -> Data {
        var w = SyncWireWriter()
        w.fixed(header, count: BundleHeader.byteCount)
        w.u32(index)
        w.u8(last ? 1 : 0)
        return w.data
    }

    /// index u32 ‖ ct ‖ tag[16].
    static func sealChunk(_ plain: some DataProtocol, index: UInt32, last: Bool, key: SymmetricKey,
                          header: Data) throws -> Data {
        let box = try sealed(plain, key: key, nonce: chunkNonce(index: index, last: last),
                             aad: chunkAAD(header: header, index: index, last: last))
        var w = SyncWireWriter()
        w.u32(index)
        var payload = w.data
        payload.append(box.ciphertext)
        payload.append(box.tag)
        return payload
    }

    /// Chunk `index`'s plaintext. Its payload must be index u32 ‖ ct ‖ tag[16] within the cap, name `index` itself, and
    /// open under that index's nonce and associated data. Any failure is `.forged`.
    static func openChunk(_ payload: Data, index: UInt32, last: Bool, key: SymmetricKey, header: Data) throws -> Data {
        let named: UInt32, rest: Data
        do {
            var r = try SyncWireReader(payload, maxBytes: indexBytes + maxChunkBytes + tagBytes)
            named = try r.u32()
            rest = try r.rest(max: maxChunkBytes + tagBytes)
        } catch {
            throw DeviceSyncError.forged
        }
        guard named == index, rest.count >= tagBytes else { throw DeviceSyncError.forged }
        return try opened(rest.dropLast(tagBytes), tag: rest.suffix(tagBytes), key: key,
                          nonce: chunkNonce(index: index, last: last), aad: chunkAAD(header: header, index: index,
                                                                                    last: last))
    }

    /// AES-256-GCM. It fails only on a nonce of the wrong size, which is a programming error here: `.malformed`.
    private static func sealed(_ plain: some DataProtocol, key: SymmetricKey, nonce: Data,
                               aad: Data) throws -> AES.GCM.SealedBox {
        do {
            return try AES.GCM.seal(plain, using: key, nonce: AES.GCM.Nonce(data: nonce), authenticating: aad)
        } catch {
            throw DeviceSyncError.malformed
        }
    }

    /// AES-256-GCM's open: a wrong key, nonce, associated data or byte is `.forged`.
    private static func opened(_ ciphertext: Data, tag: Data, key: SymmetricKey, nonce: Data,
                               aad: Data) throws -> Data {
        do {
            let box = try AES.GCM.SealedBox(nonce: AES.GCM.Nonce(data: nonce), ciphertext: ciphertext, tag: tag)
            return Data(try AES.GCM.open(box, using: key, authenticating: aad))
        } catch {
            throw DeviceSyncError.forged
        }
    }

    /// A manifest, parsed strictly: exactly 174 bytes, header ‖ commitment[32] ‖ body ct[40] ‖ tag[16].
    private struct Manifest {
        let header: BundleHeader
        let commitment: Data
        let body: Data
        let tag: Data

        init(decoding data: Data) throws {
            // The magic and version come first: a newer manifest can be longer, and it says "update", not "malformed".
            // Within 64 KiB only; over it is `.malformed` whatever its version.
            var r = try SyncWireReader(data, maxBytes: BundleSeal.maxManifestReadBytes)
            header = try BundleHeader.read(from: &r)
            guard data.count == BundleSeal.manifestBytes else { throw DeviceSyncError.malformed }
            commitment = try r.fixed(count: BundleSeal.commitmentBytes)
            body = try r.fixed(count: BundleSeal.bodyBytes)
            tag = try r.fixed(count: BundleSeal.tagBytes)
            try r.finish()
        }
    }
}
