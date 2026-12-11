import CryptoKit
import Foundation
import Network
import Synchronization
import Testing
@testable import MoneyCore

/// The one-time join over a real direct connection: TLS 1.2 ECDHE-PSK keyed with `derive(secret, .joinTLS)`, on
/// loopback only. Listeners skip Bonjour (`start(advertise: false)`) and bind to the loopback interface, so nothing
/// here touches the network. The showing device's monotonic clock is the test's own, so expiry never waits on real
/// time, and every wait is bounded, so a stall fails its test instead of holding up the run.
@Suite(.timeLimit(.minutes(2))) struct DeviceSyncJoinLinkTests {
    typealias Device = DeviceSyncJoinTests.Device
    typealias Ending = Result<JoinResult, DeviceSyncError>
    typealias Report = Result<JoinResult, any Error>

    /// Long enough for anything that takes milliseconds on an idle machine to finish on a loaded one.
    static let wait: Duration = .seconds(30)

    static func offer(for device: Device) -> JoinOffer {
        JoinOffer(deviceID: device.id, now: DeviceSyncJoinTests.t0, uptime: DeviceSyncJoinTests.u0)
    }

    // MARK: Joining

    @Test func joinOverLoopbackScannerLeads() async throws {
        // The iPhone is main and scans; the Mac shows its code and joins.
        let phone = try Device("Jordan's iPhone", .phone, leads: true)
        let mac = try Device("Jordan's MacBook Pro", .mac, leads: false)
        let offer = Self.offer(for: mac)
        let shown = try await Shown.start(mac.side, offer: offer)
        defer { shown.listener.stop() }

        let scanned = await Self.scan(try DeviceSyncJoinTests.scanned(offer), at: shown.endpoint, as: phone.side)

        guard case .added(let added) = try scanned.get() else { Issue.record("The iPhone didn't add the Mac"); return }
        #expect(DeviceSyncJoinTests.sameDevice(added, mac.me))
        #expect(phone.asked.count == 1 && mac.asked.isEmpty)
        let reports = await shown.reports.wait(for: 1)
        guard reports.count == 1, case .success(.joined(let joined)) = reports[0] else {
            Issue.record("The Mac didn't report one join (\(reports.count) reports)")
            return
        }
        let main = try #require(phone.group)
        #expect(joined == main && joined.syncKey == main.syncKey && joined.epoch == 2 && joined.mainID == phone.id)
        #expect(Set(joined.members.map(\.deviceID)) == [phone.id, mac.id])
        #expect(offer.code == nil)
    }

    @Test func joinOverLoopbackShowerLeads() async throws {
        // The Mac is main and shows its code; the iPhone scans and joins.
        let mac = try Device("Jordan's MacBook Pro", .mac, leads: true)
        let phone = try Device("Jordan's iPhone", .phone, leads: false)
        let offer = Self.offer(for: mac)
        let shown = try await Shown.start(mac.side, offer: offer)
        defer { shown.listener.stop() }

        let scanned = await Self.scan(try DeviceSyncJoinTests.scanned(offer), at: shown.endpoint, as: phone.side)

        guard case .joined(let joined) = try scanned.get() else { Issue.record("The iPhone didn't join"); return }
        let reports = await shown.reports.wait(for: 1)
        guard reports.count == 1, case .success(.added(let added)) = reports[0] else {
            Issue.record("The Mac didn't report one added device (\(reports.count) reports)")
            return
        }
        #expect(DeviceSyncJoinTests.sameDevice(added, phone.me))
        #expect(mac.asked.count == 1 && phone.asked.isEmpty)
        let main = try #require(mac.group)
        #expect(joined == main && joined.syncKey == main.syncKey && joined.epoch == 2 && joined.mainID == mac.id)
        #expect(Set(joined.members.map(\.deviceID)) == [phone.id, mac.id])
    }

    // MARK: One code, one join

    @Test func secondScannerGetsCodeUsed() async throws {
        let mac = try Device("Jordan's MacBook Pro", .mac, leads: true)
        let phone = try Device("Jordan's iPhone", .phone, leads: false)
        let other = try Device("Someone's iPhone", .phone, leads: false)
        let offer = Self.offer(for: mac)
        let code = try DeviceSyncJoinTests.scanned(offer)
        let shown = try await Shown.start(mac.side, offer: offer)
        defer { shown.listener.stop() }
        guard case .joined = try await Self.scan(code, at: shown.endpoint, as: phone.side).get() else {
            Issue.record("The first scan didn't join")
            return
        }
        #expect(await shown.reports.wait(for: 1).count == 1)

        // The same code after the join: the Mac still answers until the code expires, and says it was used.
        #expect(shown.listener.isListening)
        #expect(await Self.scan(code, at: shown.endpoint, as: other.side) == .failure(.codeUsed))

        // Nobody was asked about the second scanner, nothing more was reported, and the group is as the join left it.
        #expect(await shown.settled())
        #expect(mac.asked.count == 1 && other.asked.isEmpty)
        #expect(shown.reports.all.count == 1)
        #expect(mac.group?.members.count == 2 && mac.group?.member(other.id) == nil)

        // At expiry it stops answering, and reports nothing more.
        shown.uptime.advance(by: .seconds(120))
        #expect(await Self.eventually { !shown.listener.isListening })
        #expect(shown.reports.all.count == 1)
    }

    /// Final review, I6: a code spent by a join that didn't go through (Cancel at "Add?") is spent all the same. The
    /// listener answers the next scanner "already used" until the code expires, and only that: nobody is asked about
    /// it, nothing more is reported, and the group stays as it was. The controller keeps such a listener running when
    /// the join ends (`DeviceSyncController.keepAnsweringUsed`).
    @Test func secondScannerAfterADeclinedJoinGetsCodeUsed() async throws {
        let mac = try Device("Jordan's MacBook Pro", .mac, leads: true, answer: false)
        let phone = try Device("Jordan's iPhone", .phone, leads: false)
        let other = try Device("Someone's iPhone", .phone, leads: false)
        let offer = Self.offer(for: mac)
        let code = try DeviceSyncJoinTests.scanned(offer)
        let shown = try await Shown.start(mac.side, offer: offer)
        defer { shown.listener.stop() }
        #expect(await Self.scan(code, at: shown.endpoint, as: phone.side) == .failure(.cancelled))
        let reports = await shown.reports.wait(for: 1)
        #expect(reports.count == 1 && Self.error(reports.first) == .cancelled)

        #expect(shown.listener.isListening)
        #expect(await Self.scan(code, at: shown.endpoint, as: other.side) == .failure(.codeUsed))
        #expect(await shown.settled())
        #expect(mac.asked.count == 1 && other.asked.isEmpty)
        #expect(shown.reports.all.count == 1)
        #expect(mac.group?.members.count == 1)

        shown.uptime.advance(by: .seconds(120))
        #expect(await Self.eventually { !shown.listener.isListening })
        #expect(shown.reports.all.count == 1)
    }

    @Test func scannerDuringAJoinWaitsItsTurnThenHearsUsed() async throws {
        // The Mac is main and shows; it's asking "Add?" about the first scanner when a second one connects.
        let mac = try Device("Jordan's MacBook Pro", .mac, leads: true)
        let phone = try Device("Jordan's iPhone", .phone, leads: false)
        let other = try Device("Someone's iPhone", .phone, leads: false)
        let asked = Counter(), gate = Gate()
        let side = JoinSide(identity: mac.identity, me: mac.me, mayLead: true,
                            confirm: { _ in
                                asked.increment()
                                await gate.wait()
                                return true
                            },
                            welcome: { try mac.welcome($0) })
        let offer = Self.offer(for: mac)
        let code = try DeviceSyncJoinTests.scanned(offer)
        let shown = try await Shown.start(side, offer: offer)
        defer { shown.listener.stop() }

        let first = Task { await Self.scan(code, at: shown.endpoint, as: phone.side) }
        #expect(await Self.eventually { asked.value == 1 })
        let secondDone = Gate()
        let second = Task {
            let ending = await Self.scan(code, at: shown.endpoint, as: other.side)
            secondDone.open()
            return ending
        }
        #expect(await Self.eventually { shown.listener.openConnections == 2 })

        // One session at a time: while the Mac is still asking about the first, the second isn't answered.
        try await Task.sleep(for: .milliseconds(300))
        #expect(!secondDone.isOpen)

        gate.open()
        guard case .joined = try await first.value.get() else { Issue.record("The first scan didn't join"); return }
        #expect(await second.value == .failure(.codeUsed))
        #expect(asked.value == 1)
        #expect(await shown.reports.wait(for: 1).count == 1)
        #expect(await shown.settled())
        #expect(shown.reports.all.count == 1)
    }

    @Test func wrongSecretCannotConnectNorSpend() async throws {
        let phone = try Device("Jordan's iPhone", .phone, leads: true)
        let mac = try Device("Jordan's MacBook Pro", .mac, leads: false)
        let offer = Self.offer(for: mac)
        let code = try DeviceSyncJoinTests.scanned(offer)
        let shown = try await Shown.start(mac.side, offer: offer)
        defer { shown.listener.stop() }

        // The same code with another secret: its TLS key is wrong, so the handshake fails and nothing more happens.
        let wrong = try JoinCode(deviceID: code.deviceID, serviceName: code.serviceName,
                                 secret: SymmetricKey(size: .bits256), expires: code.expires)
        let refused = await Self.scan(wrong, at: shown.endpoint, as: phone.side)
        #expect(refused == .failure(.noAnswer) || refused == .failure(.connectionFailed))
        #expect(await shown.settled())
        #expect(offer.code != nil, "A connection that failed its handshake spent the code")
        #expect(shown.reports.all.isEmpty && phone.asked.isEmpty && mac.asked.isEmpty)
        #expect(phone.group?.members.count == 1)

        // The real code still joins.
        guard case .added = try await Self.scan(code, at: shown.endpoint, as: phone.side).get() else {
            Issue.record("The real code didn't join after a wrong one")
            return
        }
        let reports = await shown.reports.wait(for: 1)
        guard reports.count == 1, case .success(.joined(let joined)) = reports[0] else {
            Issue.record("The Mac didn't report one join (\(reports.count) reports)")
            return
        }
        #expect(joined == phone.group)
        #expect(offer.code == nil)
    }

    /// Pins the wire contract: the TLS key is HKDF-SHA256(secret, "finsync/v2/join-tls", 32 bytes) used as is, the
    /// identity is "finsync-join-v2", and only the forward-secret suite gets a session. The clients are built by hand,
    /// apart from `NearbyTLS`.
    @Test func joinTLSKeyIdentityAndSuiteArePinned() async throws {
        let mac = try Device("Jordan's MacBook Pro", .mac, leads: true)
        let offer = Self.offer(for: mac)
        let code = try DeviceSyncJoinTests.scanned(offer)
        let shown = try await Shown.start(mac.side, offer: offer)
        defer { shown.listener.stop() }
        let identity = "finsync-join-v2"
        #expect(NearbyTLS.joinIdentity == Data(identity.utf8))
        let secret = code.secret.withUnsafeBytes { Data($0) }
        let derived = HKDF<SHA256>.deriveKey(inputKeyMaterial: code.secret, info: Data("finsync/v2/join-tls".utf8),
                                             outputByteCount: 32).withUnsafeBytes { Data($0) }
        func client(_ psk: Data, _ identity: String, _ suite: UInt16) -> NearbyChannel {
            NearbyChannel(NWConnection(to: shown.endpoint, using: DeviceSyncNearbyTests.pskParameters(
                psk: psk, identity: identity, suite: suite)))
        }

        // The raw secret, or the right key under another identity: no handshake.
        let raw = client(secret, identity, DeviceSyncNearbyTests.ecdhePSKSuite)
        defer { raw.close() }
        await #expect(throws: DeviceSyncError.connectionFailed) { try await raw.open() }
        let renamed = client(derived, "finsync-join-v1", DeviceSyncNearbyTests.ecdhePSKSuite)
        defer { renamed.close() }
        await #expect(throws: DeviceSyncError.connectionFailed) { try await renamed.open() }

        // The right key on a suite without forward secrecy: dropped before any session, so the code isn't spent.
        let plain = client(derived, identity, DeviceSyncNearbyTests.plainPSKSuite)
        defer { plain.close() }
        if (try? await plain.open()) != nil {
            await #expect(throws: DeviceSyncError.connectionFailed) { _ = try await plain.receiveFrame() }
        }
        #expect(await shown.settled())
        #expect(offer.code != nil && shown.reports.all.isEmpty)

        // The right key on the forward-secret suite: the Mac's session starts, spending the code, with its `open`.
        let good = client(derived, identity, DeviceSyncNearbyTests.ecdhePSKSuite)
        defer { good.close() }
        try await good.open()
        #expect(try JoinProtocol.decode(try await good.receiveFrame()) == .open(showerLeads: true))
        #expect(offer.code == nil)
    }

    // MARK: Expiry and stopping

    @Test func expiredOfferRefuses() async throws {
        let mac = try Device("Jordan's MacBook Pro", .mac, leads: true)
        let phone = try Device("Jordan's iPhone", .phone, leads: false)
        let before = try #require(mac.group)
        let offer = Self.offer(for: mac)
        let code = try DeviceSyncJoinTests.scanned(offer)
        let shown = try await Shown.start(mac.side, offer: offer)
        defer { shown.listener.stop() }

        // Past the code's 2 minutes on the Mac's own clock.
        shown.uptime.advance(by: .seconds(120))
        let late = await Self.scan(code, at: shown.endpoint, as: phone.side)
        // Told "expired" if the Mac answered before it noticed, or nothing there to finish a join with if it had.
        let refusals: [Ending] = [.failure(.codeExpired), .failure(.connectionFailed), .failure(.noAnswer),
                                  .failure(.timedOut)]
        #expect(refusals.contains(late))

        // The listener stopped at expiry and said so, once.
        let reports = await shown.reports.wait(for: 1)
        #expect(reports.count == 1 && Self.error(reports.first) == .codeExpired)
        #expect(await Self.eventually { !shown.listener.isListening && shown.listener.openConnections == 0 })

        // A scan now finds nothing to join; nobody was asked, and the Mac's group is as it was.
        #expect(refusals.contains(await Self.scan(code, at: shown.endpoint, as: phone.side)))
        #expect(mac.asked.isEmpty)
        #expect(mac.group == before && mac.group?.syncKey == before.syncKey)
        #expect(offer.code == nil && shown.reports.all.count == 1)
    }

    @Test func expiryWithNoScanEndsTheListener() async throws {
        let mac = try Device("Jordan's MacBook Pro", .mac, leads: true)
        let offer = Self.offer(for: mac)
        let shown = try await Shown.start(mac.side, offer: offer)
        defer { shown.listener.stop() }

        // Nobody scans. Just short of 2 minutes it still listens; at 2 minutes it stops by itself and says why.
        shown.uptime.advance(by: .seconds(118))
        #expect(shown.listener.isListening && shown.reports.all.isEmpty)
        shown.uptime.advance(by: .seconds(1))
        let reports = await shown.reports.wait(for: 1)
        #expect(reports.count == 1 && Self.error(reports.first) == .codeExpired)
        #expect(!shown.listener.isListening && offer.code == nil)
    }

    @Test func joinUnderWayAtExpiryRunsToItsEnd() async throws {
        // The Mac is main and shows; the iPhone's scan spent the code, and the Mac is still asking "Add?" when the
        // code's 2 minutes are up.
        let mac = try Device("Jordan's MacBook Pro", .mac, leads: true)
        let phone = try Device("Jordan's iPhone", .phone, leads: false)
        let asked = Counter(), gate = Gate()
        let side = JoinSide(identity: mac.identity, me: mac.me, mayLead: true,
                            confirm: { _ in
                                asked.increment()
                                await gate.wait()
                                return true
                            },
                            welcome: { try mac.welcome($0) })
        let offer = Self.offer(for: mac)
        let code = try DeviceSyncJoinTests.scanned(offer)
        let shown = try await Shown.start(side, offer: offer)
        defer { shown.listener.stop() }
        let scanning = Task { await Self.scan(code, at: shown.endpoint, as: phone.side) }
        #expect(await Self.eventually { asked.value == 1 })

        // Expiry stops the listening, not the join it already let in.
        shown.uptime.advance(by: .seconds(120))
        #expect(await Self.eventually { !shown.listener.isListening })
        #expect(shown.listener.openConnections == 1 && shown.reports.all.isEmpty)

        gate.open()
        guard case .joined(let joined) = try await scanning.value.get() else {
            Issue.record("The join under way didn't finish")
            return
        }
        #expect(joined == mac.group)
        let reports = await shown.reports.wait(for: 1)
        guard reports.count == 1, case .success(.added(let added)) = reports[0] else {
            Issue.record("The Mac didn't report the device it added (\(reports.count) reports)")
            return
        }
        #expect(DeviceSyncJoinTests.sameDevice(added, phone.me))
        #expect(await shown.settled())
    }

    @Test func stopEndsEverythingAndReportsOnce() async throws {
        // The Mac is main and shows; it's asking "Add?" when it stops showing the code.
        let mac = try Device("Jordan's MacBook Pro", .mac, leads: true)
        let phone = try Device("Jordan's iPhone", .phone, leads: false)
        let asked = Counter(), answered = Counter(), gate = Gate()
        let side = JoinSide(identity: mac.identity, me: mac.me, mayLead: true,
                            confirm: { _ in
                                asked.increment()
                                await gate.wait()
                                answered.increment()
                                return !Task.isCancelled
                            },
                            welcome: { try mac.welcome($0) })
        let offer = Self.offer(for: mac)
        let code = try DeviceSyncJoinTests.scanned(offer)
        let shown = try await Shown.start(side, offer: offer)
        let scanning = Task { await Self.scan(code, at: shown.endpoint, as: phone.side) }
        #expect(await Self.eventually { asked.value == 1 })

        shown.listener.stop()

        // The iPhone hears its connection close and ends then; the question is withdrawn.
        #expect(await scanning.value == .failure(.noAnswer))
        #expect(await Self.eventually { answered.value == 1 })
        // Everything is released, and the one report says it was stopped.
        #expect(!shown.listener.isListening && shown.listener.openConnections == 0)
        let reports = await shown.reports.wait(for: 1)
        #expect(reports.count == 1)
        if case .failure(let error)? = reports.first { #expect(error is CancellationError) }
        // Nothing listens any more (another test's listener may have taken the port since), and the Mac's group is as
        // it was.
        let after = await Self.scan(code, at: shown.endpoint, as: phone.side)
        #expect([.failure(.connectionFailed), .failure(.noAnswer), .failure(.timedOut)].contains(after))
        #expect(mac.group?.members.count == 1 && shown.reports.all.count == 1)
    }

    // MARK: Dropped connections

    @Test func clientEndsWhenTheLeaderHangsUpWithoutARefusal() async throws {
        // The Mac is main and shows, but making the welcome fails there. It sends no refusal: it only closes the
        // connection.
        let mac = try Device("Jordan's MacBook Pro", .mac, leads: true)
        let phone = try Device("Jordan's iPhone", .phone, leads: false)
        let side = JoinSide(identity: mac.identity, me: mac.me, mayLead: true, confirm: { _ in true },
                            welcome: { _ in throw DeviceSyncError.notInGroup })
        let offer = Self.offer(for: mac)
        let code = try DeviceSyncJoinTests.scanned(offer)
        let shown = try await Shown.start(side, offer: offer)
        defer { shown.listener.stop() }

        // With its usual 150 s, the iPhone still ends as soon as the connection closes: the Mac was there, and didn't
        // answer.
        let phoneSide = phone.side, endpoint = shown.endpoint
        let ended = await Self.within(Self.wait) {
            do {
                return .success(try await JoinClient.run(code: code, endpoint: endpoint, side: phoneSide))
            } catch {
                return .failure(error as? DeviceSyncError ?? .malformed)
            }
        }
        #expect(ended == .failure(.noAnswer))
        let reports = await shown.reports.wait(for: 1)
        #expect(reports.count == 1 && Self.error(reports.first) == .notInGroup)
        #expect(mac.group?.members.count == 1)
    }

    @Test func idleConnectionsDontHoldUpTheJoin() async throws {
        // Each connection may take a minute over its handshake here, so the iPhone gets in only if handshakes run side
        // by side and the oldest unfinished one makes room.
        let mac = try Device("Jordan's MacBook Pro", .mac, leads: true)
        let phone = try Device("Jordan's iPhone", .phone, leads: false)
        let offer = Self.offer(for: mac)
        let shown = try await Shown.start(mac.side, offer: offer, handshakeTimeout: .seconds(60))
        defer { shown.listener.stop() }
        let queue = DispatchQueue(label: "join-link-tests.idle")
        let idle = (0..<(JoinListener.maxConnections + 2)).map { _ in
            let connection = NWConnection(to: shown.endpoint, using: .tcp)
            connection.start(queue: queue)
            return connection
        }
        defer { idle.forEach { $0.cancel() } }
        #expect(await Self.eventually { shown.listener.openConnections == JoinListener.maxConnections })

        let scanned = await Self.scan(try DeviceSyncJoinTests.scanned(offer), at: shown.endpoint, as: phone.side)

        guard case .joined = try scanned.get() else { Issue.record("The iPhone didn't join past idle sockets"); return }
        #expect(shown.listener.openConnections <= JoinListener.maxConnections)
    }

    @Test func scannerWaitsForASlowConnectionPastFiveSeconds() async throws {
        // Finding the Mac and connecting can take seconds over peer-to-peer Wi-Fi. Here the way there holds the
        // connection 6 s, past 5 s, before the Mac sees it. The iPhone's connect budget is Nearby's 20 s, so it still
        // joins, and the Mac's own 5 s for the handshake runs from when it accepts.
        let mac = try Device("Jordan's MacBook Pro", .mac, leads: true)
        let phone = try Device("Jordan's iPhone", .phone, leads: false)
        let offer = Self.offer(for: mac)
        let shown = try await Shown.start(mac.side, offer: offer)
        defer { shown.listener.stop() }
        let slow = try await TapProxy.start(upstream: shown.endpoint, holdFor: .seconds(6))
        defer { slow.stop() }
        #expect(JoinClient.openTimeout == NearbyChannel.defaultOpenTimeout)

        let scanned = await Self.scan(try DeviceSyncJoinTests.scanned(offer), at: slow.endpoint, as: phone.side)

        guard case .joined(let joined) = try scanned.get() else { Issue.record("The iPhone didn't join"); return }
        #expect(joined == mac.group)
        #expect(await shown.reports.wait(for: 1).count == 1)
    }

    /// How the leader's connection fails right as its welcome goes out.
    enum Drop: String, CaseIterable, Sendable, CustomTestStringConvertible {
        /// It saved the group, then went away before a byte of the welcome left: the app was killed then.
        case beforeSending
        /// It sent the welcome and dropped the connection at once (a reset, not a goodbye): it may or may not arrive.
        case rightAfterSending

        var testDescription: String { rawValue }
    }

    /// Passes a join's messages through, except the welcome, which it drops as `drop` says.
    struct DroppingChannel: JoinChannel {
        let inner: NWJoinChannel
        let drop: Drop

        func send(_ d: Data) async throws {
            guard case .welcome? = try? JoinProtocol.decode(d) else { return try await inner.send(d) }
            switch drop {
            case .beforeSending:
                inner.channel.connection.forceCancel()
                throw DeviceSyncError.connectionFailed
            case .rightAfterSending:
                try await inner.send(d)
                inner.channel.connection.forceCancel()
            }
        }

        func receive(maxBytes: Int) async throws -> Data {
            try await inner.receive(maxBytes: maxBytes)
        }
    }

    /// Review Focus 3: the main saves the group before its welcome leaves, so however the connection drops then, the
    /// device that joins holds the main's group or none, never one the main lacks.
    @Test(arguments: Drop.allCases) func joinDroppedAfterWelcomeLeavesMainConsistent(_ drop: Drop) async throws {
        // The iPhone is main and scans; the Mac shows and is the guest.
        let phone = try Device("Jordan's iPhone", .phone, leads: true)
        let mac = try Device("Jordan's MacBook Pro", .mac, leads: false)
        let offer = Self.offer(for: mac)
        let shown = try await Shown.start(mac.side, offer: offer)
        defer { shown.listener.stop() }

        let scanned = await Self.scan(try DeviceSyncJoinTests.scanned(offer), at: shown.endpoint, as: phone.side,
                                      wrap: { DroppingChannel(inner: $0, drop: drop) })

        // The main saved the group with the Mac in it, whatever became of the welcome.
        let main = try #require(phone.group)
        #expect(main.epoch == 2 && main.member(mac.id) != nil && phone.asked.count == 1)
        // The iPhone ends as its connection did: gone before the welcome left, or done once it was sent.
        switch (drop, scanned) {
        case (.beforeSending, .failure(.noAnswer)), (.rightAfterSending, .success(.added)): break
        default: Issue.record("The iPhone's join didn't end as its dropped connection should have")
        }

        // The Mac holds that same group, or none.
        let reports = await shown.reports.wait(for: 1)
        #expect(reports.count == 1)
        switch reports.first {
        case .success(.joined(let joined))?:
            #expect(drop == .rightAfterSending, "A welcome that never left was opened")
            #expect(joined == main && joined.syncKey == main.syncKey && joined.epoch == main.epoch)
        case .success(.added)?:
            Issue.record("The Mac is the guest here: it can't add anyone")
        case .failure?:
            break
        case nil:
            Issue.record("The Mac never reported how its join ended")
        }
    }
}

// MARK: - Fixtures

extension DeviceSyncJoinLinkTests {
    /// The showing device's monotonic clock, moved only by the test.
    final class Uptime: Sendable {
        private let value = Mutex(DeviceSyncJoinTests.u0 + .seconds(1))
        var now: Duration { value.withLock { $0 } }
        func advance(by d: Duration) { value.withLock { $0 += d } }
    }

    /// What a listener reported through `onResult`, in order.
    final class Reports: Sendable {
        private let items = Mutex<[Report]>([])
        func add(_ r: Report) { items.withLock { $0.append(r) } }
        var all: [Report] { items.withLock { $0 } }

        /// Waits, up to the tests' usual wait, until there are `count`, and returns them all.
        func wait(for count: Int) async -> [Report] {
            _ = await DeviceSyncJoinLinkTests.eventually { all.count >= count }
            return all
        }
    }

    /// A device showing its code: its listener on loopback, where to reach it, its clock and what it reported.
    struct Shown {
        let listener: JoinListener
        let endpoint: NWEndpoint
        let reports: Reports
        let uptime: Uptime

        static func start(_ side: JoinSide, offer: JoinOffer,
                          handshakeTimeout: Duration = JoinListener.defaultHandshakeTimeout) async throws -> Shown {
            let reports = Reports(), uptime = Uptime()
            let listener = JoinListener(offer: offer, side: side, uptime: { uptime.now }, onResult: { reports.add($0) },
                                        handshakeTimeout: handshakeTimeout,
                                        sessionTimeout: DeviceSyncJoinLinkTests.wait)
            let port = try await listener.start(advertise: false)
            return Shown(listener: listener, endpoint: .hostPort(host: "127.0.0.1", port: port), reports: reports,
                         uptime: uptime)
        }

        /// Waits until no connection is open: every connection the listener took has ended.
        func settled() async -> Bool {
            await DeviceSyncJoinLinkTests.eventually { listener.openConnections == 0 }
        }
    }

    final class Counter: Sendable {
        private let count = Mutex(0)
        func increment() { count.withLock { $0 += 1 } }
        var value: Int { count.withLock { $0 } }
    }

    /// Holds callers until it's opened, never longer than the tests' usual wait, and lets a cancelled caller go.
    final class Gate: Sendable {
        private let opened = Mutex(false)
        func open() { opened.withLock { $0 = true } }
        var isOpen: Bool { opened.withLock { $0 } }

        func wait() async {
            let deadline = ContinuousClock.now + DeviceSyncJoinLinkTests.wait
            while !isOpen, !Task.isCancelled, ContinuousClock.now < deadline {
                try? await Task.sleep(for: .milliseconds(10))
            }
        }
    }

    /// Scans `code` at `endpoint` as `side`, giving up after the tests' usual wait.
    static func scan(_ code: JoinCode, at endpoint: NWEndpoint, as side: JoinSide,
                     wrap: @escaping @Sendable (NWJoinChannel) -> any JoinChannel = { $0 }) async -> Ending {
        do {
            return .success(try await JoinClient.run(code: code, endpoint: endpoint, side: side, timeout: wait,
                                                     wrap: wrap))
        } catch let error as DeviceSyncError {
            return .failure(error)
        } catch {
            Issue.record(error, "A join ended with an error that isn't a DeviceSyncError")
            return .failure(.malformed)
        }
    }

    /// `work`'s ending, or nil if it hasn't ended within `limit` (it's cancelled then).
    static func within(_ limit: Duration, _ work: @escaping @Sendable () async -> Ending) async -> Ending? {
        await withTaskGroup(of: Ending?.self) { group in
            group.addTask { await work() }
            group.addTask {
                try? await Task.sleep(for: limit)
                return nil
            }
            let first = await group.next() ?? nil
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

    /// The `DeviceSyncError` a report failed with, if it did.
    static func error(_ report: Report?) -> DeviceSyncError? {
        guard case .failure(let error)? = report else { return nil }
        return error as? DeviceSyncError
    }
}
