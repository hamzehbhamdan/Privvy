import CryptoKit
import Foundation

// MARK: Messages

/// What the joining device sends: who it is. `joinedAt` isn't sent; the main sets it when it adds the device, so a
/// received request's is 1970 until then.
public struct JoinRequest: Equatable, Sendable {
    public var member: SyncMember

    public init(member: SyncMember) {
        self.member = member
    }
}

/// Why a join ended without a welcome.
public enum JoinRefusal: UInt8, Sendable {
    /// The person on the main device chose Cancel.
    case cancelled = 1
    /// The code was already spent by another connection.
    case used = 2
    /// The code ran out, by the showing device's own clock.
    case expired = 3
    /// Both devices may lead, or neither may.
    case wrongPair = 4

    /// The error a join refused for this reason ends with, on both sides.
    var error: DeviceSyncError {
        switch self {
        case .cancelled: .cancelled
        case .used: .codeUsed
        case .expired: .codeExpired
        case .wrongPair: .wrongPair
        }
    }
}

/// The messages of a join, in order: `open` from the showing device, `request` from the joining one, then `welcome`
/// from the main. Either side may send `refused` instead.
public enum JoinMessage: Equatable, Sendable {
    case open(showerLeads: Bool)
    case request(JoinRequest)
    case welcome(HPKESealed)
    case refused(JoinRefusal)
}

/// What the main gives a joining device: its public signing key, and the signed record of the epoch that adds the
/// device.
public struct JoinWelcome: Equatable, Sendable {
    public var mainKey: MainPublicKey
    public var record: EpochRecord

    public init(mainKey: MainPublicKey, record: EpochRecord) {
        self.mainKey = mainKey
        self.record = record
    }
}

// MARK: The protocol

/// The join's messages and its welcome seal.
///
/// Each message is `02` ‖ kind u8 ‖ body, big-endian, at most 256 KiB:
/// - **open** (1): a leads flag u8, 0 or 1.
/// - **request** (2): deviceID[16] ‖ `short(engineID, 64)` ‖ `string(name, 128)` ‖ role u8 ‖ pub[1216].
/// - **welcome** (3): enc[1120] ‖ mac[32] ‖ `long(ct)`.
/// - **refused** (4): a reason u8.
///
/// The welcome is HPKE base mode to the joining device's X-Wing key, with `info` = the transcript, and HMAC-SHA256 under
/// `derive(secret, .joinMAC)`, checked before it's opened. Its plaintext is mldsa[1952] ‖ ed25519[32] ‖ the epoch record
/// (the rest, at most 192 KiB).
public enum JoinProtocol {
    static let maxMessageBytes = 256 * 1024
    static let maxRecordBytes = 192 * 1024
    static let maxWelcomePlaintext = MainPublicKey.mldsaBytes + MainPublicKey.ed25519Bytes + maxRecordBytes
    /// The plaintext and AES-GCM's 16-byte tag.
    static let maxWelcomeCiphertext = maxWelcomePlaintext + 16
    static let macBytes = 32

    private enum Kind: UInt8 {
        case open = 1, request = 2, welcome = 3, refused = 4
    }

    public static func encode(_ m: JoinMessage) -> Data {
        var w = SyncWireWriter()
        w.u8(SyncCrypto.formatVersion)
        switch m {
        case .open(let showerLeads):
            w.u8(Kind.open.rawValue)
            w.u8(showerLeads ? 1 : 0)
        case .request(let r):
            w.u8(Kind.request.rawValue)
            w.fixed(r.member.deviceID.bytes, count: SyncDeviceID.byteCount)
            w.short(Data(r.member.engineID.utf8), max: SyncMember.maxEngineIDBytes)
            // The sender trims its own name at a character boundary, never the reader.
            w.string(SyncMember.trimmed(r.member.name), maxBytes: SyncMember.maxNameBytes)
            w.role(r.member.role)
            w.fixed(r.member.publicKey, count: DeviceIdentity.publicKeyBytes)
        case .welcome(let sealed):
            w.u8(Kind.welcome.rawValue)
            w.fixed(sealed.enc, count: EpochRecord.encBytes)
            // A welcome always carries its MAC; one without is a programming error, never sent as zeros.
            w.fixed(sealed.mac ?? Data(), count: macBytes)
            w.long(sealed.ciphertext, max: maxWelcomeCiphertext)
        case .refused(let reason):
            w.u8(Kind.refused.rawValue)
            w.u8(reason.rawValue)
        }
        return w.data
    }

    /// Reads one message strictly. Over 256 KiB is refused before a byte is read. A version other than 2, an unknown
    /// kind, a flag or reason out of range, a field over its cap (an engine ID over 64 bytes, a name over 128, a welcome
    /// over its own cap), a string that isn't UTF-8, a role that isn't 0 or 1, a short field or trailing bytes are all
    /// `.malformed`. A request's member is built only from fields read within their caps.
    public static func decode(_ d: Data) throws -> JoinMessage {
        var r = try SyncWireReader(d, maxBytes: maxMessageBytes)
        guard try r.u8() == SyncCrypto.formatVersion, let kind = Kind(rawValue: try r.u8()) else {
            throw DeviceSyncError.malformed
        }
        let message: JoinMessage
        switch kind {
        case .open:
            switch try r.u8() {
            case 0: message = .open(showerLeads: false)
            case 1: message = .open(showerLeads: true)
            default: throw DeviceSyncError.malformed
            }
        case .request:
            let deviceID = try SyncDeviceID(bytes: r.fixed(count: SyncDeviceID.byteCount))
            guard let engineID = String(validating: try r.short(max: SyncMember.maxEngineIDBytes), as: UTF8.self) else {
                throw DeviceSyncError.malformed
            }
            let name = try r.string(maxBytes: SyncMember.maxNameBytes)
            let role = try r.role()
            let publicKey = try r.fixed(count: DeviceIdentity.publicKeyBytes)
            message = .request(JoinRequest(member: SyncMember(deviceID: deviceID, engineID: engineID, name: name,
                                                              role: role, publicKey: publicKey,
                                                              joinedAt: Date(timeIntervalSince1970: 0))))
        case .welcome:
            let enc = try r.fixed(count: EpochRecord.encBytes)
            let mac = try r.fixed(count: macBytes)
            message = .welcome(HPKESealed(enc: enc, ciphertext: try r.long(max: maxWelcomeCiphertext), mac: mac))
        case .refused:
            guard let reason = JoinRefusal(rawValue: try r.u8()) else { throw DeviceSyncError.malformed }
            message = .refused(reason)
        }
        try r.finish()
        return message
    }

    /// SHA-256 of the code's payload, then the open and request messages exactly as this side sent or received them.
    /// The welcome's `info`: anything either side saw differently makes it unopenable.
    public static func transcript(code: JoinCode, open: Data, request: Data) -> Data {
        var hash = SHA256()
        hash.update(data: code.payload)
        hash.update(data: open)
        hash.update(data: request)
        return Data(hash.finalize())
    }

    /// The welcome sealed to the requesting device's X-Wing key, with `info` = `transcript` and a MAC under
    /// `derive(secret, .joinMAC)`. A key that isn't an X-Wing public key, a main key of the wrong length, or a record
    /// over 192 KiB is `.malformed`.
    public static func sealWelcome(_ w: JoinWelcome, to r: JoinRequest, secret: SymmetricKey,
                                   transcript: Data) throws -> HPKESealed {
        let record = w.record.encoded()
        guard w.mainKey.mldsa.count == MainPublicKey.mldsaBytes, w.mainKey.ed25519.count == MainPublicKey.ed25519Bytes,
              record.count <= maxRecordBytes
        else { throw DeviceSyncError.malformed }
        var plain = SyncWireWriter()
        plain.fixed(w.mainKey.mldsa, count: MainPublicKey.mldsaBytes)
        plain.fixed(w.mainKey.ed25519, count: MainPublicKey.ed25519Bytes)
        plain.fixed(record, count: record.count)
        let recipient = try SyncGroup.recipient(r.member.publicKey)
        do {
            return try SyncCrypto.seal(plain.data, to: recipient, info: transcript,
                                       macKey: SyncCrypto.derive(secret, .joinMAC))
        } catch {
            throw DeviceSyncError.malformed
        }
    }

    /// The group in a welcome. The MAC under `derive(secret, .joinMAC)` is checked first, then the seal is opened with
    /// `info` = `transcript` (either failing is `.forged`), then the plaintext is read strictly and the record goes
    /// through `SyncGroup.join` against the main key that came with it.
    public static func openWelcome(_ s: HPKESealed, identity: DeviceIdentity, secret: SymmetricKey,
                                   transcript: Data) throws -> SyncGroup {
        let key: XWingMLKEM768X25519.PrivateKey
        do {
            key = try identity.privateKey()
        } catch {
            throw DeviceSyncError.malformed
        }
        let plain = try SyncCrypto.open(s, with: key, info: transcript, macKey: SyncCrypto.derive(secret, .joinMAC))
        var r = try SyncWireReader(plain, maxBytes: maxWelcomePlaintext)
        let mainKey = MainPublicKey(mldsa: try r.fixed(count: MainPublicKey.mldsaBytes),
                                    ed25519: try r.fixed(count: MainPublicKey.ed25519Bytes))
        let record = try EpochRecord(decoding: r.rest(max: maxRecordBytes))
        try r.finish()
        return try SyncGroup.join(record, mainKey: mainKey, identity: identity)
    }
}

// MARK: The driver

/// A connection both devices opened with the code (TLS keyed with its secret, or in memory for tests). Each `send` is
/// one message; `receive` gives the next, refusing one over `maxBytes`.
public protocol JoinChannel: Sendable {
    func send(_ d: Data) async throws
    func receive(maxBytes: Int) async throws -> Data
}

/// One device's part in a join.
public struct JoinSide: Sendable {
    public var identity: DeviceIdentity
    /// The member it joins as: its device ID and X-Wing key are `identity`'s.
    public var me: SyncMember
    /// Whether it may lead: be the main device, which confirms and sends the group. A role, never a platform.
    public var mayLead: Bool
    /// On the leader: asks the person "Add '<name>'?". False is Cancel.
    public var confirm: @Sendable (SyncMember) async -> Bool
    /// On the leader, after Add: the welcome for this member, joined now (its `joinedAt` is 1970 until set here). The
    /// leader saves its new group **before** returning, so no device ever holds a group the main doesn't.
    public var welcome: @Sendable (SyncMember) async throws -> JoinWelcome

    public init(identity: DeviceIdentity, me: SyncMember, mayLead: Bool,
                confirm: @escaping @Sendable (SyncMember) async -> Bool,
                welcome: @escaping @Sendable (SyncMember) async throws -> JoinWelcome) {
        self.identity = identity
        self.me = me
        self.mayLead = mayLead
        self.confirm = confirm
        self.welcome = welcome
    }
}

/// How a join ended well: the guest joined this group, or the leader added this member (as it described itself).
public enum JoinResult: Equatable, Sendable {
    case joined(SyncGroup)
    case added(SyncMember)
}

/// Runs a join over a channel, on either device:
/// 1. The shower spends its offer as soon as the channel is ready. Used or expired, it sends `refused(.used)` or
///    `refused(.expired)` and both sides end with `.codeUsed` or `.codeExpired`. Fresh, it sends
///    `open(showerLeads: mayLead)`.
/// 2. If both may lead, or neither may, the scanner sends `refused(.wrongPair)` and both end with `.wrongPair`.
/// 3. The guest (the shower when it doesn't lead, else the scanner) sends its `request`. A scanner that leads takes
///    it only from the device the code names: a request from any other device ID is refused with `refused(.cancelled)`
///    and ends the leader with `.forged`, before anyone is asked.
/// 4. The leader asks `confirm`. On Cancel it sends `refused(.cancelled)` and both end with `.cancelled`. On Add it gets
///    `welcome` for the member, which saves its new group, and sends it sealed (`JoinProtocol.sealWelcome`).
/// 5. The guest opens it (`JoinProtocol.openWelcome`) and ends with `.joined`; the leader ends with `.added`.
///
/// Only the shower judges expiry, by its own monotonic `uptime`. The scanner never compares `expires` with any clock.
/// Any message out of turn is `.malformed`; a refusal at any point ends the join with its meaning.
public enum JoinDriver {
    public static func shower(_ s: JoinSide, offer: JoinOffer, channel: some JoinChannel,
                              uptime: @Sendable () -> Duration) async throws -> JoinResult {
        try checkSide(s)
        let code: JoinCode
        switch offer.spend(uptime: uptime()) {
        case .fresh(let key):
            code = offer.code(spent: key)
        case .used:
            try await refuse(.used, on: channel)
        case .expired:
            try await refuse(.expired, on: channel)
        }
        let open = JoinProtocol.encode(.open(showerLeads: s.mayLead))
        try await channel.send(open)
        return s.mayLead ? try await lead(s, code: code, open: open, guest: nil, channel: channel)
                         : try await follow(s, code: code, open: open, channel: channel)
    }

    public static func scanner(_ s: JoinSide, code: JoinCode, channel: some JoinChannel) async throws -> JoinResult {
        try checkSide(s)
        let open = try await channel.receive(maxBytes: JoinProtocol.maxMessageBytes)
        switch try JoinProtocol.decode(open) {
        case .open(let showerLeads):
            guard showerLeads != s.mayLead else { try await refuse(.wrongPair, on: channel) }
            return s.mayLead ? try await lead(s, code: code, open: open, guest: code.deviceID, channel: channel)
                             : try await follow(s, code: code, open: open, channel: channel)
        case .refused(let reason):
            throw reason.error
        case .request, .welcome:
            throw DeviceSyncError.malformed
        }
    }

    /// Steps 3 to 5 on the leader. `guest` is the device ID the request must carry: on a scanner that leads, the
    /// device the code names, since that device showed it. Nil on a shower that leads, whose guest isn't in the code.
    private static func lead(_ s: JoinSide, code: JoinCode, open: Data, guest: SyncDeviceID?,
                             channel: some JoinChannel) async throws -> JoinResult {
        let requestBytes = try await channel.receive(maxBytes: JoinProtocol.maxMessageBytes)
        let request: JoinRequest
        switch try JoinProtocol.decode(requestBytes) {
        case .request(let r):
            request = r
        case .refused(let reason):
            throw reason.error
        case .open, .welcome:
            throw DeviceSyncError.malformed
        }
        // Before anyone is asked: the device the code names, if it names the guest (else the request isn't tied to the
        // code that was shown: the guest hears "cancelled", and the leader ends with `.forged`).
        if let guest, request.member.deviceID != guest {
            try await refuse(.cancelled, on: channel, ending: .forged)
        }
        // A key the welcome can be sealed to, and never this device's own ID (adding it would replace the main in its
        // own group).
        _ = try SyncGroup.recipient(request.member.publicKey)
        guard request.member.deviceID != s.identity.deviceID else { throw DeviceSyncError.malformed }
        guard await s.confirm(request.member) else { try await refuse(.cancelled, on: channel) }
        let welcome = try await s.welcome(request.member)
        let sealed = try JoinProtocol.sealWelcome(welcome, to: request, secret: code.secret,
                                                  transcript: JoinProtocol.transcript(code: code, open: open,
                                                                                      request: requestBytes))
        try await channel.send(JoinProtocol.encode(.welcome(sealed)))
        return .added(request.member)
    }

    /// Steps 3 to 5 on the guest.
    private static func follow(_ s: JoinSide, code: JoinCode, open: Data,
                               channel: some JoinChannel) async throws -> JoinResult {
        let request = JoinProtocol.encode(.request(JoinRequest(member: s.me)))
        try await channel.send(request)
        switch try JoinProtocol.decode(try await channel.receive(maxBytes: JoinProtocol.maxMessageBytes)) {
        case .welcome(let sealed):
            return .joined(try JoinProtocol.openWelcome(sealed, identity: s.identity, secret: code.secret,
                                                        transcript: JoinProtocol.transcript(code: code, open: open,
                                                                                            request: request)))
        case .refused(let reason):
            throw reason.error
        case .open, .request:
            throw DeviceSyncError.malformed
        }
    }

    /// `me` must be this identity: its device ID and X-Wing key. Anything else is a programming error, `.malformed`.
    private static func checkSide(_ s: JoinSide) throws {
        guard s.me.deviceID == s.identity.deviceID, s.me.publicKey == s.identity.publicKey else {
            throw DeviceSyncError.malformed
        }
    }

    /// Tells the other side, then ends with `error`, the refusal's own unless given. The refusal is best-effort: the
    /// join ends either way.
    private static func refuse(_ reason: JoinRefusal, on channel: some JoinChannel,
                               ending error: DeviceSyncError? = nil) async throws -> Never {
        try? await channel.send(JoinProtocol.encode(.refused(reason)))
        throw error ?? reason.error
    }
}
