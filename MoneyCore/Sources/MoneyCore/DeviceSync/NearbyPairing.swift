import Foundation
import Security
import Synchronization

/// The pairing from before the update: the Mac's device ID, its Bonjour service name and a random 32-byte key, kept in
/// each device's Keychain (this device only). Nothing connects with it any more: it's kept only so the controller can
/// tell a device paired the old way (`DeviceSyncUpgrade.isLegacy`) and delete the item once it has joined a group.
/// Its old QR text (`FINSYNC1:`) is refused by `JoinCode.parse`.
public struct NearbyPairing: Codable, Equatable, Sendable {
    public var macDeviceID: String
    public var serviceName: String
    public var key: Data

    public static let keyByteCount = 32

    public init(macDeviceID: String, serviceName: String, key: Data) {
        self.macDeviceID = macDeviceID
        self.serviceName = serviceName
        self.key = key
    }

    /// A pairing as the old version made one: a new random key and a `Finances-` service name. For tests of the old
    /// item only.
    public static func generate(macDeviceID: String) -> NearbyPairing {
        let key = randomBytes(keyByteCount)
        let tag = randomBytes(3).map { String(format: "%02x", $0) }.joined()
        return NearbyPairing(macDeviceID: macDeviceID, serviceName: NearbyOldMac.servicePrefix + tag, key: key)
    }

    private static func randomBytes(_ count: Int) -> Data {
        var bytes = [UInt8](repeating: 0, count: count)
        let status = SecRandomCopyBytes(kSecRandomDefault, count, &bytes)
        // Never fall back to a weak or empty key.
        precondition(status == errSecSuccess, "SecRandomCopyBytes failed")
        return Data(bytes)
    }
}

/// Where a device keeps its one pairing from before the update. Saving replaces any earlier pairing.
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
