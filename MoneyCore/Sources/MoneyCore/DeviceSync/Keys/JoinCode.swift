import CryptoKit
import Foundation
import Synchronization

// MARK: The code

/// The one-time code a device shows for another to scan: `"FINSYNC2:"` and the unpadded base64url of a fixed layout,
/// big-endian: `02` ‖ deviceID[16] ‖ `short(serviceName, max 32)` ‖ secret[32] ‖ expires u32 (unix seconds). That's 66
/// bytes with a 12-character service name, and 97 characters of text: about the size of the old code.
///
/// It names the showing device, the Bonjour service it listens on for this offer only, and the 32-byte join secret the
/// connection is keyed with. It never holds a public key or the sync key. `expires` is there to be shown: only the
/// showing device judges expiry, by its own monotonic clock (`JoinOffer`), so a scanner never refuses a code by its own
/// clock. Kept only in memory; prints as "‹redacted›".
public struct JoinCode: Equatable, Sendable {
    public static let prefix = "FINSYNC2:"
    /// The old pairing code's prefix: refused as a code from an older version.
    public static let legacyPrefix = "FINSYNC1:"
    /// A real code's text is about 100 bytes; anything longer is refused before it's decoded.
    public static let maxTextBytes = 4096
    static let secretBytes = 32
    static let maxServiceNameBytes = 32
    /// The longest payload the layout allows.
    static let maxPayloadBytes = 1 + SyncDeviceID.byteCount + 1 + maxServiceNameBytes + secretBytes + 4

    /// The showing device.
    public let deviceID: SyncDeviceID
    /// The Bonjour service name for this offer only: 12 characters of Crockford's base32.
    public let serviceName: String
    /// The one-time join secret: 32 bytes.
    public let secret: SymmetricKey
    /// When the code runs out by the showing device's wall clock, in whole seconds within 1970…2106. For show only.
    public let expires: Date

    /// A code that can be written: a 12-character Crockford service name and a 32-byte secret, else `.malformed`.
    /// `expires` is taken to whole seconds and held within what the layout carries (1970…2106), never refused: a wrong
    /// wall clock doesn't stop a join.
    public init(deviceID: SyncDeviceID, serviceName: String, secret: SymmetricKey, expires: Date) throws {
        guard SyncGroup.isServiceName(Data(serviceName.utf8)), secret.bitCount == Self.secretBytes * 8 else {
            throw DeviceSyncError.malformed
        }
        self.init(valid: deviceID, serviceName: serviceName, secret: secret, expires: expires)
    }

    /// A code from values already checked.
    init(valid deviceID: SyncDeviceID, serviceName: String, secret: SymmetricKey, expires: Date) {
        self.deviceID = deviceID
        self.serviceName = serviceName
        self.secret = secret
        self.expires = Date(timeIntervalSince1970: TimeInterval(Self.seconds(expires)))
    }

    /// The layout's bytes: what the text carries, and what each side's join transcript starts with.
    public var payload: Data {
        var w = SyncWireWriter()
        w.u8(SyncCrypto.formatVersion)
        w.fixed(deviceID.bytes, count: SyncDeviceID.byteCount)
        w.short(Data(serviceName.utf8), max: Self.maxServiceNameBytes)
        let key = secret.withUnsafeBytes { Data($0) }
        w.fixed(key, count: Self.secretBytes)
        w.u32(Self.seconds(expires))
        return w.data
    }

    /// What the QR code shows: the prefix, then the payload in base64url without padding.
    public var text: String {
        Self.prefix + Self.base64url(payload)
    }

    /// Reads a scanned code strictly, in this order:
    /// 1. Over 4,096 bytes is `.malformed`, before anything is decoded.
    /// 2. The old `FINSYNC1:` code is `.unsupportedVersion(1)`.
    /// 3. Anything else that isn't `FINSYNC2:` and the payload in base64url is `.malformed`: no padding, no `+` or `/`,
    ///    nothing else around it, and only the one way to write those bytes. So is a payload off the layout: a version
    ///    other than 2, a service name that isn't 12 Crockford characters, a short field or bytes left over.
    /// 4. A newer code has a newer prefix, `FINSYNC<n>:` with n over 2 (written without leading zeros): that is
    ///    `.unsupportedVersion(n)`, whatever follows, so the screen can say to update.
    ///
    /// `expires` is never compared with this device's clock.
    public static func parse(_ text: String) throws -> JoinCode {
        guard text.utf8.count <= maxTextBytes else { throw DeviceSyncError.malformed }
        if text.utf8.starts(with: legacyPrefix.utf8) { throw DeviceSyncError.unsupportedVersion(1) }
        if let newer = newerVersion(of: text) { throw DeviceSyncError.unsupportedVersion(newer) }
        guard text.utf8.starts(with: prefix.utf8),
              let payload = data(base64url: String(decoding: text.utf8.dropFirst(prefix.utf8.count), as: UTF8.self))
        else { throw DeviceSyncError.malformed }
        return try JoinCode(payload: payload)
    }

    /// `n` of a `FINSYNC<n>:` prefix with n over 2 (at most 9 digits, no leading zero), else nil.
    static func newerVersion(of text: String) -> Int? {
        let head = "FINSYNC"
        guard text.utf8.starts(with: head.utf8) else { return nil }
        let rest = text.utf8.dropFirst(head.utf8.count)
        let digits = rest.prefix { $0 >= 0x30 && $0 <= 0x39 }
        guard (1...9).contains(digits.count), digits.first != 0x30,
              rest.dropFirst(digits.count).first == UInt8(ascii: ":"),
              let n = Int(String(decoding: digits, as: UTF8.self)), n > Int(SyncCrypto.formatVersion) else { return nil }
        return n
    }

    /// The layout, read strictly (see `parse`).
    init(payload: Data) throws {
        var r = try SyncWireReader(payload, maxBytes: Self.maxPayloadBytes)
        guard try r.u8() == SyncCrypto.formatVersion else { throw DeviceSyncError.malformed }
        let deviceID = try SyncDeviceID(bytes: r.fixed(count: SyncDeviceID.byteCount))
        let name = try r.short(max: Self.maxServiceNameBytes)
        guard SyncGroup.isServiceName(name) else { throw DeviceSyncError.malformed }
        let key = try r.fixed(count: Self.secretBytes)
        let expires = try r.u32()
        try r.finish()
        self.init(valid: deviceID, serviceName: String(decoding: name, as: UTF8.self), secret: SymmetricKey(data: key),
                  expires: Date(timeIntervalSince1970: TimeInterval(expires)))
    }

    /// `date` as whole unix seconds, rounded down and held within a u32.
    static func seconds(_ date: Date) -> UInt32 {
        let s = date.timeIntervalSince1970
        guard s.isFinite, s > 0 else { return 0 }
        guard s < Double(UInt32.max) else { return .max }
        return UInt32(s.rounded(.down))
    }

    static func base64url(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    /// Strict: only base64url's 64 characters, a length that's whole bytes, no padding, and the one way to write the
    /// bytes it decodes to (unused trailing bits are zero). Else nil.
    static func data(base64url text: String) -> Data? {
        guard text.utf8.count % 4 != 1, text.utf8.allSatisfy(isBase64URLCharacter) else { return nil }
        var base64 = text.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        base64 += String(repeating: "=", count: (4 - base64.utf8.count % 4) % 4)
        guard let data = Data(base64Encoded: base64), base64url(data) == text else { return nil }
        return data
    }

    private static func isBase64URLCharacter(_ c: UInt8) -> Bool {
        switch c {
        case UInt8(ascii: "A")...UInt8(ascii: "Z"), UInt8(ascii: "a")...UInt8(ascii: "z"),
             UInt8(ascii: "0")...UInt8(ascii: "9"), UInt8(ascii: "-"), UInt8(ascii: "_"):
            return true
        default:
            return false
        }
    }
}

// MARK: The offer

/// What spending an offer gave: its secret the first time; `used` after that; `expired` once its time ran out by the
/// showing device's monotonic clock. Prints no key.
public enum JoinSpend: Equatable, Sendable {
    case fresh(SymmetricKey), used, expired
}

/// The code this device is showing, from the moment it's made until it's spent or runs out: the only place its secret
/// lives, in memory only.
/// - It's spent the moment a connection is ready (`spend`), whatever happens after.
/// - It lasts its lifetime (2 minutes) by this device's monotonic clock: every decision takes the `uptime` it's given.
///   The wall clock (`now`) only fills in the code's `expires`, for show.
/// - Spending erases the secret, and with it the only way to the MAC key (`derive(secret, .joinMAC)`, which is never
///   kept). The TLS key alone stays until expiry, so a later scanner can still connect and be told "used".
/// - At expiry, which any call with a later `uptime` finds, everything goes.
///
/// Thread-safe. Prints as "‹redacted›".
public final class JoinOffer: Sendable {
    /// What the code says besides its secret, to rebuild it for the connection that spends it.
    let deviceID: SyncDeviceID
    let serviceName: String
    let expires: Date
    /// The uptime it runs out at.
    private let deadline: Duration
    private let state: Mutex<State>

    private struct State {
        /// The code, holding the secret: nil once spent or expired.
        var code: JoinCode?
        /// `derive(secret, .joinTLS)`: nil once expired.
        var tlsKey: SymmetricKey?
        var expired = false
    }

    /// A new offer from `deviceID`: a new random secret, and a random 12-character Crockford service name for this
    /// offer only. It runs out at `uptime + lifetime` on this device's monotonic clock; the code's `expires` is
    /// `now + lifetime`.
    public init(deviceID: SyncDeviceID, now: Date, uptime: Duration, lifetime: Duration = .seconds(120)) {
        let key = SymmetricKey(size: .bits256)
        let (seconds, attoseconds) = lifetime.components
        let code = JoinCode(valid: deviceID, serviceName: SyncGroup.newServiceName(after: nil), secret: key,
                            expires: now.addingTimeInterval(TimeInterval(seconds) + TimeInterval(attoseconds) / 1e18))
        self.deviceID = deviceID
        serviceName = code.serviceName
        expires = code.expires
        deadline = uptime + lifetime
        state = Mutex(State(code: code, tlsKey: SyncCrypto.derive(key, .joinTLS)))
    }

    /// The code to show: nil once spent, or once a call with an uptime past its lifetime found it expired.
    public var code: JoinCode? {
        state.withLock { $0.code }
    }

    /// The join connection's TLS key, `derive(secret, .joinTLS)`. It stays after a spend, so a later scanner can
    /// connect and be told "used"; nil from expiry on.
    public func tlsKey(uptime: Duration) -> SymmetricKey? {
        state.withLock { s in
            expireIfDue(&s, uptime: uptime)
            return s.tlsKey
        }
    }

    /// Spends the code: `.fresh` with its secret the first time, erasing it from the offer at once; `.used` after that;
    /// `.expired` from its expiry on.
    public func spend(uptime: Duration) -> JoinSpend {
        state.withLock { s in
            expireIfDue(&s, uptime: uptime)
            if s.expired { return .expired }
            guard let code = s.code else { return .used }
            s.code = nil
            return .fresh(code.secret)
        }
    }

    /// Whole seconds left for the countdown, rounded up: 0 exactly when it has expired.
    public func secondsLeft(uptime: Duration) -> Int {
        state.withLock { s in
            expireIfDue(&s, uptime: uptime)
            guard !s.expired else { return 0 }
            let (seconds, attoseconds) = (deadline - uptime).components
            return Int(seconds) + (attoseconds > 0 ? 1 : 0)
        }
    }

    /// The code again, around the secret a spend gave, for the connection that spent it (its transcript).
    func code(spent key: SymmetricKey) -> JoinCode {
        JoinCode(valid: deviceID, serviceName: serviceName, secret: key, expires: expires)
    }

    private func expireIfDue(_ s: inout State, uptime: Duration) {
        guard !s.expired, uptime >= deadline else { return }
        s = State(code: nil, tlsKey: nil, expired: true)
    }
}

// MARK: Redaction

extension JoinCode: CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    public var description: String { "‹redacted›" }
    public var debugDescription: String { "‹redacted›" }
    /// No children, so `dump` and debuggers that reflect show nothing of the secret.
    public var customMirror: Mirror { Mirror(self, children: [:]) }
}

extension JoinOffer: CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    public var description: String { "‹redacted›" }
    public var debugDescription: String { "‹redacted›" }
    public var customMirror: Mirror { Mirror(self, children: [:]) }
}

extension JoinSpend: CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    public var description: String {
        switch self {
        case .fresh: "fresh(‹redacted›)"
        case .used: "used"
        case .expired: "expired"
        }
    }

    public var debugDescription: String { description }
    public var customMirror: Mirror { Mirror(self, children: [:]) }
}
