import CryptoKit
import Foundation
import Network
import Testing
@testable import MoneyCore

/// Nearby pairings made by an older version of Finances (v1): their QR text is refused as an older version, and nothing
/// connects with their key. Loopback only, every wait bounded.
@Suite(.timeLimit(.minutes(3))) struct DeviceSyncNearbyLegacyTests {
    /// A v1 pairing as that version kept it: the Mac's device ID, a `Finances-` service name and a random 32-byte key.
    struct OldPairing: Codable {
        var macDeviceID: String
        var serviceName: String
        var key: Data

        static func make(macDeviceID: String) -> OldPairing {
            let tag = (0..<3).map { _ in String(format: "%02x", UInt8.random(in: 0...255)) }.joined()
            return OldPairing(macDeviceID: macDeviceID, serviceName: "Finances-" + tag,
                              key: Data((0..<32).map { _ in UInt8.random(in: 0...255) }))
        }
    }

    /// An old pairing's QR text, as the old version wrote it: `FINSYNC1:` and the pairing's JSON (sorted keys), in
    /// unpadded base64url.
    static func oldCode(_ p: OldPairing) throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return "FINSYNC1:" + DeviceSyncJoinTests.base64url(try encoder.encode(p))
    }

    /// Every old code is refused as version 1, so the screen says to update both devices; never parsed as anything
    /// else, never a crash. The controller trims what was scanned or pasted first, so a code with whitespace around it
    /// is refused the same way.
    @Test func oldPairingCodesAreRefusedAsAnOlderVersion() throws {
        let pairing = OldPairing.make(macDeviceID: UUID().uuidString)
        let code = try Self.oldCode(pairing)
        for text in [code, " " + code, code + "\n", "\t" + code + " \r\n"] {
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            #expect(throws: DeviceSyncError.unsupportedVersion(1)) { try JoinCode.parse(trimmed) }
        }
        #expect(DeviceSyncWording.problem(for: DeviceSyncError.unsupportedVersion(1), during: .pairing, thisDevice: "iPhone",
                                          otherDevice: "Mac") == DeviceSyncWording.Keys.olderVersionCode)

        // Seeded fuzz over the old code: whatever is left of it never parses, and only ever throws a sync error.
        var generator = SplitMix64(seed: 0x51C0DE)
        let alphabet = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_=+/:{}[]\"\\ \n\u{0}\u{1F4B8}\u{301}é")
        for iteration in 0..<2_000 {
            var text = Array(code)
            switch Int.random(in: 0..<4, using: &generator) {
            case 0: if !text.isEmpty { text.remove(at: Int.random(in: 0..<text.count, using: &generator)) }
            case 1: text.insert(alphabet.randomElement(using: &generator)!, at: Int.random(in: 0...text.count, using: &generator))
            case 2: if !text.isEmpty { text[Int.random(in: 0..<text.count, using: &generator)] = alphabet.randomElement(using: &generator)! }
            default: text = Array(text.prefix(Int.random(in: 0...text.count, using: &generator)))
            }
            do {
                _ = try JoinCode.parse(String(text))
                Issue.record("iteration \(iteration): a mutated old code parsed")
            } catch is DeviceSyncError {
                // Refused, as it should be.
            } catch {
                Issue.record("iteration \(iteration): threw \(error), not a sync error")
            }
        }
    }

    /// An old iPhone, keyed as the old version keyed its TLS (HKDF of the pairing key, the Mac's ID as the identity),
    /// can't complete a handshake with a listener on the group's keys, even one that holds that pairing's service
    /// name: nothing falls back to the old key, and nothing is delivered.
    @Test func nothingConnectsWithTheOldPairingKey() async throws {
        let duo = NearbyDuo.make()
        let rig = try await DeviceSyncNearbyTests.Rig.start(duo.keys, hello: duo.macHello, outgoing: Data("mac".utf8))
        defer { rig.listener.stop() }
        let pairing = OldPairing.make(macDeviceID: "mac-test")
        let oldPSK = HKDF<SHA256>.deriveKey(inputKeyMaterial: SymmetricKey(data: pairing.key),
                                            info: Data("finsync-psk-v1".utf8), outputByteCount: 32)
        let parameters = NearbyTLS.parameters(psk: oldPSK, identity: Data(pairing.macDeviceID.utf8))
        let channel = NearbyChannel(NWConnection(to: rig.endpoint, using: parameters))
        defer { channel.close() }
        await #expect(throws: DeviceSyncError.self) { try await channel.open(timeout: DeviceSyncNearbyTests.wait) }
        #expect(await rig.outcomes.wait(for: 1) == [.failed])
        #expect(rig.inbox.all.isEmpty)
        #expect(rig.outgoingCalls.value == 0)
    }
}
