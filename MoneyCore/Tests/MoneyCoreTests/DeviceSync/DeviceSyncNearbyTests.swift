import CryptoKit
import Foundation
import Network
import Synchronization
import Testing
@testable import MoneyCore

/// Nearby over loopback only: listeners skip Bonjour (`start(advertise: false)`) and bind to the loopback interface, so
/// these tests never touch the local network. Every wait is short and bounded, so a failure can't hang the run; the
/// suite's time limit backs that up, failing any test that still runs after three minutes (a timed test first waits its turn for every simulation slot, which can take a minute).
@Suite(.timeLimit(.minutes(3))) struct DeviceSyncNearbyTests {
    static let wait: Duration = .seconds(5)
    /// How often the start/cancel races are replayed. Before the fix, a lost state happened in 0.3–1.6% of rounds on
    /// macOS 27.2, so this many rounds all but certainly hit one.
    static let raceRounds = 1000

    let macHello = NearbyHello(deviceID: "mac-test", role: .mac)
    let phoneHello = NearbyHello(deviceID: "phone-test", role: .phone)

    /// Synthetic bytes standing in for an encoded bundle.
    static func fakeBundle(_ tag: String, size: Int) -> Data {
        var d = Data("bundle-\(tag)|".utf8)
        d.append(Data((0..<size).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ 7) }))
        return d
    }

    // MARK: Exchange

    @Test func exchangeRoundTripsOverLoopback() async throws {
        let pairing = NearbyPairing.generate(macDeviceID: "mac-test")
        let macBundle = Self.fakeBundle("mac", size: 300_000)
        let rig = try await Rig.start(pairing, hello: macHello, outgoing: macBundle)
        defer { rig.listener.stop() }

        let phoneBundle = Self.fakeBundle("phone", size: 2_000_000)
        let (hello, data) = try await NearbyClient.exchange(pairing: pairing, endpoint: rig.endpoint, hello: phoneHello,
                                                            outgoing: phoneBundle, timeout: Self.wait)
        #expect(hello == macHello)
        #expect(data == macBundle)
        #expect(await rig.outcomes.wait(for: 1) == [.delivered])
        let received = rig.inbox.all
        #expect(received.count == 1)
        #expect(received.first?.hello == phoneHello)
        #expect(received.first?.data == phoneBundle)

        // The listener keeps serving: a second exchange, with an empty bundle, works too.
        let (again, _) = try await NearbyClient.exchange(pairing: pairing, endpoint: rig.endpoint, hello: phoneHello,
                                                         outgoing: Data(), timeout: Self.wait)
        #expect(again == macHello)
        #expect(await rig.outcomes.wait(for: 2) == [.delivered, .delivered])
        #expect(rig.inbox.all.last?.data == Data())
        #expect(rig.outgoingCalls.value == 2)
    }

    @Test func oversizedOutgoingIsMalformed() async throws {
        let pairing = NearbyPairing.generate(macDeviceID: "mac-test")
        // Refused before any connection is made: the endpoint doesn't even exist.
        let nowhere = NWEndpoint.hostPort(host: "127.0.0.1", port: 9)
        await #expect(throws: DeviceSyncError.malformed) {
            _ = try await NearbyClient.exchange(pairing: pairing, endpoint: nowhere, hello: phoneHello,
                                                outgoing: Data(count: NearbyFrame.maxPayloadBytes + 1), timeout: Self.wait)
        }
    }

    /// Forward secrecy: the live connection's negotiated suite is ECDHE-PSK (0xCCAC), so each session's keys come from a
    /// fresh ephemeral key exchange authenticated by the PSK. A recorded session stays unreadable if the key leaks later.
    @Test func nearbyNegotiatesForwardSecretSuite() async throws {
        let pairing = NearbyPairing.generate(macDeviceID: "mac-test")
        let rig = try await Rig.start(pairing, hello: macHello, outgoing: Data("mac".utf8))
        defer { rig.listener.stop() }

        let channel = NearbyChannel(NWConnection(to: rig.endpoint, using: NearbyTLS.parameters(pairing)))
        defer { channel.close() }
        try await channel.open()
        let tls = try #require(channel.connection.metadata(definition: NWProtocolTLS.definition) as? NWProtocolTLS.Metadata)
        let meta = tls.securityProtocolMetadata
        #expect(sec_protocol_metadata_get_negotiated_tls_ciphersuite(meta).rawValue == Self.ecdhePSKSuite)
        #expect(sec_protocol_metadata_get_negotiated_tls_ciphersuite(meta).rawValue
                    == UInt16(TLS_ECDHE_PSK_WITH_CHACHA20_POLY1305_SHA256))
        #expect(sec_protocol_metadata_get_negotiated_tls_protocol_version(meta) == .TLSv12)
    }

    /// Pins the wire contract: the TLS key is HKDF-SHA256(pairing key, "finsync-psk-v1", 32 bytes) and the identity is
    /// the Mac's device ID. A hand-built client keyed that way connects; one keyed with the raw pairing key doesn't.
    @Test func handshakeUsesTheDerivedKeyNotTheRawKey() async throws {
        let pairing = NearbyPairing.generate(macDeviceID: "mac-test")
        let rig = try await Rig.start(pairing, hello: macHello, outgoing: Data("mac".utf8))
        defer { rig.listener.stop() }

        let good = NearbyChannel(NWConnection(to: rig.endpoint, using: Self.pskParameters(
            psk: Self.derivedKey(pairing), identity: pairing.macDeviceID, suite: Self.ecdhePSKSuite)))
        defer { good.close() }
        try await good.open()

        let raw = NearbyChannel(NWConnection(to: rig.endpoint, using: Self.pskParameters(
            psk: pairing.key, identity: pairing.macDeviceID, suite: Self.ecdhePSKSuite)))
        defer { raw.close() }
        await #expect(throws: DeviceSyncError.connectionFailed) { try await raw.open() }
    }

    /// No downgrade to plain PSK (no forward secrecy), in either direction, even with the right key.
    @Test func nearbyRefusesPlainPreSharedKeySuite() async throws {
        let pairing = NearbyPairing.generate(macDeviceID: "mac-test")
        let rig = try await Rig.start(pairing, hello: macHello, outgoing: Data("mac".utf8))
        defer { rig.listener.stop() }

        // A phone offering only TLS_PSK_WITH_AES_128_GCM_SHA256. Network.framework keeps the plain PSK suites enabled
        // whenever a PSK is set, so its TLS handshake may complete; the Mac then checks the negotiated suite and closes
        // the connection without sending its hello or bundle, and delivers nothing.
        let plainClient = NearbyChannel(NWConnection(to: rig.endpoint, using: Self.pskParameters(
            psk: Self.derivedKey(pairing), identity: pairing.macDeviceID, suite: Self.plainPSKSuite)))
        defer { plainClient.close() }
        if (try? await plainClient.open()) != nil {
            try? await plainClient.sendFrame(try phoneHello.encoded())
            try? await plainClient.sendFrame(Data("phone".utf8))
            await #expect(throws: DeviceSyncError.connectionFailed) { _ = try await plainClient.receiveFrame() }
        }
        #expect(await rig.outcomes.wait(for: 1) == [.failed])
        #expect(rig.inbox.all.isEmpty)
        #expect(rig.outgoingCalls.value == 0)

        // A "Mac" offering only plain PSK is refused by the phone at once, before anything is sent. The same server
        // offering the ECDHE suite completes the handshake (then says nothing, so the client gives up at its timeout), which
        // shows the refusal comes from the suite alone. Both answered, so both read "didn't answer", not "not found".
        let plainServer = try await StallingServer.start(parameters: Self.pskParameters(
            psk: Self.derivedKey(pairing), identity: pairing.macDeviceID, suite: Self.plainPSKSuite))
        defer { plainServer.stop() }
        let refused = await Self.exchangeError {
            _ = try await NearbyClient.exchange(pairing: pairing, endpoint: plainServer.endpoint, hello: phoneHello,
                                                outgoing: Data("phone".utf8), timeout: .seconds(1))
        }
        // Something answered (a handshake finished), so this is "didn't answer, pair again", not "not found".
        #expect(refused == .noAnswer)

        let ecdheServer = try await StallingServer.start(parameters: Self.pskParameters(
            psk: Self.derivedKey(pairing), identity: pairing.macDeviceID, suite: Self.ecdhePSKSuite))
        defer { ecdheServer.stop() }
        let silent = await Self.exchangeError {
            _ = try await NearbyClient.exchange(pairing: pairing, endpoint: ecdheServer.endpoint, hello: phoneHello,
                                                outgoing: Data("phone".utf8), timeout: .seconds(1))
        }
        #expect(silent == .noAnswer)
    }

    // MARK: Refusals

    @Test func nearbyRejectsWrongPairingKey() async throws {
        let pairing = NearbyPairing.generate(macDeviceID: "mac-test")
        let rig = try await Rig.start(pairing, hello: macHello, outgoing: Data("mac bundle".utf8))
        defer { rig.listener.stop() }

        var wrongKey = pairing
        wrongKey.key = Data(repeating: 7, count: 32)
        var wrongIdentity = pairing
        wrongIdentity.macDeviceID = "another-mac"
        let otherPairing = NearbyPairing.generate(macDeviceID: "mac-test")

        for impostor in [wrongKey, wrongIdentity, otherPairing] {
            let error = await Self.exchangeError {
                _ = try await NearbyClient.exchange(pairing: impostor, endpoint: rig.endpoint, hello: phoneHello,
                                                    outgoing: Data("phone bundle".utf8), timeout: Self.wait)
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

    @Test func listenerRefusesAMacHello() async throws {
        let pairing = NearbyPairing.generate(macDeviceID: "mac-test")
        let rig = try await Rig.start(pairing, hello: macHello, outgoing: Data("mac bundle".utf8))
        defer { rig.listener.stop() }

        let error = await Self.exchangeError {
            _ = try await NearbyClient.exchange(pairing: pairing, endpoint: rig.endpoint,
                                                hello: NearbyHello(deviceID: "other-mac", role: .mac),
                                                outgoing: Data("other bundle".utf8), timeout: Self.wait)
        }
        // The Mac answered and turned it away: "didn't answer, pair again", never "not found" (F1).
        #expect(error == .noAnswer)
        #expect(await rig.outcomes.wait(for: 1) == [.refused])
        #expect(rig.inbox.all.isEmpty)
        #expect(rig.outgoingCalls.value == 0)
    }

    /// Only the paired phone: a second phone holding the same key is turned away by `acceptPeer` before the Mac builds
    /// or sends anything, and nothing it sends is delivered.
    @Test func secondPhoneWithTheSameKeyIsRefused() async throws {
        let pairing = NearbyPairing.generate(macDeviceID: "mac-test")
        let rig = try await Rig.start(pairing, hello: macHello, outgoing: Data("mac bundle".utf8),
                                      acceptPeer: { $0.deviceID == "phone-1" })
        defer { rig.listener.stop() }

        let error = await Self.exchangeError {
            _ = try await NearbyClient.exchange(pairing: pairing, endpoint: rig.endpoint,
                                                hello: NearbyHello(deviceID: "phone-2", role: .phone),
                                                outgoing: Data("phone-2 bundle".utf8), timeout: Self.wait)
        }
        #expect(error == .noAnswer)
        #expect(await rig.outcomes.wait(for: 1) == [.refused])
        #expect(rig.inbox.all.isEmpty)
        #expect(rig.outgoingCalls.value == 0)

        let (hello, data) = try await NearbyClient.exchange(pairing: pairing, endpoint: rig.endpoint,
                                                            hello: NearbyHello(deviceID: "phone-1", role: .phone),
                                                            outgoing: Data("phone-1 bundle".utf8), timeout: Self.wait)
        #expect(hello == macHello)
        #expect(data == Data("mac bundle".utf8))
        #expect(await rig.outcomes.wait(for: 2) == [.refused, .delivered])
        #expect(rig.inbox.all.map(\.hello.deviceID) == ["phone-1"])
        #expect(rig.outgoingCalls.value == 1)
    }

    /// Only the paired Mac: the phone checks the Mac's hello against the QR code (device ID, role) before it sends its
    /// bundle, so a listener holding the key but claiming another identity gets nothing.
    @Test func impostorMacIsRefusedByThePhone() async throws {
        let pairing = NearbyPairing.generate(macDeviceID: "mac-test")
        for impostorHello in [NearbyHello(deviceID: "other-mac", role: .mac),
                              NearbyHello(deviceID: "mac-test", role: .phone)] {
            let rig = try await Rig.start(pairing, hello: impostorHello, outgoing: Data("impostor bundle".utf8))
            defer { rig.listener.stop() }
            let error = await Self.exchangeError {
                _ = try await NearbyClient.exchange(pairing: pairing, endpoint: rig.endpoint, hello: phoneHello,
                                                    outgoing: Data("phone bundle".utf8), timeout: Self.wait)
            }
            #expect(error == .noAnswer)
            #expect(await rig.outcomes.wait(for: 1) == [.failed])
            #expect(rig.inbox.all.isEmpty)
        }
    }

    @Test func helloWithAnotherProtocolVersionIsRefused() async throws {
        let pairing = NearbyPairing.generate(macDeviceID: "mac-test")

        // A phone speaking another version: the Mac refuses it before building or sending anything.
        let rig = try await Rig.start(pairing, hello: macHello, outgoing: Data("mac bundle".utf8))
        defer { rig.listener.stop() }
        let error = await Self.exchangeError {
            _ = try await NearbyClient.exchange(pairing: pairing, endpoint: rig.endpoint,
                                                hello: NearbyHello(deviceID: "phone-test", role: .phone, protocolVersion: 2),
                                                outgoing: Data("phone bundle".utf8), timeout: Self.wait)
        }
        #expect(error == .noAnswer)
        #expect(await rig.outcomes.wait(for: 1) == [.refused])
        #expect(rig.inbox.all.isEmpty)
        #expect(rig.outgoingCalls.value == 0)

        // A Mac speaking another version: the phone says so, and doesn't send its bundle.
        let newer = try await Rig.start(pairing, hello: NearbyHello(deviceID: "mac-test", role: .mac, protocolVersion: 2),
                                        outgoing: Data("mac bundle".utf8))
        defer { newer.listener.stop() }
        let versionError = await Self.exchangeError {
            _ = try await NearbyClient.exchange(pairing: pairing, endpoint: newer.endpoint, hello: phoneHello,
                                                outgoing: Data("phone bundle".utf8), timeout: Self.wait)
        }
        #expect(versionError == .unsupportedVersion(2))
        #expect(await newer.outcomes.wait(for: 1) == [.failed])
        #expect(newer.inbox.all.isEmpty)
    }

    /// Connections that never finish the TLS handshake can't keep the paired phone out: when every slot is taken by one,
    /// the oldest unauthenticated connection makes room. The handshake deadline here is 30 s, far longer than the client's
    /// 15 s timeout, so success can only come from that eviction (a tight margin made it fail on a loaded machine).
    @Test func idleSocketsCannotLockOutThePairedPhone() async throws {
        let pairing = NearbyPairing.generate(macDeviceID: "mac-test")
        let rig = try await Rig.start(pairing, hello: macHello, outgoing: Data("mac bundle".utf8),
                                      sessionTimeout: .seconds(60), handshakeTimeout: .seconds(30))
        defer { rig.listener.stop() }

        let idleCount = max(4, NearbyListener.maxSessions)
        let idlers = (0..<idleCount).map { _ in NWConnection(to: rig.endpoint, using: .tcp) }
        let queue = DispatchQueue(label: "nearby-tests.idle")
        defer { idlers.forEach { $0.cancel() } }
        idlers.forEach { $0.start(queue: queue) }
        #expect(await Self.eventually { rig.listener.sessionCount == idleCount })

        let (hello, _) = try await NearbyClient.exchange(pairing: pairing, endpoint: rig.endpoint, hello: phoneHello,
                                                         outgoing: Data("phone bundle".utf8), timeout: .seconds(15))
        #expect(hello == macHello)
        #expect(await Self.eventually { rig.inbox.all.count == 1 })
        #expect(rig.inbox.all.first?.data == Data("phone bundle".utf8))
    }

    /// Holding the pairing key isn't enough to keep the paired phone out. A session can be evicted until `acceptPeer` has
    /// accepted its hello, so connections that finish the keyed handshake and then say nothing make room like idle
    /// sockets do. The client's 3 s timeout is shorter than the 5 s handshake deadline, so success can only come from
    /// that eviction.
    @Test func keyedSilentSessionsCannotLockOutThePairedPhone() async throws {
        let pairing = NearbyPairing.generate(macDeviceID: "mac-test")
        let rig = try await Rig.start(pairing, hello: macHello, outgoing: Data("mac bundle".utf8),
                                      sessionTimeout: .seconds(60), handshakeTimeout: .seconds(30))
        defer { rig.listener.stop() }

        let silent = (0..<NearbyListener.maxSessions).map { _ in
            NearbyChannel(NWConnection(to: rig.endpoint, using: NearbyTLS.parameters(pairing)))
        }
        defer { silent.forEach { $0.close() } }
        for channel in silent { try await channel.open() }
        #expect(await Self.eventually { rig.listener.sessionCount == silent.count })
        // Give the Mac a moment to finish its side of the last handshakes.
        try await Task.sleep(for: .milliseconds(200))

        let (hello, _) = try await NearbyClient.exchange(pairing: pairing, endpoint: rig.endpoint, hello: phoneHello,
                                                         outgoing: Data("phone bundle".utf8), timeout: .seconds(15))
        #expect(hello == macHello)
        #expect(await Self.eventually { rig.inbox.all.count == 1 })
        #expect(rig.inbox.all.first?.data == Data("phone bundle".utf8))
    }

    /// The handshake has its own short deadline, separate from the session's, and it covers the phone's hello: neither
    /// a socket that never starts TLS nor a key holder that never says hello outlasts it.
    @Test func idleConnectionIsDroppedAtTheHandshakeDeadline() async throws {
        let pairing = NearbyPairing.generate(macDeviceID: "mac-test")
        let rig = try await Rig.start(pairing, hello: macHello, outgoing: Data("mac bundle".utf8),
                                      sessionTimeout: .seconds(60), handshakeTimeout: .milliseconds(300))
        defer { rig.listener.stop() }

        let idle = NWConnection(to: rig.endpoint, using: .tcp)
        defer { idle.cancel() }
        idle.start(queue: DispatchQueue(label: "nearby-tests.idle-one"))
        let started = ContinuousClock.now
        #expect(await rig.outcomes.wait(for: 1, within: .seconds(3)) == [.failed])
        #expect(ContinuousClock.now - started < .seconds(3))

        let silent = NearbyChannel(NWConnection(to: rig.endpoint, using: NearbyTLS.parameters(pairing)))
        defer { silent.close() }
        try await silent.open()
        let opened = ContinuousClock.now
        #expect(await rig.outcomes.wait(for: 2, within: .seconds(3)) == [.failed, .failed])
        #expect(ContinuousClock.now - opened < .seconds(3))
        #expect(rig.outgoingCalls.value == 0)
    }

    /// A phone's slot is freed once its bundle is in hand, not when the merge finishes: with every `onReceive` held
    /// open, more exchanges than there are slots still go through, and each bundle is delivered once the merges resume.
    @Test func slowMergeDoesNotHoldSlots() async throws {
        let pairing = NearbyPairing.generate(macDeviceID: "mac-test")
        let gate = Gate()
        let rig = try await Rig.start(pairing, hello: macHello, outgoing: Data("mac bundle".utf8),
                                      merge: { await gate.wait() })
        defer {
            gate.open()
            rig.listener.stop()
        }

        let exchanges = NearbyListener.maxSessions + 2
        for index in 0..<exchanges {
            let (hello, _) = try await NearbyClient.exchange(pairing: pairing, endpoint: rig.endpoint, hello: phoneHello,
                                                             outgoing: Data("phone \(index)".utf8), timeout: .seconds(3))
            #expect(hello == macHello)
        }
        #expect(await Self.eventually { rig.listener.sessionCount == 0 })
        #expect(rig.inbox.all.isEmpty)

        gate.open()
        #expect(await rig.outcomes.wait(for: exchanges) == Array(repeating: .delivered, count: exchanges))
        #expect(Set(rig.inbox.all.map(\.data)) == Set((0..<exchanges).map { Data("phone \($0)".utf8) }))
    }

    @Test func droppedConnectionDeliversNothing() async throws {
        let pairing = NearbyPairing.generate(macDeviceID: "mac-test")
        // A long session timeout, so a quick drop proves the listener noticed the problem itself.
        let rig = try await Rig.start(pairing, hello: macHello, outgoing: Data("mac bundle".utf8),
                                      sessionTimeout: .seconds(60))
        defer { rig.listener.stop() }

        // Half a bundle frame, then the phone goes away.
        let half = NearbyChannel(NWConnection(to: rig.endpoint, using: NearbyTLS.parameters(pairing)))
        try await half.open()
        try await half.sendFrame(try phoneHello.encoded())
        let bundle = Self.fakeBundle("phone", size: 100_000)
        try await half.sendRaw(try NearbyFrame.header(for: bundle.count) + bundle.prefix(bundle.count / 2))
        half.close()

        // A length prefix past the 64 MiB cap is refused on the prefix, without waiting for the bytes.
        let huge = NearbyChannel(NWConnection(to: rig.endpoint, using: NearbyTLS.parameters(pairing)))
        defer { huge.close() }
        try await huge.open()
        try await huge.sendFrame(try phoneHello.encoded())
        try await huge.sendRaw(Data([0xFF, 0xFF, 0xFF, 0xFF]))

        let ends = await rig.outcomes.wait(for: 2)
        #expect(ends == [.failed, .failed])
        #expect(rig.inbox.all.isEmpty)
    }

    @Test func framesAreCappedAt64MiB() throws {
        let cap = 64 * 1024 * 1024
        #expect(NearbyFrame.maxPayloadBytes == cap)
        #expect(try NearbyFrame.header(for: 5) == Data([0, 0, 0, 5]))
        #expect(try NearbyFrame.payloadLength(header: Data([0x04, 0, 0, 0])) == cap)
        #expect(throws: DeviceSyncError.self) { try NearbyFrame.payloadLength(header: Data([0x04, 0, 0, 1])) }
        #expect(throws: DeviceSyncError.self) { try NearbyFrame.payloadLength(header: Data([0xFF, 0xFF, 0xFF, 0xFF])) }
        #expect(throws: DeviceSyncError.self) { try NearbyFrame.payloadLength(header: Data([0, 0, 1])) }
        #expect(throws: DeviceSyncError.self) { try NearbyFrame.payloadLength(header: Data([0, 0, 0, 100]), limit: 99) }
        #expect(throws: DeviceSyncError.self) { try NearbyFrame.header(for: cap + 1) }
    }

    @Test func exchangeFailsPromptlyWithoutAPeer() async throws {
        let pairing = NearbyPairing.generate(macDeviceID: "mac-test")

        // Nobody listening on the port: fails, without waiting out the timeout. (Once the stopped listener is gone: a
        // connection racing its stop would reach it and be reset, which is an answer.)
        let gone = try await Rig.start(pairing, hello: macHello, outgoing: Data())
        gone.listener.stop()
        #expect(await Self.eventually { gone.listener.liveListenerCount == 0 })
        let started = ContinuousClock.now
        let refused = await Self.exchangeError {
            _ = try await NearbyClient.exchange(pairing: pairing, endpoint: gone.endpoint, hello: phoneHello,
                                                outgoing: Data("x".utf8), timeout: Self.wait)
        }
        #expect(refused == .connectionFailed)
        #expect(ContinuousClock.now - started < Self.wait)

        // A peer that accepts and then says nothing: the client gives up at its timeout.
        let staller = try await StallingServer.start()
        defer { staller.stop() }
        let stallStart = ContinuousClock.now
        let stalled = await Self.exchangeError {
            _ = try await NearbyClient.exchange(pairing: pairing, endpoint: staller.endpoint, hello: phoneHello,
                                                outgoing: Data("x".utf8), timeout: .seconds(1))
        }
        #expect(stalled == .timedOut)
        #expect(ContinuousClock.now - stallStart < .seconds(4))
    }

    /// What a failed exchange says (final fix F1, F2): the paired Mac wasn't there at all (nothing listening, or its
    /// service never seen) is `.connectionFailed` or `.timedOut`, "not found"; a Mac that was there but finished no
    /// session (it refused the handshake, or its service was seen and the handshake stalled, as a stale pairing code
    /// does on a real network) is `.noAnswer`, "pair again".
    @Test func aFailedExchangeSaysWhetherTheMacWasThere() async throws {
        let pairing = NearbyPairing.generate(macDeviceID: "mac-test")

        // No listener at all on the port (once the stopped one is gone).
        let gone = try await Rig.start(pairing, hello: macHello, outgoing: Data())
        gone.listener.stop()
        #expect(await Self.eventually { gone.listener.liveListenerCount == 0 })
        let absent = await Self.exchangeError {
            _ = try await NearbyClient.exchange(pairing: pairing, endpoint: gone.endpoint, hello: phoneHello,
                                                outgoing: Data("x".utf8), timeout: Self.wait)
        }
        #expect(absent == .connectionFailed)
        // What each ending looks like to the channel: nothing listening isn't an answer; a refused key is.
        let refusedChannel = NearbyChannel(NWConnection(to: gone.endpoint, using: NearbyTLS.parameters(pairing)))
        defer { refusedChannel.close() }
        await #expect(throws: DeviceSyncError.self) { try await refusedChannel.open(timeout: Self.wait) }
        #expect(!refusedChannel.peerAnswered, "nothing listening ended with \(String(describing: refusedChannel.openError))")

        // A listener with another key: it answers, and refuses.
        let other = try await Rig.start(NearbyPairing.generate(macDeviceID: "mac-test"), hello: macHello, outgoing: Data())
        defer { other.listener.stop() }
        let stale = await Self.exchangeError {
            _ = try await NearbyClient.exchange(pairing: pairing, endpoint: other.endpoint, hello: phoneHello,
                                                outgoing: Data("x".utf8), timeout: Self.wait)
        }
        #expect(stale == .noAnswer)
        let staleChannel = NearbyChannel(NWConnection(to: other.endpoint, using: NearbyTLS.parameters(pairing)))
        defer { staleChannel.close() }
        await #expect(throws: DeviceSyncError.self) { try await staleChannel.open(timeout: Self.wait) }
        #expect(staleChannel.peerAnswered, "a refused key ended with \(String(describing: staleChannel.openError))")

        // The rule itself: once the Mac was seen (its Bonjour service, or its answer to the handshake), a failure or a
        // stall is "didn't answer"; unseen, it stays what the connection gave. Other errors pass through.
        #expect(NearbyClient.failure(.timedOut, macSeen: true) == .noAnswer)
        #expect(NearbyClient.failure(.connectionFailed, macSeen: true) == .noAnswer)
        #expect(NearbyClient.failure(.timedOut, macSeen: false) == .timedOut)
        #expect(NearbyClient.failure(.connectionFailed, macSeen: false) == .connectionFailed)
        #expect(NearbyClient.failure(.unsupportedVersion(2), macSeen: true) == .unsupportedVersion(2))
        #expect(NearbyClient.failure(.malformed, macSeen: false) == .malformed)
    }

    // MARK: Listener lifecycle

    /// A listener that fails after it was ready reports it (once), so the app can start it again. Failures before it
    /// was ready are `start()`'s to report, by throwing; a listener that was replaced reports nothing.
    @Test func listenerReportsAFailureAfterItWasReady() async throws {
        let pairing = NearbyPairing.generate(macDeviceID: "mac-test")
        let failures = Counter()
        let listener = NearbyListener(pairing: pairing, hello: macHello, acceptPeer: { _ in true }, outgoing: { Data() },
                                      onReceive: { _, _ in }, onFailure: { failures.increment() })
        defer { listener.stop() }
        _ = try await listener.start(advertise: false)

        listener.currentListenerFailedForTests()
        #expect(failures.value == 1)
        #expect(listener.currentPort == nil)

        #expect(NearbyListener.reportsFailure(.failed(.posix(.ENETDOWN)), wasReady: true, isCurrent: true))
        #expect(NearbyListener.reportsFailure(.waiting(.posix(.ENETDOWN)), wasReady: true, isCurrent: true))
        #expect(!NearbyListener.reportsFailure(.failed(.posix(.ENETDOWN)), wasReady: false, isCurrent: true))
        #expect(!NearbyListener.reportsFailure(.failed(.posix(.ENETDOWN)), wasReady: true, isCurrent: false))
        #expect(!NearbyListener.reportsFailure(.cancelled, wasReady: true, isCurrent: true))
        #expect(!NearbyListener.reportsFailure(.ready, wasReady: true, isCurrent: true))

        // Started again, it serves.
        let port = try await listener.start(advertise: false)
        let (hello, _) = try await NearbyClient.exchange(pairing: pairing, endpoint: .hostPort(host: "127.0.0.1", port: port),
                                                         hello: phoneHello, outgoing: Data("phone".utf8), timeout: Self.wait)
        #expect(hello == macHello)
    }

    /// A `start()` that fails tears down only the listener it created. Once a newer `start()` has replaced that
    /// listener, the failing call's teardown (`abandon`) must leave the newer one running.
    @Test func failedStartLeavesANewerListenerRunning() async throws {
        let pairing = NearbyPairing.generate(macDeviceID: "mac-test")
        let rig = try await Rig.start(pairing, hello: macHello, outgoing: Data("mac".utf8))
        defer { rig.listener.stop() }
        let port = try #require(rig.listener.currentPort)

        let replaced = ListenerHandle(try NWListener(using: NearbyTLS.parameters(pairing)),
                                      queue: DispatchQueue(label: "nearby-tests.replaced"))
        rig.listener.abandon(replaced)
        #expect(rig.listener.currentPort == port)
        let (hello, _) = try await NearbyClient.exchange(pairing: pairing, endpoint: rig.endpoint, hello: phoneHello,
                                                         outgoing: Data("phone".utf8), timeout: Self.wait)
        #expect(hello == macHello)

        // Overlapping starts, a few times: each returns or throws, and afterwards a listener is current and serving.
        let listener = rig.listener
        for round in 1...5 {
            async let first = Self.ending(within: Self.wait) { _ = try await listener.start(advertise: false) }
            async let second = Self.ending(within: Self.wait) { _ = try await listener.start(advertise: false) }
            let endings = await [first, second]
            #expect(!endings.contains(.hung), "round \(round): a start never returned")
            #expect(endings.contains(.returned), "round \(round): both starts failed")
            let current = try #require(rig.listener.currentPort, "round \(round): no listener left running")
            _ = try await NearbyClient.exchange(pairing: pairing, endpoint: .hostPort(host: "127.0.0.1", port: current),
                                                hello: phoneHello, outgoing: Data("phone".utf8), timeout: Self.wait)
        }
    }

    /// `start()` swaps listeners atomically: however many run at once, exactly one listener is left running afterwards
    /// (so only one advertises the Bonjour name), it serves, and `stop()` leaves none.
    @Test func concurrentStartsLeaveOneLiveListener() async throws {
        let pairing = NearbyPairing.generate(macDeviceID: "mac-test")
        let rig = try await Rig.start(pairing, hello: macHello, outgoing: Data("mac".utf8))
        defer { rig.listener.stop() }
        #expect(rig.listener.liveListenerCount == 1)

        let listener = rig.listener
        for round in 1...3 {
            let endings = await withTaskGroup(of: Ending.self) { group in
                for _ in 0..<16 {
                    group.addTask { await Self.ending(within: Self.wait) { _ = try await listener.start(advertise: false) } }
                }
                return await group.reduce(into: [Ending]()) { $0.append($1) }
            }
            #expect(!endings.contains(.hung), "round \(round): a start never returned")
            #expect(await Self.eventually { rig.listener.liveListenerCount == 1 },
                    "round \(round): \(rig.listener.liveListenerCount) listeners left running")
            let port = try #require(rig.listener.currentPort, "round \(round): no listener left running")
            let (hello, _) = try await NearbyClient.exchange(pairing: pairing,
                                                             endpoint: .hostPort(host: "127.0.0.1", port: port),
                                                             hello: phoneHello, outgoing: Data("phone".utf8),
                                                             timeout: Self.wait)
            #expect(hello == macHello)
        }

        rig.listener.stop()
        #expect(await Self.eventually { rig.listener.liveListenerCount == 0 })
    }

    /// A `start()` whose listener is replaced before it has even started throws; it never waits forever. On macOS 27.2,
    /// Network.framework sometimes reports no state at all for a listener cancelled before `start(queue:)` (0.3–1.6%
    /// of the time), so this replays that exact order many times, each `start()` bounded by 2 s, then checks the survivor serves.
    @Test func supersededStartThrowsInsteadOfHanging() async throws {
        let pairing = NearbyPairing.generate(macDeviceID: "mac-test")
        let rig = try await Rig.start(pairing, hello: macHello, outgoing: Data("mac".utf8))
        defer { rig.listener.stop() }
        let listener = rig.listener

        var endings: [Ending] = []
        for _ in 0..<Self.raceRounds {
            let swapped = Event()
            let resume = Event()
            listener.testHooks.withLock { $0.afterSwap = { swapped.fire(); await resume.wait() } }
            async let first = Self.ending(within: .seconds(2)) { _ = try await listener.start(advertise: false) }
            await swapped.wait()
            // Replaces (and cancels) the first start's listener before that listener has been started.
            _ = try await listener.start(advertise: false)
            resume.fire()
            endings.append(await first)
        }
        let unexpected = endings.filter { $0 != .threw(.connectionFailed) }
        #expect(unexpected.isEmpty, "\(unexpected.count) of \(endings.count) superseded starts: \(Array(unexpected.prefix(3)))")

        let port = try #require(listener.currentPort)
        let (hello, _) = try await NearbyClient.exchange(pairing: pairing, endpoint: .hostPort(host: "127.0.0.1", port: port),
                                                         hello: phoneHello, outgoing: Data("phone".utf8), timeout: Self.wait)
        #expect(hello == macHello)
        #expect(await Self.eventually { listener.liveListenerCount == 1 })
    }

    /// `start()` is bounded: if its listener never reports a state (simulated here), it gives up after `readyTimeout`
    /// and throws, leaving nothing current.
    @Test func startGivesUpOnASilentListener() async throws {
        let pairing = NearbyPairing.generate(macDeviceID: "mac-test")
        let rig = try await Rig.start(pairing, hello: macHello, outgoing: Data("mac".utf8),
                                      readyTimeout: .milliseconds(300))
        defer { rig.listener.stop() }
        let listener = rig.listener
        listener.testHooks.withLock { $0.neverStart = true }

        let started = ContinuousClock.now
        let ending = await Self.ending(within: .seconds(3)) { _ = try await listener.start(advertise: false) }
        #expect(ending == .threw(.connectionFailed))
        #expect(ContinuousClock.now - started < .seconds(2))
        #expect(listener.currentPort == nil)
    }

    /// A channel closed before it is opened (the listener drops a session whose task hasn't started yet) fails at once;
    /// it never waits forever. A connection cancelled before `start(queue:)` sometimes reports no state at all (0.3–1.6%
    /// of the time on macOS 27.2), so this replays that order many times, each `open()` bounded by 2 s.
    @Test func closedChannelOpenFailsInsteadOfHanging() async {
        let pairing = NearbyPairing.generate(macDeviceID: "mac-test")
        var endings: [Ending] = []
        for _ in 0..<Self.raceRounds {
            let channel = NearbyChannel(NWConnection(to: .hostPort(host: "127.0.0.1", port: 9),
                                                     using: NearbyTLS.parameters(pairing)))
            channel.close()
            endings.append(await Self.ending(within: .seconds(2)) { try await channel.open() })
        }
        let unexpected = endings.filter { $0 != .threw(.connectionFailed) }
        #expect(unexpected.isEmpty, "\(unexpected.count) of \(endings.count) opens: \(Array(unexpected.prefix(3)))")
    }

    /// `open()` is bounded: a peer that accepts TCP and never answers the TLS handshake makes it throw `.timedOut` at its
    /// timeout.
    @Test func openGivesUpAtItsTimeout() async throws {
        let pairing = NearbyPairing.generate(macDeviceID: "mac-test")
        let staller = try await StallingServer.start()
        defer { staller.stop() }
        let channel = NearbyChannel(NWConnection(to: staller.endpoint, using: NearbyTLS.parameters(pairing)))
        defer { channel.close() }

        // Timed alone: the seeded sync simulations wait while it holds every slot.
        await SimSlots.shared.enterAll()
        let started = ContinuousClock.now
        let ending = await Self.ending(within: .seconds(3)) { try await channel.open(timeout: .milliseconds(300)) }
        let took = ContinuousClock.now - started
        await SimSlots.shared.leaveAll()
        #expect(ending == .threw(.timedOut))
        #expect(took < .seconds(2))
    }

    // MARK: Pairing

    @Test func pairingQRRoundTripsAndRejectsGarbage() throws {
        let pairing = NearbyPairing.generate(macDeviceID: "mac-test")
        #expect(pairing.key.count == 32)
        #expect(pairing.macDeviceID == "mac-test")
        #expect(pairing.serviceName.wholeMatch(of: /Finances-[0-9a-f]{6}/) != nil)
        let other = NearbyPairing.generate(macDeviceID: "mac-test")
        #expect(other.key != pairing.key)

        let qr = pairing.qrString
        #expect(qr.hasPrefix("FINSYNC1:"))
        let body = qr.dropFirst("FINSYNC1:".count)
        #expect(!body.isEmpty)
        #expect(body.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") })
        #expect(try NearbyPairing(qrString: qr) == pairing)

        // A realistic device ID (a UUID) stays far below the 4 KB cap.
        let uuidPairing = NearbyPairing.generate(macDeviceID: UUID().uuidString)
        #expect(uuidPairing.qrString.utf8.count < 512)
        #expect(try NearbyPairing(qrString: uuidPairing.qrString) == uuidPairing)

        func qrText(_ json: String) -> String { "FINSYNC1:" + Self.base64url(Data(json.utf8)) }
        func json(id: String = "mac-test", name: String = "Finances-abc123", key: Data) -> String {
            #"{"macDeviceID":"\#(id)","serviceName":"\#(name)","key":"\#(key.base64EncodedString())"}"#
        }
        let good = Data(repeating: 1, count: 32)
        #expect(try NearbyPairing(qrString: qrText(json(key: good))).key == good)

        let garbage = [
            "",
            "FINSYNC1:",
            "FINSYNC2:" + qr.dropFirst("FINSYNC1:".count),
            "finsync1:" + qr.dropFirst("FINSYNC1:".count),
            String(qr.dropFirst("FINSYNC1:".count)),
            "FINSYNC1:!!!not-base64!!!",
            "FINSYNC1:\u{0301}AAAA",
            "FINSYNC1:" + Self.base64url(Data("not json".utf8)),
            qrText(#"{"macDeviceID":"mac-test"}"#),
            qrText(json(key: Data(repeating: 1, count: 31))),
            qrText(json(key: Data(repeating: 1, count: 33))),
            qrText(json(key: Data())),
            qrText(json(id: "", key: good)),
            qrText(json(name: "", key: good)),
            // Over 4 KB: refused before decoding, even when the content is otherwise a valid pairing.
            qrText(json(id: String(repeating: "m", count: 5_000), key: good)),
            "FINSYNC1:" + String(repeating: "A", count: 10_000),
        ]
        for text in garbage {
            #expect(throws: DeviceSyncError.malformed) { try NearbyPairing(qrString: text) }
        }
    }

    @Test func pairingKeepsOnlyOneDevice() async throws {
        let store = MemoryPairingStore()
        #expect(store.load() == nil)
        let a = NearbyPairing.generate(macDeviceID: "mac-test")
        try store.save(a)
        #expect(store.load() == a)

        // The phone paired with A syncs.
        let first = try await Rig.start(try #require(store.load()), hello: macHello, outgoing: Data("mac".utf8))
        _ = try await NearbyClient.exchange(pairing: a, endpoint: first.endpoint, hello: phoneHello,
                                            outgoing: Data("phone A".utf8), timeout: Self.wait)
        first.listener.stop()

        // The Mac pairs again: B replaces A.
        let b = NearbyPairing.generate(macDeviceID: "mac-test")
        try store.save(b)
        #expect(store.load() == b)

        let second = try await Rig.start(try #require(store.load()), hello: macHello, outgoing: Data("mac".utf8))
        defer { second.listener.stop() }
        let error = await Self.exchangeError {
            _ = try await NearbyClient.exchange(pairing: a, endpoint: second.endpoint, hello: phoneHello,
                                                outgoing: Data("phone A again".utf8), timeout: Self.wait)
        }
        // A stale pairing: the Mac is there but refuses the old key, so the phone says to pair again (F1).
        #expect(error == .noAnswer)
        let (hello, _) = try await NearbyClient.exchange(pairing: b, endpoint: second.endpoint, hello: phoneHello,
                                                         outgoing: Data("phone B".utf8), timeout: Self.wait)
        #expect(hello == macHello)
        let ends = await second.outcomes.wait(for: 2)
        #expect(ends.filter { $0 == .failed }.count == 1)
        #expect(ends.filter { $0 == .delivered }.count == 1)
        #expect(second.inbox.all.map(\.data) == [Data("phone B".utf8)])

        store.delete()
        #expect(store.load() == nil)
    }

    @Test(.enabled(if: KeychainVault.isUsable(), "The data-protection keychain needs an entitled process"))
    func keychainPairingStoreKeepsOneItem() throws {
        let store = KeychainPairingStore(service: "com.example.money.devicesync.tests", account: "nearby.pairing")
        store.delete()
        defer { store.delete() }
        let a = NearbyPairing.generate(macDeviceID: "mac-test")
        let b = NearbyPairing.generate(macDeviceID: "mac-test")
        try store.save(a)
        try store.save(b)
        #expect(store.load() == b)
        store.delete()
        #expect(store.load() == nil)
    }

    @Test func keychainPairingStoreDefaultsToTheProductionItem() {
        let store = KeychainPairingStore()
        #expect(store.service == "com.example.money.devicesync")
        #expect(store.account == "nearby.pairing")
    }

    @Test func tlsIsKeyedWithADerivedKeyAndAllowsPeerToPeer() throws {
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

    // MARK: Helpers

    static func base64url(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    /// TLS_ECDHE_PSK_WITH_CHACHA20_POLY1305_SHA256: forward secret.
    static let ecdhePSKSuite: UInt16 = 0xCCAC
    /// TLS_PSK_WITH_AES_128_GCM_SHA256: no forward secrecy; must never be accepted.
    static let plainPSKSuite: UInt16 = 0x00A8

    /// HKDF-SHA256(pairing key, "finsync-psk-v1", 32 bytes), computed independently of `NearbyTLS`.
    static func derivedKey(_ pairing: NearbyPairing) -> Data {
        HKDF<SHA256>.deriveKey(inputKeyMaterial: SymmetricKey(data: pairing.key), info: Data("finsync-psk-v1".utf8),
                               outputByteCount: 32).withUnsafeBytes { Data($0) }
    }

    /// TLS-PSK parameters built by hand, independently of `NearbyTLS`, offering one cipher suite.
    static func pskParameters(psk: Data, identity: String, suite: UInt16) -> NWParameters {
        let tls = NWProtocolTLS.Options()
        let options = tls.securityProtocolOptions
        sec_protocol_options_add_pre_shared_key(options, psk.withUnsafeBytes { DispatchData(bytes: $0) } as __DispatchData,
                                                Data(identity.utf8).withUnsafeBytes { DispatchData(bytes: $0) } as __DispatchData)
        sec_protocol_options_append_tls_ciphersuite(options, tls_ciphersuite_t(rawValue: suite)!)
        sec_protocol_options_set_min_tls_protocol_version(options, .TLSv12)
        return NWParameters(tls: tls, tcp: NWProtocolTCP.Options())
    }

    /// Runs a client exchange that must fail, and returns its error.
    static func exchangeError(_ body: () async throws -> Void) async -> DeviceSyncError? {
        do {
            try await body()
            Issue.record("the exchange should have failed")
            return nil
        } catch let error as DeviceSyncError {
            return error
        } catch {
            Issue.record("unexpected error \(error)")
            return nil
        }
    }

    /// How a bounded call ended.
    enum Ending: Equatable, Sendable {
        case returned
        /// `nil` for an error that isn't a `DeviceSyncError`.
        case threw(DeviceSyncError?)
        case hung
    }

    /// Runs `body` for up to `limit`. If it hasn't finished by then, its task is cancelled and the result is `.hung`, so
    /// a call that never resumes fails the test instead of blocking the suite.
    static func ending(within limit: Duration, _ body: @escaping @Sendable () async throws -> Void) async -> Ending {
        await withTaskGroup(of: Ending.self) { group in
            group.addTask {
                do {
                    try await body()
                    return .returned
                } catch {
                    return .threw(error as? DeviceSyncError)
                }
            }
            group.addTask {
                try? await Task.sleep(for: limit)
                return .hung
            }
            let first = await group.next() ?? .hung
            group.cancelAll()
            return first
        }
    }

    /// Polls `condition` for up to `limit`; true as soon as it holds.
    static func eventually(within limit: Duration = wait, _ condition: () -> Bool) async -> Bool {
        let deadline = ContinuousClock.now + limit
        while !condition() {
            guard ContinuousClock.now < deadline else { return false }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return true
    }
}

// MARK: - Test fixtures

extension DeviceSyncNearbyTests {
    /// A Mac-side listener on loopback, recording what it delivers, how each session ended and how often it built its
    /// bundle.
    struct Rig {
        let listener: NearbyListener
        let endpoint: NWEndpoint
        let inbox: Inbox
        let outcomes: Outcomes
        let outgoingCalls: Counter

        static func start(_ pairing: NearbyPairing, hello: NearbyHello, outgoing: Data,
                          acceptPeer: @escaping @Sendable (NearbyHello) async -> Bool = { _ in true },
                          merge: @escaping @Sendable () async -> Void = {},
                          sessionTimeout: Duration = DeviceSyncNearbyTests.wait,
                          handshakeTimeout: Duration = NearbyListener.defaultHandshakeTimeout,
                          readyTimeout: Duration = NearbyListener.defaultReadyTimeout) async throws -> Rig {
            let inbox = Inbox()
            let outcomes = Outcomes()
            let calls = Counter()
            let listener = NearbyListener(pairing: pairing, hello: hello, acceptPeer: acceptPeer,
                                          outgoing: { calls.increment(); return outgoing },
                                          onReceive: { await merge(); inbox.add($0, $1) }, sessionTimeout: sessionTimeout,
                                          handshakeTimeout: handshakeTimeout, readyTimeout: readyTimeout,
                                          onSessionEnd: { outcomes.add($0) })
            let port = try await listener.start(advertise: false)
            return Rig(listener: listener, endpoint: .hostPort(host: "127.0.0.1", port: port), inbox: inbox,
                       outcomes: outcomes, outgoingCalls: calls)
        }
    }

    /// A one-shot signal for a single waiter: `wait` returns once `fire()` has been called, or after `limit`.
    final class Event: Sendable {
        private let stream: AsyncStream<Void>
        private let continuation: AsyncStream<Void>.Continuation

        init() {
            (stream, continuation) = AsyncStream.makeStream()
        }

        func fire() { continuation.finish() }

        func wait(within limit: Duration = DeviceSyncNearbyTests.wait) async {
            let stream = self.stream
            _ = await DeviceSyncNearbyTests.ending(within: limit) { for await _ in stream {} }
        }
    }

    /// Holds callers until it's opened, and never longer than the tests' usual wait.
    final class Gate: Sendable {
        private let opened = Mutex(false)
        func open() { opened.withLock { $0 = true } }
        func wait() async { _ = await DeviceSyncNearbyTests.eventually { opened.withLock { $0 } } }
    }

    final class Counter: Sendable {
        private let count = Mutex(0)
        func increment() { count.withLock { $0 += 1 } }
        var value: Int { count.withLock { $0 } }
    }

    final class Inbox: Sendable {
        private let items = Mutex<[(hello: NearbyHello, data: Data)]>([])
        func add(_ hello: NearbyHello, _ data: Data) { items.withLock { $0.append((hello, data)) } }
        var all: [(hello: NearbyHello, data: Data)] { items.withLock { $0 } }
    }

    final class Outcomes: Sendable {
        private let items = Mutex<[NearbyListener.SessionOutcome]>([])
        func add(_ outcome: NearbyListener.SessionOutcome) { items.withLock { $0.append(outcome) } }
        var all: [NearbyListener.SessionOutcome] { items.withLock { $0 } }

        /// Waits, briefly, until `count` sessions have ended, and returns them all.
        func wait(for count: Int, within limit: Duration = DeviceSyncNearbyTests.wait) async -> [NearbyListener.SessionOutcome] {
            _ = await DeviceSyncNearbyTests.eventually(within: limit) { all.count >= count }
            return all
        }
    }

    /// A server on loopback that accepts connections (plain TCP unless given other parameters, such as hand-built TLS)
    /// and never answers: a stand-in for a hung or misconfigured peer.
    final class StallingServer: Sendable {
        private let listener: NWListener
        private let held: Held
        let endpoint: NWEndpoint

        final class Held: Sendable {
            let connections = Mutex<[NWConnection]>([])
        }

        private init(listener: NWListener, held: Held, endpoint: NWEndpoint) {
            self.listener = listener
            self.held = held
            self.endpoint = endpoint
        }

        static func start(parameters: NWParameters = .tcp) async throws -> StallingServer {
            parameters.requiredInterfaceType = .loopback
            let listener = try NWListener(using: parameters)
            let queue = DispatchQueue(label: "nearby-tests.staller")
            let held = Held()
            listener.newConnectionHandler = { connection in
                connection.start(queue: queue)
                held.connections.withLock { $0.append(connection) }
            }
            let ready = Mutex<CheckedContinuation<Void, any Error>?>(nil)
            try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, any Error>) in
                ready.withLock { $0 = c }
                listener.stateUpdateHandler = { state in
                    switch state {
                    case .ready: ready.withLock { $0.take() }?.resume()
                    case .waiting, .failed, .cancelled:
                        ready.withLock { $0.take() }?.resume(throwing: DeviceSyncError.connectionFailed)
                    default: break
                    }
                }
                listener.start(queue: queue)
            }
            guard let port = listener.port else { throw DeviceSyncError.connectionFailed }
            return StallingServer(listener: listener, held: held, endpoint: .hostPort(host: "127.0.0.1", port: port))
        }

        func stop() {
            listener.cancel()
            held.connections.withLock { $0.forEach { $0.cancel() }; $0.removeAll() }
        }
    }
}
