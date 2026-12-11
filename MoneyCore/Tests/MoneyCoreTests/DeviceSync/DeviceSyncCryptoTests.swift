import CryptoKit
import Foundation
import Testing
@testable import MoneyCore

/// The crypto every format-2 sync format stands on: the version byte, the HKDF labels, HPKE base mode with a MAC
/// checked before opening, and the strict big-endian reader and writer.
@Suite struct DeviceSyncCryptoTests {
    // MARK: Version and labels

    @Test func formatVersionIsTwo() {
        #expect(SyncCrypto.formatVersion == 2)
    }

    /// The log carries an error's code, which is its case's place: the new cases follow `noAnswer`, in this order, so
    /// no earlier code moves.
    @Test func newErrorCodesFollowNoAnswerInOrder() {
        func code(_ e: DeviceSyncError) -> Int { (e as NSError).code }
        let added: [DeviceSyncError] = [.forged, .stale, .codeUsed, .codeExpired, .notInGroup, .groupClosed, .needsNewScan,
                                        .cancelled, .wrongPair]
        for (i, e) in added.enumerated() { #expect(code(e) == code(.noAnswer) + 1 + i, "\(e)") }
    }

    @Test func labelsKnownAnswer() {
        let ikm = SymmetricKey(data: Data(repeating: 0x01, count: 32))
        let expected: [SyncCrypto.Label: String] = [
            .joinTLS: "82ba3caba98e4c80b80b1e392f9045cf328fba2a829d21162aa7e5d12cfbc7bc",
            .joinMAC: "b28e69127970ca26a839207beceeba8ba736ce82438fe6dafb27ebe896b017e9",
            .bundle: "03222d26308a2845dc9efb493cfea3067a017f710aeb300cff3515e418dc49da",
            .commit: "3358a08b8ff107543b876f715ab4ac474de884d9b86fbc2e44063f78ec6a4ab7",
            .nearbyPSK: "14eb0745ec9263582a0b9cf15c60c179835d60313602cfb562bb4fee343e5b1b",
            .nearbyID: "3dd5e1f531fd7ac7e8541623d6ec7497d494640a247d4f70dc540b6f41a4835c",
            .nearbyInner: "d84c18cb696f2c4f4d64d9cf98dc624c5031fdf21db307627ca497da5b047fb4",
            .rekey: "dbf00c4048ba865e80227c3684acb4620635dcb4b45233372cbaa220b0846da6",
            .recovery: "92addd480d2424ffb89eb661e682bc91b9e3a7ab680a3195a55a5ceac64ffd9f",
            .recoveryMAC: "6c997897e3549e4707535169138c1ee9bdb6ada07035e95214755969175f7556"]
        #expect(Set(SyncCrypto.Label.allCases) == Set(expected.keys))
        for (label, hex) in expected { #expect(SyncCrypto.derive(ikm, label).hex == hex) }
    }

    /// Each label's `info` is `finsync/v2/` and the label; `derive` appends the context, takes the salt and the length.
    @Test func deriveUsesInfoContextSaltAndLength() {
        #expect(SyncCrypto.Label.nearbyPSK.info == Data("finsync/v2/nearby-psk".utf8))
        for label in SyncCrypto.Label.allCases {
            #expect(label.info == Data(("finsync/v2/" + label.rawValue).utf8))
        }
        let ikm = SymmetricKey(data: Data(repeating: 0x02, count: 32))
        let context = Data([0, 0, 0, 7])
        let salt = Data(repeating: 0x5A, count: 32)
        let direct = HKDF<SHA256>.deriveKey(inputKeyMaterial: ikm, salt: salt,
                                            info: Data("finsync/v2/bundle".utf8) + context, outputByteCount: 16)
        let derived = SyncCrypto.derive(ikm, .bundle, context: context, salt: salt, byteCount: 16)
        #expect(derived.bitCount == 128)
        #expect(derived == direct)
        #expect(SyncCrypto.derive(ikm, .bundle, context: context) != SyncCrypto.derive(ikm, .bundle))
        #expect(SyncCrypto.derive(ikm, .bundle, salt: salt) != SyncCrypto.derive(ikm, .bundle))
    }

    @Test func randomBytesAreFreshEachTime() {
        let a = SyncCrypto.randomBytes(32), b = SyncCrypto.randomBytes(32)
        #expect(a.count == 32 && b.count == 32)
        #expect(a != b)
        #expect(SyncCrypto.randomBytes(0).isEmpty)
    }

    // MARK: HPKE

    let info = Data("finsync test info".utf8)
    let plaintext = Data([1, 2, 3, 4, 5])

    func flipped(_ data: Data, bit: Int) -> Data {
        var bytes = [UInt8](data)
        bytes[bit / 8] ^= 1 << UInt8(bit % 8)
        return Data(bytes)
    }

    @Test func hpkeRoundTripWithMAC() throws {
        let key = try XWingMLKEM768X25519.PrivateKey.generate()
        let macKey = SymmetricKey(size: .bits256)
        let sealed = try SyncCrypto.seal(plaintext, to: key.publicKey, info: info, macKey: macKey)
        #expect(sealed.enc.count == 1120)
        #expect(sealed.mac?.count == 32)
        #expect(sealed.ciphertext.count == 21)
        // CryptoKit hands back slices; a seal's fields are re-based, so indices start at 0.
        #expect(sealed.enc.startIndex == 0 && sealed.ciphertext.startIndex == 0)
        #expect(try SyncCrypto.open(sealed, with: key, info: info, macKey: macKey) == plaintext)

        // No MAC key: no MAC, and it opens with none.
        let bare = try SyncCrypto.seal(plaintext, to: key.publicKey, info: info, macKey: nil)
        #expect(bare.mac == nil)
        #expect(bare.enc.count == 1120)
        #expect(try SyncCrypto.open(bare, with: key, info: info, macKey: nil) == plaintext)
    }

    @Test func hpkeMACCheckedBeforeOpening() throws {
        let key = try XWingMLKEM768X25519.PrivateKey.generate()
        let macKey = SymmetricKey(size: .bits256)
        let sealed = try SyncCrypto.seal(plaintext, to: key.publicKey, info: info, macKey: macKey)
        let mac = try #require(sealed.mac)
        func open(_ s: HPKESealed) throws -> Data { try SyncCrypto.open(s, with: key, info: info, macKey: macKey) }

        // One bit of the MAC, the encapsulated key or the ciphertext: forged. (HPKE alone would open a flipped MAC.)
        for bit in [0, 255] {
            var s = sealed
            s.mac = flipped(mac, bit: bit)
            #expect(throws: DeviceSyncError.forged) { try open(s) }
        }
        for bit in [0, 4_000, 1120 * 8 - 1] {
            var s = sealed
            s.enc = flipped(sealed.enc, bit: bit)
            #expect(throws: DeviceSyncError.forged) { try open(s) }
        }
        for bit in [0, 21 * 8 - 1] {
            var s = sealed
            s.ciphertext = flipped(sealed.ciphertext, bit: bit)
            #expect(throws: DeviceSyncError.forged) { try open(s) }
        }
        // No MAC, a short MAC, or a wrong MAC key, when a MAC key is given: forged.
        var noMAC = sealed
        noMAC.mac = nil
        #expect(throws: DeviceSyncError.forged) { try open(noMAC) }
        var shortMAC = sealed
        shortMAC.mac = mac.prefix(16)
        #expect(throws: DeviceSyncError.forged) { try open(shortMAC) }
        #expect(throws: DeviceSyncError.forged) {
            try SyncCrypto.open(sealed, with: key, info: info, macKey: SymmetricKey(size: .bits256))
        }

        // Before opening: an encapsulated key a byte short is one HPKE can't take (malformed), but the MAC refuses it
        // first, so it never reaches HPKE.
        var shortEnc = sealed
        shortEnc.enc = Data(sealed.enc.prefix(1119))
        #expect(throws: DeviceSyncError.forged) { try open(shortEnc) }
        shortEnc.mac = nil
        #expect(throws: DeviceSyncError.malformed) { try SyncCrypto.open(shortEnc, with: key, info: info, macKey: nil) }

        // A MAC where none is expected isn't this format.
        #expect(throws: DeviceSyncError.malformed) { try SyncCrypto.open(sealed, with: key, info: info, macKey: nil) }
    }

    @Test func hpkeWrongInfoFails() throws {
        let key = try XWingMLKEM768X25519.PrivateKey.generate()
        let other = Data("finsync other info".utf8)
        // HPKE alone: CryptoKit's authenticationFailure is forged.
        let bare = try SyncCrypto.seal(plaintext, to: key.publicKey, info: info, macKey: nil)
        #expect(throws: DeviceSyncError.forged) { try SyncCrypto.open(bare, with: key, info: other, macKey: nil) }
        // With a MAC, which covers the info too.
        let macKey = SymmetricKey(size: .bits256)
        let sealed = try SyncCrypto.seal(plaintext, to: key.publicKey, info: info, macKey: macKey)
        #expect(throws: DeviceSyncError.forged) { try SyncCrypto.open(sealed, with: key, info: other, macKey: macKey) }
        // Another device's key: forged too.
        let stranger = try XWingMLKEM768X25519.PrivateKey.generate()
        #expect(throws: DeviceSyncError.forged) { try SyncCrypto.open(bare, with: stranger, info: info, macKey: nil) }
    }

    // MARK: The wire format

    @Test func wireWritesBigEndianAndReadsBack() throws {
        var w = SyncWireWriter()
        w.u8(0x01)
        w.u16(0x0203)
        w.u32(0x0405_0607)
        w.u64(0x0809_0A0B_0C0D_0E0F)
        #expect(w.data == Data(1...15))
        w.fixed(Data(repeating: 0xAA, count: 4), count: 4)
        w.short(Data([7, 8]), max: 8)
        w.long(Data([9]), max: 8)
        w.string("Mac", maxBytes: 16)
        w.string("é", maxBytes: 300)
        w.role(.phone)
        w.role(.mac)
        let tail = Data([0xAA, 0xAA, 0xAA, 0xAA, 2, 7, 8, 0, 0, 0, 1, 9, 3, 0x4D, 0x61, 0x63, 0, 2, 0xC3, 0xA9, 0, 1])
        #expect(w.data == Data(1...15) + tail)

        // From a slice that doesn't start at 0, as a frame's payload would.
        let framed = Data([0xFF, 0xFF]) + w.data
        var r = try SyncWireReader(framed.dropFirst(2), maxBytes: 64)
        #expect(try r.u8() == 0x01)
        #expect(try r.u16() == 0x0203)
        #expect(try r.u32() == 0x0405_0607)
        #expect(try r.u64() == 0x0809_0A0B_0C0D_0E0F)
        let fixed = try r.fixed(count: 4)
        #expect(fixed == Data(repeating: 0xAA, count: 4))
        #expect(fixed.startIndex == 0)
        let short = try r.short(max: 8)
        #expect(short == Data([7, 8]) && short.startIndex == 0)
        #expect(try r.long(max: 8) == Data([9]))
        #expect(try r.string(maxBytes: 16) == "Mac")
        #expect(try r.string(maxBytes: 300) == "é")
        #expect(try r.role() == .phone)
        #expect(try r.role() == .mac)
        try r.finish()

        // `rest` takes what's left, within its cap.
        var rest = try SyncWireReader(Data([1, 2, 3, 4]), maxBytes: 64)
        _ = try rest.u8()
        let left = try rest.rest(max: 3)
        #expect(left == Data([2, 3, 4]) && left.startIndex == 0)
        try rest.finish()
    }

    @Test func wireReaderIsStrict() throws {
        // A trailing byte at finish().
        var trailing = try SyncWireReader(Data([7, 0]), maxBytes: 64)
        #expect(try trailing.u8() == 7)
        #expect(throws: DeviceSyncError.malformed) { try trailing.finish() }

        // A short length past the end, or over its cap.
        var pastEnd = try SyncWireReader(Data([5, 1, 2, 3]), maxBytes: 64)
        #expect(throws: DeviceSyncError.malformed) { try pastEnd.short(max: 32) }
        var overCap = try SyncWireReader(Data([5, 1, 2, 3, 4, 5]), maxBytes: 64)
        #expect(throws: DeviceSyncError.malformed) { try overCap.short(max: 4) }
        var longPastEnd = try SyncWireReader(Data([0, 0, 0, 9, 1]), maxBytes: 64)
        #expect(throws: DeviceSyncError.malformed) { try longPastEnd.long(max: 64) }
        var longOverCap = try SyncWireReader(Data([0xFF, 0xFF, 0xFF, 0xFF, 1]), maxBytes: 64)
        #expect(throws: DeviceSyncError.malformed) { try longOverCap.long(max: 64) }

        // A string over maxBytes, or not UTF-8.
        var w = SyncWireWriter()
        w.string("hello", maxBytes: 16)
        var longString = try SyncWireReader(w.data, maxBytes: 64)
        #expect(throws: DeviceSyncError.malformed) { try longString.string(maxBytes: 4) }
        var notUTF8 = try SyncWireReader(Data([2, 0xC3, 0x28]), maxBytes: 64)
        #expect(throws: DeviceSyncError.malformed) { try notUTF8.string(maxBytes: 16) }

        // Role byte 2.
        var role = try SyncWireReader(Data([2]), maxBytes: 64)
        #expect(throws: DeviceSyncError.malformed) { try role.role() }

        // Too short for a fixed field or a number; more than `rest` allows.
        var fixed = try SyncWireReader(Data([1, 2, 3]), maxBytes: 64)
        #expect(throws: DeviceSyncError.malformed) { try fixed.fixed(count: 4) }
        var number = try SyncWireReader(Data([1, 2, 3, 4, 5, 6, 7]), maxBytes: 64)
        #expect(throws: DeviceSyncError.malformed) { try number.u64() }
        var empty = try SyncWireReader(Data(), maxBytes: 64)
        #expect(throws: DeviceSyncError.malformed) { try empty.u8() }
        var rest = try SyncWireReader(Data([1, 2, 3]), maxBytes: 64)
        #expect(throws: DeviceSyncError.malformed) { try rest.rest(max: 2) }

        // Input over maxBytes, refused in init.
        #expect(throws: DeviceSyncError.malformed) { try SyncWireReader(Data(count: 65), maxBytes: 64) }
        _ = try SyncWireReader(Data(count: 64), maxBytes: 64)
    }

    /// A sample layout that uses every reader once, ending with `finish()`.
    struct Sample: Equatable {
        var version: UInt8, kind: UInt16, epoch: UInt32, createdAt: UInt64
        var id: Data, engine: Data, blob: Data, name: String, note: String, role: DeviceRole

        var encoded: Data {
            var w = SyncWireWriter()
            w.u8(version)
            w.u16(kind)
            w.u32(epoch)
            w.u64(createdAt)
            w.fixed(id, count: 16)
            w.short(engine, max: 64)
            w.long(blob, max: 512)
            w.string(name, maxBytes: 128)
            w.string(note, maxBytes: 1000)
            w.role(role)
            return w.data
        }

        static func decode(_ data: Data) throws -> Sample {
            var r = try SyncWireReader(data, maxBytes: 2048)
            let s = Sample(version: try r.u8(), kind: try r.u16(), epoch: try r.u32(), createdAt: try r.u64(),
                           id: try r.fixed(count: 16), engine: try r.short(max: 64), blob: try r.long(max: 512),
                           name: try r.string(maxBytes: 128), note: try r.string(maxBytes: 1000), role: try r.role())
            try r.finish()
            return s
        }
    }

    @Test func fuzzWireReader() throws {
        let sample = Sample(version: 2, kind: 3, epoch: 41, createdAt: 1_800_000_000, id: Data(repeating: 0x11, count: 16),
                            engine: Data("engine-test".utf8), blob: Data(repeating: 0x42, count: 40), name: "Test iPhone",
                            note: "Café ☕️ test", role: .phone)
        let valid = sample.encoded
        #expect(try Sample.decode(valid) == sample)

        let seed: UInt64 = 0x5EC2_F022
        #expect(SyncFuzz.mutations(of: valid, seed: seed, count: 20) == SyncFuzz.mutations(of: valid, seed: seed, count: 20))
        let mutations = SyncFuzz.mutations(of: valid, seed: seed, count: 5_000)
        #expect(mutations.count == 5_000)
        var parsed = 0, refused = 0
        for (i, bytes) in mutations.enumerated() {
            do {
                // Whatever parses is exactly what it says: written again, it's the same bytes.
                #expect(try Sample.decode(bytes).encoded == bytes, "mutation \(i)")
                parsed += 1
            } catch {
                #expect(error as? DeviceSyncError == .malformed, "mutation \(i): \(error)")
                refused += 1
            }
        }
        // Both happen, so the fuzz reaches past the first field.
        #expect(parsed > 0 && refused > 0)
    }
}
