import CryptoKit
import Foundation
import Network
import Testing
@testable import MoneyCore

/// What's left of Nearby from before the update: the old pairing is only read and deleted, its QR text is refused as an
/// older version, nothing connects with its key, and an old Mac's service is recognised only to say "update". Loopback
/// only, every wait bounded.
@Suite(.timeLimit(.minutes(3))) struct DeviceSyncNearbyLegacyTests {
    /// An old pairing's QR text, as the old version wrote it: `FINSYNC1:` and the pairing's JSON (sorted keys), in
    /// unpadded base64url.
    static func oldCode(_ p: NearbyPairing) throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return "FINSYNC1:" + DeviceSyncJoinTests.base64url(try encoder.encode(p))
    }

    /// Every old code is refused as version 1, so the screen says to update both devices; never parsed as anything
    /// else, never a crash. The controller trims what was scanned or pasted first, so a code with whitespace around it
    /// is refused the same way.
    @Test func oldPairingCodesAreRefusedAsAnOlderVersion() throws {
        let pairing = NearbyPairing.generate(macDeviceID: UUID().uuidString)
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

    /// The old pairing item is still read (to tell a device paired the old way) and deleted (once it has joined).
    @Test func oldPairingIsOnlyReadAndDeleted() throws {
        let store = MemoryPairingStore()
        #expect(store.load() == nil)
        let pairing = NearbyPairing.generate(macDeviceID: "mac-test")
        #expect(pairing.key.count == NearbyPairing.keyByteCount)
        #expect(pairing.serviceName.wholeMatch(of: /Finances-[0-9a-f]{6}/) != nil)
        try store.save(pairing)
        #expect(store.load() == pairing)
        #expect(DeviceSyncUpgrade.isLegacy(state: nil, hasLegacyPairing: store.load() != nil, hasGroup: true))
        store.delete()
        #expect(store.load() == nil)
        #expect(!DeviceSyncUpgrade.isLegacy(state: nil, hasLegacyPairing: store.load() != nil, hasGroup: true))
    }

    /// An old iPhone, keyed as the old version keyed its TLS (HKDF of the pairing key, the Mac's ID as the identity),
    /// can't complete a handshake with a listener on the group's keys, even one that holds that pairing's service
    /// name: nothing falls back to the old key, and nothing is delivered.
    @Test func nothingConnectsWithTheOldPairingKey() async throws {
        let duo = NearbyDuo.make()
        let rig = try await DeviceSyncNearbyTests.Rig.start(duo.keys, hello: duo.macHello, outgoing: Data("mac".utf8))
        defer { rig.listener.stop() }
        let pairing = NearbyPairing.generate(macDeviceID: "mac-test")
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

    /// The old Mac's service: the old pairing's own name when this iPhone still holds it, else only a name the old
    /// version made (`Finances-` and six lowercase hex digits). A group's service (12 Crockford characters) never is.
    @Test func oldMacServicesAreRecognised() {
        let paired = "Finances-0a1b2c"
        #expect(NearbyOldMac.isOldService(paired, pairedName: paired))
        #expect(!NearbyOldMac.isOldService("Finances-ffffff", pairedName: paired))
        for name in ["Finances-0a1b2c", "Finances-ffffff", "Finances-000000"] {
            #expect(NearbyOldMac.isOldService(name, pairedName: nil), "\(name)")
        }
        let group = NearbyDuo.make().group.serviceName
        for name in ["", "Finances-", "Finances-abc12", "Finances-abcdef0", "Finances-ABCDEF", "finances-abcdef",
                     "Finances-abcdeg", "Finances -abcdef", group, "ABCDEFGHJKMN"] {
            #expect(!NearbyOldMac.isOldService(name, pairedName: nil), "\(name)")
        }
    }
}
