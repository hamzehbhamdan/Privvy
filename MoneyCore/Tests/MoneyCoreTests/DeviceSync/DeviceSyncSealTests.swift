import CryptoKit
import Foundation
import Testing
@testable import MoneyCore

/// The iCloud copy's seal (design §6): a per-bundle key from the group's sync key, a key commitment checked before any
/// decryption, a sealed manifest, chunks bound to the header so they can't be swapped, reordered or cut short, and an
/// (epoch, generation) mark that refuses rollback.
@Suite struct DeviceSyncSealTests {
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

    /// A main (`a`, the iPhone) and a member (`b`, the Mac), with their group at epochs 2, 3 and 4.
    struct Fixture {
        let a: Device, b: Device
        let g2: SyncGroup, g3: SyncGroup, g4: SyncGroup
    }

    func fixture() throws -> Fixture {
        let a = try Self.device("Jordan's iPhone", .phone), b = try Self.device("Jordan's MacBook Pro", .mac)
        let signer = try MainSigner.make()
        let (g1, _) = try SyncGroup.create(me: a.member, signer: signer, now: t0)
        let (g2, _) = try g1.adding(b.member, signer: signer, now: t0 + 60)
        let (g3, _) = try g2.rekeyed(recoveryKey: nil, signer: signer, now: t0 + 120)
        let (g4, _) = try g3.rekeyed(recoveryKey: nil, signer: signer, now: t0 + 180)
        return Fixture(a: a, b: b, g2: g2, g3: g3, g4: g4)
    }

    /// Chunks as the store hands them over: by index.
    static func indexed(_ chunks: [Data]) -> [UInt32: Data] {
        Dictionary(uniqueKeysWithValues: chunks.enumerated().map { (UInt32($0.offset), $0.element) })
    }

    /// Each chunk's index field rewritten to the key it sits under: what someone moving chunks around would also do.
    static func reindexed(_ chunks: [UInt32: Data]) -> [UInt32: Data] {
        chunks.reduce(into: [:]) { out, entry in
            var w = SyncWireWriter()
            w.u32(entry.key)
            out[entry.key] = w.data + entry.value.dropFirst(4)
        }
    }

    static func flipped(_ data: Data, byte: Int, bit: Int) -> Data {
        var bytes = [UInt8](data)
        bytes[byte] ^= UInt8(1) << UInt8(bit)
        return Data(bytes)
    }

    static func replaced(_ data: Data, at offset: Int, with new: [UInt8]) -> Data {
        var bytes = [UInt8](data)
        bytes.replaceSubrange(offset..<offset + new.count, with: new)
        return Data(bytes)
    }

    static func bigEndian(_ value: UInt32) -> [UInt8] {
        var w = SyncWireWriter()
        w.u32(value)
        return [UInt8](w.data)
    }

    /// A header with every field fixed, for the known answers.
    static func knownHeader(role: DeviceRole = .mac) throws -> BundleHeader {
        BundleHeader(groupID: Data(repeating: 0x11, count: 16), epoch: 7,
                     deviceID: try SyncDeviceID(bytes: Data(repeating: 0x22, count: 16)), role: role,
                     generation: 0x0102_0304_0506_0708, salt: Data(repeating: 0x33, count: 32), chunkCount: 4)
    }

    // MARK: Known answers

    @Test func bundleKeyKnownAnswer() {
        let k = BundleSeal.bundleKey(syncKey: SymmetricKey(data: Data(repeating: 1, count: 32)),
                                     salt: Data(repeating: 2, count: 32), deviceID: Data(0..<16), epoch: 3,
                                     generation: 5)
        #expect(k.hex == "0ce36993bddee244a4a98d708393fcfe398c952fbd479a56bbd216bef0196ceb")
        #expect(SyncCrypto.derive(k, .commit).hex == "04c0646265fcc44569fe29170f2bdbc0b7e8c215923dbede3886c3b1fae346ee")
    }

    @Test func bundleHeaderKnownAnswer() throws {
        let header = try Self.knownHeader()
        // Written out by hand from the layout: "FSB2" ‖ 02 ‖ groupID[16] ‖ epoch u32 ‖ deviceID[16] ‖ role u8 ‖
        // generation u64 ‖ salt[32] ‖ chunkCount u32.
        let expected = "46534232" + "02" + String(repeating: "11", count: 16) + "00000007"
            + String(repeating: "22", count: 16) + "01" + "0102030405060708" + String(repeating: "33", count: 32)
            + "00000004"
        #expect(header.encoded.hex == expected)
        #expect(header.encoded.count == 86)
        #expect(try BundleHeader(decoding: header.encoded) == header)
        #expect(header.mark == SyncMark(epoch: 7, generation: 0x0102_0304_0506_0708))

        // The iPhone is 0, the Mac 1.
        let phone = try Self.knownHeader(role: .phone)
        #expect(phone.encoded.hex == expected.prefix(82) + "00" + expected.dropFirst(84))
        #expect(try BundleHeader(decoding: phone.encoded) == phone)
    }

    @Test func bundleNoncesAndAssociatedDataKnownAnswer() throws {
        // The manifest's nonce ends 02; a chunk's ends 01 when it's the last, else 00. They never meet under one key.
        #expect(BundleSeal.manifestNonce.hex == String(repeating: "00", count: 11) + "02")
        #expect(BundleSeal.chunkNonce(index: 0, last: false).hex == String(repeating: "00", count: 12))
        #expect(BundleSeal.chunkNonce(index: 0, last: true).hex == String(repeating: "00", count: 11) + "01")
        #expect(BundleSeal.chunkNonce(index: 0x0102_0304, last: false).hex
                == String(repeating: "00", count: 7) + "01020304" + "00")
        #expect(BundleSeal.chunkNonce(index: 127, last: true).hex == String(repeating: "00", count: 10) + "7f" + "01")

        // A chunk's associated data: the header ‖ index u32 ‖ last u8.
        let header = try Self.knownHeader().encoded
        #expect(BundleSeal.chunkAAD(header: header, index: 3, last: true).hex == header.hex + "00000003" + "01")
        #expect(BundleSeal.chunkAAD(header: header, index: 2, last: false).hex == header.hex + "00000002" + "00")
    }

    // MARK: Round trip

    @Test func bundleSealRoundTrip() throws {
        let f = try fixture()
        let plaintext = SyncCrypto.randomBytes(2_000_000)
        let sealed = try BundleSeal.seal(plaintext, group: f.g2, me: f.b.id, role: .mac, generation: 9,
                                         chunkBytes: 600_000)
        #expect(sealed.chunks.count == 4 && sealed.header.chunkCount == 4)
        // Each chunk is index u32 ‖ ct ‖ tag[16]; the manifest is header ‖ commitment[32] ‖ body[40] ‖ tag[16].
        #expect(sealed.chunks.map(\.count) == [600_020, 600_020, 600_020, 200_020])
        #expect(sealed.chunks.enumerated().allSatisfy {
            $0.element.prefix(4) == Data(Self.bigEndian(UInt32($0.offset)))
        })
        #expect(sealed.manifest.count == 174)
        #expect(sealed.manifest.prefix(86) == sealed.header.encoded)
        #expect(sealed.header.groupID == f.g2.groupID && sealed.header.epoch == 2 && sealed.header.deviceID == f.b.id)
        #expect(sealed.header.salt.count == 32)
        #expect(try BundleSeal.header(ofManifest: sealed.manifest) == sealed.header)

        let opened = try BundleSeal.open(manifest: sealed.manifest, chunks: Self.indexed(sealed.chunks), group: f.g2,
                                         after: nil)
        #expect(opened.plaintext == plaintext)
        #expect(opened.header.role == .mac && opened.header.generation == 9)
        #expect(opened.header == sealed.header)

        // The edges: an empty bundle is one empty last chunk; an exact multiple of the chunk size has no empty chunk
        // after it; a slice of a larger buffer seals as its own bytes; the default size holds a small bundle in one.
        let buffer = Data((0..<200).map { UInt8($0) })
        let cases: [(Data, Int, Int)] = [(Data(), 10, 1), (Data([7]), 10, 1), (buffer.prefix(10), 10, 1),
                                         (buffer.prefix(20), 10, 2), (buffer.prefix(21), 10, 3),
                                         (buffer[50..<175], 10, 13), (buffer, BundleSeal.chunkBytes, 1)]
        for (plain, chunkBytes, count) in cases {
            let s = try BundleSeal.seal(plain, group: f.g2, me: f.a.id, role: .phone, generation: 1,
                                        chunkBytes: chunkBytes)
            #expect(s.chunks.count == count && s.header.chunkCount == UInt32(count), "\(plain.count) bytes")
            #expect(s.chunks.last?.count == 4 + (plain.count - (count - 1) * chunkBytes) + 16, "\(plain.count) bytes")
            let back = try BundleSeal.open(manifest: s.manifest, chunks: Self.indexed(s.chunks), group: f.g2,
                                           after: nil)
            #expect(back.plaintext == Data(plain), "\(plain.count) bytes")
            #expect(back.header.role == .phone && back.header.deviceID == f.a.id)
        }

        // Every seal has its own salt, so its own key: the same bundle twice shares no ciphertext.
        let one = try BundleSeal.seal(buffer, group: f.g2, me: f.b.id, role: .mac, generation: 9, chunkBytes: 100)
        let two = try BundleSeal.seal(buffer, group: f.g2, me: f.b.id, role: .mac, generation: 9, chunkBytes: 100)
        #expect(one.header.salt != two.header.salt)
        #expect(one.manifest.suffix(88) != two.manifest.suffix(88))
        #expect(zip(one.chunks, two.chunks).allSatisfy { $0.dropFirst(4) != $1.dropFirst(4) })
    }

    @Test func sealedBundleHoldsNoKey() throws {
        let f = try fixture()
        let sealed = try BundleSeal.seal(Data(repeating: 0x41, count: 100), group: f.g2, me: f.b.id, role: .mac,
                                         generation: 3, chunkBytes: 40)
        let h = sealed.header
        let key = BundleSeal.bundleKey(syncKey: f.g2.syncKey, salt: h.salt, deviceID: h.deviceID.bytes, epoch: h.epoch,
                                       generation: h.generation)
        let secrets = [key, f.g2.syncKey].map { $0.withUnsafeBytes { Data($0) } }
        let needles = secrets.flatMap { [$0.hex, $0.hex.uppercased(), $0.base64EncodedString()] }

        // Only ciphertext, the header and the commitment: nothing to redact.
        var dumped = ""
        dump(sealed, to: &dumped)
        let text = dumped + "\(sealed)" + String(reflecting: sealed) + "\(h)" + String(reflecting: h)
        for needle in needles { #expect(!text.contains(needle)) }
        for secret in secrets {
            for bytes in [sealed.manifest] + sealed.chunks { #expect(bytes.range(of: secret) == nil) }
        }
        // The commitment, one-way from the key, sits right after the header.
        #expect(sealed.manifest.subdata(in: 86..<118) == SyncCrypto.derive(key, .commit).withUnsafeBytes { Data($0) })
    }

    // MARK: Tampering

    @Test func bundleSealRejectsTampering() throws {
        let f = try fixture()
        let plaintext = Data((0..<35).map { UInt8($0) })
        let sealed = try BundleSeal.seal(plaintext, group: f.g2, me: f.b.id, role: .mac, generation: 9, chunkBytes: 10)
        #expect(sealed.chunks.count == 4)
        let chunks = Self.indexed(sealed.chunks)
        func open(_ manifest: Data, _ chunks: [UInt32: Data]) throws -> (plaintext: Data, header: BundleHeader) {
            try BundleSeal.open(manifest: manifest, chunks: chunks, group: f.g2, after: nil)
        }
        // Untouched, it opens.
        #expect(try open(sealed.manifest, chunks).plaintext == plaintext)

        // Two chunks swapped: as they are, and with each index field rewritten to its new place.
        var swapped = chunks
        swapped[0] = chunks[1]
        swapped[1] = chunks[0]
        #expect(throws: DeviceSyncError.forged) { try open(sealed.manifest, swapped) }
        #expect(throws: DeviceSyncError.forged) { try open(sealed.manifest, Self.reindexed(swapped)) }

        // Reordered under the same index keys: every chunk moved along one place.
        let rotated = Dictionary(uniqueKeysWithValues: (0..<4).map { (UInt32($0), chunks[UInt32(($0 + 1) % 4)]!) })
        #expect(throws: DeviceSyncError.forged) { try open(sealed.manifest, rotated) }
        #expect(throws: DeviceSyncError.forged) { try open(sealed.manifest, Self.reindexed(rotated)) }

        // The last chunk dropped, or any other, or all of them.
        for i in UInt32(0)..<4 {
            var cut = chunks
            cut[i] = nil
            #expect(throws: DeviceSyncError.forged, "chunk \(i) dropped") { try open(sealed.manifest, cut) }
        }
        #expect(throws: DeviceSyncError.forged) { try open(sealed.manifest, [:]) }

        // A chunk past the count: a copy of the last under index 4, or anything under the highest index.
        var extra = chunks
        extra[4] = Self.reindexed([4: chunks[3]!])[4]
        #expect(throws: DeviceSyncError.forged) { try open(sealed.manifest, extra) }
        extra = chunks
        extra[.max] = chunks[3]
        #expect(throws: DeviceSyncError.forged) { try open(sealed.manifest, extra) }

        // A non-last chunk passed as the last: chunk 2 in place of chunk 3, as it is and re-indexed.
        var early = chunks
        early[3] = chunks[2]
        #expect(throws: DeviceSyncError.forged) { try open(sealed.manifest, early) }
        #expect(throws: DeviceSyncError.forged) { try open(sealed.manifest, Self.reindexed(early)) }
        // The last flag alone decides it: chunk 2 at its own index opens only as a middle chunk, and chunk 3 only as
        // the last.
        let h = sealed.header
        let key = BundleSeal.bundleKey(syncKey: f.g2.syncKey, salt: h.salt, deviceID: h.deviceID.bytes, epoch: h.epoch,
                                       generation: h.generation)
        #expect(try BundleSeal.openChunk(sealed.chunks[2], index: 2, last: false, key: key, header: h.encoded)
                == plaintext[20..<30])
        #expect(throws: DeviceSyncError.forged) {
            try BundleSeal.openChunk(sealed.chunks[2], index: 2, last: true, key: key, header: h.encoded)
        }
        #expect(throws: DeviceSyncError.forged) {
            try BundleSeal.openChunk(sealed.chunks[3], index: 3, last: false, key: key, header: h.encoded)
        }

        // A duplicated chunk replacing another: chunk 1 again in place of chunk 2, as it is and re-indexed.
        var duplicated = chunks
        duplicated[2] = chunks[1]
        #expect(throws: DeviceSyncError.forged) { try open(sealed.manifest, duplicated) }
        #expect(throws: DeviceSyncError.forged) { try open(sealed.manifest, Self.reindexed(duplicated)) }

        // A chunk cut short, run on, emptied, or over the cap.
        for bad in [chunks[1]!.dropLast(), chunks[1]! + [0], Data(), Data(count: 19),
                    Data(count: 4 + BundleSeal.maxChunkBytes + 16 + 1)] {
            var tampered = chunks
            tampered[1] = bad
            #expect(throws: DeviceSyncError.forged, "\(bad.count) bytes") { try open(sealed.manifest, tampered) }
        }

        // One bit flipped anywhere in the manifest (each header field, the commitment, the body or its tag): refused at
        // the step its field belongs to.
        #expect(sealed.manifest.count == 174)
        for byte in 0..<sealed.manifest.count {
            for bit in 0..<8 {
                let tampered = Self.flipped(sealed.manifest, byte: byte, bit: bit)
                #expect(throws: Self.refusal(ofFlipAt: byte, bit: bit), "manifest byte \(byte) bit \(bit)") {
                    try open(tampered, chunks)
                }
            }
        }

        // One bit flipped anywhere in a chunk: its index, its ciphertext or its tag.
        for (i, chunk) in sealed.chunks.enumerated() {
            for byte in 0..<chunk.count {
                for bit in 0..<8 {
                    var tampered = chunks
                    tampered[UInt32(i)] = Self.flipped(chunk, byte: byte, bit: bit)
                    #expect(throws: DeviceSyncError.forged, "chunk \(i) byte \(byte) bit \(bit)") {
                        try open(sealed.manifest, tampered)
                    }
                }
            }
        }

        // A manifest from another group.
        let (elsewhere, _) = try SyncGroup.create(me: f.b.member, signer: MainSigner.make(), now: t0)
        let foreign = try BundleSeal.seal(plaintext, group: elsewhere, me: f.b.id, role: .mac, generation: 9)
        #expect(throws: DeviceSyncError.notInGroup) { try open(foreign.manifest, Self.indexed(foreign.chunks)) }

        // A sender who isn't a member, even one sealing with the group's own key.
        let stranger = try BundleSeal.seal(plaintext, group: f.g2, me: SyncDeviceID.random(), role: .mac, generation: 9)
        #expect(throws: DeviceSyncError.forged) { try open(stranger.manifest, Self.indexed(stranger.chunks)) }

        // A member sending under the wrong role, either way round. Under its own role, the main's bundle opens too.
        let macAsPhone = try BundleSeal.seal(plaintext, group: f.g2, me: f.b.id, role: .phone, generation: 9)
        #expect(throws: DeviceSyncError.forged) { try open(macAsPhone.manifest, Self.indexed(macAsPhone.chunks)) }
        let phoneAsMac = try BundleSeal.seal(plaintext, group: f.g2, me: f.a.id, role: .mac, generation: 9)
        #expect(throws: DeviceSyncError.forged) { try open(phoneAsMac.manifest, Self.indexed(phoneAsMac.chunks)) }
        let phone = try BundleSeal.seal(plaintext, group: f.g2, me: f.a.id, role: .phone, generation: 9)
        #expect(try open(phone.manifest, Self.indexed(phone.chunks)).plaintext == plaintext)
    }

    /// What `open` refuses a manifest from `b` (the Mac, 4 chunks, no mark) as, with one bit flipped at `byte`: the
    /// step its field belongs to.
    static func refusal(ofFlipAt byte: Int, bit: Int) -> DeviceSyncError {
        switch byte {
        case 0..<4: return .malformed                                   // the magic
        case 4: return .unsupportedVersion(2 ^ (1 << bit))              // the version
        case 5..<21: return .notInGroup                                 // the group ID
        case 21..<25: return .stale                                     // the epoch
        case 25..<41: return .forged                                    // the device ID: not a member
        case 41: return bit == 0 ? .forged : .malformed                 // the role: the iPhone's, or none at all
        case 82..<86:                                                   // the chunk count: 0 or over 128 is malformed
            let count = UInt32(4) ^ (UInt32(1) << UInt32(8 * (85 - byte) + bit))
            return (1...128).contains(count) ? .forged : .malformed
        default: return .forged                                         // generation, salt, commitment, body, tag
        }
    }

    // MARK: Rollback

    @Test func bundleSealRefusesRollback() throws {
        let f = try fixture()
        let mark = SyncMark(epoch: 3, generation: 5)
        let plaintext = Data("the books".utf8)
        func sealed(_ group: SyncGroup, _ generation: UInt64) throws -> SealedBundle {
            try BundleSeal.seal(plaintext, group: group, me: f.b.id, role: .mac, generation: generation)
        }
        func open(_ s: SealedBundle, group: SyncGroup, after mark: SyncMark?) throws -> (plaintext: Data,
                                                                                         header: BundleHeader) {
            try BundleSeal.open(manifest: s.manifest, chunks: Self.indexed(s.chunks), group: group, after: mark)
        }

        // The generation the mark holds, or an older one: a replay.
        #expect(throws: DeviceSyncError.stale) { try open(sealed(f.g3, 5), group: f.g3, after: mark) }
        #expect(throws: DeviceSyncError.stale) { try open(sealed(f.g3, 4), group: f.g3, after: mark) }
        #expect(throws: DeviceSyncError.stale) { try open(sealed(f.g3, 0), group: f.g3, after: mark) }

        // The next generation opens, and carries the mark on.
        let next = try open(sealed(f.g3, 6), group: f.g3, after: mark)
        #expect(next.plaintext == plaintext)
        #expect(next.header.mark == SyncMark(epoch: 3, generation: 6) && next.header.mark > mark)

        // An older epoch is stale whatever its generation.
        #expect(throws: DeviceSyncError.stale) { try open(sealed(f.g2, 6), group: f.g3, after: mark) }
        #expect(throws: DeviceSyncError.stale) { try open(sealed(f.g2, .max), group: f.g3, after: mark) }

        // A newer epoch than this device's group is stale for `open` too, but the header says so without a key, so the
        // caller leaves it for the epoch record (Task 7) instead of consuming it.
        let ahead = try sealed(f.g4, 1)
        #expect(throws: DeviceSyncError.stale) { try open(ahead, group: f.g3, after: mark) }
        let header = try BundleSeal.header(ofManifest: ahead.manifest)
        #expect(header.epoch == 4 && header.epoch > f.g3.epoch && header.generation == 1)
        // Once the device has that epoch, it opens: a newer epoch passes the mark whatever its generation.
        #expect(try open(ahead, group: f.g4, after: mark).plaintext == plaintext)

        // With no mark yet (the first bundle from that sender), any generation at the group's epoch opens.
        #expect(try open(sealed(f.g3, 0), group: f.g3, after: nil).plaintext == plaintext)
    }

    @Test func syncMarkOrdersByEpochThenGeneration() throws {
        let marks = [SyncMark(epoch: 2, generation: .max), SyncMark(epoch: 3, generation: 0),
                     SyncMark(epoch: 3, generation: 5), SyncMark(epoch: 3, generation: 6),
                     SyncMark(epoch: 4, generation: 0)]
        for (i, a) in marks.enumerated() {
            for (j, b) in marks.enumerated() {
                #expect((a < b) == (i < j) && (a == b) == (i == j), "\(i) against \(j)")
            }
        }
        // Kept between syncs as JSON: the same marks come back.
        #expect(try JSONDecoder().decode([SyncMark].self, from: JSONEncoder().encode(marks)) == marks)
    }

    // MARK: The order of checks

    @Test func openChecksInOrder() throws {
        let f = try fixture()
        let plaintext = Data("in order".utf8)
        let mark = SyncMark(epoch: 3, generation: 5)
        func open(_ manifest: Data, _ chunks: [UInt32: Data], after: SyncMark? = nil) throws
            -> (plaintext: Data, header: BundleHeader) {
            try BundleSeal.open(manifest: manifest, chunks: chunks, group: f.g3, after: after)
        }

        // 1 before 2: the version is read before the group is looked at.
        let (elsewhere, _) = try SyncGroup.create(me: f.b.member, signer: MainSigner.make(), now: t0)
        let foreign = try BundleSeal.seal(plaintext, group: elsewhere, me: SyncDeviceID.random(), role: .mac,
                                          generation: 1)
        #expect(throws: DeviceSyncError.unsupportedVersion(3)) {
            try open(Self.replaced(foreign.manifest, at: 4, with: [3]), Self.indexed(foreign.chunks))
        }
        // 2 before 3 and 4: another group's bundle, at another epoch, from a stranger, is not in the group.
        #expect(throws: DeviceSyncError.notInGroup) { try open(foreign.manifest, Self.indexed(foreign.chunks)) }

        // 3 before 4: a stranger's bundle at an old epoch is stale.
        let oldStranger = try BundleSeal.seal(plaintext, group: f.g2, me: SyncDeviceID.random(), role: .mac,
                                              generation: 9)
        #expect(throws: DeviceSyncError.stale) { try open(oldStranger.manifest, Self.indexed(oldStranger.chunks)) }

        // 4 before 5: a stranger's replay is forged.
        let stranger = try BundleSeal.seal(plaintext, group: f.g3, me: SyncDeviceID.random(), role: .mac, generation: 1)
        #expect(throws: DeviceSyncError.forged) {
            try open(stranger.manifest, Self.indexed(stranger.chunks), after: mark)
        }

        // 5 before 6: a replay with a broken commitment is stale: the mark is checked before any key is derived.
        let replay = try BundleSeal.seal(plaintext, group: f.g3, me: f.b.id, role: .mac, generation: 5)
        let broken = Self.flipped(replay.manifest, byte: 100, bit: 3)
        #expect(throws: DeviceSyncError.stale) { try open(broken, Self.indexed(replay.chunks), after: mark) }
        #expect(throws: DeviceSyncError.forged) { try open(broken, Self.indexed(replay.chunks)) }

        // 8 before 9, and 9 last: only a holder of the key could make a body that disagrees with its chunks. That's
        // corruption, refused as malformed once every chunk has opened; a missing chunk is still forged first.
        let header = BundleHeader(groupID: f.g3.groupID, epoch: 3, deviceID: f.b.id, role: .mac, generation: 7,
                                  salt: SyncCrypto.randomBytes(32), chunkCount: 1)
        let key = BundleSeal.bundleKey(syncKey: f.g3.syncKey, salt: header.salt, deviceID: f.b.id.bytes, epoch: 3,
                                       generation: 7)
        let chunk = try BundleSeal.sealChunk(plaintext, index: 0, last: true, key: key, header: header.encoded)
        func manifest(sha256: Data, length: Int) throws -> Data {
            var body = SyncWireWriter()
            body.fixed(sha256, count: 32)
            body.u64(UInt64(length))
            return try BundleSeal.sealManifest(header: header, key: key, body: body.data)
        }
        let sha = Data(SHA256.hash(data: plaintext))
        #expect(try open(manifest(sha256: sha, length: plaintext.count), [0: chunk]).plaintext == plaintext)
        #expect(throws: DeviceSyncError.malformed) {
            try open(manifest(sha256: Data(SHA256.hash(data: Data("other".utf8))), length: plaintext.count), [0: chunk])
        }
        #expect(throws: DeviceSyncError.malformed) {
            try open(manifest(sha256: sha, length: plaintext.count + 1), [0: chunk])
        }
        #expect(throws: DeviceSyncError.forged) {
            try open(manifest(sha256: Data(count: 32), length: 0), [:])
        }
    }

    // MARK: Strict parsing, limits and fuzzing

    @Test func manifestParseIsStrict() throws {
        let f = try fixture()
        let sealed = try BundleSeal.seal(Data("x".utf8), group: f.g2, me: f.b.id, role: .mac, generation: 1)
        let m = sealed.manifest
        let chunks = Self.indexed(sealed.chunks)
        // It parses alone: no key and no group.
        #expect(try BundleSeal.header(ofManifest: m) == sealed.header)
        // A slice of a larger buffer reads as its own bytes.
        #expect(try BundleSeal.header(ofManifest: (Data([0xAA]) + m + Data([0xBB]))[1..<175]) == sealed.header)

        // Exactly 174 bytes: a byte short or long is malformed, and so is nothing.
        #expect(throws: DeviceSyncError.malformed) { try BundleSeal.header(ofManifest: m.dropLast()) }
        #expect(throws: DeviceSyncError.malformed) { try BundleSeal.header(ofManifest: m + [0]) }
        #expect(throws: DeviceSyncError.malformed) { try BundleSeal.header(ofManifest: Data()) }

        // The magic first, then the version, which is refused whole as Task 3's records are, before the size is checked.
        let v3 = Self.replaced(m, at: 4, with: [3])
        #expect(throws: DeviceSyncError.unsupportedVersion(3)) { try BundleSeal.header(ofManifest: v3) }
        #expect(throws: DeviceSyncError.unsupportedVersion(3)) { try BundleSeal.header(ofManifest: v3.prefix(5)) }
        #expect(throws: DeviceSyncError.malformed) {
            try BundleSeal.header(ofManifest: Self.replaced(v3, at: 0, with: [0x58]))
        }
        #expect(throws: DeviceSyncError.unsupportedVersion(3)) { try BundleSeal.header(ofManifest: v3 + [0]) }

        // A role that's neither the iPhone (0) nor the Mac (1).
        #expect(throws: DeviceSyncError.malformed) {
            try BundleSeal.header(ofManifest: Self.replaced(m, at: 41, with: [2]))
        }

        // The header alone is exactly 86 bytes.
        #expect(try BundleHeader(decoding: m.prefix(86)) == sealed.header)
        #expect(throws: DeviceSyncError.malformed) { try BundleHeader(decoding: m.prefix(85)) }
        #expect(throws: DeviceSyncError.malformed) { try BundleHeader(decoding: m.prefix(87)) }
        #expect(throws: DeviceSyncError.unsupportedVersion(3)) { try BundleHeader(decoding: v3.prefix(86)) }

        // `open` refuses what the parse refuses, with the same error, first.
        #expect(throws: DeviceSyncError.unsupportedVersion(3)) {
            try BundleSeal.open(manifest: v3, chunks: chunks, group: f.g2, after: nil)
        }
        #expect(throws: DeviceSyncError.malformed) {
            try BundleSeal.open(manifest: m + [0], chunks: chunks, group: f.g2, after: nil)
        }
    }

    /// A newer device's longer manifest says "update", not "malformed"; version 2 stays exact.
    @Test func longerFutureManifestIsUnsupportedVersion() throws {
        let f = try fixture()
        let sealed = try BundleSeal.seal(Data("x".utf8), group: f.g2, me: f.b.id, role: .mac, generation: 1)
        let v3 = Self.replaced(sealed.manifest, at: 4, with: [3]) + Data(repeating: 7, count: 100)
        #expect(throws: DeviceSyncError.unsupportedVersion(3)) { try BundleSeal.header(ofManifest: v3) }
        #expect(throws: DeviceSyncError.unsupportedVersion(3)) {
            try BundleSeal.open(manifest: v3, chunks: Self.indexed(sealed.chunks), group: f.g2, after: nil)
        }
        let atCap = Self.replaced(sealed.manifest, at: 4, with: [3]) + Data(count: 65_536 - 174)
        #expect(atCap.count == 65_536)
        #expect(throws: DeviceSyncError.unsupportedVersion(3)) { try BundleSeal.header(ofManifest: atCap) }
        #expect(throws: DeviceSyncError.malformed) { try BundleSeal.header(ofManifest: atCap + [0]) }
        // Wrong magic stays malformed, and version 2 keeps its exact size.
        #expect(throws: DeviceSyncError.malformed) { try BundleSeal.header(ofManifest: Self.replaced(v3, at: 0, with: [0x58])) }
        #expect(throws: DeviceSyncError.malformed) { try BundleSeal.header(ofManifest: sealed.manifest + Data(count: 100)) }
    }

    @Test func tooManyChunksRefused() throws {
        let valid = try Self.knownHeader().encoded
        func counting(_ n: UInt32) -> Data { Self.replaced(valid, at: 82, with: Self.bigEndian(n)) }
        // At the header parse: 129 and up, and 0, are refused; 1 through 128 read.
        for n: UInt32 in [0, 129, 130, 0x8000_0004, .max] {
            #expect(throws: DeviceSyncError.malformed, "\(n)") { try BundleHeader(decoding: counting(n)) }
        }
        for n: UInt32 in [1, 4, 128] { #expect(try BundleHeader(decoding: counting(n)).chunkCount == n) }
        #expect(BundleSeal.chunkBytes == 750_000 && BundleSeal.maxChunks == 128)

        // In a manifest too, before any key is used.
        let f = try fixture()
        let sealed = try BundleSeal.seal(Data("x".utf8), group: f.g2, me: f.b.id, role: .mac, generation: 1)
        let over = Self.replaced(sealed.manifest, at: 82, with: Self.bigEndian(129))
        #expect(throws: DeviceSyncError.malformed) { try BundleSeal.header(ofManifest: over) }
        #expect(throws: DeviceSyncError.malformed) {
            try BundleSeal.open(manifest: over, chunks: Self.indexed(sealed.chunks), group: f.g2, after: nil)
        }

        // Sealing: a bundle that would need 129 chunks is refused; 128 is the most, and opens.
        #expect(throws: DeviceSyncError.malformed) {
            try BundleSeal.seal(Data(count: 129), group: f.g2, me: f.b.id, role: .mac, generation: 1, chunkBytes: 1)
        }
        let most = try BundleSeal.seal(Data(count: 128), group: f.g2, me: f.b.id, role: .mac, generation: 1,
                                       chunkBytes: 1)
        #expect(most.chunks.count == 128 && most.header.chunkCount == 128)
        #expect(try BundleSeal.open(manifest: most.manifest, chunks: Self.indexed(most.chunks), group: f.g2,
                                    after: nil).plaintext == Data(count: 128))
    }

    @Test func fuzzBundleHeader() throws {
        let valid = try Self.knownHeader().encoded
        let seed: UInt64 = 0xB5E2_A106
        #expect(SyncFuzz.mutations(of: valid, seed: seed, count: 10)
                == SyncFuzz.mutations(of: valid, seed: seed, count: 10))
        var parsed = 0, refused = 0
        for (i, bytes) in SyncFuzz.mutations(of: valid, seed: seed, count: 3_000).enumerated() {
            do {
                let header = try BundleHeader(decoding: bytes)
                // Whatever parses is exactly what it says: written again, it's the same bytes.
                #expect(header.encoded == bytes, "mutation \(i)")
                #expect((1...128).contains(header.chunkCount) && header.salt.count == 32, "mutation \(i)")
                parsed += 1
            } catch let error as DeviceSyncError {
                if case .unsupportedVersion = error {} else { #expect(error == .malformed, "mutation \(i)") }
                refused += 1
            }
        }
        #expect(parsed > 0 && refused > 0)

        // The whole manifest the same way: `header(ofManifest:)` only parses, so this stays fast.
        let f = try fixture()
        let manifest = try BundleSeal.seal(Data("fuzz".utf8), group: f.g2, me: f.b.id, role: .mac,
                                           generation: 1).manifest
        parsed = 0
        refused = 0
        for (i, bytes) in SyncFuzz.mutations(of: manifest, seed: seed + 1, count: 3_000).enumerated() {
            do {
                let header = try BundleSeal.header(ofManifest: bytes)
                #expect(bytes.count == 174 && header.encoded == bytes.prefix(86), "mutation \(i)")
                parsed += 1
            } catch let error as DeviceSyncError {
                if case .unsupportedVersion = error {} else { #expect(error == .malformed, "mutation \(i)") }
                refused += 1
            }
        }
        #expect(parsed > 0 && refused > 0)
    }
}
