// Where the CLI and lock settings live. They gate the command-line tool, so they're kept in the Keychain, where another
// program running as the same user can't rewrite them (UserDefaults would let it).
import Foundation
import Synchronization

/// One opaque blob holding the settings. Neither store logs anything.
public protocol CLISettingsStore: Sendable {
    /// The stored bytes, or nil when there's no item. Throws when there may be one that couldn't be read: the caller
    /// then mustn't write the defaults over it (`CLISettingsPersistence`).
    func read() throws -> Data?
    func write(_ data: Data) throws
}

/// A data-protection Keychain item: generic password, account `cli.settings`, readable after first unlock, never
/// synced or backed up. It's stored through `KeychainVault`, so it has the same query shape and update-then-add.
public final class KeychainCLISettingsStore: CLISettingsStore {
    static let account = "cli.settings"
    private let vault: KeychainVault

    public init(service: String) {
        vault = KeychainVault(service: service)
    }

    /// Nil when there's no item. Throws when the Keychain can't be read (locked, refused, unusable) or the item isn't
    /// text: loading then falls back to the defaults, and nothing is written over the item.
    public func read() throws -> Data? {
        try vault.get(Self.account).map { Data($0.utf8) }
    }

    /// The settings are always UTF-8 JSON, which `KeychainVault` stores as text.
    public func write(_ data: Data) throws {
        guard let text = String(data: data, encoding: .utf8) else { throw VaultError.corruptValue }
        try vault.set(text, for: Self.account)
    }
}

/// For tests, and for when the Keychain isn't usable.
public final class InMemoryCLISettingsStore: CLISettingsStore {
    private let data = Mutex<Data?>(nil)

    public init() {}

    public func read() -> Data? { data.withLock { $0 } }
    public func write(_ data: Data) throws { self.data.withLock { $0 = data } }
}
