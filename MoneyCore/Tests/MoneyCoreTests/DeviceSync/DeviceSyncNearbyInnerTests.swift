import CryptoKit
import Foundation
import Network
import Synchronization
import Testing
@testable import MoneyCore

/// The post-quantum layer inside Nearby's TLS: the key-layer tests run the offer, the reply and the channels directly;
/// the exchange tests run over loopback only (listeners skip Bonjour and bind to loopback). Every wait is bounded and the
/// suite has a time limit, so a bug shows up as a failure, never a hang.
@Suite(.timeLimit(.minutes(3))) struct DeviceSyncNearbyInnerTests {
    static let patient: Duration = .seconds(20)
    typealias Kind = NearbyInner.Kind

    // MARK: Step 1: the TLS exporter

    /// Both ends of one TLS 1.2 PSK session export the same 32 bytes under the label, and two sessions export different
    /// ones.
    @Test func tlsExporterMatchesOnBothEnds() async throws {
        let duo = NearbyDuo.make()
        let server = try await ExporterServer.start(keys: duo.keys)
        defer { server.stop() }

        var clientValues: [Data] = []
        for _ in 0..<2 {
            let channel = try await NearbyPeers.keyedChannel(duo.keys, to: server.endpoint)
            defer { channel.close() }
            clientValues.append(try #require(NearbyTLS.exporter(channel.connection), "the client exported nothing"))
        }
        #expect(await DeviceSyncNearbyTests.eventually(within: Self.patient) { server.values.count == 2 })
        let serverValues = server.values
        #expect(clientValues.allSatisfy { $0.count == 32 })
        #expect(serverValues.map { $0 ?? Data() } == clientValues, "the two ends exported different values")
        #expect(clientValues[0] != clientValues[1], "two sessions exported the same value")
    }

    // MARK: The offer, the reply and the channels

    /// The offer and the reply are exactly the brief's layouts, the MAC is HMAC-SHA256(innerKey, info ‖ listener public
    /// key ‖ enc) with info = exporter ‖ listener ID ‖ connector ID ‖ epoch, and three frames each way open in order, each
    /// as its kind. A frame is kind ‖ AES-256-GCM ciphertext ‖ tag, under the nonce 00000000 ‖ counter and the kind as AAD.
    @Test func innerLayerRoundTripBothDirections() throws {
        let duo = NearbyDuo.make()
        let keys = duo.keys
        let exporter = NearbyPeers.bytes(seed: 11, count: 32)
        let offer = try NearbyInner.Offer(me: duo.mac.deviceID)
        let message = offer.message
        #expect(message.count == 1 + 16 + 1216 && message.count == NearbyInner.offerBytes)
        #expect(message.first == 2)
        #expect(Data(message[1..<17]) == duo.mac.deviceID.bytes)

        let (reply, connectorSide) = try NearbyInner.connect(offer: message, me: duo.phone.deviceID, keys: keys,
                                                             exporter: exporter)
        #expect(reply.count == 1 + 16 + 1120 + 32 && reply.count == NearbyInner.replyBytes)
        #expect(reply.first == 2)
        #expect(Data(reply[1..<17]) == duo.phone.deviceID.bytes)

        let epoch = withUnsafeBytes(of: keys.epoch.bigEndian) { Data($0) }
        let info = NearbyInner.info(exporter: exporter, listener: duo.mac.deviceID, connector: duo.phone.deviceID,
                                    epoch: keys.epoch)
        #expect(info == exporter + duo.mac.deviceID.bytes + duo.phone.deviceID.bytes + epoch)
        #expect(info.count == 68)
        let listenerPub = Data(message[17...])
        let enc = Data(reply[17..<(17 + 1120)])
        let mac = Data(reply.suffix(32))
        let expected = Data(HMAC<SHA256>.authenticationCode(for: info + listenerPub + enc, using: keys.innerKey))
        #expect(mac == expected, "the reply's MAC isn't HMAC-SHA256(innerKey, info ‖ listener key ‖ enc)")

        var listener = try offer.accept(reply, keys: keys, exporter: exporter)
        var connector = connectorSide
        #expect(listener.peer == duo.phone.deviceID)
        #expect(connector.peer == duo.mac.deviceID)

        let up: [(UInt8, Data)] = [(Kind.hello, duo.phoneHello.encoded()), (Kind.bundle, Self.body("phone", 100_000)),
                                   (Kind.epochRecord, Data())]
        let down: [(UInt8, Data)] = [(Kind.hello, duo.macHello.encoded()), (Kind.epochRecord, Self.body("record", 300)),
                                     (Kind.bundle, Self.body("mac", 70_000))]
        // Each side seals all three first, then the other opens them in order: the counters run on their own.
        let upFrames = try up.map { try connector.seal(kind: $0.0, $0.1) }
        let downFrames = try down.map { try listener.seal(kind: $0.0, $0.1) }
        for (frame, (kind, body)) in zip(upFrames + downFrames, up + down) {
            #expect(frame.count == body.count + 17 && frame.first == kind)
            if body.count >= 8 { #expect(frame.range(of: body.prefix(8)) == nil, "a body crossed in the clear") }
        }
        for (frame, (kind, body)) in zip(upFrames, up) {
            let opened = try listener.open(frame)
            #expect(opened.kind == kind && opened.body == body)
        }
        for (frame, (kind, body)) in zip(downFrames, down) {
            let opened = try connector.open(frame)
            #expect(opened.kind == kind && opened.body == body)
        }

        // The frame layout, pinned with a known key: AES-256-GCM, nonce 00000000 ‖ counter u64, AAD = the kind byte.
        let known = SymmetricKey(data: Data(repeating: 7, count: 32))
        var pinned = NearbyInnerChannel(peer: duo.mac.deviceID, sealKey: known, openKey: known)
        for counter in UInt64(0)..<3 {
            let body = Data("frame \(counter)".utf8)
            let frame = try pinned.seal(kind: Kind.bundle, body)
            let nonce = Data(count: 4) + withUnsafeBytes(of: counter.bigEndian) { Data($0) }
            let box = try AES.GCM.SealedBox(nonce: AES.GCM.Nonce(data: nonce), ciphertext: frame[1..<(frame.count - 16)],
                                            tag: frame.suffix(16))
            #expect(try AES.GCM.open(box, using: known, authenticating: Data([Kind.bundle])) == body)
        }
    }

    /// A connector holding another epoch's (or another group's) inner key makes a reply the listener refuses at
    /// `accept` with `.forged`, by the MAC, before anything is decapsulated: the refused reply leaves the offer unspent,
    /// so the right reply is still accepted after it, and only once. A reply for another TLS session (another exporter),
    /// one naming the listener's own device, and an offer naming the connector's own device are forged too.
    @Test func nearbyInnerLayerRejectsWrongKey() throws {
        let duo = NearbyDuo.make()
        let keys = duo.keys
        let exporter = NearbyPeers.bytes(seed: 21, count: 32)
        let offer = try NearbyInner.Offer(me: duo.mac.deviceID)

        let wrongKeys = [duo.at(epoch: duo.group.epoch - 1).keys,
                         duo.at(epoch: duo.group.epoch + 1, syncKey: NearbyDuo.randomKey()).keys,
                         duo.otherGroup().keys]
        for wrong in wrongKeys {
            #expect(wrong.innerKey != keys.innerKey)
            let (reply, _) = try NearbyInner.connect(offer: offer.message, me: duo.phone.deviceID, keys: wrong,
                                                     exporter: exporter)
            #expect(throws: DeviceSyncError.forged) { try offer.accept(reply, keys: keys, exporter: exporter) }
        }
        // Another session's exporter on either side.
        let (otherSession, _) = try NearbyInner.connect(offer: offer.message, me: duo.phone.deviceID, keys: keys,
                                                        exporter: NearbyPeers.bytes(seed: 22, count: 32))
        #expect(throws: DeviceSyncError.forged) { try offer.accept(otherSession, keys: keys, exporter: exporter) }

        // A reply naming the listener's own device, with a MAC that is right for it: refused for the ID alone.
        let ownID = try Self.handMadeReply(to: offer, listener: duo.mac.deviceID, connector: duo.mac.deviceID,
                                           keys: keys, exporter: exporter)
        #expect(throws: DeviceSyncError.forged) { try offer.accept(ownID, keys: keys, exporter: exporter) }
        // An offer naming the connector's own device.
        let ownOffer = try NearbyInner.Offer(me: duo.phone.deviceID)
        #expect(throws: DeviceSyncError.forged) {
            _ = try NearbyInner.connect(offer: ownOffer.message, me: duo.phone.deviceID, keys: keys, exporter: exporter)
        }

        // None of that spent the offer: the right reply is accepted, and the channel works.
        let (good, connectorSide) = try NearbyInner.connect(offer: offer.message, me: duo.phone.deviceID, keys: keys,
                                                            exporter: exporter)
        var listener = try offer.accept(good, keys: keys, exporter: exporter)
        var connector = connectorSide
        #expect(try listener.open(try connector.seal(kind: Kind.hello, Data("hi".utf8))).body == Data("hi".utf8))
        // Spent now: the same reply again, or another right one, is refused.
        #expect(throws: DeviceSyncError.forged) { try offer.accept(good, keys: keys, exporter: exporter) }
        let (another, _) = try NearbyInner.connect(offer: offer.message, me: duo.phone.deviceID, keys: keys,
                                                   exporter: exporter)
        #expect(throws: DeviceSyncError.forged) { try offer.accept(another, keys: keys, exporter: exporter) }
        // A hand-made reply to a fresh offer, with a right MAC, is accepted: the refusals above weren't the helper's.
        let fresh = try NearbyInner.Offer(me: duo.mac.deviceID)
        let handMade = try Self.handMadeReply(to: fresh, listener: duo.mac.deviceID, connector: duo.phone.deviceID,
                                              keys: keys, exporter: exporter)
        #expect(try fresh.accept(handMade, keys: keys, exporter: exporter).peer == duo.phone.deviceID)
    }

    /// A frame opened twice, a skipped counter, swapped frames, a frame reflected back to its sender, a changed kind or
    /// byte, and a frame too short for its tag each throw `.forged`, and the channel then refuses every frame after.
    @Test func innerLayerRejectsReplayGapAndReorder() throws {
        let body = Data("phone bundle".utf8)

        // Opened twice.
        var (listener, connector) = try Self.pair()
        let first = try connector.seal(kind: Kind.hello, body)
        #expect(try listener.open(first).body == body)
        #expect(throws: DeviceSyncError.forged) { try listener.open(first) }
        // Dropped: the next good frame is refused too.
        let next = try connector.seal(kind: Kind.bundle, body)
        #expect(throws: DeviceSyncError.forged) { try listener.open(next) }

        // A skipped counter.
        (listener, connector) = try Self.pair()
        _ = try connector.seal(kind: Kind.hello, body)
        let skipped = try connector.seal(kind: Kind.bundle, body)
        #expect(throws: DeviceSyncError.forged) { try listener.open(skipped) }

        // Swapped.
        (listener, connector) = try Self.pair()
        let zero = try connector.seal(kind: Kind.hello, body)
        let one = try connector.seal(kind: Kind.bundle, body)
        #expect(throws: DeviceSyncError.forged) { try listener.open(one) }
        #expect(throws: DeviceSyncError.forged) { try listener.open(zero) }

        // Reflected: the connector's own frame, sent back to it.
        (listener, connector) = try Self.pair()
        let reflected = try connector.seal(kind: Kind.hello, body)
        #expect(throws: DeviceSyncError.forged) { try connector.open(reflected) }

        // The kind is authenticated, and so is every other byte; a frame shorter than kind and tag doesn't open.
        for change in 0..<4 {
            (listener, connector) = try Self.pair()
            var frame = try connector.seal(kind: Kind.hello, body)
            switch change {
            case 0: frame[0] = Kind.bundle
            case 1: frame[3] ^= 0x01
            case 2: frame[frame.count - 1] ^= 0x80
            default: frame = Data(frame.prefix(16))
            }
            #expect(throws: DeviceSyncError.forged, "change \(change)") { try listener.open(frame) }
        }
    }

    /// Two connections with the same group (and even the same TLS exporter) get different keys, because each offer is a
    /// fresh key pair: the same body sealed first on each differs, and neither opens on the other connection. Each
    /// direction has its own key too.
    @Test func innerKeysDifferPerConnection() throws {
        let duo = NearbyDuo.make()
        let exporter = NearbyPeers.bytes(seed: 31, count: 32)
        let a = try Self.pair(duo, exporter: exporter)
        let b = try Self.pair(duo, exporter: exporter)
        let body = Data(repeating: 0x42, count: 64)

        // c2s: the connectors' first frames.
        var aConnector = a.connector, bConnector = b.connector
        let aUp = try aConnector.seal(kind: Kind.bundle, body)
        let bUp = try bConnector.seal(kind: Kind.bundle, body)
        #expect(aUp != bUp, "two connections sealed under the same c2s key")
        var aListener = a.listener, bListener = b.listener
        #expect(throws: DeviceSyncError.forged) { var l = bListener; _ = try l.open(aUp) }
        #expect(try aListener.open(aUp).body == body)

        // s2c differs from c2s on one connection: the listener's first frame of the same body isn't the connector's.
        let bDown = try bListener.seal(kind: Kind.bundle, body)
        #expect(bDown != bUp, "one connection sealed both directions under one key")
        #expect(try bListener.open(bUp).body == body)
        #expect(try bConnector.open(bDown).body == body)

        // The key pair is fresh every time: two offers from one device carry different public keys.
        let one = try NearbyInner.Offer(me: duo.mac.deviceID).message
        let two = try NearbyInner.Offer(me: duo.mac.deviceID).message
        #expect(one.prefix(17) == two.prefix(17))
        #expect(one != two)
    }

    /// A channel whose counter has reached `UInt64.max` refuses to seal or open: the last counter used is max − 1.
    @Test func innerLayerCounterOverflowDrops() throws {
        let key = SymmetricKey(size: .bits256)
        let peer = NearbyDuo.make().phone.deviceID
        var full = NearbyInnerChannel(peer: peer, sealKey: key, openKey: key, sealCount: .max, openCount: .max)
        #expect(throws: DeviceSyncError.forged) { try full.seal(kind: Kind.bundle, Data("x".utf8)) }

        var last = NearbyInnerChannel(peer: peer, sealKey: key, openKey: key, sealCount: .max - 1, openCount: .max - 1)
        let frame = try last.seal(kind: Kind.bundle, Data("last".utf8))
        #expect(try last.open(frame).body == Data("last".utf8))
        #expect(throws: DeviceSyncError.forged) { try last.open(frame) }
        #expect(throws: DeviceSyncError.forged) { try last.seal(kind: Kind.bundle, Data("one more".utf8)) }

        var opener = NearbyInnerChannel(peer: peer, sealKey: key, openKey: key, sealCount: 0, openCount: .max)
        let any = try opener.seal(kind: Kind.bundle, Data("y".utf8))
        #expect(throws: DeviceSyncError.forged) { try opener.open(any) }
    }

    /// The largest bundle that crosses a keys session is the 64 MiB frame cap less the inner layer's 17 bytes: sealed,
    /// it fills a frame exactly. One byte more is refused before any connection is made. The cap itself didn't move.
    @Test func innerFramesFitUnderTheFrameCap() async throws {
        #expect(NearbyFrame.maxPayloadBytes == 64 * 1024 * 1024)
        #expect(NearbyInnerChannel.overhead == 17)
        #expect(NearbyInner.maxBodyBytes == NearbyFrame.maxPayloadBytes - 17)
        var (_, connector) = try Self.pair()
        let largest = try connector.seal(kind: Kind.bundle, Data(count: NearbyInner.maxBodyBytes))
        #expect(largest.count == NearbyFrame.maxPayloadBytes)
        #expect(try NearbyFrame.header(for: largest.count).count == 4)

        let duo = NearbyDuo.make()
        let nowhere = NWEndpoint.hostPort(host: "127.0.0.1", port: 9)
        await #expect(throws: DeviceSyncError.malformed) {
            _ = try await NearbyClient.exchange(keys: duo.keys, endpoint: nowhere, hello: duo.phoneHello,
                                                outgoing: Data(count: NearbyInner.maxBodyBytes + 1), timeout: .seconds(2))
        }
    }

    // MARK: Over loopback

    /// A keys exchange over loopback goes through the inner layer: the listener's first frame is its offer, a client
    /// that skips the layer (Task 10's wire) is dropped, the bundles' marker never crosses the TLS stream, and a proxy
    /// flipping one byte of the offer's TLS record drops the connection. One byte of the offer changed inside the TLS
    /// (by a peer holding the keys) is refused by the listener, by the MAC.
    @Test func exchangeOverLoopbackUsesInnerLayer() async throws {
        let duo = NearbyDuo.make()
        let marker = Data("PLAINTEXT-MARKER-5c2e91".utf8)
        let macBundle = marker + Self.body("mac", 40_000)
        let phoneBundle = marker + Self.body("phone", 60_000)
        let rig = try await DeviceSyncNearbyTests.Rig.start(duo.keys, hello: duo.macHello, outgoing: macBundle,
                                                            sessionTimeout: Self.patient)
        defer { rig.listener.stop() }

        // Through a tap: the exchange works, and the marker crosses neither way.
        let tap = try await TapProxy.start(upstream: rig.endpoint)
        defer { tap.stop() }
        let (hello, data) = try await NearbyClient.exchange(keys: duo.keys, endpoint: tap.endpoint, hello: duo.phoneHello,
                                                            outgoing: phoneBundle, timeout: Self.patient)
        #expect(hello == duo.macHello)
        #expect(data == macBundle)
        #expect(await rig.outcomes.wait(for: 1, within: Self.patient) == [.delivered])
        #expect(rig.inbox.all.map(\.data) == [phoneBundle])
        #expect(!tap.clientToServer.isEmpty && !tap.serverToClient.isEmpty)
        #expect(tap.clientToServer.range(of: marker) == nil, "the marker crossed phone to Mac")
        #expect(tap.serverToClient.range(of: marker) == nil, "the marker crossed Mac to phone")

        // The listener's first frame is its offer, naming it.
        let raw = try await NearbyPeers.keyedChannel(duo.keys, to: rig.endpoint)
        let first = try await raw.receiveFrame(limit: NearbyInner.offerBytes)
        #expect(first.count == NearbyInner.offerBytes && first.first == 2)
        #expect(Data(first[1..<17]) == duo.mac.deviceID.bytes)
        // A client that skips the layer and says hello in the clear is dropped, and gets nothing.
        try await raw.sendFrame(duo.phoneHello.encoded())
        await #expect(throws: DeviceSyncError.connectionFailed) { _ = try await raw.receiveFrame() }
        raw.close()
        #expect(await rig.outcomes.wait(for: 2, within: Self.patient) == [.delivered, .failed])
        #expect(rig.outgoingCalls.value == 1)

        // One byte of the offer's TLS record flipped on the way: the connection drops and nothing moves.
        let flipper = try await TapProxy.start(upstream: rig.endpoint,
                                               flip: TapProxy.Flip(minimumRecordBytes: 1_000, offset: 100))
        defer { flipper.stop() }
        let flipped = await DeviceSyncNearbyTests.exchangeError {
            _ = try await NearbyClient.exchange(keys: duo.keys, endpoint: flipper.endpoint, hello: duo.phoneHello,
                                                outgoing: phoneBundle, timeout: .seconds(5))
        }
        #expect(flipped == .noAnswer)
        #expect(flipper.flipped, "the proxy never found the offer's record")
        #expect(await rig.outcomes.wait(for: 3, within: Self.patient) == [.delivered, .failed, .failed])
        #expect(rig.inbox.all.count == 1)
        #expect(rig.outgoingCalls.value == 1)

        // Inside the TLS: one byte of the offer changed (its ID, or its key) gives a reply the listener refuses.
        let exporter = NearbyPeers.bytes(seed: 41, count: 32)
        for position in [1, 16, 17, 600, NearbyInner.offerBytes - 1] {
            let offer = try NearbyInner.Offer(me: duo.mac.deviceID)
            var changed = offer.message
            changed[position] ^= 0x01
            do {
                let (reply, _) = try NearbyInner.connect(offer: changed, me: duo.phone.deviceID, keys: duo.keys,
                                                         exporter: exporter)
                #expect(throws: DeviceSyncError.forged, "byte \(position)") {
                    try offer.accept(reply, keys: duo.keys, exporter: exporter)
                }
            } catch DeviceSyncError.malformed {
                // A key that no longer parses: the connector refuses it itself.
            }
        }
    }

    /// Each side's hello must name the device that side put in its offer or reply. A Mac whose offer names another
    /// member, and whose hello names the roster's Mac, gets no bundle from the phone (the same server naming itself
    /// truly does); a phone whose reply names another member, and whose hello names the paired phone, is dropped before
    /// the Mac builds anything (the same peer naming itself truly is let in).
    @Test func helloMustNameTheInnerLayersDevice() async throws {
        let duo = NearbyDuo.make(withThird: true)
        let macBundle = Data("mac bundle".utf8)

        // The phone checks the Mac.
        let lying = try await HelloServer.start(keys: duo.keys, hello: duo.macHello.encoded(), as: duo.third.deviceID,
                                                bundle: macBundle)
        defer { lying.stop() }
        let refused = await DeviceSyncNearbyTests.exchangeError {
            _ = try await NearbyClient.exchange(keys: duo.keys, endpoint: lying.endpoint, hello: duo.phoneHello,
                                                outgoing: Data("phone bundle".utf8), timeout: .seconds(5))
        }
        #expect(refused == .noAnswer)
        let truthful = try await HelloServer.start(keys: duo.keys, hello: duo.macHello.encoded(), as: duo.mac.deviceID,
                                                   bundle: macBundle)
        defer { truthful.stop() }
        let (hello, data) = try await NearbyClient.exchange(keys: duo.keys, endpoint: truthful.endpoint, hello: duo.phoneHello,
                                                            outgoing: Data("phone bundle".utf8), timeout: Self.patient)
        #expect(hello == duo.macHello && data == macBundle)

        // The Mac checks the phone.
        let rig = try await DeviceSyncNearbyTests.Rig.start(duo.keys, hello: duo.macHello, outgoing: macBundle,
                                                            sessionTimeout: Self.patient)
        defer { rig.listener.stop() }
        let liar = try await InnerPeer.connect(duo.keys, as: duo.third.deviceID, to: rig.endpoint)
        defer { liar.close() }
        try await liar.send(Kind.hello, duo.phoneHello.encoded())
        await #expect(throws: DeviceSyncError.connectionFailed) { _ = try await liar.receive() }
        #expect(await rig.outcomes.wait(for: 1, within: Self.patient) == [.failed])
        #expect(rig.outgoingCalls.value == 0)

        let honest = try await InnerPeer.connect(duo.keys, as: duo.phone.deviceID, to: rig.endpoint)
        defer { honest.close() }
        #expect(honest.listenerID == duo.mac.deviceID)
        try await honest.send(Kind.hello, duo.phoneHello.encoded())
        try await honest.send(Kind.bundle, Data("phone bundle".utf8))
        #expect(try await honest.receive().body == duo.macHello.encoded())
        #expect(try await honest.receive().body == macBundle)
        #expect(await rig.outcomes.wait(for: 2, within: Self.patient) == [.failed, .delivered])
        #expect(rig.inbox.all.map(\.hello) == [duo.phoneHello])
    }

    // MARK: Fuzz

    /// A newer device's longer offer or reply says "update", not "malformed"; version 2 stays exact.
    @Test func longerFutureInnerMessagesAreUnsupportedVersion() throws {
        let duo = NearbyDuo.make()
        let keys = duo.keys
        let exporter = NearbyPeers.bytes(seed: 52, count: 32)
        let offer = try NearbyInner.Offer(me: duo.mac.deviceID)
        let (reply, _) = try NearbyInner.connect(offer: offer.message, me: duo.phone.deviceID, keys: keys, exporter: exporter)

        let longOffer = Data([3]) + offer.message.dropFirst() + Data(repeating: 1, count: 50)
        #expect(throws: DeviceSyncError.unsupportedVersion(3)) {
            try NearbyInner.connect(offer: longOffer, me: duo.phone.deviceID, keys: keys, exporter: exporter)
        }
        let longReply = Data([3]) + reply.dropFirst() + Data(repeating: 1, count: 50)
        #expect(throws: DeviceSyncError.unsupportedVersion(3)) { try offer.accept(longReply, keys: keys, exporter: exporter) }

        // Up to 64 KiB says update; over it is malformed whatever the version.
        #expect(throws: DeviceSyncError.unsupportedVersion(3)) {
            try NearbyInner.connect(offer: Data([3]) + Data(count: 65_535), me: duo.phone.deviceID, keys: keys, exporter: exporter)
        }
        #expect(throws: DeviceSyncError.malformed) {
            try NearbyInner.connect(offer: Data([3]) + Data(count: 65_536), me: duo.phone.deviceID, keys: keys, exporter: exporter)
        }
        #expect(throws: DeviceSyncError.unsupportedVersion(3)) {
            try offer.accept(Data([3]) + Data(count: 65_535), keys: keys, exporter: exporter)
        }
        #expect(throws: DeviceSyncError.malformed) {
            try offer.accept(Data([3]) + Data(count: 65_536), keys: keys, exporter: exporter)
        }
        // Version 2 stays exact, and the offer was never spent.
        #expect(throws: DeviceSyncError.malformed) {
            try NearbyInner.connect(offer: offer.message + [0], me: duo.phone.deviceID, keys: keys, exporter: exporter)
        }
        #expect(throws: DeviceSyncError.malformed) { try offer.accept(reply + [0], keys: keys, exporter: exporter) }
        _ = try offer.accept(reply, keys: keys, exporter: exporter)
    }

    /// Seeded mutations of a valid offer, reply and frame (parse-only: no network). Nothing crashes; each throws only
    /// `.malformed`, `.unsupportedVersion` or `.forged` (a frame only `.forged`), and nothing changed is ever accepted: a
    /// reply made from a changed offer, a changed reply and a changed frame are all refused, and the offer is never spent.
    @Test func fuzzInnerParsers() throws {
        let duo = NearbyDuo.make()
        let keys = duo.keys
        let exporter = NearbyPeers.bytes(seed: 51, count: 32)
        let seed: UInt64 = 0x1A_E7_F0
        #expect(SyncFuzz.mutations(of: Data([1, 2, 3]), seed: seed, count: 5) == SyncFuzz.mutations(of: Data([1, 2, 3]), seed: seed, count: 5))
        func allowed(_ error: DeviceSyncError) -> Bool {
            if case .unsupportedVersion = error { return true }
            return error == .malformed || error == .forged
        }

        // Offers.
        let offer = try NearbyInner.Offer(me: duo.mac.deviceID)
        let validOffer = offer.message
        var taken = 0
        for (i, bytes) in SyncFuzz.mutations(of: validOffer, seed: seed, count: 300).enumerated() where bytes != validOffer {
            do {
                let (reply, _) = try NearbyInner.connect(offer: bytes, me: duo.phone.deviceID, keys: keys, exporter: exporter)
                taken += 1
                #expect(throws: DeviceSyncError.forged, "offer mutation \(i)") {
                    try offer.accept(reply, keys: keys, exporter: exporter)
                }
            } catch let error as DeviceSyncError {
                #expect(allowed(error), "offer mutation \(i): \(error)")
            }
        }
        #expect(taken < 300)

        // Replies.
        let (validReply, connectorSide) = try NearbyInner.connect(offer: validOffer, me: duo.phone.deviceID, keys: keys,
                                                                  exporter: exporter)
        for (i, bytes) in SyncFuzz.mutations(of: validReply, seed: seed + 1, count: 2_000).enumerated() where bytes != validReply {
            do {
                _ = try offer.accept(bytes, keys: keys, exporter: exporter)
                Issue.record("reply mutation \(i) was accepted")
            } catch let error as DeviceSyncError {
                #expect(allowed(error), "reply mutation \(i): \(error)")
            }
        }
        // Nothing above spent the offer: the valid reply still keys a working channel.
        var listener = try offer.accept(validReply, keys: keys, exporter: exporter)
        var connector = connectorSide

        // Frames: each mutation is opened by a fresh copy of the listener, at the counter the frame was sealed at.
        let frame = try connector.seal(kind: Kind.bundle, Self.body("fuzz", 200))
        for (i, bytes) in SyncFuzz.mutations(of: frame, seed: seed + 2, count: 2_000).enumerated() where bytes != frame {
            var copy = listener
            do {
                _ = try copy.open(bytes)
                Issue.record("frame mutation \(i) opened")
            } catch let error as DeviceSyncError {
                #expect(error == .forged, "frame mutation \(i): \(error)")
            }
        }
        #expect(try listener.open(frame).body == Self.body("fuzz", 200))
    }

    // MARK: Redaction

    /// The offer holds a private key and the channel two keys: both print as "‹redacted›", and `dump` shows no field.
    @Test func innerLayerPrintsNothingSecret() throws {
        let offer = try NearbyInner.Offer(me: NearbyDuo.make().mac.deviceID)
        let (_, channel) = try Self.pair()
        let values: [Any] = [offer, channel]
        for value in values {
            var dumped = ""
            dump(value, to: &dumped)
            #expect("\(value)" == "‹redacted›")
            #expect(String(reflecting: value) == "‹redacted›")
            for field in ["privateKey", "sealKey", "openKey", "SymmetricKey", "PrivateKey"] {
                #expect(!dumped.contains(field), "dump shows \(field)")
                #expect(!String(describing: Optional(value)).contains(field))
            }
        }
    }

    /// A longer version-3 offer from the listener reaches the client's version check over a real connection: the client
    /// ends with `.unsupportedVersion(3)`, not `.malformed` or a refused frame. (The listener's reply side can't be shown
    /// the same way: its outcome only says `.failed`, never which error.)
    @Test func clientSeesALongerFutureOfferAsUnsupportedVersion() async throws {
        let duo = NearbyDuo.make()
        let server = try await FutureOfferServer.start(keys: duo.keys, offer: Data([3]) + Data(repeating: 5, count: 2_000))
        defer { server.stop() }
        let error = await DeviceSyncNearbyTests.exchangeError {
            _ = try await NearbyClient.exchange(keys: duo.keys, endpoint: server.endpoint, hello: duo.phoneHello,
                                                outgoing: Data("x".utf8), timeout: Self.patient)
        }
        #expect(error == .unsupportedVersion(3))
    }

    // MARK: Helpers

    /// A listener's and a connector's channel, after an offer, a reply and an accept.
    static func pair(_ duo: NearbyDuo = NearbyDuo.make(), exporter: Data = NearbyPeers.bytes(seed: 1, count: 32)) throws
        -> (listener: NearbyInnerChannel, connector: NearbyInnerChannel) {
        let offer = try NearbyInner.Offer(me: duo.mac.deviceID)
        let (reply, connector) = try NearbyInner.connect(offer: offer.message, me: duo.phone.deviceID, keys: duo.keys,
                                                         exporter: exporter)
        return (try offer.accept(reply, keys: duo.keys, exporter: exporter), connector)
    }

    /// A reply built by hand with CryptoKit, as the brief lays it out, for IDs `connect` won't use.
    static func handMadeReply(to offer: NearbyInner.Offer, listener: SyncDeviceID, connector: SyncDeviceID,
                              keys: NearbySessionKeys, exporter: Data) throws -> Data {
        let listenerPub = Data(offer.message.suffix(1216))
        let info = NearbyInner.info(exporter: exporter, listener: listener, connector: connector, epoch: keys.epoch)
        let sender = try HPKE.Sender(recipientKey: try XWingMLKEM768X25519.PublicKey(rawRepresentation: listenerPub),
                                     ciphersuite: .XWingMLKEM768X25519_SHA256_AES_GCM_256, info: info)
        let enc = Data(sender.encapsulatedKey)
        let mac = Data(HMAC<SHA256>.authenticationCode(for: info + listenerPub + enc, using: keys.innerKey))
        return Data([2]) + connector.bytes + enc + mac
    }

    /// Synthetic bytes standing in for a body.
    static func body(_ tag: String, _ size: Int) -> Data {
        Data("body-\(tag)|".utf8) + Data((0..<size).map { UInt8(truncatingIfNeeded: $0 &* 13 &+ 5) })
    }
}

// MARK: - Fixtures

/// A TLS listener on loopback, keyed like a real one, that writes down what each connection exports once it's ready
/// (nil if the export failed), and then holds the connection.
final class ExporterServer: Sendable {
    private let listener: NWListener
    private let held = Mutex<[NWConnection]>([])
    private let exported = Mutex<[Data?]>([])
    let endpoint: NWEndpoint

    var values: [Data?] { exported.withLock { $0 } }

    private init(listener: NWListener, endpoint: NWEndpoint) {
        self.listener = listener
        self.endpoint = endpoint
    }

    static func start(keys: NearbySessionKeys) async throws -> ExporterServer {
        let parameters = NearbyTLS.parameters(keys)
        parameters.requiredInterfaceType = .loopback
        let listener = try NWListener(using: parameters)
        let queue = DispatchQueue(label: "nearby-tests.exporter-server")
        let box = Mutex<ExporterServer?>(nil)
        listener.newConnectionHandler = { connection in
            guard let server = box.withLock({ $0 }) else { return connection.cancel() }
            server.held.withLock { $0.append(connection) }
            connection.stateUpdateHandler = { [weak connection] state in
                guard case .ready = state, let connection else { return }
                server.exported.withLock { $0.append(NearbyTLS.exporter(connection)) }
            }
            connection.start(queue: queue)
        }
        let port = try await NearbyPeers.startLoopbackListener(listener, queue: queue)
        let server = ExporterServer(listener: listener, endpoint: .hostPort(host: "127.0.0.1", port: port))
        box.withLock { $0 = server }
        return server
    }

    func stop() {
        listener.cancel()
        held.withLock { $0.forEach { $0.cancel() }; $0.removeAll() }
    }
}

/// A TLS listener on loopback, keyed like a real one, that sends `offer` as its first frame on each connection.
final class FutureOfferServer: Sendable {
    private let listener: NWListener
    private let held = Mutex<[NearbyChannel]>([])
    let endpoint: NWEndpoint

    private init(listener: NWListener, endpoint: NWEndpoint) {
        self.listener = listener
        self.endpoint = endpoint
    }

    static func start(keys: NearbySessionKeys, offer: Data) async throws -> FutureOfferServer {
        let parameters = NearbyTLS.parameters(keys)
        parameters.requiredInterfaceType = .loopback
        let listener = try NWListener(using: parameters)
        let queue = DispatchQueue(label: "nearby-tests.future-offer-server")
        let box = Mutex<FutureOfferServer?>(nil)
        listener.newConnectionHandler = { connection in
            guard let server = box.withLock({ $0 }) else { return connection.cancel() }
            let channel = NearbyChannel(connection)
            server.held.withLock { $0.append(channel) }
            connection.stateUpdateHandler = { state in
                guard case .ready = state else { return }
                Task { try? await channel.sendFrame(offer) }
            }
            connection.start(queue: queue)
        }
        let port = try await NearbyPeers.startLoopbackListener(listener, queue: queue)
        let server = FutureOfferServer(listener: listener, endpoint: .hostPort(host: "127.0.0.1", port: port))
        box.withLock { $0 = server }
        return server
    }

    func stop() {
        listener.cancel()
        held.withLock { $0.forEach { $0.close() }; $0.removeAll() }
    }
}
