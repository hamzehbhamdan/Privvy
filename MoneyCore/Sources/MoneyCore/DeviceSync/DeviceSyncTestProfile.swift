import Foundation

/// The isolated "sync test" profile a Debug build runs in when it's launched with `-syncTestStore`, so the iPhone and
/// the Mac can be synced end to end without the person's real data, settings or pairing: its own store, sync files,
/// Keychain item and settings, in a `Money-SyncTest` folder beside the real `Money` one. With `-syncTestSeed` as well,
/// an empty test store gets a small made-up bank (`DeviceSyncTestSeed`). A release build never runs in it, whatever
/// it's launched with.
public struct DeviceSyncTestProfile: Equatable, Sendable {
    public static let storeArgument = "-syncTestStore"
    public static let seedArgument = "-syncTestSeed"
    public static let directoryName = "Money-SyncTest"
    /// The real store's folder and file name (`MoneyContainer.defaultStoreURL`).
    static let realDirectoryName = "Money"
    static let storeFileName = "Money.store"
    static let pairingService = "com.example.money.devicesync.synctest"
    static let defaultsSuite = "com.example.money.synctest"

    /// Running in the test profile.
    public let isActive: Bool
    /// An empty test store gets the made-up bank.
    public let seeds: Bool

    /// `debugBuild`: the app was built for Debug. Only then do the launch arguments count.
    public init(arguments: [String], debugBuild: Bool) {
        isActive = debugBuild && arguments.contains(Self.storeArgument)
        seeds = isActive && arguments.contains(Self.seedArgument)
    }

    /// The person's own profile.
    public static let real = DeviceSyncTestProfile(arguments: [], debugBuild: false)

    /// Where files kept beside the store go (place lists, statement formats, Ask's chats, sync's files). `base` is
    /// Application Support.
    public func supportDirectory(base: URL) -> URL {
        isActive ? base.appendingPathComponent(Self.directoryName, isDirectory: true) : base
    }

    public func storeURL(base: URL) -> URL {
        base.appendingPathComponent(isActive ? Self.directoryName : Self.realDirectoryName, isDirectory: true)
            .appendingPathComponent(Self.storeFileName)
    }

    /// Sync's own files: state, undo copy, CloudKit state (and the files beside it) and the journal.
    public func syncFiles(base: URL) -> DeviceSyncFiles {
        DeviceSyncFiles(directory: supportDirectory(base: base))
    }

    /// Where the Nearby pairing is kept: its own Keychain item in the test profile.
    public func pairingStore() -> KeychainPairingStore {
        isActive ? KeychainPairingStore(service: Self.pairingService) : KeychainPairingStore()
    }

    /// Where sync's keyring is kept: its own Keychain item in the test profile, under the same test service as the
    /// pairing.
    public func keyringStore() -> KeychainSyncKeyringStore {
        isActive ? KeychainSyncKeyringStore(service: Self.pairingService) : KeychainSyncKeyringStore()
    }

    /// The settings suite to use instead of the standard one, nil for the standard one.
    public var defaultsSuiteName: String? {
        isActive ? Self.defaultsSuite : nil
    }
}

/// A tiny made-up bank for the sync test profile: one item, "Test Bank" (`synctest-item`), one checking account and
/// ten transactions at obviously fake places. Never real data, and never written over anything.
public enum DeviceSyncTestSeed {
    public static let itemID = "synctest-item"
    public static let accountID = "synctest-checking"

    /// The bank as of `today`, the same every time for the same day.
    public static func bank(today: DayKey, now: Date) -> (item: Item, account: Account, transactions: [Transaction]) {
        let item = Item(id: itemID, institutionName: "Test Bank", lastSyncAt: now, historyComplete: true)
        let account = Account(id: accountID, itemID: itemID, name: "Test Checking", kind: .depository, subtype: "checking",
                              currentCents: 250_000, availableCents: 250_000, balanceAsOf: now)
        // (days ago, merchant, cents out; money in is negative)
        let rows: [(Int, String, Cents)] = [
            (1, "Test Coffee", 475), (2, "Test Grocer", 6_420), (3, "Test Coffee", 525), (5, "Test Payroll", -210_000),
            (6, "Test Gas", 3_810), (8, "Test Grocer", 4_975), (10, "Test Books", 1_899), (13, "Test Coffee", 450),
            (17, "Test Grocer", 7_230), (21, "Test Gas", 4_105),
        ]
        let transactions = rows.enumerated().map { index, row in
            Transaction(id: "synctest-txn-\(index + 1)", accountID: accountID, day: today.adding(days: -row.0),
                        amountCents: row.2, name: row.1, merchantName: row.1)
        }
        return (item, account, transactions)
    }

    /// Writes the bank into `store`, only on the iPhone (`role`; the Mac gets its banks from it), only in a test
    /// profile that seeds and only when the store holds nothing yet (no banks, accounts, transactions or assets). True
    /// when it wrote it.
    public static func seed(_ store: StoreActor, profile: DeviceSyncTestProfile, role: DeviceRole, today: DayKey,
                            now: Date) async throws -> Bool {
        guard profile.isActive, profile.seeds, role == .phone else { return false }
        var payload = try await store.exportPayload(now: now)
        guard payload.items.isEmpty, payload.accounts.isEmpty, payload.transactions.isEmpty,
              payload.manualAssets.isEmpty else { return false }
        let bank = bank(today: today, now: now)
        payload.items = [bank.item]
        payload.accounts = [bank.account]
        payload.transactions = bank.transactions
        try await store.applySyncedPayload(payload)
        return true
    }
}
