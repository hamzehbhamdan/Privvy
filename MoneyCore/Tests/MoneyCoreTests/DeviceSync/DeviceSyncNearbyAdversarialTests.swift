import Foundation
import Network
import Synchronization
import Testing
@testable import MoneyCore

/// Nearby under attack, over real loopback TLS-PSK as `DeviceSyncNearbyTests` does (listeners skip Bonjour and bind to
/// loopback only, so nothing touches the network). Every wait is bounded and the suite has a time limit, so a bug
/// shows up as a failure, never a hang.
@Suite(.timeLimit(.minutes(3))) struct DeviceSyncNearbyAdversarialTests {
    typealias Rig = DeviceSyncNearbyTests.Rig
    typealias Outcome = NearbyListener.SessionOutcome
    typealias Kind = NearbyInner.Kind

    static let wait = DeviceSyncNearbyTests.wait
    /// For waits that end as soon as their condition holds, so only a loaded machine ever uses the whole of it.
    static let patient: Duration = .seconds(20)

    // MARK: Foreign and malformed connections

    /// One listener, many hostile connections one after another: each ends the way it should (refused or failed),
    /// nothing is ever delivered, the Mac builds its bundle only for peers that got past `acceptPeer`, and afterwards
    /// the paired phone still syncs.
    @Test func nearbyRefusesEveryMalformedOrForeignConnection() async throws {
        let duo = NearbyDuo.make(withThird: true)
        let acceptedPhone = duo.phone.deviceID
        let rig = try await Rig.start(duo.keys, hello: duo.macHello, outgoing: Data("mac bundle".utf8),
                                      acceptPeer: { $0.deviceID == acceptedPhone })
        defer { rig.listener.stop() }
        let endpoint = rig.endpoint
        let phoneHello = duo.phoneHello
        let wait = Self.wait
        let keys = duo.keys

        struct Case {
            let name: String
            let expect: Outcome
            /// Whether the Mac gets as far as building its bundle for this one (it passed `acceptPeer`).
            let accepted: Bool
            let run: @Sendable () async -> Void
        }

        /// The Mac is there and turns each away (its handshake, or its session after the handshake): `.noAnswer`.
        func exchange(as impostor: NearbySessionKeys, hello: NearbySessionHello) -> @Sendable () async -> Void {
            { let error = await DeviceSyncNearbyTests.exchangeError {
                _ = try await NearbyClient.exchange(keys: impostor, endpoint: endpoint, hello: hello,
                                                    outgoing: Data("impostor bundle".utf8), timeout: wait)
            }
            #expect(error == .noAnswer) }
        }
        /// A keyed session that skips the inner layer: it sends `wire` where the reply goes, and goes away.
        func keyed(sending wire: [Data], then close: Bool = true) -> @Sendable () async -> Void {
            { guard let channel = try? await NearbyPeers.keyedChannel(keys, to: endpoint) else {
                Issue.record("the keyed connection should open")
                return
            }
            for chunk in wire { try? await channel.sendRaw(chunk) }
            if close { channel.close() } else { try? await Task.sleep(for: .milliseconds(200)); channel.close() } }
        }
        /// A keyed session that speaks the inner layer as `me` (its reply's MAC under `innerKeys`, the session's own
        /// unless given), then runs `steps` and goes away.
        func inner(as me: SyncDeviceID = acceptedPhone, innerKeys: NearbySessionKeys? = nil, then close: Bool = true,
                   _ steps: @escaping @Sendable (InnerPeer) async throws -> Void) -> @Sendable () async -> Void {
            { guard let peer = try? await InnerPeer.connect(keys, as: me, to: endpoint, innerKeys: innerKeys) else {
                Issue.record("the inner layer should open")
                return
            }
            try? await steps(peer)
            if close { peer.close() } else { try? await Task.sleep(for: .milliseconds(200)); peer.close() } }
        }
        /// A connection with no TLS at all that sends `wire` and goes away.
        func plain(sending wire: Data) -> @Sendable () async -> Void {
            { guard let channel = try? await NearbyPeers.plainChannel(to: endpoint) else { return }
            try? await channel.sendRaw(wire)
            try? await Task.sleep(for: .milliseconds(50))
            channel.close() }
        }

        let otherGroup = duo.otherGroup().keys
        // One epoch behind: a removed device's keys. Another key and service name, same group.
        let behind = duo.at(epoch: duo.group.epoch - 1, syncKey: NearbyDuo.randomKey()).keys
        let behindSameKey = duo.at(epoch: duo.group.epoch - 1).keys
        #expect(NearbyTLS.endpoint(otherGroup) != NearbyTLS.endpoint(keys))

        /// The right key under another identity: the handshake is refused.
        func wrongIdentity() -> @Sendable () async -> Void {
            { let channel = try? await NearbyPeers.keyedChannel(psk: keys.psk, identity: Data("another-identity".utf8), to: endpoint)
              #expect(channel == nil, "a wrong identity connected")
              channel?.close() }
        }
        /// A version byte of 3 in a hello that is otherwise this phone's.
        var newerHello = phoneHello.encoded()
        newerHello[0] = 3
        /// A group member the listener's `acceptPeer` doesn't let in, and a device that isn't a member.
        let thirdHello = duo.thirdHello
        let strangerHello = NearbySessionHello(deviceID: .random(), engineID: "phone-engine", role: .phone)
        let wrongRoleHello = NearbySessionHello(deviceID: duo.phone.deviceID, engineID: duo.phone.engineID, role: .mac)

        let goodHello = try NearbyPeers.framed(phoneHello.encoded())
        let sayHello: @Sendable (InnerPeer) async throws -> Void = { try await $0.send(Kind.hello, phoneHello.encoded()) }
        let thirdID = duo.third.deviceID
        let cap = NearbyFrame.maxPayloadBytes
        @Sendable func lengthPrefix(_ n: Int) -> Data { Data([UInt8((n >> 24) & 0xFF), UInt8((n >> 16) & 0xFF), UInt8((n >> 8) & 0xFF), UInt8(n & 0xFF)]) }
        let versionThreeHello = newerHello

        let cases: [Case] = [
            Case(name: "another group's keys", expect: .failed, accepted: false,
                 run: exchange(as: otherGroup, hello: phoneHello)),
            Case(name: "one epoch behind, with its own key", expect: .failed, accepted: false,
                 run: exchange(as: behind, hello: phoneHello)),
            Case(name: "one epoch behind, with the same key", expect: .failed, accepted: false,
                 run: exchange(as: behindSameKey, hello: phoneHello)),
            Case(name: "the right key under another identity", expect: .failed, accepted: false, run: wrongIdentity()),
            Case(name: "another member with the right keys", expect: .refused, accepted: false,
                 run: exchange(as: keys, hello: thirdHello)),
            Case(name: "a device that isn't a member, with the right keys", expect: .refused, accepted: false,
                 run: exchange(as: keys, hello: strangerHello)),
            Case(name: "a member's ID with the wrong role", expect: .refused, accepted: false,
                 run: exchange(as: keys, hello: wrongRoleHello)),
            // Skipping the inner layer: whatever comes where the reply goes is refused.
            Case(name: "a hello in the clear where the reply goes", expect: .failed, accepted: false,
                 run: keyed(sending: [goodHello])),
            Case(name: "random bytes the size of a reply", expect: .failed, accepted: false,
                 run: keyed(sending: [lengthPrefix(NearbyInner.replyBytes) + NearbyPeers.bytes(seed: 3, count: NearbyInner.replyBytes)])),
            Case(name: "a reply over its size", expect: .failed, accepted: false,
                 run: keyed(sending: [lengthPrefix(NearbyInner.replyBytes + 1)], then: false)),
            // The inner layer's own refusals.
            Case(name: "a reply under another epoch's inner key", expect: .failed, accepted: false,
                 run: inner(innerKeys: behindSameKey, sayHello)),
            Case(name: "a member's hello under another member's reply", expect: .failed, accepted: false,
                 run: inner(as: thirdID, sayHello)),
            Case(name: "a good hello in the clear after the reply", expect: .failed, accepted: false,
                 run: inner { try await $0.sendRaw(goodHello) }),
            Case(name: "a good hello sealed as a bundle", expect: .failed, accepted: false,
                 run: inner { try await $0.send(Kind.bundle, phoneHello.encoded()) }),
            Case(name: "a good hello with one byte of its frame flipped", expect: .failed, accepted: false,
                 run: inner { peer in
                     var frame = try peer.sealedFrame(Kind.hello, phoneHello.encoded())
                     frame[frame.count - 3] ^= 0x01
                     try await peer.sendRaw(frame)
                 }),
            // The hello itself, sealed.
            Case(name: "another protocol version", expect: .refused, accepted: false,
                 run: inner { try await $0.send(Kind.hello, versionThreeHello) }),
            Case(name: "zero-length hello", expect: .failed, accepted: false,
                 run: inner { try await $0.sendRaw(lengthPrefix(0)) }),
            Case(name: "truncated hello", expect: .failed, accepted: false,
                 run: inner { try await $0.sendRaw(lengthPrefix(100) + Data(repeating: 0x7B, count: 10)) }),
            Case(name: "hello over its size cap", expect: .failed, accepted: false,
                 run: inner(then: false) {
                     try await $0.sendRaw(lengthPrefix(NearbyFrame.maxHelloBytes + NearbyInnerChannel.overhead + 1))
                 }),
            Case(name: "hello of version 2 and then random bytes", expect: .failed, accepted: false,
                 run: inner { try await $0.send(Kind.hello, Data([2]) + NearbyPeers.bytes(seed: 1, count: 299)) }),
            Case(name: "a good hello with a byte after it", expect: .failed, accepted: false,
                 run: inner { try await $0.send(Kind.hello, phoneHello.encoded() + Data([0])) }),
            Case(name: "the old JSON hello", expect: .refused, accepted: false,
                 run: inner { try await $0.send(Kind.hello, Data(#"{"deviceID":"phone-test","role":"phone","protocolVersion":1}"#.utf8)) }),
            Case(name: "hello that is a JSON array", expect: .refused, accepted: false,
                 run: inner { try await $0.send(Kind.hello, Data("[1,2,3]".utf8)) }),
            // After a good hello.
            Case(name: "good hello, then nothing and a close", expect: .failed, accepted: true,
                 run: inner(sayHello)),
            Case(name: "good hello, then the same sealed hello again where the bundle goes", expect: .failed, accepted: true,
                 run: inner { peer in
                     let frame = try peer.sealedFrame(Kind.hello, phoneHello.encoded())
                     try await peer.sendRaw(frame + frame)
                 }),
            Case(name: "good hello, then a bundle with one byte flipped", expect: .failed, accepted: true,
                 run: inner { peer in
                     try await sayHello(peer)
                     var bundle = try peer.sealedFrame(Kind.bundle, Data("phone bundle".utf8))
                     bundle[6] ^= 0x01
                     try await peer.sendRaw(bundle)
                 }),
            Case(name: "good hello, then a bundle in the clear", expect: .failed, accepted: true,
                 run: inner { peer in
                     try await sayHello(peer)
                     try await peer.sendRaw(try NearbyPeers.framed(Data("phone bundle in the clear".utf8)))
                 }),
            Case(name: "good hello, then a bundle length over the cap", expect: .failed, accepted: true,
                 run: inner(then: false) { peer in
                     try await sayHello(peer)
                     try await peer.sendRaw(lengthPrefix(cap + 1))
                 }),
            Case(name: "good hello, then a length of 0xDEADBEEF", expect: .failed, accepted: true,
                 run: inner(then: false) { peer in
                     try await sayHello(peer)
                     try await peer.sendRaw(Data([0xDE, 0xAD, 0xBE, 0xEF]))
                 }),
            Case(name: "good hello, then a truncated bundle", expect: .failed, accepted: true,
                 run: inner { peer in
                     try await sayHello(peer)
                     try await peer.sendRaw(lengthPrefix(1_000) + Data(repeating: 1, count: 10))
                 }),
            Case(name: "no TLS: random bytes", expect: .failed, accepted: false,
                 run: plain(sending: NearbyPeers.bytes(seed: 2, count: 4_096))),
            Case(name: "no TLS: an HTTP request", expect: .failed, accepted: false,
                 run: plain(sending: Data("GET / HTTP/1.1\r\nHost: localhost\r\n\r\n".utf8))),
            Case(name: "no TLS: well-formed frames in the clear", expect: .failed, accepted: false,
                 run: plain(sending: goodHello + (try NearbyPeers.framed(Data("phone bundle".utf8))))),
            Case(name: "no TLS: connects and leaves", expect: .failed, accepted: false,
                 run: plain(sending: Data())),
        ]

        var acceptedSoFar = 0
        for (index, hostile) in cases.enumerated() {
            await hostile.run()
            if hostile.accepted { acceptedSoFar += 1 }
            let ends = await rig.outcomes.wait(for: index + 1, within: Self.patient)
            #expect(ends.count == index + 1, "\(hostile.name): the session never ended")
            if ends.count > index {
                #expect(ends[index] == hostile.expect, "\(hostile.name): ended \(ends[index]), expected \(hostile.expect)")
            }
            #expect(rig.inbox.all.isEmpty, "\(hostile.name): something was delivered")
            // The Mac builds its bundle only for a peer that `acceptPeer` let in (and not always then: a peer that goes
            // away at once ends its session first).
            #expect(rig.outgoingCalls.value <= acceptedSoFar, "\(hostile.name): the Mac built a bundle for a refused peer")
        }
        #expect(await Self.eventually { rig.listener.sessionCount == 0 })

        // The paired phone still gets through, and its bundle is the only thing ever delivered.
        let (macSide, data) = try await NearbyClient.exchange(keys: duo.keys, endpoint: rig.endpoint, hello: duo.phoneHello,
                                                              outgoing: Data("phone bundle".utf8), timeout: Self.patient)
        #expect(macSide == duo.macHello)
        #expect(data == Data("mac bundle".utf8))
        #expect(await Self.eventually { rig.inbox.all.count == 1 })
        #expect(rig.inbox.all.map(\.data) == [Data("phone bundle".utf8)])
        #expect(rig.outcomes.all.last == .delivered)
    }

    /// An empty bundle frame is a whole frame, so it is delivered as empty bytes; the codec, which the app runs
    /// everything through before merging, refuses it.
    @Test func emptyBundleFrameIsDeliveredEmptyAndTheCodecRefusesIt() async throws {
        let duo = NearbyDuo.make()
        let rig = try await Rig.start(duo.keys, hello: duo.macHello, outgoing: Data("mac bundle".utf8))
        defer { rig.listener.stop() }

        let peer = try await InnerPeer.connect(duo.keys, as: duo.phone.deviceID, to: rig.endpoint)
        defer { peer.close() }
        try await peer.send(Kind.hello, duo.phoneHello.encoded())
        try await peer.send(Kind.bundle, Data())
        let hello = try await peer.receive()
        #expect(hello.kind == Kind.hello && hello.body == duo.macHello.encoded())
        #expect(try await peer.receive().kind == Kind.bundle)
        #expect(await rig.outcomes.wait(for: 1, within: Self.patient) == [.delivered])
        #expect(rig.inbox.all.map(\.data) == [Data()])
        #expect(throws: DeviceSyncError.malformed) { try DeviceSyncCodec.decode(Data()) }
    }

    // MARK: Replay

    /// A recorded session is no use later: its bytes replayed at the listener fail the handshake (fresh ephemeral keys
    /// every session), so nothing is delivered twice and the Mac builds nothing; the Mac's recorded replies played back
    /// at a phone fail too, before the phone sends its bundle.
    @Test func replayedSessionIsRefusedByBothSides() async throws {
        let duo = NearbyDuo.make()
        let rig = try await Rig.start(duo.keys, hello: duo.macHello, outgoing: Data("mac bundle".utf8))
        defer { rig.listener.stop() }
        let tap = try await TapProxy.start(upstream: rig.endpoint)
        defer { tap.stop() }

        let (hello, data) = try await NearbyClient.exchange(keys: duo.keys, endpoint: tap.endpoint, hello: duo.phoneHello,
                                                            outgoing: Data("phone bundle".utf8), timeout: Self.patient)
        #expect(hello == duo.macHello)
        #expect(data == Data("mac bundle".utf8))
        #expect(await rig.outcomes.wait(for: 1, within: Self.patient) == [.delivered])
        #expect(await Self.eventually { rig.inbox.all.count == 1 })
        let recordedUp = tap.clientToServer
        let recordedDown = tap.serverToClient
        #expect(recordedUp.count > 64 && recordedDown.count > 64)

        // The phone's whole side, byte for byte, in a new session.
        let replayer = try await NearbyPeers.plainChannel(to: rig.endpoint)
        defer { replayer.close() }
        try? await replayer.sendRaw(recordedUp)
        #expect(await rig.outcomes.wait(for: 2, within: Self.patient) == [.delivered, .failed])
        #expect(rig.inbox.all.count == 1, "a replayed session was delivered")
        #expect(rig.outgoingCalls.value == 1, "the Mac built a bundle for a replayed session")

        // The same bytes sent a second time, and at once on a fresh connection that is already past TCP.
        for round in 3...4 {
            let again = try await NearbyPeers.plainChannel(to: rig.endpoint)
            defer { again.close() }
            try? await again.sendRaw(recordedUp)
            #expect(await rig.outcomes.wait(for: round, within: Self.patient).count == round)
        }
        #expect(rig.inbox.all.count == 1)
        #expect(rig.outgoingCalls.value == 1)

        // The Mac's side replayed at a phone: no handshake completes, and the phone never sends anything real.
        let fakeMac = try await ReplayServer.start(replaying: recordedDown)
        defer { fakeMac.stop() }
        let error = await DeviceSyncNearbyTests.exchangeError {
            _ = try await NearbyClient.exchange(keys: duo.keys, endpoint: fakeMac.endpoint, hello: duo.phoneHello,
                                                outgoing: Data("phone bundle 2".utf8), timeout: .seconds(4))
        }
        #expect(error == .connectionFailed || error == .timedOut || error == .noAnswer,
                "the replayed Mac was believed: \(String(describing: error))")
    }

    // MARK: Slow and flooding clients

    /// A client that starts a handshake and stops is dropped at the 5 s handshake deadline, and its slot comes back.
    @Test func slowHandshakeIsDroppedAtTheDeadline() async throws {
        let duo = NearbyDuo.make()
        let rig = try await Rig.start(duo.keys, hello: duo.macHello, outgoing: Data("mac bundle".utf8),
                                      sessionTimeout: .seconds(60))
        defer { rig.listener.stop() }
        #expect(NearbyListener.defaultHandshakeTimeout == .seconds(5))

        // Three bytes of a TLS record header, then silence. The clock starts before the connection is opened: the
        // listener's deadline starts at accept, so load in the steps below can only make `held` longer, never shorter.
        let started = ContinuousClock.now
        let slow = try await NearbyPeers.plainChannel(to: rig.endpoint)
        defer { slow.close() }
        try await slow.sendRaw(Data([0x16, 0x03, 0x01]))
        #expect(await Self.eventually { rig.listener.sessionCount == 1 })
        #expect(await rig.outcomes.wait(for: 1, within: Self.patient) == [.failed])
        let held = ContinuousClock.now - started
        // Not dropped early (that would be a different bug: sessions that die before the deadline), and then freed.
        #expect(held >= .seconds(4), "the slow client was dropped after only \(held)")
        #expect(await Self.eventually { rig.listener.sessionCount == 0 })
        #expect(rig.outgoingCalls.value == 0)
    }

    /// 20 idle sockets and a few stalled handshakes at once, far over the 8 slots: the slot count never passes 8, the
    /// oldest unauthenticated connection makes room each time, and the paired phone gets in while the flood is still
    /// holding every slot (the handshake deadline is 30 s here, so only eviction can have made room).
    @Test func nearbyRecoversFromSlowAndFloodingClients() async throws {
        let duo = NearbyDuo.make()
        let rig = try await Rig.start(duo.keys, hello: duo.macHello, outgoing: Data("mac bundle".utf8),
                                      sessionTimeout: .seconds(60), handshakeTimeout: .seconds(30))
        defer { rig.listener.stop() }

        let flood = 20
        let queue = DispatchQueue(label: "nearby-adversarial.flood")
        let idlers = (0..<flood).map { _ in NWConnection(to: rig.endpoint, using: .tcp) }
        defer { idlers.forEach { $0.cancel() } }

        let peak = Mutex(0)
        let listener = rig.listener
        let sampler = Task {
            while !Task.isCancelled {
                let n = listener.sessionCount
                peak.withLock { $0 = max($0, n) }
                try? await Task.sleep(for: .milliseconds(2))
            }
        }
        defer { sampler.cancel() }

        idlers.forEach { $0.start(queue: queue) }
        #expect(await Self.eventually(within: Self.patient) { rig.listener.sessionCount == NearbyListener.maxSessions })
        // Half-open handshakes join the flood.
        var stalled: [NearbyChannel] = []
        defer { stalled.forEach { $0.close() } }
        for _ in 0..<4 {
            let channel = try await NearbyPeers.plainChannel(to: rig.endpoint)
            try await channel.sendRaw(Data([0x16, 0x03, 0x01, 0x00]))
            stalled.append(channel)
        }

        let (hello, _) = try await NearbyClient.exchange(keys: duo.keys, endpoint: rig.endpoint, hello: duo.phoneHello,
                                                         outgoing: Data("phone bundle".utf8), timeout: Self.patient)
        #expect(hello == duo.macHello)
        #expect(await Self.eventually(within: Self.patient) { rig.inbox.all.count == 1 })
        #expect(rig.inbox.all.first?.data == Data("phone bundle".utf8))
        #expect(peak.withLock { $0 } <= NearbyListener.maxSessions, "\(peak.withLock { $0 }) sessions were open at once")

        // The flood goes away: every slot comes back, and the listener serves again.
        idlers.forEach { $0.cancel() }
        stalled.forEach { $0.close() }
        #expect(await Self.eventually(within: Self.patient) { rig.listener.sessionCount == 0 })
        let (again, _) = try await NearbyClient.exchange(keys: duo.keys, endpoint: rig.endpoint, hello: duo.phoneHello,
                                                         outgoing: Data("phone bundle 2".utf8), timeout: Self.patient)
        #expect(again == duo.macHello)
        #expect(await Self.eventually { rig.inbox.all.count == 2 })
        sampler.cancel()
        #expect(peak.withLock { $0 } <= NearbyListener.maxSessions)
    }

    /// Eight sessions that `acceptPeer` let in can't be evicted, so a ninth connection is turned away; once they go
    /// (the phones hang up here; a stalled one is ended by the session timeout, which `DeviceSyncNearbyTests` covers),
    /// the ninth is let in. Only the paired phone can hold a slot like this.
    @Test func ninthConnectionWaitsForASlotThatAnAcceptedSessionHolds() async throws {
        let duo = NearbyDuo.make()
        let rig = try await Rig.start(duo.keys, hello: duo.macHello, outgoing: Data("mac bundle".utf8),
                                      sessionTimeout: .seconds(120))
        defer { rig.listener.stop() }

        // Eight exchanges that say hello and then never send their bundle.
        var holders: [InnerPeer] = []
        defer { holders.forEach { $0.close() } }
        for _ in 0..<NearbyListener.maxSessions {
            let peer = try await InnerPeer.connect(duo.keys, as: duo.phone.deviceID, to: rig.endpoint)
            try await peer.send(Kind.hello, duo.phoneHello.encoded())
            holders.append(peer)
        }
        #expect(await Self.eventually(within: Self.patient) { rig.outgoingCalls.value == NearbyListener.maxSessions })
        #expect(rig.listener.sessionCount == NearbyListener.maxSessions)

        let error = await DeviceSyncNearbyTests.exchangeError {
            _ = try await NearbyClient.exchange(keys: duo.keys, endpoint: rig.endpoint, hello: duo.phoneHello,
                                                outgoing: Data("ninth".utf8), timeout: .seconds(2))
        }
        #expect(error == .connectionFailed || error == .timedOut || error == .noAnswer)
        #expect(rig.inbox.all.isEmpty)
        #expect(rig.listener.sessionCount == NearbyListener.maxSessions, "an accepted session was evicted")

        // The phones hang up: all eight end as failures and free their slots, and then the ninth goes through.
        holders.forEach { $0.close() }
        let ends = await rig.outcomes.wait(for: NearbyListener.maxSessions, within: Self.patient)
        #expect(ends.count == NearbyListener.maxSessions)
        #expect(ends.allSatisfy { $0 == .failed })
        #expect(await Self.eventually(within: Self.patient) { rig.listener.sessionCount == 0 })
        let (hello, _) = try await NearbyClient.exchange(keys: duo.keys, endpoint: rig.endpoint, hello: duo.phoneHello,
                                                         outgoing: Data("tenth".utf8), timeout: Self.patient)
        #expect(hello == duo.macHello)
        #expect(await Self.eventually { rig.inbox.all.count == 1 })
        #expect(rig.inbox.all.first?.data == Data("tenth".utf8))
    }

    // MARK: Cancelled and restarted mid-transfer

    /// A client that goes away halfway through its bundle delivers nothing, however it goes: closing the socket, or
    /// cancelling the task that runs the exchange (then the bundle is either whole or not delivered at all).
    @Test func clientCancellingMidTransferDeliversNothing() async throws {
        let duo = NearbyDuo.make()
        let rig = try await Rig.start(duo.keys, hello: duo.macHello, outgoing: Data("mac bundle".utf8),
                                      sessionTimeout: .seconds(30))
        defer { rig.listener.stop() }

        // Half of a 2 MB sealed bundle frame, then the socket closes.
        let half = try await InnerPeer.connect(duo.keys, as: duo.phone.deviceID, to: rig.endpoint)
        try await half.send(Kind.hello, duo.phoneHello.encoded())
        let bundle = try half.sealedFrame(Kind.bundle, DeviceSyncNearbyTests.fakeBundle("half", size: 2_000_000))
        try await half.sendRaw(bundle.prefix(bundle.count / 2))
        #expect(await Self.eventually { rig.outgoingCalls.value == 1 })
        half.close()
        #expect(await rig.outcomes.wait(for: 1, within: Self.patient) == [.failed])
        #expect(rig.inbox.all.isEmpty)

        // The exchange cancelled while it runs: 48 MiB, so it is usually still going when the cancel lands.
        let big = Data(repeating: 0x5A, count: 48 * 1024 * 1024)
        let endpoint = rig.endpoint
        let task = Task { try await NearbyClient.exchange(keys: duo.keys, endpoint: endpoint, hello: duo.phoneHello,
                                                          outgoing: big, timeout: Self.patient) }
        #expect(await Self.eventually(within: Self.patient) { rig.outgoingCalls.value == 2 })
        task.cancel()
        let result = await task.result
        _ = result  // Either way is allowed: it may have finished before the cancel landed.
        #expect(await Self.eventually(within: Self.patient) { rig.listener.sessionCount == 0 })
        let delivered = rig.inbox.all
        #expect(delivered.count <= 1)
        if let only = delivered.first { #expect(only.data == big, "a partial bundle was delivered") }

        // And the listener is none the worse.
        let (hello, _) = try await NearbyClient.exchange(keys: duo.keys, endpoint: rig.endpoint, hello: duo.phoneHello,
                                                         outgoing: Data("after".utf8), timeout: Self.patient)
        #expect(hello == duo.macHello)
        #expect(await Self.eventually { rig.inbox.all.last?.data == Data("after".utf8) })
    }

    /// The listener restarted (or stopped and started) while a bundle is half received delivers nothing of it; the
    /// new listener, on a new port, serves the paired phone.
    @Test func listenerRestartingMidTransferDeliversNothing() async throws {
        let duo = NearbyDuo.make()
        let rig = try await Rig.start(duo.keys, hello: duo.macHello, outgoing: Data("mac bundle".utf8),
                                      sessionTimeout: .seconds(30))
        defer { rig.listener.stop() }
        let plain = DeviceSyncNearbyTests.fakeBundle("restart", size: 2_000_000)

        var endpoint = rig.endpoint
        for (round, stopFirst) in [false, true].enumerated() {
            let peer = try await InnerPeer.connect(duo.keys, as: duo.phone.deviceID, to: endpoint)
            defer { peer.close() }
            try await peer.send(Kind.hello, duo.phoneHello.encoded())
            let bundle = try peer.sealedFrame(Kind.bundle, plain)
            try await peer.sendRaw(bundle.prefix(bundle.count / 2))
            #expect(await Self.eventually { rig.outgoingCalls.value == 2 * round + 1 })

            if stopFirst { rig.listener.stop() }
            let port = try await rig.listener.start(advertise: false)
            endpoint = .hostPort(host: "127.0.0.1", port: port)
            // What is left of the bundle goes nowhere: the old session was dropped.
            try? await peer.sendRaw(bundle.suffix(from: bundle.count / 2))
            #expect(await rig.outcomes.wait(for: 2 * round + 1, within: Self.patient).last == .failed, "round \(round)")
            #expect(rig.inbox.all.count == round, "round \(round): a half bundle was delivered")

            let (hello, _) = try await NearbyClient.exchange(keys: duo.keys, endpoint: endpoint,
                                                             hello: duo.phoneHello, outgoing: Data("round \(round)".utf8),
                                                             timeout: Self.patient)
            #expect(hello == duo.macHello)
            #expect(await Self.eventually { rig.inbox.all.count == round + 1 }, "round \(round)")
            #expect(rig.inbox.all.last?.data == Data("round \(round)".utf8))
            #expect(await rig.outcomes.wait(for: 2 * round + 2, within: Self.patient).last == .delivered)
        }
    }

    // MARK: Size

    /// A real iPhone bundle with 50,000 transactions crosses a loopback session in both directions and decodes to the
    /// same data (the exchange is bounded by the 64 MiB frame cap; this bundle is a fraction of it).
    @Test func nearbyCarriesFiftyThousandTransactions() async throws {
        let item = Item(id: "plaid-big", institutionName: "Test Bank")
        let account = Account(id: "acct-big", itemID: item.id, name: "Test Checking", kind: .depository)
        let merchants = ["Test Coffee", "Test Grocer", "Test Books", "Test Gym", "Test Cinema", "Test Fuel"]
        var generator = SplitMix64(seed: 50_000)
        let transactions = (0..<50_000).map { i in
            Transaction(id: "txn-big-\(i)-\(UInt16.random(in: 0...UInt16.max, using: &generator))", accountID: account.id,
                        day: DayKey(2024 + i % 3, 1 + i % 12, 1 + i % 28), amountCents: Cents(100 + i % 9_000),
                        name: "\(merchants[i % merchants.count]) #\(i)")
        }
        let payload = BackupPayload(exportedAt: Date(timeIntervalSince1970: 1_800_000_000), items: [item],
                                    accounts: [account], transactions: transactions)
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let phoneBundle = DeviceSyncBundle.make(payload: payload, state: DeviceSyncState(deviceID: "phone-test", role: .phone),
                                                extras: [:], now: now)
        let phoneBytes = try DeviceSyncCodec.encode(phoneBundle)
        #expect(phoneBundle.bank.transactions.count == 50_000)
        #expect(phoneBytes.count < NearbyFrame.maxPayloadBytes)

        let macBundle = DeviceSyncBundle.make(payload: BackupPayload(exportedAt: now), state: DeviceSyncState(deviceID: "mac-test", role: .mac),
                                              extras: [:], now: now)
        let macBytes = try DeviceSyncCodec.encode(macBundle)

        let duo = NearbyDuo.make()
        let rig = try await Rig.start(duo.keys, hello: duo.macHello, outgoing: macBytes, sessionTimeout: .seconds(60))
        defer { rig.listener.stop() }
        let (hello, reply) = try await NearbyClient.exchange(keys: duo.keys, endpoint: rig.endpoint, hello: duo.phoneHello,
                                                             outgoing: phoneBytes, timeout: .seconds(90))
        #expect(hello == duo.macHello)
        #expect(reply == macBytes)
        #expect(await rig.outcomes.wait(for: 1, within: .seconds(60)) == [.delivered])

        let received = try #require(rig.inbox.all.first)
        #expect(received.hello == duo.phoneHello)
        #expect(received.data == phoneBytes)
        let decoded = try DeviceSyncCodec.decode(received.data)
        #expect(decoded.bank.transactions.count == 50_000)
        #expect(decoded.bank == phoneBundle.bank)
        #expect(decoded.deviceID == "phone-test")
    }

    // MARK: QR codes

    /// A QR string is trusted only if it is exactly a well-formed pairing. Table first (each of these must be
    /// refused), then a seeded fuzz: mutated and random strings must never crash, only ever throw `.malformed`, and
    /// whatever does parse must be a pairing that survives its own round trip.
    @Test func qrParsingRejectsEveryMalformedCode() throws {
        let pairing = NearbyPairing(macDeviceID: "mac-test", serviceName: "Finances-abc123", key: Data(repeating: 0x42, count: 32))
        let valid = pairing.qrString
        let body = String(valid.dropFirst("FINSYNC1:".count))
        func code(_ json: String) -> String { "FINSYNC1:" + DeviceSyncNearbyTests.base64url(Data(json.utf8)) }
        let key = Data(repeating: 0x42, count: 32).base64EncodedString()
        func json(_ fields: String) -> String { "{\(fields)}" }
        let id = #""macDeviceID":"mac-test""#, name = #""serviceName":"Finances-abc123""#, keyField = #""key":"\#(key)""#

        let malformed: [(String, String)] = [
            ("empty", ""),
            ("prefix only", "FINSYNC1:"),
            ("wrong version", "FINSYNC2:" + body),
            ("lowercase prefix", "finsync1:" + body),
            ("no prefix", body),
            ("prefix twice", "FINSYNC1:FINSYNC1:" + body),
            ("space inside the prefix", "FINSYNC1 :" + body),
            ("padding kept", "FINSYNC1:" + body + "=="),
            ("standard base64 alphabet", "FINSYNC1:" + Data(json(id + "," + name + "," + keyField).utf8).base64EncodedString() + "+/"),
            ("not base64", "FINSYNC1:!!!not-base64!!!"),
            ("emoji body", "FINSYNC1:\u{1F4B8}\u{1F4B8}\u{1F4B8}\u{1F4B8}"),
            ("combining mark", "FINSYNC1:\u{0301}AAAA"),
            ("NUL in the body", "FINSYNC1:AAAA\u{0}AAAA"),
            ("one char of body", "FINSYNC1:A"),
            ("body of one more than a multiple of 4", "FINSYNC1:" + body + "A"),
            ("bad JSON", "FINSYNC1:" + DeviceSyncNearbyTests.base64url(Data("not json".utf8))),
            ("truncated JSON", code(String(json(id + "," + name + "," + keyField).dropLast()))),
            ("JSON array", code("[1,2,3]")),
            ("JSON null", code("null")),
            ("JSON string", code(#""hello""#)),
            ("no fields", code("{}")),
            ("missing key", code(json(id + "," + name))),
            ("missing service name", code(json(id + "," + keyField))),
            ("missing Mac ID", code(json(name + "," + keyField))),
            ("only the Mac ID", code(json(id))),
            ("key a number", code(json(id + "," + name + #","key":42"#))),
            ("key null", code(json(id + "," + name + #","key":null"#))),
            ("key not base64", code(json(id + "," + name + #","key":"%%%""#))),
            ("key an array of bytes", code(json(id + "," + name + #","key":[1,2,3]"#))),
            ("Mac ID a number", code(json(#""macDeviceID":7,"# + name + "," + keyField))),
            ("service name null", code(json(id + #","serviceName":null,"# + keyField))),
            ("31-byte key", code(json(id + "," + name + #","key":"\#(Data(repeating: 1, count: 31).base64EncodedString())""#))),
            ("33-byte key", code(json(id + "," + name + #","key":"\#(Data(repeating: 1, count: 33).base64EncodedString())""#))),
            ("empty key", code(json(id + "," + name + #","key":"""#))),
            ("empty Mac ID", code(json(#""macDeviceID":"","# + name + "," + keyField))),
            ("empty service name", code(json(id + #","serviceName":"","# + keyField))),
            ("over 4 KB with a valid pairing inside", code(json(#""macDeviceID":"\#(String(repeating: "m", count: 5_000))","# + name + "," + keyField))),
            ("over 4 KB of body", "FINSYNC1:" + String(repeating: "A", count: 10_000)),
            ("over 4 KB of whitespace after a valid code", valid + String(repeating: " ", count: 5_000)),
            ("a valid code with text after it", valid + "!"),
            ("a valid code with a space inside", String(valid.prefix(20)) + " " + String(valid.dropFirst(20))),
            ("two valid codes", valid + valid),
        ]
        for (label, text) in malformed {
            #expect(throws: DeviceSyncError.malformed, "\(label)") { try NearbyPairing(qrString: text) }
        }

        // Well-formed codes pair: with surrounding whitespace, with extra fields (ignored), with a UUID or non-ASCII ID.
        #expect(try NearbyPairing(qrString: "\n" + valid + "\r\n ") == pairing)
        let extra = try NearbyPairing(qrString: code(json(id + "," + name + "," + keyField + #","version":2,"note":"extra","nested":{"a":[1,2]}"#)))
        #expect(extra == pairing)
        for macID in ["6F1C2B7E-3D4A-4E58-9B0C-2A7D5E8F1A34", "mac-ünï-☃", "a", String(repeating: "x", count: 1_000)] {
            let p = NearbyPairing.generate(macDeviceID: macID)
            #expect(try NearbyPairing(qrString: p.qrString) == p, "Mac ID \(macID.prefix(12))")
        }

        // The 4 KB cap is on the whole text: the largest code that fits pairs, the first that doesn't is refused.
        var fits: NearbyPairing?, tooBig: NearbyPairing?
        for length in 2_000...4_000 {
            let candidate = NearbyPairing(macDeviceID: String(repeating: "m", count: length), serviceName: "Finances-abc123",
                                          key: Data(repeating: 1, count: 32))
            let size = candidate.qrString.utf8.count
            if size <= NearbyPairing.maxQRBytes { fits = candidate } else { tooBig = candidate; break }
        }
        #expect(try NearbyPairing(qrString: try #require(fits).qrString) == fits)
        #expect(try #require(fits).qrString.utf8.count > NearbyPairing.maxQRBytes - 4)
        #expect(throws: DeviceSyncError.malformed) { try NearbyPairing(qrString: try #require(tooBig).qrString) }

        // Seeded fuzz.
        let seed: UInt64 = 0x51C0DE
        var generator = SplitMix64(seed: seed)
        let alphabet = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_=+/:{}[]\"\\ \n\u{0}\u{1F4B8}\u{301}é")
        var parsed = 0
        let iterations = ProcessInfo.processInfo.environment["DEVICESYNC_SOAK"] == "1" ? 200_000 : 10_000
        for iteration in 0..<iterations {
            var text = Array(valid)
            switch Int.random(in: 0..<8, using: &generator) {
            case 0: if !text.isEmpty { text.remove(at: Int.random(in: 0..<text.count, using: &generator)) }
            case 1: text.insert(alphabet.randomElement(using: &generator)!, at: Int.random(in: 0...text.count, using: &generator))
            case 2: if !text.isEmpty { text[Int.random(in: 0..<text.count, using: &generator)] = alphabet.randomElement(using: &generator)! }
            case 3: text = Array(text.prefix(Int.random(in: 0...text.count, using: &generator)))
            case 4: text = Array(text.suffix(Int.random(in: 0...text.count, using: &generator)))
            case 5: text += Array(text.prefix(Int.random(in: 0...text.count, using: &generator)))
            case 6:
                let count = Int.random(in: 0...200, using: &generator)
                text = Array("FINSYNC1:") + (0..<count).map { _ in alphabet.randomElement(using: &generator)! }
            default:
                let count = Int.random(in: 0...300, using: &generator)
                text = (0..<count).map { _ in Character(UnicodeScalar(UInt32.random(in: 0...0x2FFF, using: &generator)) ?? " ") }
            }
            let candidate = String(text)
            do {
                let p = try NearbyPairing(qrString: candidate)
                parsed += 1
                #expect(p.key.count == NearbyPairing.keyByteCount && !p.macDeviceID.isEmpty && !p.serviceName.isEmpty,
                        "seed \(seed), iteration \(iteration): a pairing with a bad shape parsed")
                #expect(try NearbyPairing(qrString: p.qrString) == p, "seed \(seed), iteration \(iteration): no round trip")
            } catch DeviceSyncError.malformed {
                // Refused, as it should be.
            } catch {
                Issue.record("seed \(seed), iteration \(iteration): threw \(error), not .malformed")
            }
        }
        // Some of the mutations leave a valid code (a no-op swap, whitespace), but most do not.
        #expect(parsed < iterations / 2, "seed \(seed): \(parsed) of \(iterations) mutated codes parsed")
    }

    // MARK: Helpers

    static func eventually(within limit: Duration = patient, _ condition: () -> Bool) async -> Bool {
        await DeviceSyncNearbyTests.eventually(within: limit, condition)
    }
}
