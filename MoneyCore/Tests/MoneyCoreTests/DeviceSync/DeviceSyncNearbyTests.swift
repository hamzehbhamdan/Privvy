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

    /// Synthetic bytes standing in for an encoded bundle.
    static func fakeBundle(_ tag: String, size: Int) -> Data {
        var d = Data("bundle-\(tag)|".utf8)
        d.append(Data((0..<size).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ 7) }))
        return d
    }

    // MARK: Exchange

    @Test func exchangeRoundTripsOverLoopback() async throws {
        let duo = NearbyDuo.make()
        let macBundle = Self.fakeBundle("mac", size: 300_000)
        let rig = try await Rig.start(duo.keys, hello: duo.macHello, outgoing: macBundle)
        defer { rig.listener.stop() }

        let phoneBundle = Self.fakeBundle("phone", size: 2_000_000)
        let (hello, data) = try await NearbyClient.exchange(keys: duo.keys, endpoint: rig.endpoint, hello: duo.phoneHello,
                                                            outgoing: phoneBundle, timeout: Self.wait)
        #expect(hello == duo.macHello)
        #expect(data == macBundle)
        #expect(await rig.outcomes.wait(for: 1) == [.delivered])
        let received = rig.inbox.all
        #expect(received.count == 1)
        #expect(received.first?.hello == duo.phoneHello)
        #expect(received.first?.data == phoneBundle)

        // The listener keeps serving: a second exchange, with an empty bundle, works too.
        let (again, _) = try await NearbyClient.exchange(keys: duo.keys, endpoint: rig.endpoint, hello: duo.phoneHello,
                                                         outgoing: Data(), timeout: Self.wait)
        #expect(again == duo.macHello)
        #expect(await rig.outcomes.wait(for: 2) == [.delivered, .delivered])
        #expect(rig.inbox.all.last?.data == Data())
        #expect(rig.outgoingCalls.value == 2)
    }

    /// Off on the main, with the other member's listener there: the main's close goes over a session on the group's
    /// keys, as an epoch record in place of a bundle. The listener hands it over as received (it's checked against the
    /// group there), merges nothing, and the close it carries is `.closed` for the member.
    @Test func closingRecordReachesTheListener() async throws {
        let signer = try MainSigner.make()
        let phone = NearbyFixtureParts.parts.phone
        let macIdentity = try DeviceIdentity.make()
        let mac = SyncMember(deviceID: macIdentity.deviceID, engineID: "mac-engine", name: "Mac", role: .mac,
                             publicKey: macIdentity.publicKey, joinedAt: Date(timeIntervalSince1970: 1_800_000_000))
        let (alone, _) = try SyncGroup.create(me: phone, signer: signer, now: Date(timeIntervalSince1970: 1_800_000_000))
        let (both, _) = try alone.adding(mac, signer: signer, now: Date(timeIntervalSince1970: 1_800_000_060))
        let record = try both.closing(signer: signer, now: Date(timeIntervalSince1970: 1_800_000_120))
        let keys = NearbySessionKeys(group: both)
        let rig = try await Rig.start(keys, hello: NearbyDuo.hello(mac), outgoing: Self.fakeBundle("mac", size: 300_000))
        defer { rig.listener.stop() }

        try await NearbyClient.deliver(record: record.encoded(), keys: keys, endpoint: rig.endpoint,
                                       hello: NearbyDuo.hello(phone), timeout: Self.wait)
        #expect(await rig.outcomes.wait(for: 1) == [.delivered])
        #expect(rig.inbox.all.isEmpty, "an epoch record is never merged as a bundle")
        let got = try #require(rig.epochs.all.first)
        #expect(rig.epochs.all.count == 1)
        #expect(got.hello == NearbyDuo.hello(phone))
        #expect(got.data == record.encoded())
        #expect(SyncGroup.accept(try EpochRecord(decoding: got.data), current: both, identity: macIdentity) == .closed)

        // A bundle still goes as before on the same listener.
        let (hello, _) = try await NearbyClient.exchange(keys: keys, endpoint: rig.endpoint, hello: NearbyDuo.hello(phone),
                                                         outgoing: Data("phone".utf8), timeout: Self.wait)
        #expect(hello == NearbyDuo.hello(mac))
        #expect(await rig.outcomes.wait(for: 2) == [.delivered, .delivered])
        #expect(rig.inbox.all.count == 1)
        #expect(rig.epochs.all.count == 1)
    }

    /// A close on keys the listener doesn't hold (another epoch) reaches no one: the handshake is refused, nothing is
    /// handed over, and the main hears that the Mac was there and didn't answer.
    @Test func closingRecordOnOtherKeysReachesNoOne() async throws {
        let duo = NearbyDuo.make()
        let rig = try await Rig.start(duo.at(epoch: 4, syncKey: NearbyDuo.randomKey()).keys, hello: duo.macHello,
                                      outgoing: Data("mac".utf8))
        defer { rig.listener.stop() }
        let error = await Self.exchangeError {
            try await NearbyClient.deliver(record: Data("record".utf8), keys: duo.keys, endpoint: rig.endpoint,
                                           hello: duo.phoneHello, timeout: Self.wait)
        }
        #expect(error == .noAnswer)
        #expect(await rig.outcomes.wait(for: 1) == [.failed])
        #expect(rig.epochs.all.isEmpty)
        #expect(rig.inbox.all.isEmpty)
        #expect(rig.outgoingCalls.value == 0)

        // A record over the epoch record's cap is refused before any connection is made.
        let nowhere = NWEndpoint.hostPort(host: "127.0.0.1", port: 9)
        await #expect(throws: DeviceSyncError.malformed) {
            try await NearbyClient.deliver(record: Data(count: EpochRecord.maxBytes + 1), keys: duo.keys,
                                           endpoint: nowhere, hello: duo.phoneHello, timeout: Self.wait)
        }
    }

    /// A member that sends an "epoch record" over the record's cap (256 KiB) in place of a bundle: the listener never
    /// hands it over, and the session fails.
    @Test func oversizedEpochRecordIsNeverHandedOver() async throws {
        let duo = NearbyDuo.make()
        let rig = try await Rig.start(duo.keys, hello: duo.macHello, outgoing: Data("mac".utf8))
        defer { rig.listener.stop() }
        let channel = NearbyChannel(NWConnection(to: rig.endpoint, using: NearbyTLS.parameters(duo.keys)))
        defer { channel.close() }
        try await channel.open()
        let wire = try await NearbyWire.connect(channel, me: duo.phoneHello.deviceID, keys: duo.keys)
        try await wire.send(NearbyInner.Kind.hello, duo.phoneHello.encoded())
        _ = try await wire.receive(NearbyInner.Kind.hello, limit: NearbySessionHello.maxBytes)
        try await wire.send(NearbyInner.Kind.epochRecord, Data(count: EpochRecord.maxBytes + 1))
        #expect(await rig.outcomes.wait(for: 1) == [.failed])
        #expect(rig.epochs.all.isEmpty)
        #expect(rig.inbox.all.isEmpty)
    }

    @Test func oversizedOutgoingIsMalformed() async throws {
        let duo = NearbyDuo.make()
        // Refused before any connection is made: the endpoint doesn't even exist.
        let nowhere = NWEndpoint.hostPort(host: "127.0.0.1", port: 9)
        await #expect(throws: DeviceSyncError.malformed) {
            _ = try await NearbyClient.exchange(keys: duo.keys, endpoint: nowhere, hello: duo.phoneHello,
                                                outgoing: Data(count: NearbyFrame.maxPayloadBytes + 1), timeout: Self.wait)
        }
    }

    /// Forward secrecy: the live connection's negotiated suite is ECDHE-PSK (0xCCAC), so each session's keys come from a
    /// fresh ephemeral key exchange authenticated by the PSK. A recorded session stays unreadable if the key leaks later.
    @Test func nearbyNegotiatesForwardSecretSuite() async throws {
        let duo = NearbyDuo.make()
        let rig = try await Rig.start(duo.keys, hello: duo.macHello, outgoing: Data("mac".utf8))
        defer { rig.listener.stop() }

        let channel = NearbyChannel(NWConnection(to: rig.endpoint, using: NearbyTLS.parameters(duo.keys)))
        defer { channel.close() }
        try await channel.open()
        let tls = try #require(channel.connection.metadata(definition: NWProtocolTLS.definition) as? NWProtocolTLS.Metadata)
        let meta = tls.securityProtocolMetadata
        #expect(sec_protocol_metadata_get_negotiated_tls_ciphersuite(meta).rawValue == Self.ecdhePSKSuite)
        #expect(sec_protocol_metadata_get_negotiated_tls_ciphersuite(meta).rawValue
                    == UInt16(TLS_ECDHE_PSK_WITH_CHACHA20_POLY1305_SHA256))
        #expect(sec_protocol_metadata_get_negotiated_tls_protocol_version(meta) == .TLSv12)
    }

    /// Pins the wire contract: the TLS key is HKDF-SHA256(sync key, "finsync/v2/nearby-psk" ‖ epoch u32) and the
    /// identity is the unpadded base64url of HKDF(.., "finsync/v2/nearby-id" ‖ epoch, 16 bytes). A hand-built client keyed
    /// that way connects; one keyed with the raw sync key, or with the derived key under another identity, doesn't.
    @Test func handshakeUsesTheDerivedKeyNotTheRawKey() async throws {
        let duo = NearbyDuo.make()
        let rig = try await Rig.start(duo.keys, hello: duo.macHello, outgoing: Data("mac".utf8))
        defer { rig.listener.stop() }

        let good = NearbyChannel(NWConnection(to: rig.endpoint, using: Self.pskParameters(
            psk: Self.derivedKey(duo), identity: Self.derivedIdentity(duo), suite: Self.ecdhePSKSuite)))
        defer { good.close() }
        try await good.open()

        let raw = NearbyChannel(NWConnection(to: rig.endpoint, using: Self.pskParameters(
            psk: duo.group.syncKey.withUnsafeBytes { Data($0) }, identity: Self.derivedIdentity(duo), suite: Self.ecdhePSKSuite)))
        defer { raw.close() }
        await #expect(throws: DeviceSyncError.connectionFailed) { try await raw.open() }

        let wrongIdentity = NearbyChannel(NWConnection(to: rig.endpoint, using: Self.pskParameters(
            psk: Self.derivedKey(duo), identity: Data("not-the-identity".utf8), suite: Self.ecdhePSKSuite)))
        defer { wrongIdentity.close() }
        await #expect(throws: DeviceSyncError.connectionFailed) { try await wrongIdentity.open() }
    }

    /// No downgrade to plain PSK (no forward secrecy), in either direction, even with the right key.
    @Test func nearbyRefusesPlainPreSharedKeySuite() async throws {
        let duo = NearbyDuo.make()
        let rig = try await Rig.start(duo.keys, hello: duo.macHello, outgoing: Data("mac".utf8))
        defer { rig.listener.stop() }

        // A phone offering only TLS_PSK_WITH_AES_128_GCM_SHA256. Network.framework keeps the plain PSK suites enabled
        // whenever a PSK is set, so its TLS handshake may complete; the Mac then checks the negotiated suite and closes
        // the connection without sending its hello or bundle, and delivers nothing.
        let plainClient = NearbyChannel(NWConnection(to: rig.endpoint, using: Self.pskParameters(
            psk: Self.derivedKey(duo), identity: Self.derivedIdentity(duo), suite: Self.plainPSKSuite)))
        defer { plainClient.close() }
        if (try? await plainClient.open()) != nil {
            try? await plainClient.sendFrame(duo.phoneHello.encoded())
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
            psk: Self.derivedKey(duo), identity: Self.derivedIdentity(duo), suite: Self.plainPSKSuite))
        defer { plainServer.stop() }
        let refused = await Self.exchangeError {
            _ = try await NearbyClient.exchange(keys: duo.keys, endpoint: plainServer.endpoint, hello: duo.phoneHello,
                                                outgoing: Data("phone".utf8), timeout: .seconds(1))
        }
        // Something answered (a handshake finished), so this is "didn't answer, pair again", not "not found".
        #expect(refused == .noAnswer)

        let ecdheServer = try await StallingServer.start(parameters: Self.pskParameters(
            psk: Self.derivedKey(duo), identity: Self.derivedIdentity(duo), suite: Self.ecdhePSKSuite))
        defer { ecdheServer.stop() }
        let silent = await Self.exchangeError {
            _ = try await NearbyClient.exchange(keys: duo.keys, endpoint: ecdheServer.endpoint, hello: duo.phoneHello,
                                                outgoing: Data("phone".utf8), timeout: .seconds(1))
        }
        #expect(silent == .noAnswer)
    }

    // MARK: Refusals

    /// A peer on another group's keys, or on this group one epoch behind (a removed device's keys are exactly that), can't
    /// connect and delivers nothing; neither can a peer keyed right but under another identity, or one with no TLS.
    @Test func nearbyRejectsWrongPairingKey() async throws {
        let duo = NearbyDuo.make()
        let rig = try await Rig.start(duo.keys, hello: duo.macHello, outgoing: Data("mac bundle".utf8))
        defer { rig.listener.stop() }

        let otherGroup = duo.otherGroup()
        let behindWithItsKey = duo.at(epoch: duo.group.epoch - 1, syncKey: NearbyDuo.randomKey())
        let behindWithSameKey = duo.at(epoch: duo.group.epoch - 1)
        let ahead = duo.at(epoch: duo.group.epoch + 1)
        #expect(otherGroup.keys.psk != duo.keys.psk)
        #expect(behindWithSameKey.keys.psk != duo.keys.psk, "the epoch alone must change the key")

        for impostor in [otherGroup, behindWithItsKey, behindWithSameKey, ahead] {
            let error = await Self.exchangeError {
                _ = try await NearbyClient.exchange(keys: impostor.keys, endpoint: rig.endpoint, hello: duo.phoneHello,
                                                    outgoing: Data("phone bundle".utf8), timeout: Self.wait)
            }
            // The Mac answered and refused the handshake: "didn't answer, pair again", not "not found" (F1).
            #expect(error == .noAnswer)
        }

        // The right key under another identity gets nowhere either.
        let wrongIdentity = NearbyChannel(NWConnection(to: rig.endpoint, using: NearbyTLS.parameters(
            psk: duo.keys.psk, identity: Data("another-identity".utf8))))
        defer { wrongIdentity.close() }
        await #expect(throws: DeviceSyncError.self) { try await wrongIdentity.open(timeout: Self.wait) }

        // A peer with no TLS at all, sending well-formed frames in the clear, gets nowhere either.
        // The TLS listener may drop the plain connection before `open()` or a send finishes (more so under a loaded
        // machine): that is the refusal this test is after, so a `.connectionFailed` from either counts as one. Anything
        // other than a refusal is still a failure.
        let plain = NearbyChannel(NWConnection(to: rig.endpoint, using: .tcp))
        defer { plain.close() }
        do {
            try await plain.open()
            try await plain.sendFrame(duo.phoneHello.encoded())
            try await plain.sendFrame(Data("phone bundle".utf8))
        } catch DeviceSyncError.connectionFailed {
            // Refused before the frames went out.
        }

        // Generous: the wait ends as soon as the six sessions have ended, so only a loaded run uses it.
        let ends = await rig.outcomes.wait(for: 6, within: .seconds(15))
        #expect(ends.count == 6)
        #expect(ends.allSatisfy { $0 == .failed })
        #expect(rig.inbox.all.isEmpty)
        #expect(rig.outgoingCalls.value == 0)
    }

    /// A hello from a device that isn't in the group, or from the listener's own device ID, is turned away before the
    /// Mac builds or sends anything. The stranger is refused at its hello; the listener's own ID goes no further than the
    /// inner layer, where an offer or reply naming the device that reads it is forged, so that session fails.
    @Test func listenerRefusesAMacHello() async throws {
        let duo = NearbyDuo.make()
        let rig = try await Rig.start(duo.keys, hello: duo.macHello, outgoing: Data("mac bundle".utf8))
        defer { rig.listener.stop() }

        let strangerMac = NearbySessionHello(deviceID: .random(), engineID: "mac-engine", role: .mac)
        let endings: [NearbyListener.SessionOutcome] = [.refused, .failed]
        for (count, impostor) in [strangerMac, duo.macHello].enumerated() {
            let error = await Self.exchangeError {
                _ = try await NearbyClient.exchange(keys: duo.keys, endpoint: rig.endpoint, hello: impostor,
                                                    outgoing: Data("other bundle".utf8), timeout: Self.wait)
            }
            // The Mac answered and turned it away: "didn't answer, pair again", never "not found" (F1).
            #expect(error == .noAnswer)
            #expect(await rig.outcomes.wait(for: count + 1) == Array(endings.prefix(count + 1)))
        }
        #expect(rig.inbox.all.isEmpty)
        #expect(rig.outgoingCalls.value == 0)
    }

    /// A hello with a member's device ID but another engine ID is dropped, and so is one with the wrong role, before the
    /// Mac builds anything; the same hello with the roster's engine ID and role gets through.
    @Test func helloMustMatchMember() async throws {
        let duo = NearbyDuo.make()
        let rig = try await Rig.start(duo.keys, hello: duo.macHello, outgoing: Data("mac bundle".utf8))
        defer { rig.listener.stop() }

        let wrongEngine = NearbySessionHello(deviceID: duo.phone.deviceID, engineID: "someone-elses-engine", role: .phone)
        let wrongRole = NearbySessionHello(deviceID: duo.phone.deviceID, engineID: duo.phone.engineID, role: .mac)
        for (count, hello) in [wrongEngine, wrongRole].enumerated() {
            let error = await Self.exchangeError {
                _ = try await NearbyClient.exchange(keys: duo.keys, endpoint: rig.endpoint, hello: hello,
                                                    outgoing: Data("forged".utf8), timeout: Self.wait)
            }
            #expect(error == .noAnswer)
            #expect(await rig.outcomes.wait(for: count + 1) == Array(repeating: .refused, count: count + 1))
        }
        #expect(rig.inbox.all.isEmpty)
        #expect(rig.outgoingCalls.value == 0)

        // The same member, saying what the roster says, is let in.
        let (hello, _) = try await NearbyClient.exchange(keys: duo.keys, endpoint: rig.endpoint, hello: duo.phoneHello,
                                                         outgoing: Data("phone bundle".utf8), timeout: Self.wait)
        #expect(hello == duo.macHello)
        #expect(await rig.outcomes.wait(for: 3) == [.refused, .refused, .delivered])
        #expect(rig.inbox.all.map(\.data) == [Data("phone bundle".utf8)])

        // The phone checks the Mac the same way: a Mac hello that isn't the roster's goes nowhere (nothing is sent).
        for impostorHello in [NearbySessionHello(deviceID: duo.mac.deviceID, engineID: "other-engine", role: .mac),
                              NearbySessionHello(deviceID: duo.mac.deviceID, engineID: duo.mac.engineID, role: .phone)] {
            let server = try await HelloServer.start(keys: duo.keys, hello: impostorHello.encoded(), as: impostorHello.deviceID)
            defer { server.stop() }
            let error = await Self.exchangeError {
                _ = try await NearbyClient.exchange(keys: duo.keys, endpoint: server.endpoint, hello: duo.phoneHello,
                                                    outgoing: Data("phone bundle".utf8), timeout: Self.wait)
            }
            #expect(error == .noAnswer)
        }
    }

    /// Only the accepted member: a second member holding the same keys is turned away by `acceptPeer` before the Mac
    /// builds or sends anything, and nothing it sends is delivered.
    @Test func secondPhoneWithTheSameKeyIsRefused() async throws {
        let duo = NearbyDuo.make(withThird: true)
        let allowed = duo.phone.deviceID
        let rig = try await Rig.start(duo.keys, hello: duo.macHello, outgoing: Data("mac bundle".utf8),
                                      acceptPeer: { $0.deviceID == allowed })
        defer { rig.listener.stop() }

        let error = await Self.exchangeError {
            _ = try await NearbyClient.exchange(keys: duo.keys, endpoint: rig.endpoint, hello: duo.thirdHello,
                                                outgoing: Data("phone-2 bundle".utf8), timeout: Self.wait)
        }
        #expect(error == .noAnswer)
        #expect(await rig.outcomes.wait(for: 1) == [.refused])
        #expect(rig.inbox.all.isEmpty)
        #expect(rig.outgoingCalls.value == 0)

        let (hello, data) = try await NearbyClient.exchange(keys: duo.keys, endpoint: rig.endpoint, hello: duo.phoneHello,
                                                            outgoing: Data("phone-1 bundle".utf8), timeout: Self.wait)
        #expect(hello == duo.macHello)
        #expect(data == Data("mac bundle".utf8))
        #expect(await rig.outcomes.wait(for: 2) == [.refused, .delivered])
        #expect(rig.inbox.all.map(\.hello.deviceID) == [duo.phone.deviceID])
        #expect(rig.outgoingCalls.value == 1)
    }

    /// Only the roster's Mac: the phone checks the Mac's hello against the group (device ID, engine ID, role) before it
    /// sends its bundle, so a listener holding the keys but claiming another identity gets nothing.
    @Test func impostorMacIsRefusedByThePhone() async throws {
        let duo = NearbyDuo.make()
        for impostorHello in [NearbySessionHello(deviceID: .random(), engineID: "mac-engine", role: .mac),
                              NearbySessionHello(deviceID: duo.mac.deviceID, engineID: duo.mac.engineID, role: .phone)] {
            let rig = try await Rig.start(duo.keys, hello: impostorHello, outgoing: Data("impostor bundle".utf8))
            defer { rig.listener.stop() }
            let error = await Self.exchangeError {
                _ = try await NearbyClient.exchange(keys: duo.keys, endpoint: rig.endpoint, hello: duo.phoneHello,
                                                    outgoing: Data("phone bundle".utf8), timeout: Self.wait)
            }
            #expect(error == .noAnswer)
            #expect(await rig.outcomes.wait(for: 1) == [.failed])
            #expect(rig.inbox.all.isEmpty)
        }
    }

    @Test func helloWithAnotherProtocolVersionIsRefused() async throws {
        let duo = NearbyDuo.make()

        // A peer speaking another version (inside the inner layer): the Mac refuses it before building or sending anything.
        let rig = try await Rig.start(duo.keys, hello: duo.macHello, outgoing: Data("mac bundle".utf8))
        defer { rig.listener.stop() }
        let peer = try await InnerPeer.connect(duo.keys, as: duo.phone.deviceID, to: rig.endpoint)
        defer { peer.close() }
        var newerPhone = duo.phoneHello.encoded()
        newerPhone[0] = 3
        try await peer.send(NearbyInner.Kind.hello, newerPhone)
        #expect(await rig.outcomes.wait(for: 1) == [.refused])
        #expect(rig.inbox.all.isEmpty)
        #expect(rig.outgoingCalls.value == 0)

        // A Mac speaking another version: the phone says so, and doesn't send its bundle.
        var newerMac = duo.macHello.encoded()
        newerMac[0] = 3
        let server = try await HelloServer.start(keys: duo.keys, hello: newerMac, as: duo.mac.deviceID)
        defer { server.stop() }
        let versionError = await Self.exchangeError {
            _ = try await NearbyClient.exchange(keys: duo.keys, endpoint: server.endpoint, hello: duo.phoneHello,
                                                outgoing: Data("phone bundle".utf8), timeout: Self.wait)
        }
        #expect(versionError == .unsupportedVersion(3))
    }

    /// Connections that never finish the TLS handshake can't keep the paired phone out: when every slot is taken by one,
    /// the oldest unauthenticated connection makes room. The handshake deadline here is 30 s, far longer than the client's
    /// 15 s timeout, so success can only come from that eviction (a tight margin made it fail on a loaded machine).
    @Test func idleSocketsCannotLockOutThePairedPhone() async throws {
        let duo = NearbyDuo.make()
        let rig = try await Rig.start(duo.keys, hello: duo.macHello, outgoing: Data("mac bundle".utf8),
                                      sessionTimeout: .seconds(60), handshakeTimeout: .seconds(30))
        defer { rig.listener.stop() }

        let idleCount = max(4, NearbyListener.maxSessions)
        let idlers = (0..<idleCount).map { _ in NWConnection(to: rig.endpoint, using: .tcp) }
        let queue = DispatchQueue(label: "nearby-tests.idle")
        defer { idlers.forEach { $0.cancel() } }
        idlers.forEach { $0.start(queue: queue) }
        #expect(await Self.eventually { rig.listener.sessionCount == idleCount })

        let (hello, _) = try await NearbyClient.exchange(keys: duo.keys, endpoint: rig.endpoint, hello: duo.phoneHello,
                                                         outgoing: Data("phone bundle".utf8), timeout: .seconds(15))
        #expect(hello == duo.macHello)
        #expect(await Self.eventually { rig.inbox.all.count == 1 })
        #expect(rig.inbox.all.first?.data == Data("phone bundle".utf8))
    }

    /// Holding the pairing key isn't enough to keep the paired phone out. A session can be evicted until `acceptPeer` has
    /// accepted its hello, so connections that finish the keyed handshake and then say nothing make room like idle
    /// sockets do. The client's 3 s timeout is shorter than the 5 s handshake deadline, so success can only come from
    /// that eviction.
    @Test func keyedSilentSessionsCannotLockOutThePairedPhone() async throws {
        let duo = NearbyDuo.make()
        let rig = try await Rig.start(duo.keys, hello: duo.macHello, outgoing: Data("mac bundle".utf8),
                                      sessionTimeout: .seconds(60), handshakeTimeout: .seconds(30))
        defer { rig.listener.stop() }

        let silent = (0..<NearbyListener.maxSessions).map { _ in
            NearbyChannel(NWConnection(to: rig.endpoint, using: NearbyTLS.parameters(duo.keys)))
        }
        defer { silent.forEach { $0.close() } }
        for channel in silent { try await channel.open() }
        #expect(await Self.eventually { rig.listener.sessionCount == silent.count })
        // Give the Mac a moment to finish its side of the last handshakes.
        try await Task.sleep(for: .milliseconds(200))

        let (hello, _) = try await NearbyClient.exchange(keys: duo.keys, endpoint: rig.endpoint, hello: duo.phoneHello,
                                                         outgoing: Data("phone bundle".utf8), timeout: .seconds(15))
        #expect(hello == duo.macHello)
        #expect(await Self.eventually { rig.inbox.all.count == 1 })
        #expect(rig.inbox.all.first?.data == Data("phone bundle".utf8))
    }

    /// The handshake has its own short deadline, separate from the session's, and it covers the phone's hello: neither
    /// a socket that never starts TLS nor a key holder that never says hello outlasts it.
    @Test func idleConnectionIsDroppedAtTheHandshakeDeadline() async throws {
        let duo = NearbyDuo.make()
        let rig = try await Rig.start(duo.keys, hello: duo.macHello, outgoing: Data("mac bundle".utf8),
                                      sessionTimeout: .seconds(60), handshakeTimeout: .milliseconds(300))
        defer { rig.listener.stop() }

        let idle = NWConnection(to: rig.endpoint, using: .tcp)
        defer { idle.cancel() }
        idle.start(queue: DispatchQueue(label: "nearby-tests.idle-one"))
        let started = ContinuousClock.now
        #expect(await rig.outcomes.wait(for: 1, within: .seconds(3)) == [.failed])
        #expect(ContinuousClock.now - started < .seconds(3))

        let silent = NearbyChannel(NWConnection(to: rig.endpoint, using: NearbyTLS.parameters(duo.keys)))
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
        let duo = NearbyDuo.make()
        let gate = Gate()
        let rig = try await Rig.start(duo.keys, hello: duo.macHello, outgoing: Data("mac bundle".utf8),
                                      merge: { await gate.wait() })
        defer {
            gate.open()
            rig.listener.stop()
        }

        let exchanges = NearbyListener.maxSessions + 2
        for index in 0..<exchanges {
            let (hello, _) = try await NearbyClient.exchange(keys: duo.keys, endpoint: rig.endpoint, hello: duo.phoneHello,
                                                             outgoing: Data("phone \(index)".utf8), timeout: .seconds(3))
            #expect(hello == duo.macHello)
        }
        #expect(await Self.eventually { rig.listener.sessionCount == 0 })
        #expect(rig.inbox.all.isEmpty)

        gate.open()
        #expect(await rig.outcomes.wait(for: exchanges) == Array(repeating: .delivered, count: exchanges))
        #expect(Set(rig.inbox.all.map(\.data)) == Set((0..<exchanges).map { Data("phone \($0)".utf8) }))
    }

    @Test func droppedConnectionDeliversNothing() async throws {
        let duo = NearbyDuo.make()
        // A long session timeout, so a quick drop proves the listener noticed the problem itself.
        let rig = try await Rig.start(duo.keys, hello: duo.macHello, outgoing: Data("mac bundle".utf8),
                                      sessionTimeout: .seconds(60))
        defer { rig.listener.stop() }

        // Half a sealed bundle frame, then the phone goes away.
        let half = try await InnerPeer.connect(duo.keys, as: duo.phone.deviceID, to: rig.endpoint)
        try await half.send(NearbyInner.Kind.hello, duo.phoneHello.encoded())
        let bundle = try half.sealedFrame(NearbyInner.Kind.bundle, Self.fakeBundle("phone", size: 100_000))
        try await half.sendRaw(bundle.prefix(bundle.count / 2))
        half.close()

        // A length prefix past the 64 MiB cap is refused on the prefix, without waiting for the bytes.
        let huge = try await InnerPeer.connect(duo.keys, as: duo.phone.deviceID, to: rig.endpoint)
        defer { huge.close() }
        try await huge.send(NearbyInner.Kind.hello, duo.phoneHello.encoded())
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
        let duo = NearbyDuo.make()

        // Nobody listening on the port: fails, without waiting out the timeout. (Once the stopped listener is gone: a
        // connection racing its stop would reach it and be reset, which is an answer.)
        let gone = try await Rig.start(duo.keys, hello: duo.macHello, outgoing: Data())
        gone.listener.stop()
        #expect(await Self.eventually { gone.listener.liveListenerCount == 0 })
        let started = ContinuousClock.now
        let refused = await Self.exchangeError {
            _ = try await NearbyClient.exchange(keys: duo.keys, endpoint: gone.endpoint, hello: duo.phoneHello,
                                                outgoing: Data("x".utf8), timeout: Self.wait)
        }
        #expect(refused == .connectionFailed)
        #expect(ContinuousClock.now - started < Self.wait)

        // A peer that accepts and then says nothing: the client gives up at its timeout.
        let staller = try await StallingServer.start()
        defer { staller.stop() }
        let stallStart = ContinuousClock.now
        let stalled = await Self.exchangeError {
            _ = try await NearbyClient.exchange(keys: duo.keys, endpoint: staller.endpoint, hello: duo.phoneHello,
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
        let duo = NearbyDuo.make()

        // No listener at all on the port (once the stopped one is gone).
        let gone = try await Rig.start(duo.keys, hello: duo.macHello, outgoing: Data())
        gone.listener.stop()
        #expect(await Self.eventually { gone.listener.liveListenerCount == 0 })
        let absent = await Self.exchangeError {
            _ = try await NearbyClient.exchange(keys: duo.keys, endpoint: gone.endpoint, hello: duo.phoneHello,
                                                outgoing: Data("x".utf8), timeout: Self.wait)
        }
        #expect(absent == .connectionFailed)
        // What each ending looks like to the channel: nothing listening isn't an answer; a refused key is.
        let refusedChannel = NearbyChannel(NWConnection(to: gone.endpoint, using: NearbyTLS.parameters(duo.keys)))
        defer { refusedChannel.close() }
        await #expect(throws: DeviceSyncError.self) { try await refusedChannel.open(timeout: Self.wait) }
        #expect(!refusedChannel.peerAnswered, "nothing listening ended with \(String(describing: refusedChannel.openError))")

        // A listener with another key: it answers, and refuses.
        let other = try await Rig.start(duo.otherGroup().keys, hello: duo.macHello, outgoing: Data())
        defer { other.listener.stop() }
        let stale = await Self.exchangeError {
            _ = try await NearbyClient.exchange(keys: duo.keys, endpoint: other.endpoint, hello: duo.phoneHello,
                                                outgoing: Data("x".utf8), timeout: Self.wait)
        }
        #expect(stale == .noAnswer)
        let staleChannel = NearbyChannel(NWConnection(to: other.endpoint, using: NearbyTLS.parameters(duo.keys)))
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
        let duo = NearbyDuo.make()
        let failures = Counter()
        let listener = NearbyListener(keys: duo.keys, hello: duo.macHello, acceptPeer: { _ in true }, outgoing: { Data() },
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
        let (hello, _) = try await NearbyClient.exchange(keys: duo.keys, endpoint: .hostPort(host: "127.0.0.1", port: port),
                                                         hello: duo.phoneHello, outgoing: Data("phone".utf8), timeout: Self.wait)
        #expect(hello == duo.macHello)
    }

    /// A `start()` that fails tears down only the listener it created. Once a newer `start()` has replaced that
    /// listener, the failing call's teardown (`abandon`) must leave the newer one running.
    @Test func failedStartLeavesANewerListenerRunning() async throws {
        let duo = NearbyDuo.make()
        let rig = try await Rig.start(duo.keys, hello: duo.macHello, outgoing: Data("mac".utf8))
        defer { rig.listener.stop() }
        let port = try #require(rig.listener.currentPort)

        let replaced = ListenerHandle(try NWListener(using: NearbyTLS.parameters(duo.keys)),
                                      queue: DispatchQueue(label: "nearby-tests.replaced"))
        rig.listener.abandon(replaced)
        #expect(rig.listener.currentPort == port)
        let (hello, _) = try await NearbyClient.exchange(keys: duo.keys, endpoint: rig.endpoint, hello: duo.phoneHello,
                                                         outgoing: Data("phone".utf8), timeout: Self.wait)
        #expect(hello == duo.macHello)

        // Overlapping starts, a few times: each returns or throws, and afterwards a listener is current and serving.
        let listener = rig.listener
        for round in 1...5 {
            async let first = Self.ending(within: Self.wait) { _ = try await listener.start(advertise: false) }
            async let second = Self.ending(within: Self.wait) { _ = try await listener.start(advertise: false) }
            let endings = await [first, second]
            #expect(!endings.contains(.hung), "round \(round): a start never returned")
            #expect(endings.contains(.returned), "round \(round): both starts failed")
            let current = try #require(rig.listener.currentPort, "round \(round): no listener left running")
            _ = try await NearbyClient.exchange(keys: duo.keys, endpoint: .hostPort(host: "127.0.0.1", port: current),
                                                hello: duo.phoneHello, outgoing: Data("phone".utf8), timeout: Self.wait)
        }
    }

    /// `start()` swaps listeners atomically: however many run at once, exactly one listener is left running afterwards
    /// (so only one advertises the Bonjour name), it serves, and `stop()` leaves none.
    @Test func concurrentStartsLeaveOneLiveListener() async throws {
        let duo = NearbyDuo.make()
        let rig = try await Rig.start(duo.keys, hello: duo.macHello, outgoing: Data("mac".utf8))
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
            let (hello, _) = try await NearbyClient.exchange(keys: duo.keys,
                                                             endpoint: .hostPort(host: "127.0.0.1", port: port),
                                                             hello: duo.phoneHello, outgoing: Data("phone".utf8),
                                                             timeout: Self.wait)
            #expect(hello == duo.macHello)
        }

        rig.listener.stop()
        #expect(await Self.eventually { rig.listener.liveListenerCount == 0 })
    }

    /// A `start()` whose listener is replaced before it has even started throws; it never waits forever. On macOS 27.2,
    /// Network.framework sometimes reports no state at all for a listener cancelled before `start(queue:)` (0.3–1.6%
    /// of the time), so this replays that exact order many times, each `start()` bounded by 2 s, then checks the survivor serves.
    @Test func supersededStartThrowsInsteadOfHanging() async throws {
        let duo = NearbyDuo.make()
        let rig = try await Rig.start(duo.keys, hello: duo.macHello, outgoing: Data("mac".utf8))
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
        let (hello, _) = try await NearbyClient.exchange(keys: duo.keys, endpoint: .hostPort(host: "127.0.0.1", port: port),
                                                         hello: duo.phoneHello, outgoing: Data("phone".utf8), timeout: Self.wait)
        #expect(hello == duo.macHello)
        #expect(await Self.eventually { listener.liveListenerCount == 1 })
    }

    /// `start()` is bounded: if its listener never reports a state (simulated here), it gives up after `readyTimeout`
    /// and throws, leaving nothing current.
    @Test func startGivesUpOnASilentListener() async throws {
        let duo = NearbyDuo.make()
        let rig = try await Rig.start(duo.keys, hello: duo.macHello, outgoing: Data("mac".utf8),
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
        let duo = NearbyDuo.make()
        var endings: [Ending] = []
        for _ in 0..<Self.raceRounds {
            let channel = NearbyChannel(NWConnection(to: .hostPort(host: "127.0.0.1", port: 9),
                                                     using: NearbyTLS.parameters(duo.keys)))
            channel.close()
            endings.append(await Self.ending(within: .seconds(2)) { try await channel.open() })
        }
        let unexpected = endings.filter { $0 != .threw(.connectionFailed) }
        #expect(unexpected.isEmpty, "\(unexpected.count) of \(endings.count) opens: \(Array(unexpected.prefix(3)))")
    }

    /// `open()` is bounded: a peer that accepts TCP and never answers the TLS handshake makes it throw `.timedOut` at its
    /// timeout.
    @Test func openGivesUpAtItsTimeout() async throws {
        let duo = NearbyDuo.make()
        let staller = try await StallingServer.start()
        defer { staller.stop() }
        let channel = NearbyChannel(NWConnection(to: staller.endpoint, using: NearbyTLS.parameters(duo.keys)))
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

    /// The keyring holds one group: saving a newly joined group replaces the old one. After the main removes the Mac, a
    /// session on the Mac's old keys can't connect, and the group (two members) takes no third device.
    @Test func pairingKeepsOnlyOneDevice() async throws {
        let signer = try MainSigner.make()
        let phone = NearbyFixtureParts.parts.phone, mac = NearbyFixtureParts.parts.mac
        let (alone, _) = try SyncGroup.create(me: phone, signer: signer, now: Date(timeIntervalSince1970: 1_800_000_000))
        #expect(alone.mayAddDevice)
        let (both, _) = try alone.adding(mac, signer: signer, now: Date(timeIntervalSince1970: 1_800_000_060))
        #expect(!both.mayAddDevice, "a group of two takes no third device")
        #expect(both.members.count == 2)

        // The keyring keeps one group: a newly joined group replaces the one before it.
        let identity = try DeviceIdentity.make()
        let store = MemorySyncKeyringStore()
        #expect(try store.load() == nil)
        try store.save(SyncKeyring(identity: identity, group: alone))
        #expect(try store.load()?.group == alone)
        try store.save(SyncKeyring(identity: identity, group: both))
        #expect(try store.load()?.group == both)
        #expect(try store.load()?.group != alone)

        // Both devices hold the group at this epoch, so the Mac's keys let it sync with the main.
        let macKeys = NearbySessionKeys(group: both)
        let main = try await Rig.start(NearbySessionKeys(group: both), hello: NearbyDuo.hello(phone),
                                       outgoing: Data("phone".utf8))
        let macSide = NearbyDuo.hello(mac)
        let (hello, _) = try await NearbyClient.exchange(keys: macKeys, endpoint: main.endpoint, hello: macSide,
                                                         outgoing: Data("mac A".utf8), timeout: Self.wait)
        #expect(hello == NearbyDuo.hello(phone))
        main.listener.stop()

        // The main removes the Mac: the new epoch has a new key the Mac never gets, and its old keys can't connect.
        let (removed, _) = try both.removing(mac.deviceID, signer: signer, now: Date(timeIntervalSince1970: 1_800_000_120))
        #expect(removed.members.map(\.deviceID) == [phone.deviceID])
        #expect(removed.mayAddDevice)
        let after = try await Rig.start(NearbySessionKeys(group: removed), hello: NearbyDuo.hello(phone),
                                        outgoing: Data("phone".utf8))
        defer { after.listener.stop() }
        let error = await Self.exchangeError {
            _ = try await NearbyClient.exchange(keys: macKeys, endpoint: after.endpoint, hello: macSide,
                                                outgoing: Data("mac removed".utf8), timeout: Self.wait)
        }
        // The main is there but refuses the old keys, so the removed Mac is told to pair again.
        #expect(error == .noAnswer)
        #expect(await after.outcomes.wait(for: 1) == [.failed])
        #expect(after.inbox.all.isEmpty)
        #expect(after.outgoingCalls.value == 0)

        try store.delete()
        #expect(try store.load() == nil)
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
        let duo = NearbyDuo.make()
        let keys = duo.keys
        #expect(keys.psk.withUnsafeBytes { Data($0) } == Self.derivedKey(duo))
        #expect(keys.psk.bitCount == 256)
        #expect(keys.psk != duo.group.syncKey)
        #expect(keys.identity == Self.derivedIdentity(duo))

        let parameters = NearbyTLS.parameters(keys)
        #expect(parameters.includePeerToPeer)
        #expect(parameters.defaultProtocolStack.applicationProtocols.first is NWProtocolTLS.Options)
        #expect(NearbyTLS.serviceType == "_finsync._tcp")
        #expect(NearbyTLS.endpoint(keys) == .service(name: duo.group.serviceName, type: "_finsync._tcp",
                                                     domain: "local.", interface: nil))
    }

    /// Fixed vectors: the PSK is HKDF-SHA256(sync key, "finsync/v2/nearby-psk" ‖ epoch u32), the identity the unpadded
    /// base64url of HKDF(.., "finsync/v2/nearby-id" ‖ epoch, 16 bytes), the inner key the "nearby-inner" one.
    @Test func nearbyKeysKnownAnswer() throws {
        let keys = NearbySessionKeys(group: try .fixture(syncKey: Data(repeating: 1, count: 32), epoch: 3))
        #expect(keys.psk.hex == "64dffa55e2b3668c3c24352c8953b93470110f0fa50497d31fad2f232c7ba124")
        #expect(String(decoding: keys.identity, as: UTF8.self) == "zlN6leixFx2aRpCToXtxow")
        #expect(keys.epoch == 3)
        #expect(keys.innerKey.bitCount == 256)
        #expect(keys.innerKey != keys.psk, "each use has its own label")
        #expect(keys.serviceName == "ABCDEFGHJKMN")
    }

    /// The keys follow the epoch and the group's key, and nothing else: the same key at another epoch, or another key at
    /// the same epoch, is a different session key and identity.
    @Test func nearbyKeysFollowTheEpochAndTheKey() throws {
        let key = Data(repeating: 1, count: 32)
        let base = NearbySessionKeys(group: try .fixture(syncKey: key, epoch: 3))
        let again = NearbySessionKeys(group: try .fixture(syncKey: key, epoch: 3))
        #expect(again.psk == base.psk && again.identity == base.identity && again.innerKey == base.innerKey)

        for other in [try SyncGroup.fixture(syncKey: key, epoch: 2), try .fixture(syncKey: key, epoch: 4),
                      try .fixture(syncKey: Data(repeating: 2, count: 32), epoch: 3)] {
            let keys = NearbySessionKeys(group: other)
            #expect(keys.psk != base.psk)
            #expect(keys.identity != base.identity)
            #expect(keys.innerKey != base.innerKey)
        }
        // 16 random bytes in base64url without padding: 22 characters of the URL-safe alphabet.
        #expect(base.identity.count == 22)
        #expect(String(decoding: base.identity, as: UTF8.self).allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") })
    }

    /// The Bonjour name is the group's (this epoch's random one), never the old `Finances-…` tied to one Mac.
    @Test func serviceNameIsTheGroups() async throws {
        let duo = NearbyDuo.make(serviceName: "QRSTVWXYZ012")
        let keys = duo.keys
        #expect(keys.serviceName == duo.group.serviceName)
        #expect(!keys.serviceName.hasPrefix("Finances-"))
        #expect(NearbyTLS.endpoint(keys) == NearbyTLS.endpoint(serviceName: "QRSTVWXYZ012"))

        let listener = NearbyListener(keys: keys, hello: duo.macHello, acceptPeer: { _ in true }, outgoing: { Data() },
                                      onReceive: { _, _ in })
        #expect(listener.advertisedServiceName == duo.group.serviceName)
        #expect(!listener.advertisedServiceName.hasPrefix("Finances-"))
        // Another epoch's group has its own name.
        let next = NearbyDuo.make(epoch: 4, serviceName: "012ZYXWVTSRQ")
        #expect(NearbySessionKeys(group: next.group).serviceName == "012ZYXWVTSRQ")
    }

    // MARK: The hello

    /// A newer device's longer hello says "update", not "malformed"; version 2 stays exact.
    @Test func longerFutureHelloIsUnsupportedVersion() throws {
        let duo = NearbyDuo.make()
        let bytes = duo.phoneHello.encoded()
        let v3 = Data([3]) + bytes.dropFirst() + Data(repeating: 9, count: 200)
        #expect(v3.count > NearbySessionHello.maxBytes)
        #expect(throws: DeviceSyncError.unsupportedVersion(3)) { try NearbySessionHello(decoding: v3) }
        let atCap = Data([3]) + Data(count: 65_535)
        #expect(throws: DeviceSyncError.unsupportedVersion(3)) { try NearbySessionHello(decoding: atCap) }
        #expect(throws: DeviceSyncError.malformed) { try NearbySessionHello(decoding: atCap + [0]) }
        #expect(throws: DeviceSyncError.malformed) { try NearbySessionHello(decoding: Data([2]) + Data(count: 65_535)) }
        #expect(throws: DeviceSyncError.malformed) { try NearbySessionHello(decoding: bytes + Data(count: 200)) }
    }

    /// `02` ‖ deviceID[16] ‖ short(engineID, 64) ‖ role u8, and nothing else.
    @Test func sessionHelloLayoutAndStrictParsing() throws {
        let duo = NearbyDuo.make()
        let hello = duo.phoneHello
        let bytes = hello.encoded()
        #expect(bytes == Data([2]) + duo.phone.deviceID.bytes + Data([UInt8(duo.phone.engineID.utf8.count)])
                    + Data(duo.phone.engineID.utf8) + Data([0]))
        #expect(try NearbySessionHello(decoding: bytes) == hello)
        let mac = duo.macHello.encoded()
        #expect(mac.last == 1)
        #expect(try NearbySessionHello(decoding: mac) == duo.macHello)

        // The longest engine ID fits; one more byte can't be made.
        let longest = NearbySessionHello(deviceID: duo.phone.deviceID, engineID: String(repeating: "e", count: 64), role: .phone)
        #expect(try NearbySessionHello(decoding: longest.encoded()) == longest)
        let tooLong = Data([2]) + duo.phone.deviceID.bytes + Data([65]) + Data(repeating: 0x65, count: 65) + Data([0])
        #expect(throws: DeviceSyncError.malformed) { try NearbySessionHello(decoding: tooLong) }

        // Another version is its own error, whatever follows.
        for version: UInt8 in [0, 1, 3, 255] {
            var other = bytes
            other[0] = version
            #expect(throws: DeviceSyncError.unsupportedVersion(Int(version))) { try NearbySessionHello(decoding: other) }
        }
        // Everything else off the layout is malformed: empty, truncated at every length, trailing bytes, a bad role,
        // bytes that aren't UTF-8.
        #expect(throws: DeviceSyncError.malformed) { try NearbySessionHello(decoding: Data()) }
        for count in 1..<bytes.count {
            #expect(throws: DeviceSyncError.malformed, "cut to \(count)") { try NearbySessionHello(decoding: bytes.prefix(count)) }
        }
        #expect(throws: DeviceSyncError.malformed) { try NearbySessionHello(decoding: bytes + Data([0])) }
        var badRole = bytes
        badRole[badRole.count - 1] = 2
        #expect(throws: DeviceSyncError.malformed) { try NearbySessionHello(decoding: badRole) }
        let notUTF8 = Data([2]) + duo.phone.deviceID.bytes + Data([2, 0xFF, 0xFE, 0])
        #expect(throws: DeviceSyncError.malformed) { try NearbySessionHello(decoding: notUTF8) }
        // An old JSON hello is another version, not a crash.
        #expect(throws: DeviceSyncError.unsupportedVersion(0x7B)) {
            try NearbySessionHello(decoding: Data(#"{"deviceID":"x","role":"mac","protocolVersion":1}"#.utf8))
        }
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

    /// The epoch as four big-endian bytes.
    static func epochBytes(_ duo: NearbyDuo) -> Data {
        withUnsafeBytes(of: duo.group.epoch.bigEndian) { Data($0) }
    }

    /// HKDF-SHA256(sync key, "finsync/v2/nearby-psk" ‖ epoch u32, 32 bytes), computed independently of `NearbyTLS`.
    static func derivedKey(_ duo: NearbyDuo) -> Data {
        HKDF<SHA256>.deriveKey(inputKeyMaterial: duo.group.syncKey, info: Data("finsync/v2/nearby-psk".utf8) + epochBytes(duo),
                               outputByteCount: 32).withUnsafeBytes { Data($0) }
    }

    /// The unpadded base64url of HKDF-SHA256(sync key, "finsync/v2/nearby-id" ‖ epoch u32, 16 bytes), as UTF-8.
    static func derivedIdentity(_ duo: NearbyDuo) -> Data {
        let raw = HKDF<SHA256>.deriveKey(inputKeyMaterial: duo.group.syncKey,
                                         info: Data("finsync/v2/nearby-id".utf8) + epochBytes(duo),
                                         outputByteCount: 16).withUnsafeBytes { Data($0) }
        return Data(base64url(raw).utf8)
    }

    /// TLS-PSK parameters built by hand, independently of `NearbyTLS`, offering one cipher suite.
    static func pskParameters(psk: Data, identity: String, suite: UInt16) -> NWParameters {
        pskParameters(psk: psk, identity: Data(identity.utf8), suite: suite)
    }

    static func pskParameters(psk: Data, identity: Data, suite: UInt16) -> NWParameters {
        let tls = NWProtocolTLS.Options()
        let options = tls.securityProtocolOptions
        sec_protocol_options_add_pre_shared_key(options, psk.withUnsafeBytes { DispatchData(bytes: $0) } as __DispatchData,
                                                identity.withUnsafeBytes { DispatchData(bytes: $0) } as __DispatchData)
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
        let inbox: Inbox<NearbySessionHello>
        /// Epoch records peers sent in place of a bundle.
        let epochs: Inbox<NearbySessionHello>
        let outcomes: Outcomes
        let outgoingCalls: Counter

        static func start(_ keys: NearbySessionKeys, hello: NearbySessionHello, outgoing: Data,
                          acceptPeer: @escaping @Sendable (NearbySessionHello) async -> Bool = { _ in true },
                          merge: @escaping @Sendable () async -> Void = {},
                          sessionTimeout: Duration = DeviceSyncNearbyTests.wait,
                          handshakeTimeout: Duration = NearbyListener.defaultHandshakeTimeout,
                          readyTimeout: Duration = NearbyListener.defaultReadyTimeout) async throws -> Rig {
            let inbox = Inbox<NearbySessionHello>()
            let epochs = Inbox<NearbySessionHello>()
            let outcomes = Outcomes()
            let calls = Counter()
            let listener = NearbyListener(keys: keys, hello: hello, acceptPeer: acceptPeer,
                                          outgoing: { calls.increment(); return outgoing },
                                          onReceive: { await merge(); inbox.add($0, $1) },
                                          onEpoch: { epochs.add($0, $1) }, sessionTimeout: sessionTimeout,
                                          handshakeTimeout: handshakeTimeout, readyTimeout: readyTimeout,
                                          onSessionEnd: { outcomes.add($0) })
            let port = try await listener.start(advertise: false)
            return Rig(listener: listener, endpoint: .hostPort(host: "127.0.0.1", port: port), inbox: inbox,
                       epochs: epochs, outcomes: outcomes, outgoingCalls: calls)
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

    final class Inbox<Hello: Sendable>: Sendable {
        private let items = Mutex<[(hello: Hello, data: Data)]>([])
        func add(_ hello: Hello, _ data: Data) { items.withLock { $0.append((hello, data)) } }
        var all: [(hello: Hello, data: Data)] { items.withLock { $0 } }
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
