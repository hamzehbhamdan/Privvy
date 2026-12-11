import CryptoKit
import Foundation
import Network
import Synchronization
import Testing
@testable import MoneyCore

/// The `pairing:` path of Nearby, which the app still uses until the new pairing replaces it. `DeviceSyncNearbyTests`
/// covers every Nearby behaviour on the group's keys; these are the copies of the tests that only the old path has a
/// test for: its JSON hello, the Mac-only listener, the pairing's identity and the pairing store. They go with the old
/// path. Loopback only, every wait bounded.
@Suite(.timeLimit(.minutes(3))) struct DeviceSyncNearbyLegacyTests {
    let macHello = NearbyHello(deviceID: "mac-test", role: .mac)
    let phoneHello = NearbyHello(deviceID: "phone-test", role: .phone)

    @Test func exchangeRoundTripsOverLoopbackLegacy() async throws {
        let pairing = NearbyPairing.generate(macDeviceID: "mac-test")
        let macBundle = DeviceSyncNearbyTests.fakeBundle("mac", size: 300_000)
        let rig = try await LegacyRig.start(pairing, hello: macHello, outgoing: macBundle)
        defer { rig.listener.stop() }

        let phoneBundle = DeviceSyncNearbyTests.fakeBundle("phone", size: 2_000_000)
        let (hello, data) = try await NearbyClient.exchange(pairing: pairing, endpoint: rig.endpoint, hello: phoneHello,
                                                            outgoing: phoneBundle, timeout: DeviceSyncNearbyTests.wait)
        #expect(hello == macHello)
        #expect(data == macBundle)
        #expect(await rig.outcomes.wait(for: 1) == [.delivered])
        let received = rig.inbox.all
        #expect(received.count == 1)
        #expect(received.first?.hello == phoneHello)
        #expect(received.first?.data == phoneBundle)

        // The listener keeps serving: a second exchange, with an empty bundle, works too.
        let (again, _) = try await NearbyClient.exchange(pairing: pairing, endpoint: rig.endpoint, hello: phoneHello,
                                                         outgoing: Data(), timeout: DeviceSyncNearbyTests.wait)
        #expect(again == macHello)
        #expect(await rig.outcomes.wait(for: 2) == [.delivered, .delivered])
        #expect(rig.inbox.all.last?.data == Data())
        #expect(rig.outgoingCalls.value == 2)
    }

    /// Pins the wire contract: the TLS key is HKDF-SHA256(pairing key, "finsync-psk-v1", 32 bytes) and the identity is
    /// the Mac's device ID. A hand-built client keyed that way connects; one keyed with the raw pairing key doesn't.
    @Test func handshakeUsesTheDerivedKeyNotTheRawKeyLegacy() async throws {
        let pairing = NearbyPairing.generate(macDeviceID: "mac-test")
        let rig = try await LegacyRig.start(pairing, hello: macHello, outgoing: Data("mac".utf8))
        defer { rig.listener.stop() }

        let good = NearbyChannel(NWConnection(to: rig.endpoint, using: DeviceSyncNearbyTests.pskParameters(
            psk: Self.derivedKey(pairing), identity: pairing.macDeviceID, suite: DeviceSyncNearbyTests.ecdhePSKSuite)))
        defer { good.close() }
        try await good.open()

        let raw = NearbyChannel(NWConnection(to: rig.endpoint, using: DeviceSyncNearbyTests.pskParameters(
            psk: pairing.key, identity: pairing.macDeviceID, suite: DeviceSyncNearbyTests.ecdhePSKSuite)))
        defer { raw.close() }
        await #expect(throws: DeviceSyncError.connectionFailed) { try await raw.open() }
    }

    @Test func nearbyRejectsWrongPairingKeyLegacy() async throws {
        let pairing = NearbyPairing.generate(macDeviceID: "mac-test")
        let rig = try await LegacyRig.start(pairing, hello: macHello, outgoing: Data("mac bundle".utf8))
        defer { rig.listener.stop() }

        var wrongKey = pairing
        wrongKey.key = Data(repeating: 7, count: 32)
        var wrongIdentity = pairing
        wrongIdentity.macDeviceID = "another-mac"
        let otherPairing = NearbyPairing.generate(macDeviceID: "mac-test")

        for impostor in [wrongKey, wrongIdentity, otherPairing] {
            let error = await DeviceSyncNearbyTests.exchangeError {
                _ = try await NearbyClient.exchange(pairing: impostor, endpoint: rig.endpoint, hello: phoneHello,
                                                    outgoing: Data("phone bundle".utf8), timeout: DeviceSyncNearbyTests.wait)
            }
            // The Mac answered and refused the handshake: "didn't answer, pair again", not "not found" (F1).
            #expect(error == .noAnswer)
        }

        // A peer with no TLS at all, sending well-formed frames in the clear, gets nowhere either.
        // The TLS listener may drop the plain connection before `open()` or a send finishes (more so under a loaded
        // machine): that is the refusal this test is after, so a `.connectionFailed` from either counts as one. Anything
        // other than a refusal is still a failure.
        let plain = NearbyChannel(NWConnection(to: rig.endpoint, using: .tcp))
        defer { plain.close() }
        do {
            try await plain.open()
            try await plain.sendFrame(try phoneHello.encoded())
            try await plain.sendFrame(Data("phone bundle".utf8))
        } catch DeviceSyncError.connectionFailed {
            // Refused before the frames went out.
        }

        // Generous: the wait ends as soon as the four sessions have ended, so only a loaded run uses it.
        let ends = await rig.outcomes.wait(for: 4, within: .seconds(15))
        #expect(ends.count == 4)
        #expect(ends.allSatisfy { $0 == .failed })
        #expect(rig.inbox.all.isEmpty)
        #expect(rig.outgoingCalls.value == 0)
    }

    @Test func listenerRefusesAMacHelloLegacy() async throws {
        let pairing = NearbyPairing.generate(macDeviceID: "mac-test")
        let rig = try await LegacyRig.start(pairing, hello: macHello, outgoing: Data("mac bundle".utf8))
        defer { rig.listener.stop() }

        let error = await DeviceSyncNearbyTests.exchangeError {
            _ = try await NearbyClient.exchange(pairing: pairing, endpoint: rig.endpoint,
                                                hello: NearbyHello(deviceID: "other-mac", role: .mac),
                                                outgoing: Data("other bundle".utf8), timeout: DeviceSyncNearbyTests.wait)
        }
        // The Mac answered and turned it away: "didn't answer, pair again", never "not found" (F1).
        #expect(error == .noAnswer)
        #expect(await rig.outcomes.wait(for: 1) == [.refused])
        #expect(rig.inbox.all.isEmpty)
        #expect(rig.outgoingCalls.value == 0)
    }

    /// Only the paired Mac: the phone checks the Mac's hello against the QR code (device ID, role) before it sends its
    /// bundle, so a listener holding the key but claiming another identity gets nothing.
    @Test func impostorMacIsRefusedByThePhoneLegacy() async throws {
        let pairing = NearbyPairing.generate(macDeviceID: "mac-test")
        for impostorHello in [NearbyHello(deviceID: "other-mac", role: .mac),
                              NearbyHello(deviceID: "mac-test", role: .phone)] {
            let rig = try await LegacyRig.start(pairing, hello: impostorHello, outgoing: Data("impostor bundle".utf8))
            defer { rig.listener.stop() }
            let error = await DeviceSyncNearbyTests.exchangeError {
                _ = try await NearbyClient.exchange(pairing: pairing, endpoint: rig.endpoint, hello: phoneHello,
                                                    outgoing: Data("phone bundle".utf8), timeout: DeviceSyncNearbyTests.wait)
            }
            #expect(error == .noAnswer)
            #expect(await rig.outcomes.wait(for: 1) == [.failed])
            #expect(rig.inbox.all.isEmpty)
        }
    }

    @Test func helloWithAnotherProtocolVersionIsRefusedLegacy() async throws {
        let pairing = NearbyPairing.generate(macDeviceID: "mac-test")

        // A phone speaking another version: the Mac refuses it before building or sending anything.
        let rig = try await LegacyRig.start(pairing, hello: macHello, outgoing: Data("mac bundle".utf8))
        defer { rig.listener.stop() }
        let error = await DeviceSyncNearbyTests.exchangeError {
            _ = try await NearbyClient.exchange(pairing: pairing, endpoint: rig.endpoint,
                                                hello: NearbyHello(deviceID: "phone-test", role: .phone, protocolVersion: 2),
                                                outgoing: Data("phone bundle".utf8), timeout: DeviceSyncNearbyTests.wait)
        }
        #expect(error == .noAnswer)
        #expect(await rig.outcomes.wait(for: 1) == [.refused])
        #expect(rig.inbox.all.isEmpty)
        #expect(rig.outgoingCalls.value == 0)

        // A Mac speaking another version: the phone says so, and doesn't send its bundle.
        let newer = try await LegacyRig.start(pairing, hello: NearbyHello(deviceID: "mac-test", role: .mac, protocolVersion: 2),
                                        outgoing: Data("mac bundle".utf8))
        defer { newer.listener.stop() }
        let versionError = await DeviceSyncNearbyTests.exchangeError {
            _ = try await NearbyClient.exchange(pairing: pairing, endpoint: newer.endpoint, hello: phoneHello,
                                                outgoing: Data("phone bundle".utf8), timeout: DeviceSyncNearbyTests.wait)
        }
        #expect(versionError == .unsupportedVersion(2))
        #expect(await newer.outcomes.wait(for: 1) == [.failed])
        #expect(newer.inbox.all.isEmpty)
    }

    @Test func pairingKeepsOnlyOneDeviceLegacy() async throws {
        let store = MemoryPairingStore()
        #expect(store.load() == nil)
        let a = NearbyPairing.generate(macDeviceID: "mac-test")
        try store.save(a)
        #expect(store.load() == a)

        // The phone paired with A syncs.
        let first = try await LegacyRig.start(try #require(store.load()), hello: macHello, outgoing: Data("mac".utf8))
        _ = try await NearbyClient.exchange(pairing: a, endpoint: first.endpoint, hello: phoneHello,
                                            outgoing: Data("phone A".utf8), timeout: DeviceSyncNearbyTests.wait)
        first.listener.stop()

        // The Mac pairs again: B replaces A.
        let b = NearbyPairing.generate(macDeviceID: "mac-test")
        try store.save(b)
        #expect(store.load() == b)

        let second = try await LegacyRig.start(try #require(store.load()), hello: macHello, outgoing: Data("mac".utf8))
        defer { second.listener.stop() }
        let error = await DeviceSyncNearbyTests.exchangeError {
            _ = try await NearbyClient.exchange(pairing: a, endpoint: second.endpoint, hello: phoneHello,
                                                outgoing: Data("phone A again".utf8), timeout: DeviceSyncNearbyTests.wait)
        }
        // A stale pairing: the Mac is there but refuses the old key, so the phone says to pair again (F1).
        #expect(error == .noAnswer)
        let (hello, _) = try await NearbyClient.exchange(pairing: b, endpoint: second.endpoint, hello: phoneHello,
                                                         outgoing: Data("phone B".utf8), timeout: DeviceSyncNearbyTests.wait)
        #expect(hello == macHello)
        let ends = await second.outcomes.wait(for: 2)
        #expect(ends.filter { $0 == .failed }.count == 1)
        #expect(ends.filter { $0 == .delivered }.count == 1)
        #expect(second.inbox.all.map(\.data) == [Data("phone B".utf8)])

        store.delete()
        #expect(store.load() == nil)
    }

    @Test func tlsIsKeyedWithADerivedKeyAndAllowsPeerToPeerLegacy() throws {
        let pairing = NearbyPairing.generate(macDeviceID: "mac-test")
        let psk = NearbyTLS.preSharedKey(for: pairing.key)
        #expect(psk == Self.derivedKey(pairing))
        #expect(psk.count == 32)
        #expect(psk != pairing.key)

        let parameters = NearbyTLS.parameters(pairing)
        #expect(parameters.includePeerToPeer)
        #expect(parameters.defaultProtocolStack.applicationProtocols.first is NWProtocolTLS.Options)
        #expect(NearbyTLS.serviceType == "_finsync._tcp")
        #expect(NearbyTLS.endpoint(pairing) == .service(name: pairing.serviceName, type: "_finsync._tcp",
                                                         domain: "local.", interface: nil))
    }

    /// HKDF-SHA256(pairing key, "finsync-psk-v1", 32 bytes), computed independently of `NearbyTLS`.
    static func derivedKey(_ pairing: NearbyPairing) -> Data {
        HKDF<SHA256>.deriveKey(inputKeyMaterial: SymmetricKey(data: pairing.key), info: Data("finsync-psk-v1".utf8),
                               outputByteCount: 32).withUnsafeBytes { Data($0) }
    }

    /// A pairing-keyed Mac on loopback, recording what it delivers and how each session ended.
    struct LegacyRig {
        let listener: NearbyListener
        let endpoint: NWEndpoint
        let inbox: DeviceSyncNearbyTests.Inbox<NearbyHello>
        let outcomes: DeviceSyncNearbyTests.Outcomes
        let outgoingCalls: DeviceSyncNearbyTests.Counter

        static func start(_ pairing: NearbyPairing, hello: NearbyHello, outgoing: Data,
                          acceptPeer: @escaping @Sendable (NearbyHello) async -> Bool = { _ in true }) async throws -> LegacyRig {
            let inbox = DeviceSyncNearbyTests.Inbox<NearbyHello>()
            let outcomes = DeviceSyncNearbyTests.Outcomes()
            let calls = DeviceSyncNearbyTests.Counter()
            let listener = NearbyListener(pairing: pairing, hello: hello, acceptPeer: acceptPeer,
                                          outgoing: { calls.increment(); return outgoing },
                                          onReceive: { inbox.add($0, $1) }, sessionTimeout: DeviceSyncNearbyTests.wait,
                                          handshakeTimeout: NearbyListener.defaultHandshakeTimeout,
                                          onSessionEnd: { outcomes.add($0) })
            let port = try await listener.start(advertise: false)
            return LegacyRig(listener: listener, endpoint: .hostPort(host: "127.0.0.1", port: port), inbox: inbox,
                             outcomes: outcomes, outgoingCalls: calls)
        }
    }
}
