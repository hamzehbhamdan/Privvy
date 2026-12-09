import Foundation
import Security
import Synchronization

/// What the Mac's QR code carries: the Mac's device ID, its Bonjour service name and a random 32-byte key. Both devices
/// keep it in their Keychain (this device only); Nearby connections are keyed with it (`NearbyTLS`).
public struct NearbyPairing: Codable, Equatable, Sendable {
    public var macDeviceID: String
    public var serviceName: String
    public var key: Data

    public static let keyByteCount = 32
    static let qrPrefix = "FINSYNC1:"
    /// A real pairing's QR text is a few hundred bytes; anything longer is refused before it's decoded.
    static let maxQRBytes = 4096

    public init(macDeviceID: String, serviceName: String, key: Data) {
        self.macDeviceID = macDeviceID
        self.serviceName = serviceName
        self.key = key
    }

    /// A fresh pairing: a new random key and a new service name. Pairing again replaces the old one, so a phone holding
    /// the old key can no longer connect.
    public static func generate(macDeviceID: String) -> NearbyPairing {
        let key = randomBytes(keyByteCount)
        let tag = randomBytes(3).map { String(format: "%02x", $0) }.joined()
        return NearbyPairing(macDeviceID: macDeviceID, serviceName: "Finances-" + tag, key: key)
    }

    /// `"FINSYNC1:"` followed by the pairing as JSON, base64url-encoded without padding.
    public var qrString: String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        // Encoding three plain fields can't fail.
        let json = (try? encoder.encode(self)) ?? Data()
        return Self.qrPrefix + Self.base64url(json)
    }

    /// Reads a QR code's text. Anything but a well-formed pairing with a 32-byte key and non-empty names, in at most
    /// 4 KB, is `.malformed`.
    public init(qrString: String) throws {
        guard qrString.utf8.count <= Self.maxQRBytes else { throw DeviceSyncError.malformed }
        let text = qrString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.utf8.starts(with: Self.qrPrefix.utf8),
              let json = Self.data(base64url: String(decoding: text.utf8.dropFirst(Self.qrPrefix.utf8.count),
                                                     as: UTF8.self)),
              let pairing = try? JSONDecoder().decode(NearbyPairing.self, from: json),
              pairing.key.count == Self.keyByteCount,
              !pairing.macDeviceID.isEmpty,
              !pairing.serviceName.isEmpty
        else { throw DeviceSyncError.malformed }
        self = pairing
    }

    private static func randomBytes(_ count: Int) -> Data {
        var bytes = [UInt8](repeating: 0, count: count)
        let status = SecRandomCopyBytes(kSecRandomDefault, count, &bytes)
        // Never fall back to a weak or empty key.
        precondition(status == errSecSuccess, "SecRandomCopyBytes failed")
        return Data(bytes)
    }

    private static func base64url(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    /// Strict: only the base64url alphabet, no padding.
    private static func data(base64url text: String) -> Data? {
        guard !text.isEmpty, text.count % 4 != 1,
              text.utf8.allSatisfy({ $0.isBase64URLDigit }) else { return nil }
        var base64 = text.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        base64 += String(repeating: "=", count: (4 - base64.count % 4) % 4)
        return Data(base64Encoded: base64)
    }
}

private extension UInt8 {
    var isBase64URLDigit: Bool {
        (0x41...0x5A).contains(self) || (0x61...0x7A).contains(self) || (0x30...0x39).contains(self)
            || self == 0x2D || self == 0x5F
    }
}

/// Where a device keeps its one pairing. Saving replaces any earlier pairing: there's never a second peer.
public protocol PairingStore: Sendable {
    func load() -> NearbyPairing?
    func save(_ p: NearbyPairing) throws
    func delete()
}

/// The pairing as one generic-password Keychain item, readable after first unlock, on this device only, never synced.
public struct KeychainPairingStore: PairingStore {
    public let service: String
    public let account: String

    public init(service: String = "com.example.money.devicesync", account: String = "nearby.pairing") {
        self.service = service
        self.account = account
    }

    private var query: [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecUseDataProtectionKeychain as String: true,
        ]
    }

    public func load() -> NearbyPairing? {
        var q = query
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var out: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let data = out as? Data else { return nil }
        return try? JSONDecoder().decode(NearbyPairing.self, from: data)
    }

    public func save(_ p: NearbyPairing) throws {
        delete()
        var add = query
        add[kSecValueData as String] = try JSONEncoder().encode(p)
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        let status = SecItemAdd(add as CFDictionary, nil)
        guard status == errSecSuccess else { throw VaultError.keychain(status) }
    }

    public func delete() {
        _ = SecItemDelete(query as CFDictionary)
    }
}

/// In memory, for tests and previews.
public final class MemoryPairingStore: PairingStore {
    private let pairing = Mutex<NearbyPairing?>(nil)

    public init() {}

    public func load() -> NearbyPairing? { pairing.withLock { $0 } }
    public func save(_ p: NearbyPairing) throws { pairing.withLock { $0 = p } }
    public func delete() { pairing.withLock { $0 = nil } }
}
