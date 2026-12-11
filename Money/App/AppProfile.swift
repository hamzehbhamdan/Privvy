import Foundation
import MoneyCore

/// Where the app keeps what it saves, and whether it may reach outside itself. Normally the usual places. A Debug build
/// launched with `-syncTestStore` runs in the isolated sync test profile (`DeviceSyncTestProfile`), for checking sync
/// end to end without the person's real data: its own store, settings, files beside the store and Nearby pairing, and
/// no Plaid, widgets, notifications, Siri suggestions, Ollama, iCloud or scheduled refreshes. Release builds never do.
enum AppProfile {
    static let syncTest: DeviceSyncTestProfile = {
        #if DEBUG
        DeviceSyncTestProfile(arguments: ProcessInfo.processInfo.arguments, debugBuild: true)
        #else
        DeviceSyncTestProfile.real
        #endif
    }()

    /// Running in the sync test profile.
    static var isSyncTest: Bool { syncTest.isActive }

    /// Every setting the app saves (and `@AppStorage`, through `.defaultAppStorage`). The test profile has its own.
    /// One instance, so observers can name it; UserDefaults is thread-safe.
    nonisolated(unsafe) static let defaults: UserDefaults = syncTest.defaultsSuiteName.flatMap(UserDefaults.init(suiteName:)) ?? .standard

    private static func applicationSupport() throws -> URL {
        try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
    }

    /// The folder for files kept beside the store (created if it isn't there yet).
    static func supportDirectory() throws -> URL {
        let dir = syncTest.supportDirectory(base: try applicationSupport())
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    /// A file kept beside the store, such as the place lists or Ask's chats.
    static func supportFile(_ name: String) -> URL? {
        try? supportDirectory().appendingPathComponent(name)
    }

    static func storeURL() throws -> URL {
        syncTest.storeURL(base: try applicationSupport())
    }

    static func deviceSyncFiles() throws -> DeviceSyncFiles {
        DeviceSyncFiles(directory: try supportDirectory())
    }

    /// The pairing from before the update: only read (to tell a device paired the old way) and deleted.
    static func pairingStore() -> KeychainPairingStore {
        syncTest.pairingStore()
    }

    /// Sync's keyring: this device's identity, and its group once it has one.
    static func keyringStore() -> KeychainSyncKeyringStore {
        syncTest.keyringStore()
    }
}
