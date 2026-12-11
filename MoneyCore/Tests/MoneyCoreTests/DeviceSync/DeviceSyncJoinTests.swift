import CryptoKit
import Foundation
import Synchronization
import Testing
@testable import MoneyCore

/// The one-time join: the `FINSYNC2:` code, the offer that lets it be spent once, and the protocol that gives a new
/// device the group over a connection both ends opened with that code. Only the showing device judges expiry, by its own
/// monotonic clock. "Main" is a role (`mayLead`), never a platform. A join that stalls fails its test instead of holding
/// up the run.
@Suite(.timeLimit(.minutes(1))) struct DeviceSyncJoinTests {
    static let t0 = Date(timeIntervalSince1970: 1_800_000_000)
    /// The showing device's uptime when it made its offer.
    static let u0 = Duration.seconds(86_400)

    // MARK: Devices

    /// A device in a join: its identity and the member it joins as and, on a main, its signer and the group it keeps.
    final class Device: Sendable {
        struct State {
            var group: SyncGroup?
            /// Whom the person was asked about ("Add '<name>'?").
            var asked: [SyncMember] = []
        }

        let identity: DeviceIdentity
        let me: SyncMember
        let signer: MainSigner?
        /// What the person answers when asked.
        let answer: Bool
        private let state: Mutex<State>

        /// A main (`leads`) has its group from the start, as after turning sync on; any other device has none. A new
        /// identity and engine ID unless given.
        init(_ name: String, _ role: DeviceRole, leads: Bool, answer: Bool = true, identity given: DeviceIdentity? = nil,
             engineID: String? = nil) throws {
            let identity = try given ?? DeviceIdentity.make()
            let me = SyncMember(deviceID: identity.deviceID, engineID: engineID ?? UUID().uuidString, name: name,
                                role: role, publicKey: identity.publicKey, joinedAt: DeviceSyncJoinTests.t0)
            self.identity = identity
            self.me = me
            self.answer = answer
            if leads {
                let signer = try MainSigner.make()
                self.signer = signer
                state = Mutex(State(group: try SyncGroup.create(me: me, signer: signer, now: DeviceSyncJoinTests.t0).0))
            } else {
                signer = nil
                state = Mutex(State())
            }
        }

        var id: SyncDeviceID { identity.deviceID }
        var group: SyncGroup? { state.withLock { $0.group } }
        var asked: [SyncMember] { state.withLock { $0.asked } }

        /// Its side of a join: it may lead when it's a main.
        var side: JoinSide {
            JoinSide(identity: identity, me: me, mayLead: signer != nil,
                     confirm: { [self] member in
                         state.withLock { $0.asked.append(member) }
                         return answer
                     },
                     welcome: { [self] member in try welcome(member) })
        }

        /// What a main does on Add: the next epoch with `member` in it, joined now, saved before the welcome goes out.
        func welcome(_ member: SyncMember) throws -> JoinWelcome {
            guard let signer, let current = group else { throw DeviceSyncError.notInGroup }
            let now = DeviceSyncJoinTests.t0 + 60
            let joined = SyncMember(deviceID: member.deviceID, engineID: member.engineID, name: member.name,
                                    role: member.role, publicKey: member.publicKey, joinedAt: now)
            let (next, record) = try current.adding(joined, signer: signer, now: now)
            state.withLock { $0.group = next }
            return JoinWelcome(mainKey: signer.publicKey, record: record)
        }
    }

    /// Something an `alter` closure notes as messages pass.
    final class Noted<Value: Sendable>: Sendable {
        private let value: Mutex<Value>
        init(_ initial: Value) { value = Mutex(initial) }
        var current: Value { value.withLock { $0 } }
        func set(_ newValue: Value) { value.withLock { $0 = newValue } }
    }

    typealias Ending = Result<JoinResult, DeviceSyncError>

    /// The code as the scanning device reads it off the screen.
    static func scanned(_ offer: JoinOffer) throws -> JoinCode {
        try JoinCode.parse(try #require(offer.code).text)
    }

    /// One join over a pair of in-memory channels: `shower` shows `offer`, spending it at `uptime`, and `scanner` scans
    /// `code`. `alter` sees (and may change) every message on its way. Each end closes once its side is done, as a real
    /// connection does.
    static func join(shower: Device, offer: JoinOffer, uptime: Duration = u0 + .seconds(5), scanner: Device,
                     code: JoinCode, alter: @escaping @Sendable (Data) -> Data = { $0 }) async
        -> (shower: Ending, scanner: Ending) {
        let (a, b) = MemoryJoinChannel.pair(alter: alter)
        let showing = shower.side, scanning = scanner.side
        async let shown = ending(a) { try await JoinDriver.shower(showing, offer: offer, channel: a, uptime: { uptime }) }
        async let read = ending(b) { try await JoinDriver.scanner(scanning, code: code, channel: b) }
        return await (shown, read)
    }

    static func ending(_ channel: MemoryJoinChannel, _ run: () async throws -> JoinResult) async -> Ending {
        let ending: Ending
        do {
            ending = .success(try await run())
        } catch let error as DeviceSyncError {
            ending = .failure(error)
        } catch {
            Issue.record(error, "A join ended with an error that isn't a DeviceSyncError")
            ending = .failure(.malformed)
        }
        await channel.close()
        return ending
    }

    /// The same device, whenever it joined.
    static func sameDevice(_ a: SyncMember, _ b: SyncMember) -> Bool {
        a.deviceID == b.deviceID && a.engineID == b.engineID && a.name == b.name && a.role == b.role
            && a.publicKey == b.publicKey
    }

    static func base64url(_ data: Data) -> String {
        data.base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    // MARK: Known answer

    @Test func joinCodeKnownAnswer() throws {
        let code = try JoinCode(deviceID: SyncDeviceID(bytes: Data(0..<16)), serviceName: "ABCDEFGHJKMN",
                                secret: SymmetricKey(data: Data(repeating: 0x20, count: 32)),
                                expires: Date(timeIntervalSince1970: 1_800_000_000))
        #expect(code.text == "FINSYNC2:AgABAgMEBQYHCAkKCwwNDg8MQUJDREVGR0hKS01OICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICBrSdIA")
        #expect(code.payload.count == 66)
        #expect(try JoinCode.parse(code.text) == code)
    }

    // MARK: Parsing the code

    @Test func legacyCodeIsRefusedAsOlderVersion() {
        let texts = ["FINSYNC1:", "FINSYNC1:eyJrZXkiOiJBQUFBIn0", "FINSYNC1:" + String(repeating: "A", count: 300),
                     "FINSYNC1:not base64 at all!", JoinCode.legacyPrefix + "AgABAgMEBQYHCAkKCwwNDg8"]
        for text in texts {
            #expect(throws: DeviceSyncError.unsupportedVersion(1)) { try JoinCode.parse(text) }
        }
    }

    @Test func codeOverFourKBIsRefusedBeforeDecoding() throws {
        // At the cap the text is read: a legacy code of 4,096 bytes is still known for one.
        let atCap = JoinCode.legacyPrefix + String(repeating: "A", count: JoinCode.maxTextBytes - 9)
        #expect(atCap.utf8.count == 4_096)
        #expect(throws: DeviceSyncError.unsupportedVersion(1)) { try JoinCode.parse(atCap) }
        // One byte over is refused before anything else, the legacy prefix included.
        #expect(throws: DeviceSyncError.malformed) { try JoinCode.parse(atCap + "A") }

        // A real code made 4,097 bytes long, and one over the cap only in bytes (three-byte characters).
        let code = try #require(JoinOffer(deviceID: .random(), now: Self.t0, uptime: Self.u0).code)
        let long = code.text + String(repeating: "A", count: 4_097 - code.text.utf8.count)
        let wide = JoinCode.prefix + String(repeating: "€", count: 1_363)
        #expect(long.utf8.count == 4_097 && wide.utf8.count == 4_098 && wide.count < 4_096)
        #expect(throws: DeviceSyncError.malformed) { try JoinCode.parse(long) }
        #expect(throws: DeviceSyncError.malformed) { try JoinCode.parse(wide) }
    }

    @Test func codeWithPaddingOrBadBase64IsRefused() throws {
        // 0xFB and 0xFF bytes put both of base64url's own characters, - and _, into the text.
        let code = try JoinCode(deviceID: SyncDeviceID(bytes: Data(repeating: 0xFB, count: 16)),
                                serviceName: "ABCDEFGHJKMN", secret: SymmetricKey(data: Data(repeating: 0xFF, count: 32)),
                                expires: Self.t0)
        let text = code.text
        #expect(text.contains("-") && text.contains("_"))
        #expect(try JoinCode.parse(text) == code)

        let body = String(text.dropFirst(JoinCode.prefix.count))
        let bad = [
            // Padding, and standard base64's own characters.
            text + "=", text + "==", text + "===",
            text.replacingOccurrences(of: "-", with: "+"), text.replacingOccurrences(of: "_", with: "/"),
            JoinCode.prefix + Data(base64URLBody: body).base64EncodedString(),
            // Characters base64 doesn't have, and spaces.
            String(text.dropLast()) + "!", String(text.dropLast()) + "é", text + " ", " " + text, text + "\n",
            JoinCode.prefix + " " + body,
            // A length that isn't whole bytes, and a short one.
            text + "A", String(text.dropLast()), String(text.dropLast(4)),
            // No payload, another prefix, or none.
            JoinCode.prefix, "finsync2:" + body, "FINSYNC2" + body, body, "",
        ]
        for b in bad {
            #expect(throws: DeviceSyncError.malformed, "\(b)") { try JoinCode.parse(b) }
        }
        // A newer prefix is a newer version, never "not a pairing code".
        #expect(throws: DeviceSyncError.unsupportedVersion(3)) { try JoinCode.parse("FINSYNC3:" + body) }
    }

    @Test func codePayloadIsStrict() throws {
        let id = Data(0..<16)
        func text(version: UInt8 = 2, id: Data = Data(0..<16), name: Data = Data("ABCDEFGHJKMN".utf8),
                  secret: Data = Data(repeating: 0x20, count: 32), tail: Data = Data()) -> String {
            var w = SyncWireWriter()
            w.u8(version)
            w.fixed(id, count: id.count)
            w.short(name, max: 255)
            w.fixed(secret, count: secret.count)
            w.u32(1_800_000_000)
            return JoinCode.prefix + DeviceSyncJoinTests.base64url(w.data + tail)
        }
        #expect(try JoinCode.parse(text()).serviceName == "ABCDEFGHJKMN")
        #expect(try JoinCode.parse(text()).expires == Self.t0)

        let bad = [
            // A version other than 2 under FINSYNC2: refused whole (a newer code would have a new prefix).
            text(version: 1), text(version: 3), text(version: 0),
            // A short device ID or secret, trailing bytes.
            text(id: Data(0..<15)), text(secret: Data(count: 31)), text(tail: Data([0])), text(tail: Data(count: 40)),
            // A service name that isn't 12 characters of Crockford's base32, or is over the field's cap.
            text(name: Data("abcdefghjkmn".utf8)), text(name: Data("ABCDEFGHJKMO".utf8)),
            text(name: Data("ABCDEFGHJKM".utf8)), text(name: Data("ABCDEFGHJKMNP".utf8)), text(name: Data()),
            text(name: Data(repeating: 0x41, count: 33)), text(name: Data([0xFF] + Array("BCDEFGHJKMN".utf8))),
        ]
        for b in bad {
            #expect(throws: DeviceSyncError.malformed, "\(b)") { try JoinCode.parse(b) }
        }

        // The public init refuses what it couldn't write.
        let deviceID = try SyncDeviceID(bytes: id)
        #expect(throws: DeviceSyncError.malformed) {
            try JoinCode(deviceID: deviceID, serviceName: "Finances-abc", secret: SymmetricKey(size: .bits256),
                         expires: Self.t0)
        }
        #expect(throws: DeviceSyncError.malformed) {
            try JoinCode(deviceID: deviceID, serviceName: "ABCDEFGHJKMN", secret: SymmetricKey(size: .bits128),
                         expires: Self.t0)
        }
        // Times are whole seconds within what the layout carries (1970…2106), never refused: only the showing
        // device's own clock judges expiry.
        func expiring(_ date: Date) throws -> Date {
            try JoinCode(deviceID: deviceID, serviceName: "ABCDEFGHJKMN", secret: SymmetricKey(size: .bits256),
                         expires: date).expires
        }
        #expect(try expiring(Self.t0 + 0.75) == Self.t0)
        #expect(try expiring(.distantPast) == Date(timeIntervalSince1970: 0))
        #expect(try expiring(.distantFuture) == Date(timeIntervalSince1970: TimeInterval(UInt32.max)))
    }

    // MARK: The offer

    @Test func joinCodeWorksOnce() throws {
        let offer = JoinOffer(deviceID: .random(), now: Self.t0, uptime: Self.u0)
        let code = try #require(offer.code)
        #expect(code.expires == Self.t0 + 120)
        #expect(SyncGroup.isServiceName(Data(code.serviceName.utf8)))

        #expect(offer.spend(uptime: Self.u0 + .seconds(1)) == .fresh(code.secret))
        #expect(offer.spend(uptime: Self.u0 + .seconds(2)) == .used)
        #expect(offer.spend(uptime: Self.u0 + .seconds(3)) == .used)
        #expect(offer.code == nil)

        // Every offer is new: its own secret and its own service name.
        let other = try #require(JoinOffer(deviceID: code.deviceID, now: Self.t0, uptime: Self.u0).code)
        #expect(other.secret != code.secret && other.serviceName != code.serviceName)
    }

    @Test func offerExpiresByMonotonicClock() throws {
        // The wall clock may be right, decades behind or far ahead: only the uptime decides.
        let clocks = [Self.t0, Date(timeIntervalSince1970: 0), Self.t0 - 86_400 * 365 * 20, Self.t0 + 86_400 * 365 * 3,
                      .distantPast, .distantFuture]
        for now in clocks {
            let fresh = JoinOffer(deviceID: .random(), now: now, uptime: Self.u0)
            #expect(fresh.secondsLeft(uptime: Self.u0) == 120)
            #expect(fresh.secondsLeft(uptime: Self.u0 + .milliseconds(119_500)) == 1)
            #expect(fresh.tlsKey(uptime: Self.u0 + .seconds(119)) != nil)
            let code = try #require(fresh.code)
            #expect(fresh.spend(uptime: Self.u0 + .seconds(119)) == .fresh(code.secret))

            let late = JoinOffer(deviceID: .random(), now: now, uptime: Self.u0)
            #expect(late.spend(uptime: Self.u0 + .seconds(120)) == .expired)
            #expect(late.code == nil && late.tlsKey(uptime: Self.u0 + .seconds(120)) == nil)
            #expect(late.secondsLeft(uptime: Self.u0 + .seconds(120)) == 0)
            // Once expired it stays expired.
            #expect(late.spend(uptime: Self.u0) == .expired)

            // Asking for the time left is enough to find it expired and erase it.
            let shown = JoinOffer(deviceID: .random(), now: now, uptime: Self.u0)
            #expect(shown.secondsLeft(uptime: Self.u0 + .seconds(600)) == 0)
            #expect(shown.code == nil)
        }
    }

    @Test func offerErasesSecretWhenSpent() throws {
        let offer = JoinOffer(deviceID: .random(), now: Self.t0, uptime: Self.u0)
        let code = try #require(offer.code)
        let tls = try #require(offer.tlsKey(uptime: Self.u0))
        #expect(tls == SyncCrypto.derive(code.secret, .joinTLS))
        #expect(tls != code.secret && tls != SyncCrypto.derive(code.secret, .joinMAC))

        #expect(offer.spend(uptime: Self.u0 + .seconds(10)) == .fresh(code.secret))
        #expect(offer.code == nil)
        // The TLS key stays until expiry, so a second scanner can still connect and be told "used".
        #expect(offer.tlsKey(uptime: Self.u0 + .seconds(119)) == tls)
        #expect(offer.spend(uptime: Self.u0 + .seconds(119)) == .used)
        #expect(offer.secondsLeft(uptime: Self.u0 + .seconds(119)) == 1)
        // At expiry it goes too.
        #expect(offer.tlsKey(uptime: Self.u0 + .seconds(120)) == nil)
        #expect(offer.spend(uptime: Self.u0 + .seconds(121)) == .expired)
        #expect(offer.code == nil)
    }

    // MARK: Joining in memory

    @Test func joinRoundTripScannerLeads() async throws {
        let phone = try Device("Jordan's iPhone", .phone, leads: true)
        let mac = try Device("Jordan's MacBook Pro", .mac, leads: false)
        let offer = JoinOffer(deviceID: mac.id, now: Self.t0, uptime: Self.u0)
        let code = try Self.scanned(offer)

        // When the welcome leaves the phone, the phone has already saved the group with the Mac in it.
        let savedFirst = Noted<Bool?>(nil)
        let ended = await Self.join(shower: mac, offer: offer, scanner: phone, code: code) { bytes in
            if case .welcome? = try? JoinProtocol.decode(bytes) {
                savedFirst.set(phone.group?.member(mac.id) != nil)
            }
            return bytes
        }

        guard case .added(let added) = try ended.scanner.get() else { Issue.record("The phone didn't add the Mac"); return }
        guard case .joined(let joined) = try ended.shower.get() else { Issue.record("The Mac didn't join"); return }
        #expect(Self.sameDevice(added, mac.me))
        #expect(phone.asked.count == 1 && Self.sameDevice(phone.asked[0], mac.me))
        #expect(savedFirst.current == true)

        let main = try #require(phone.group)
        #expect(joined == main && joined.syncKey == main.syncKey && joined.epoch == 2)
        #expect(joined.mainID == phone.id && joined.mainKey == phone.signer?.publicKey)
        #expect(joined.members.map(\.deviceID) == main.members.map(\.deviceID))
        #expect(Set(joined.members.map(\.deviceID)) == [phone.id, mac.id])
        #expect(Self.sameDevice(try #require(joined.member(mac.id)), mac.me))
        #expect(Self.sameDevice(try #require(joined.member(phone.id)), phone.me))
        #expect(offer.code == nil)
    }

    @Test func joinRoundTripShowerLeads() async throws {
        let mac = try Device("Jordan's MacBook Pro", .mac, leads: true)
        let phone = try Device("Jordan's iPhone", .phone, leads: false)
        let offer = JoinOffer(deviceID: mac.id, now: Self.t0, uptime: Self.u0)

        let ended = await Self.join(shower: mac, offer: offer, scanner: phone, code: try Self.scanned(offer))

        guard case .added(let added) = try ended.shower.get() else { Issue.record("The Mac didn't add the phone"); return }
        guard case .joined(let joined) = try ended.scanner.get() else { Issue.record("The phone didn't join"); return }
        #expect(Self.sameDevice(added, phone.me))
        #expect(mac.asked.count == 1 && phone.asked.isEmpty)
        let main = try #require(mac.group)
        #expect(joined == main && joined.epoch == 2 && joined.mainID == mac.id)
        #expect(Set(joined.members.map(\.deviceID)) == [phone.id, mac.id])
    }

    @Test(arguments: [true, false]) func scannerIgnoresItsClockForExpiry(scannerLeads: Bool) async throws {
        let phone = try Device("Jordan's iPhone", .phone, leads: scannerLeads)
        let mac = try Device("Jordan's MacBook Pro", .mac, leads: !scannerLeads)
        // By the scanning phone's clock the code ran out an hour ago; the Mac's offer is 30 seconds old.
        let phoneClock = Date()
        let offer = JoinOffer(deviceID: mac.id, now: phoneClock - 3_600 - 120, uptime: Self.u0)
        let code = try Self.scanned(offer)
        #expect(code.expires <= phoneClock - 3_600)

        let ended = await Self.join(shower: mac, offer: offer, uptime: Self.u0 + .seconds(30), scanner: phone,
                                    code: code)
        let (guest, leader) = scannerLeads ? (ended.shower, ended.scanner) : (ended.scanner, ended.shower)
        guard case .joined(let joined) = try guest.get() else { Issue.record("The guest didn't join"); return }
        guard case .added = try leader.get() else { Issue.record("The leader didn't add the guest"); return }
        #expect(joined.members.count == 2)
    }

    @Test(arguments: [true, false]) func cancelledJoin(scannerLeads: Bool) async throws {
        let phone = try Device("Jordan's iPhone", .phone, leads: scannerLeads, answer: false)
        let mac = try Device("Jordan's MacBook Pro", .mac, leads: !scannerLeads, answer: false)
        let (guest, leader) = scannerLeads ? (mac, phone) : (phone, mac)
        let before = try #require(leader.group)
        let offer = JoinOffer(deviceID: mac.id, now: Self.t0, uptime: Self.u0)

        let ended = await Self.join(shower: mac, offer: offer, scanner: phone, code: try Self.scanned(offer))

        let (guestEnded, leaderEnded) = scannerLeads ? (ended.shower, ended.scanner) : (ended.scanner, ended.shower)
        #expect(guestEnded == .failure(.cancelled))
        #expect(leaderEnded == .failure(.cancelled))
        #expect(leader.asked.count == 1 && Self.sameDevice(leader.asked[0], guest.me))
        // The leader's group is as it was: same epoch, same key, only the leader in it.
        let after = try #require(leader.group)
        #expect(after == before && after.syncKey == before.syncKey && after.members.map(\.deviceID) == [leader.id])
        #expect(guest.group == nil)
        #expect(offer.code == nil)
    }

    @Test func wrongPairRefused() async throws {
        for leads in [true, false] {
            let phone = try Device("Jordan's iPhone", .phone, leads: leads)
            let mac = try Device("Jordan's MacBook Pro", .mac, leads: leads)
            let offer = JoinOffer(deviceID: mac.id, now: Self.t0, uptime: Self.u0)

            let ended = await Self.join(shower: mac, offer: offer, scanner: phone, code: try Self.scanned(offer))

            #expect(ended.shower == .failure(.wrongPair), "both lead: \(leads)")
            #expect(ended.scanner == .failure(.wrongPair), "both lead: \(leads)")
            #expect(phone.asked.isEmpty && mac.asked.isEmpty)
            #expect(phone.group?.members.count == (leads ? 1 : nil) && mac.group?.members.count == (leads ? 1 : nil))
            #expect(offer.code == nil)
        }
    }

    @Test func scannerLeaderRefusesRequestFromAnotherDevice() async throws {
        // The phone leads and scans: its guest must be the device the code names. Two ways it isn't: another device
        // answered at the code's service (the code names someone else), or the request changed on the way.
        let renamed: @Sendable (Data) -> Data = { bytes in
            guard case .request(let r)? = try? JoinProtocol.decode(bytes) else { return bytes }
            let m = r.member
            return JoinProtocol.encode(.request(JoinRequest(member: SyncMember(
                deviceID: .random(), engineID: m.engineID, name: m.name, role: m.role, publicKey: m.publicKey,
                joinedAt: m.joinedAt))))
        }
        for changedOnTheWay in [false, true] {
            let phone = try Device("Jordan's iPhone", .phone, leads: true)
            let mac = try Device("Jordan's MacBook Pro", .mac, leads: false)
            let before = try #require(phone.group)
            let named = changedOnTheWay ? mac.id : SyncDeviceID.random()
            let unchanged: @Sendable (Data) -> Data = { $0 }
            let alter = changedOnTheWay ? renamed : unchanged
            let offer = JoinOffer(deviceID: named, now: Self.t0, uptime: Self.u0)

            let ended = await Self.join(shower: mac, offer: offer, scanner: phone, code: try Self.scanned(offer),
                                        alter: alter)

            // The leader ends with forged; the guest hears only "cancelled".
            #expect(ended.scanner == .failure(.forged), "changed on the way: \(changedOnTheWay)")
            #expect(ended.shower == .failure(.cancelled), "changed on the way: \(changedOnTheWay)")
            // Nobody was asked, and the leader's group is as it was.
            #expect(phone.asked.isEmpty)
            let after = try #require(phone.group)
            #expect(after == before && after.syncKey == before.syncKey && after.members.map(\.deviceID) == [phone.id])
            #expect(mac.group == nil)
        }
    }

    @Test func joinUnderAMembersIDWithAnotherKeyIsRefused() async throws {
        // The phone leads and scans. The Mac joined first; then a code claims the Mac's device ID (and engine ID) with
        // a key of its own. Even after Add, the welcome's `adding` refuses: the Mac keeps its place and key.
        let phone = try Device("Jordan's iPhone", .phone, leads: true)
        let mac = try Device("Jordan's MacBook Pro", .mac, leads: false)
        let first = JoinOffer(deviceID: mac.id, now: Self.t0, uptime: Self.u0)
        let joined = await Self.join(shower: mac, offer: first, scanner: phone, code: try Self.scanned(first))
        guard case .added = try joined.scanner.get() else { Issue.record("The phone didn't add the Mac"); return }
        let before = try #require(phone.group)

        let claimed = try DeviceIdentity(deviceID: mac.id,
                                         seed: XWingMLKEM768X25519.PrivateKey.generate().seedRepresentation)
        let impostor = try Device("Jordan's MacBook Pro", .mac, leads: false, identity: claimed,
                                  engineID: mac.me.engineID)
        #expect(impostor.id == mac.id && impostor.me.publicKey != mac.me.publicKey)
        let offer = JoinOffer(deviceID: impostor.id, now: Self.t0, uptime: Self.u0)

        let ended = await Self.join(shower: impostor, offer: offer, scanner: phone, code: try Self.scanned(offer))

        #expect(ended.scanner == .failure(.forged))
        // The leader hangs up without a welcome: the guest gets nothing it could open.
        #expect(ended.shower == .failure(.connectionFailed))
        #expect(impostor.group == nil)
        let after = try #require(phone.group)
        #expect(after == before && after.syncKey == before.syncKey && after.epoch == before.epoch)
        #expect(after.member(mac.id)?.publicKey == mac.identity.publicKey)
    }

    @Test func spentOrExpiredCodeIsRefusedByTheShower() async throws {
        let phone = try Device("Jordan's iPhone", .phone, leads: true)
        let mac = try Device("Jordan's MacBook Pro", .mac, leads: false)
        let offer = JoinOffer(deviceID: mac.id, now: Self.t0, uptime: Self.u0)
        let code = try Self.scanned(offer)
        let first = await Self.join(shower: mac, offer: offer, scanner: phone, code: code)
        guard case .added = try first.scanner.get() else { Issue.record("The first scan didn't join"); return }

        // A second scan of the same code: the Mac still answers, and both hear "used".
        let second = await Self.join(shower: mac, offer: offer, uptime: Self.u0 + .seconds(30), scanner: phone,
                                     code: code)
        #expect(second.shower == .failure(.codeUsed) && second.scanner == .failure(.codeUsed))

        // A code scanned after its 2 minutes on the Mac's clock: both hear "expired".
        let late = JoinOffer(deviceID: mac.id, now: Self.t0, uptime: Self.u0)
        let lateCode = try Self.scanned(late)
        let third = await Self.join(shower: mac, offer: late, uptime: Self.u0 + .seconds(120), scanner: phone,
                                    code: lateCode)
        #expect(third.shower == .failure(.codeExpired) && third.scanner == .failure(.codeExpired))
        #expect(phone.asked.count == 1 && phone.group?.epoch == 2)
    }

    @Test func welcomeWithWrongMACIsRefusedBeforeOpening() async throws {
        let phone = try Device("Jordan's iPhone", .phone, leads: true)
        let mac = try Device("Jordan's MacBook Pro", .mac, leads: false)
        let offer = JoinOffer(deviceID: mac.id, now: Self.t0, uptime: Self.u0)
        let code = try Self.scanned(offer)

        // One MAC byte flipped on the way.
        let ended = await Self.join(shower: mac, offer: offer, scanner: phone, code: code) { bytes in
            guard case .welcome(var sealed)? = try? JoinProtocol.decode(bytes), var tag = sealed.mac else { return bytes }
            tag[0] ^= 0x01
            sealed.mac = tag
            return JoinProtocol.encode(.welcome(sealed))
        }
        #expect(ended.shower == .failure(.forged))
        #expect(mac.group == nil)

        // At the key layer: the same welcome opens with its own MAC, and never without it.
        let open = JoinProtocol.encode(.open(showerLeads: false))
        let request = JoinProtocol.encode(.request(JoinRequest(member: mac.me)))
        let transcript = JoinProtocol.transcript(code: code, open: open, request: request)
        let sealed = try JoinProtocol.sealWelcome(phone.welcome(mac.me), to: JoinRequest(member: mac.me),
                                                  secret: code.secret, transcript: transcript)
        let opened = try JoinProtocol.openWelcome(sealed, identity: mac.identity, secret: code.secret,
                                                  transcript: transcript)
        #expect(opened == phone.group)

        var flipped = sealed
        flipped.mac?[31] ^= 0x80
        var missing = sealed
        missing.mac = nil
        var changed = sealed
        changed.ciphertext[changed.ciphertext.count - 1] ^= 0x01
        for forged in [flipped, missing, changed] {
            #expect(throws: DeviceSyncError.forged) {
                try JoinProtocol.openWelcome(forged, identity: mac.identity, secret: code.secret, transcript: transcript)
            }
        }
        // Another secret's MAC key: forged.
        #expect(throws: DeviceSyncError.forged) {
            try JoinProtocol.openWelcome(sealed, identity: mac.identity, secret: SymmetricKey(size: .bits256),
                                         transcript: transcript)
        }
        // The MAC is checked before HPKE is reached: a seal HPKE would call malformed is forged when its MAC is wrong.
        let garbage = HPKESealed(enc: Data(count: 5), ciphertext: Data(count: 3), mac: Data(count: 32))
        #expect(throws: DeviceSyncError.malformed) {
            try SyncCrypto.open(HPKESealed(enc: garbage.enc, ciphertext: garbage.ciphertext, mac: nil),
                                with: mac.identity.privateKey(), info: transcript, macKey: nil)
        }
        #expect(throws: DeviceSyncError.forged) {
            try JoinProtocol.openWelcome(garbage, identity: mac.identity, secret: code.secret, transcript: transcript)
        }
    }

    @Test func welcomeForAnotherTranscriptFails() async throws {
        let phone = try Device("Jordan's iPhone", .phone, leads: true)
        let mac = try Device("Jordan's MacBook Pro", .mac, leads: false)
        let offer = JoinOffer(deviceID: mac.id, now: Self.t0, uptime: Self.u0)
        let code = try Self.scanned(offer)

        // The request's name changed on the way: the main seals to a transcript the Mac never saw.
        let ended = await Self.join(shower: mac, offer: offer, scanner: phone, code: code) { bytes in
            guard case .request(let r)? = try? JoinProtocol.decode(bytes) else { return bytes }
            let m = r.member
            return JoinProtocol.encode(.request(JoinRequest(member: SyncMember(
                deviceID: m.deviceID, engineID: m.engineID, name: "Someone Else's Mac", role: m.role,
                publicKey: m.publicKey, joinedAt: m.joinedAt))))
        }
        #expect(ended.shower == .failure(.forged))
        guard case .added(let added) = try ended.scanner.get() else { Issue.record("The phone didn't send"); return }
        #expect(added.name == "Someone Else's Mac")
        #expect(mac.group == nil)

        // At the key layer: any difference in what either side sent is another transcript.
        let open = JoinProtocol.encode(.open(showerLeads: false))
        let request = JoinProtocol.encode(.request(JoinRequest(member: mac.me)))
        let transcript = JoinProtocol.transcript(code: code, open: open, request: request)
        #expect(transcript.count == 32)
        #expect(transcript == Data(SHA256.hash(data: code.payload + open + request)))
        let sealed = try JoinProtocol.sealWelcome(phone.welcome(mac.me), to: JoinRequest(member: mac.me),
                                                  secret: code.secret, transcript: transcript)
        let other = try JoinCode(deviceID: code.deviceID, serviceName: code.serviceName, secret: code.secret,
                                 expires: code.expires + 1)
        let others = [
            JoinProtocol.transcript(code: code, open: JoinProtocol.encode(.open(showerLeads: true)), request: request),
            JoinProtocol.transcript(code: other, open: open, request: request),
            JoinProtocol.transcript(code: code, open: open, request: request + Data([0])),
        ]
        for wrong in others {
            #expect(throws: DeviceSyncError.forged) {
                try JoinProtocol.openWelcome(sealed, identity: mac.identity, secret: code.secret, transcript: wrong)
            }
        }
        #expect(try JoinProtocol.openWelcome(sealed, identity: mac.identity, secret: code.secret,
                                             transcript: transcript) == phone.group)
    }

    @Test func joinThirdDeviceAtKeyLayer() throws {
        let a = try Device("Jordan's iPhone", .phone, leads: true)
        let b = try Device("Jordan's MacBook Pro", .mac, leads: false)
        let c = try Device("Jordan's Mac mini", .mac, leads: false)
        // The second member joined at epoch 2.
        let w2 = try a.welcome(b.me)
        let b2 = try SyncGroup.join(EpochRecord(decoding: w2.record.encoded()), mainKey: w2.mainKey,
                                    identity: b.identity)

        // The third joins through the join protocol's seal, as its messages crossed the wire.
        let offer = JoinOffer(deviceID: c.id, now: Self.t0, uptime: Self.u0)
        let code = try #require(offer.code)
        guard case .fresh(let secret) = offer.spend(uptime: Self.u0) else { Issue.record("Not fresh"); return }
        let open = JoinProtocol.encode(.open(showerLeads: false))
        let request = JoinProtocol.encode(.request(JoinRequest(member: c.me)))
        guard case .request(let received) = try JoinProtocol.decode(request) else { Issue.record("No request"); return }
        let w3 = try a.welcome(received.member)
        let sealed = try JoinProtocol.sealWelcome(w3, to: received, secret: secret,
                                                  transcript: JoinProtocol.transcript(code: code, open: open,
                                                                                      request: request))
        guard case .welcome(let delivered) = try JoinProtocol.decode(JoinProtocol.encode(.welcome(sealed))) else {
            Issue.record("No welcome")
            return
        }
        let c3 = try JoinProtocol.openWelcome(delivered, identity: c.identity, secret: code.secret,
                                              transcript: JoinProtocol.transcript(code: code, open: open,
                                                                                  request: request))

        let a3 = try #require(a.group)
        let outcome = SyncGroup.accept(try EpochRecord(decoding: w3.record.encoded()), current: b2, identity: b.identity)
        guard case .advanced(let b3) = outcome else { Issue.record("The second member didn't advance: \(outcome)"); return }
        for group in [a3, b3, c3] {
            #expect(group.epoch == 3 && group == a3 && group.syncKey == a3.syncKey)
            #expect(Set(group.members.map(\.deviceID)) == [a.id, b.id, c.id])
        }
    }

    @Test func longDeviceNameIsTrimmedNotRefused() async throws {
        let long = String(String(repeating: "Jordan’s 👨‍👩‍👧‍👦 MacBook Pro ✈︎ ", count: 10).prefix(200))
        #expect(long.count == 200 && long.utf8.count > 128)
        let phone = try Device("Jordan's iPhone", .phone, leads: true)
        let mac = try Device(long, .mac, leads: false)
        let offer = JoinOffer(deviceID: mac.id, now: Self.t0, uptime: Self.u0)

        let ended = await Self.join(shower: mac, offer: offer, scanner: phone, code: try Self.scanned(offer))

        guard case .added(let added) = try ended.scanner.get() else { Issue.record("The phone didn't add it"); return }
        guard case .joined(let joined) = try ended.shower.get() else { Issue.record("The Mac didn't join"); return }
        // At most 128 bytes, cut between two characters: the start of the name, and the next character wouldn't fit.
        let name = added.name
        let characters = Array(long), kept = Array(name)
        #expect(name.utf8.count <= 128 && !name.isEmpty)
        #expect(characters.starts(with: kept) && kept.count < characters.count)
        #expect(name.utf8.count + characters[kept.count].utf8.count > 128)
        #expect(name == SyncMember.trimmed(long))
        #expect(phone.asked.map(\.name) == [name])
        #expect(joined.member(mac.id)?.name == name)
    }

    // MARK: Messages

    @Test func joinMessagesAreStrict() throws {
        // The fixed layouts.
        #expect(JoinProtocol.encode(.open(showerLeads: true)).hex == "020101")
        #expect(JoinProtocol.encode(.open(showerLeads: false)).hex == "020100")
        #expect(JoinProtocol.encode(.refused(.cancelled)).hex == "020401")
        #expect(JoinProtocol.encode(.refused(.used)).hex == "020402")
        #expect(JoinProtocol.encode(.refused(.expired)).hex == "020403")
        #expect(JoinProtocol.encode(.refused(.wrongPair)).hex == "020404")

        let mac = try Device("Jordan's MacBook Pro", .mac, leads: false)
        let request = JoinProtocol.encode(.request(JoinRequest(member: mac.me)))
        var w = SyncWireWriter()
        w.u8(2)
        w.u8(2)
        w.fixed(mac.id.bytes, count: 16)
        w.short(Data(mac.me.engineID.utf8), max: 64)
        w.short(Data(mac.me.name.utf8), max: 128)
        w.u8(1)
        w.fixed(mac.identity.publicKey, count: 1216)
        #expect(request == w.data)

        // Each kind reads back as sent. A received request's `joinedAt` isn't sent: the main sets it.
        guard case .request(let received) = try JoinProtocol.decode(request) else { Issue.record("No request"); return }
        #expect(Self.sameDevice(received.member, mac.me))
        #expect(received.member.joinedAt == Date(timeIntervalSince1970: 0))
        let messages: [JoinMessage] = [.open(showerLeads: true), .open(showerLeads: false), .refused(.cancelled),
                                       .refused(.used), .refused(.expired), .refused(.wrongPair)]
        for m in messages {
            #expect(try JoinProtocol.decode(JoinProtocol.encode(m)) == m)
        }
        let sealed = HPKESealed(enc: Data(repeating: 1, count: 1120), ciphertext: Data(repeating: 2, count: 50),
                                mac: Data(repeating: 3, count: 32))
        let welcome = JoinProtocol.encode(.welcome(sealed))
        #expect(welcome.hex == "0203" + Data(repeating: 1, count: 1120).hex + Data(repeating: 3, count: 32).hex
                    + "00000032" + Data(repeating: 2, count: 50).hex)
        #expect(try JoinProtocol.decode(welcome) == .welcome(sealed))

        // Refused whole: another version, an unknown kind, a flag or reason out of range, a short or long message.
        let bad: [Data] = [Data([3, 1, 1]), Data([1, 1, 1]), Data([0, 1, 1]), Data([2, 0, 0]), Data([2, 5, 0]),
                           Data([2, 1, 2]), Data([2, 4, 0]), Data([2, 4, 5]), Data([2, 1, 1, 0]), Data([2, 4, 1, 1]),
                           Data([2, 1]), Data([2]), Data(), request + Data([0]), Data(request.dropLast()),
                           welcome + Data([0]), Data(welcome.dropLast())]
        for b in bad {
            #expect(throws: DeviceSyncError.malformed, "\(b.prefix(8).hex)") { try JoinProtocol.decode(b) }
        }

        // A request's fields over their caps are refused, never trapped on: an engine ID of 65 bytes, a name of 129,
        // a name that isn't UTF-8, a role that isn't 0 or 1, a public key one byte short.
        func requestBytes(engineID: Data = Data("engine".utf8), name: Data = Data("Mac".utf8), role: UInt8 = 1,
                          publicKey: Data? = nil) -> Data {
            let publicKey = publicKey ?? mac.identity.publicKey
            var w = SyncWireWriter()
            w.u8(2)
            w.u8(2)
            w.fixed(mac.id.bytes, count: 16)
            w.short(engineID, max: 255)
            w.short(name, max: 255)
            w.u8(role)
            w.fixed(publicKey, count: publicKey.count)
            return w.data
        }
        let atCaps = [requestBytes(), requestBytes(engineID: Data(repeating: 0x61, count: 64)),
                      requestBytes(name: Data(repeating: 0x61, count: 128)), requestBytes(engineID: Data(), name: Data())]
        for b in atCaps {
            #expect(throws: Never.self) { try JoinProtocol.decode(b) }
        }
        let overCaps = [requestBytes(engineID: Data(repeating: 0x61, count: 65)),
                        requestBytes(name: Data(repeating: 0x61, count: 129)), requestBytes(engineID: Data([0xC3, 0x28])),
                        requestBytes(name: Data([0xFF, 0xFE])), requestBytes(role: 2),
                        requestBytes(publicKey: Data(count: 1215))]
        for b in overCaps {
            #expect(throws: DeviceSyncError.malformed) { try JoinProtocol.decode(b) }
        }

        // Over 256 KiB is refused before a byte is read; a welcome's ciphertext has its own, smaller cap.
        var huge = SyncWireWriter()
        huge.u8(2)
        huge.u8(3)
        huge.fixed(Data(count: 1152), count: 1152)
        huge.long(Data(count: 256 * 1024 - 1158 + 1), max: 1 << 20)
        #expect(huge.data.count == 256 * 1024 + 1)
        #expect(throws: DeviceSyncError.malformed) { try JoinProtocol.decode(huge.data) }
        var large = SyncWireWriter()
        large.u8(2)
        large.u8(3)
        large.fixed(Data(count: 1152), count: 1152)
        large.long(Data(count: 250 * 1024), max: 1 << 20)
        #expect(throws: DeviceSyncError.malformed) { try JoinProtocol.decode(large.data) }
    }

    // MARK: Redaction and fuzzing

    @Test func joinSecretsPrintNothing() throws {
        let offer = JoinOffer(deviceID: .random(), now: Self.t0, uptime: Self.u0)
        let code = try #require(offer.code)
        let secret = code.secret.withUnsafeBytes { Data($0) }
        let body = String(code.text.dropFirst(JoinCode.prefix.count))
        var needles = [secret.hex, secret.hex.uppercased(), secret.base64EncodedString(), Self.base64url(secret), body]
        needles += [SyncCrypto.derive(code.secret, .joinTLS).hex, SyncCrypto.derive(code.secret, .joinMAC).hex]

        let spent = offer.spend(uptime: Self.u0)
        let values: [Any] = [code, offer, spent]
        for value in values {
            var dumped = ""
            dump(value, to: &dumped)
            for text in ["\(value)", String(reflecting: value), String(describing: value), dumped] {
                for needle in needles { #expect(!text.contains(needle)) }
            }
        }
        #expect("\(code)" == "‹redacted›" && String(reflecting: code) == "‹redacted›")
        #expect("\(offer)" == "‹redacted›" && String(reflecting: offer) == "‹redacted›")
        #expect("\(spent)" == "fresh(‹redacted›)")
        // Inside an optional or a collection too.
        for text in [String(describing: Optional(code)), "\([code])", String(reflecting: [spent])] {
            for needle in needles { #expect(!text.contains(needle)) }
        }
    }

    @Test func fuzzJoinParsers() throws {
        let phone = try Device("Jordan's iPhone", .phone, leads: true)
        let mac = try Device("Jordan's MacBook Pro", .mac, leads: false)
        let code = try #require(JoinOffer(deviceID: mac.id, now: Self.t0, uptime: Self.u0).code)
        let open = JoinProtocol.encode(.open(showerLeads: false))
        let request = JoinProtocol.encode(.request(JoinRequest(member: mac.me)))
        let sealed = try JoinProtocol.sealWelcome(phone.welcome(mac.me), to: JoinRequest(member: mac.me),
                                                  secret: code.secret,
                                                  transcript: JoinProtocol.transcript(code: code, open: open,
                                                                                      request: request))
        let welcome = JoinProtocol.encode(.welcome(sealed))

        let seed: UInt64 = 0x4A01_C0DE
        #expect(SyncFuzz.mutations(of: request, seed: seed, count: 10) == SyncFuzz.mutations(of: request, seed: seed, count: 10))

        // The code's text, and its payload under a well-formed text. Whatever parses is exactly what it says.
        var parsed = 0, refused = 0
        for (i, bytes) in SyncFuzz.mutations(of: Data(code.text.utf8), seed: seed, count: 3_000).enumerated() {
            let text = String(decoding: bytes, as: UTF8.self)
            do {
                #expect(try JoinCode.parse(text).text == text, "mutation \(i)")
                parsed += 1
            } catch let error as DeviceSyncError {
                // A mutation can also land on a newer prefix (`FINSYNC3:`), which says to update.
                var allowed = error == .malformed || error == .unsupportedVersion(1)
                if case .unsupportedVersion(let n) = error, n > 2 { allowed = true }
                #expect(allowed, "mutation \(i)")
                refused += 1
            }
        }
        #expect(parsed > 0 && refused > 0)

        parsed = 0
        refused = 0
        for (i, bytes) in SyncFuzz.mutations(of: code.payload, seed: seed + 1, count: 3_000).enumerated() {
            do {
                #expect(try JoinCode.parse(JoinCode.prefix + Self.base64url(bytes)).payload == bytes, "mutation \(i)")
                parsed += 1
            } catch let error as DeviceSyncError {
                #expect(error == .malformed, "mutation \(i)")
                refused += 1
            }
        }
        #expect(parsed > 0 && refused > 0)

        // A request and a welcome.
        for (valid, offset) in [(request, UInt64(2)), (welcome, UInt64(3))] {
            parsed = 0
            refused = 0
            for (i, bytes) in SyncFuzz.mutations(of: valid, seed: seed + offset, count: 3_000).enumerated() {
                do {
                    #expect(JoinProtocol.encode(try JoinProtocol.decode(bytes)) == bytes, "mutation \(i)")
                    parsed += 1
                } catch let error as DeviceSyncError {
                    #expect(error == .malformed, "mutation \(i)")
                    refused += 1
                }
            }
            #expect(parsed > 0 && refused > 0)
        }
    }
}

extension Data {
    /// Base64url text back into bytes, leniently (for building a bad code from a good one).
    fileprivate init(base64URLBody text: String) {
        var base64 = text.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        base64 += String(repeating: "=", count: (4 - base64.count % 4) % 4)
        self = Data(base64Encoded: base64) ?? Data()
    }
}
