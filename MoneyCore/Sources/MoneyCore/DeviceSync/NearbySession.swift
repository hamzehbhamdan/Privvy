import CryptoKit
import Foundation
import Network

// MARK: Keys

/// What one Nearby session is keyed with, made from a group's sync key and epoch: the TLS pre-shared key, the PSK identity
/// (sent in the clear, so it is derived and says nothing about a device), this epoch's Bonjour name, and the key of the
/// post-quantum inner layer. A new epoch is a new set of keys, so a removed device's keys stop connecting at the next
/// rekey. Prints as "‹redacted›".
///
/// - `psk` = HKDF-SHA256(sync key, `finsync/v2/nearby-psk` ‖ epoch u32), 32 bytes;
/// - `identity` = the UTF-8 of the unpadded base64url of HKDF-SHA256(sync key, `finsync/v2/nearby-id` ‖ epoch u32), 16 bytes;
/// - `innerKey` = HKDF-SHA256(sync key, `finsync/v2/nearby-inner` ‖ epoch u32), 32 bytes.
public struct NearbySessionKeys: Sendable {
    public let psk: SymmetricKey
    public let identity: Data
    public let serviceName: String
    public let innerKey: SymmetricKey
    public let epoch: UInt32
    /// The group these keys came from, for checking a peer's hello against its roster.
    let group: SyncGroup

    public init(group: SyncGroup) {
        var context = SyncWireWriter()
        context.u32(group.epoch)
        let epoch = context.data
        let rawID = SyncCrypto.derive(group.syncKey, .nearbyID, context: epoch, byteCount: 16).withUnsafeBytes { Data($0) }
        self.psk = SyncCrypto.derive(group.syncKey, .nearbyPSK, context: epoch)
        self.identity = Data(Self.base64url(rawID).utf8)
        self.serviceName = group.serviceName
        self.innerKey = SyncCrypto.derive(group.syncKey, .nearbyInner, context: epoch)
        self.epoch = group.epoch
        self.group = group
    }

    /// Unpadded base64url (RFC 4648 §5).
    static func base64url(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}

extension NearbySessionKeys: CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    public var description: String { "‹redacted›" }
    public var debugDescription: String { "‹redacted›" }
    /// No children, so `dump` and debuggers that reflect show nothing of the keys.
    public var customMirror: Mirror { Mirror(self, children: [:]) }
}

extension NearbyTLS {
    /// TLS keyed with the group's keys for this epoch, exactly as `parameters(psk:identity:)` does it.
    public static func parameters(_ keys: NearbySessionKeys) -> NWParameters {
        parameters(psk: keys.psk, identity: keys.identity)
    }

    /// The group's Bonjour service for this epoch.
    public static func endpoint(_ keys: NearbySessionKeys) -> NWEndpoint {
        endpoint(serviceName: keys.serviceName)
    }
}

// MARK: Hello

/// The first frame each side sends: which member it is. Checked against the group's roster before any bundle moves.
///
/// Layout, big-endian: `02` ‖ deviceID[16] ‖ short(engineID, 64) ‖ role u8, and nothing after it.
public struct NearbySessionHello: Equatable, Sendable {
    static let maxBytes = 1 + SyncDeviceID.byteCount + 1 + SyncMember.maxEngineIDBytes + 1
    /// The most read before the version is known.
    static let maxReadBytes = 64 * 1024

    public let deviceID: SyncDeviceID
    public let engineID: String
    public let role: DeviceRole

    /// An engine ID over 64 UTF-8 bytes is a programming error.
    public init(deviceID: SyncDeviceID, engineID: String, role: DeviceRole) {
        precondition(engineID.utf8.count <= SyncMember.maxEngineIDBytes, "An engine ID over its cap")
        self.deviceID = deviceID
        self.engineID = engineID
        self.role = role
    }

    public func encoded() -> Data {
        var w = SyncWireWriter()
        w.u8(SyncCrypto.formatVersion)
        w.fixed(deviceID.bytes, count: SyncDeviceID.byteCount)
        w.short(Data(engineID.utf8), max: SyncMember.maxEngineIDBytes)
        w.role(role)
        return w.data
    }

    /// Parses strictly. A first byte other than 2 is `.unsupportedVersion`, whatever follows (within 64 KiB); anything else off the
    /// layout (too long, too short, an engine ID over 64 bytes or not UTF-8, a role that isn't 0 or 1, bytes left over)
    /// is `.malformed`.
    public init(decoding data: Data) throws {
        // The version first: a newer hello can be longer, and says "update", not "malformed". Over 64 KiB is
        // `.malformed` whatever its version; version 2 keeps its exact size.
        var r = try SyncWireReader(data, maxBytes: Self.maxReadBytes)
        let version = try r.u8()
        guard version == SyncCrypto.formatVersion else { throw DeviceSyncError.unsupportedVersion(Int(version)) }
        guard data.count <= Self.maxBytes else { throw DeviceSyncError.malformed }
        let deviceID = try SyncDeviceID(bytes: try r.fixed(count: SyncDeviceID.byteCount))
        let engine = try r.short(max: SyncMember.maxEngineIDBytes)
        guard let engineID = String(validating: engine, as: UTF8.self) else { throw DeviceSyncError.malformed }
        let role = try r.role()
        try r.finish()
        self.init(deviceID: deviceID, engineID: engineID, role: role)
    }

    /// The sender is a member of `g`, and its engine ID and role are the ones the roster lists for it.
    public func matches(_ g: SyncGroup) -> Bool {
        guard let member = g.member(deviceID) else { return false }
        return member.engineID == engineID && member.role == role
    }
}

// MARK: One body for both ways of keying

/// How a Nearby session is keyed: by the old pairing, or by the group's keys. Both share one listener and one client body;
/// the old case goes with the old pairing.
enum NearbyAuth: Sendable {
    case legacy(NearbyPairing)
    case keys(NearbySessionKeys)

    func parameters() -> NWParameters {
        switch self {
        case .legacy(let pairing): NearbyTLS.parameters(pairing)
        case .keys(let keys): NearbyTLS.parameters(keys)
        }
    }

    /// The Bonjour name the listener advertises and the client looks for.
    var serviceName: String {
        switch self {
        case .legacy(let pairing): pairing.serviceName
        case .keys(let keys): keys.serviceName
        }
    }
}
