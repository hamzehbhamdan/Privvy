import Foundation
import Security
import Synchronization

public enum VaultError: Error, Equatable, Sendable {
    case keychain(OSStatus)
    case corruptValue
    /// True when the process has no keychain entitlement (errSecMissingEntitlement, -34018).
    public var isMissingEntitlement: Bool {
        if case .keychain(let s) = self { return s == -34018 }
        return false
    }
}

/// Key names shared by every `SecretVault`.
enum VaultKey {
    static func plaidClientID(_ e: PlaidEnvironment) -> String { "plaid.\(e.rawValue).clientID" }
    static func plaidSecret(_ e: PlaidEnvironment) -> String { "plaid.\(e.rawValue).secret" }
    static func accessToken(_ itemID: String) -> String { "plaid.token.\(itemID)" }
    static let clientUserID = "plaid.clientUserID"
    static let alphaVantage = "alphavantage.key"
}

/// Generic-password Keychain items, readable after first unlock, never synced or backed up.
/// Never logs anything.
public final class KeychainVault: SecretVault, @unchecked Sendable {
    public let service: String

    public init(service: String = "com.example.money") {
        self.service = service
    }

    // MARK: SecretVault

    public func plaidCredentials(for environment: PlaidEnvironment) throws -> PlaidCredentials? {
        guard let id = try get(VaultKey.plaidClientID(environment)),
              let secret = try get(VaultKey.plaidSecret(environment)) else { return nil }
        return PlaidCredentials(clientID: id, secret: secret, environment: environment)
    }

    public func setPlaidCredentials(_ c: PlaidCredentials) throws {
        try set(c.clientID, for: VaultKey.plaidClientID(c.environment))
        try set(c.secret, for: VaultKey.plaidSecret(c.environment))
    }

    public func accessToken(itemID: String) throws -> String? { try get(VaultKey.accessToken(itemID)) }
    public func setAccessToken(_ token: String, itemID: String) throws { try set(token, for: VaultKey.accessToken(itemID)) }
    public func removeAccessToken(itemID: String) throws { try remove(VaultKey.accessToken(itemID)) }

    public func clientUserID() throws -> String {
        if let existing = try get(VaultKey.clientUserID) { return existing }
        let fresh = UUID().uuidString
        try set(fresh, for: VaultKey.clientUserID)
        return fresh
    }

    public func alphaVantageKey() throws -> String? { try get(VaultKey.alphaVantage) }

    public func setAlphaVantageKey(_ key: String?) throws {
        if let key, !key.isEmpty { try set(key, for: VaultKey.alphaVantage) } else { try remove(VaultKey.alphaVantage) }
    }

    public func removeAll() throws {
        let status = SecItemDelete(baseQuery() as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw VaultError.keychain(status) }
    }

    // MARK: Primitives

    private func baseQuery(account: String? = nil) -> [String: Any] {
        var q: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecUseDataProtectionKeychain as String: true,
        ]
        if let account { q[kSecAttrAccount as String] = account }
        return q
    }

    func get(_ key: String) throws -> String? {
        var q = baseQuery(account: key)
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var out: CFTypeRef?
        let status = SecItemCopyMatching(q as CFDictionary, &out)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess else { throw VaultError.keychain(status) }
        guard let data = out as? Data, let s = String(data: data, encoding: .utf8) else { throw VaultError.corruptValue }
        return s
    }

    func set(_ value: String, for key: String) throws {
        let data = Data(value.utf8)
        let update = SecItemUpdate(baseQuery(account: key) as CFDictionary,
                                   [kSecValueData as String: data] as CFDictionary)
        if update == errSecSuccess { return }
        guard update == errSecItemNotFound else { throw VaultError.keychain(update) }
        var add = baseQuery(account: key)
        add[kSecValueData as String] = data
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        let status = SecItemAdd(add as CFDictionary, nil)
        guard status == errSecSuccess else { throw VaultError.keychain(status) }
    }

    func remove(_ key: String) throws {
        let status = SecItemDelete(baseQuery(account: key) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw VaultError.keychain(status) }
    }

    /// Probes whether this process can use the data-protection keychain (false in unsigned test runners).
    public static func isUsable(service: String = "com.example.money.probe") -> Bool {
        let v = KeychainVault(service: service)
        do {
            try v.set("probe", for: "probe")
            try v.removeAll()
            return true
        } catch {
            return false
        }
    }
}

/// Thread-safe in-memory vault for tests and previews.
public final class InMemoryVault: SecretVault, Sendable {
    private let items = Mutex<[String: String]>([:])

    public init() {}

    public func plaidCredentials(for environment: PlaidEnvironment) throws -> PlaidCredentials? {
        items.withLock { d in
            guard let id = d[VaultKey.plaidClientID(environment)], let s = d[VaultKey.plaidSecret(environment)] else { return nil }
            return PlaidCredentials(clientID: id, secret: s, environment: environment)
        }
    }

    public func setPlaidCredentials(_ c: PlaidCredentials) throws {
        items.withLock {
            $0[VaultKey.plaidClientID(c.environment)] = c.clientID
            $0[VaultKey.plaidSecret(c.environment)] = c.secret
        }
    }

    public func accessToken(itemID: String) throws -> String? { items.withLock { $0[VaultKey.accessToken(itemID)] } }
    public func setAccessToken(_ token: String, itemID: String) throws { items.withLock { $0[VaultKey.accessToken(itemID)] = token } }
    public func removeAccessToken(itemID: String) throws { items.withLock { $0[VaultKey.accessToken(itemID)] = nil } }

    public func clientUserID() throws -> String {
        items.withLock { d in
            if let e = d[VaultKey.clientUserID] { return e }
            let fresh = UUID().uuidString
            d[VaultKey.clientUserID] = fresh
            return fresh
        }
    }

    public func alphaVantageKey() throws -> String? { items.withLock { $0[VaultKey.alphaVantage] } }

    public func setAlphaVantageKey(_ key: String?) throws {
        items.withLock { $0[VaultKey.alphaVantage] = (key?.isEmpty == false) ? key : nil }
    }

    public func removeAll() throws { items.withLock { $0.removeAll() } }
}
