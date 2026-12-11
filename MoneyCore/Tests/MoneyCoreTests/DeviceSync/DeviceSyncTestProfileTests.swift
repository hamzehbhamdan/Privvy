import Foundation
import Testing
@testable import MoneyCore

/// The Debug-only sync test profile (`-syncTestStore`, `-syncTestSeed`): where it keeps things, and the made-up bank it
/// seeds. It must never touch the real profile's store, sync files, pairing or settings.
@Suite struct DeviceSyncTestProfileTests {
    let base = URL(fileURLWithPath: "/tmp/AppSupport", isDirectory: true)
    let t0 = Date(timeIntervalSince1970: 1_800_000_000)
    let today = DayKey(2026, 12, 9)

    func makeStore() throws -> StoreActor {
        StoreActor(modelContainer: try MoneyContainer.make(inMemory: true))
    }

    // MARK: When it's on

    @Test func testProfileOnlyInADebugBuildLaunchedForIt() {
        let both = ["Finances", "-syncTestStore", "-syncTestSeed"]
        let debug = DeviceSyncTestProfile(arguments: both, debugBuild: true)
        #expect(debug.isActive && debug.seeds)

        // A release build ignores the arguments.
        let release = DeviceSyncTestProfile(arguments: both, debugBuild: false)
        #expect(!release.isActive && !release.seeds)

        // No arguments: the real profile.
        let plain = DeviceSyncTestProfile(arguments: ["Finances"], debugBuild: true)
        #expect(!plain.isActive && !plain.seeds)
        #expect(plain == .real)

        // Seeding only ever happens in the test profile.
        let seedOnly = DeviceSyncTestProfile(arguments: ["Finances", "-syncTestSeed"], debugBuild: true)
        #expect(!seedOnly.isActive && !seedOnly.seeds)

        // The store argument alone: the test profile, nothing seeded.
        let storeOnly = DeviceSyncTestProfile(arguments: ["Finances", "-syncTestStore"], debugBuild: true)
        #expect(storeOnly.isActive && !storeOnly.seeds)

        // A value that merely contains the word isn't the argument.
        let lookalike = DeviceSyncTestProfile(arguments: ["Finances", "-syncTestStoreX", "x-syncTestStore"], debugBuild: true)
        #expect(!lookalike.isActive)
    }

    // MARK: Where it keeps things

    @Test func realProfileKeepsTheUsualPlaces() throws {
        let real = DeviceSyncTestProfile.real
        #expect(real.supportDirectory(base: base) == base)
        #expect(real.storeURL(base: base) == base.appendingPathComponent("Money", isDirectory: true)
            .appendingPathComponent("Money.store"))
        #expect(real.syncFiles(base: base).directory == base)
        #expect(real.pairingStore().service == KeychainPairingStore().service)
        #expect(real.pairingStore().account == KeychainPairingStore().account)
        #expect(real.defaultsSuiteName == nil)

        // The same store the app has always opened.
        let support = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                                  appropriateFor: nil, create: false)
        #expect(real.storeURL(base: support) == (try MoneyContainer.defaultStoreURL()))
        // The same sync files the app has always used.
        #expect(real.syncFiles(base: support).directory == (try DeviceSyncFiles.standard()).directory)
    }

    @Test func testProfileKeepsEverythingApart() {
        let test = DeviceSyncTestProfile(arguments: ["-syncTestStore"], debugBuild: true)
        let real = DeviceSyncTestProfile.real
        let folder = base.appendingPathComponent("Money-SyncTest", isDirectory: true)

        #expect(test.supportDirectory(base: base) == folder)
        #expect(test.storeURL(base: base) == folder.appendingPathComponent("Money.store"))
        #expect(test.storeURL(base: base) != real.storeURL(base: base))

        // Every sync file (state, undo copy, CloudKit state and its siblings, journal) is in the test folder.
        let files = test.syncFiles(base: base)
        for url in [files.state, files.undo, files.iCloudState, files.journal] {
            #expect(url.deletingLastPathComponent() == folder)
        }
        let realFiles = real.syncFiles(base: base)
        #expect(Set([files.state, files.undo, files.iCloudState, files.journal])
            .isDisjoint(with: [realFiles.state, realFiles.undo, realFiles.iCloudState, realFiles.journal]))

        // Its own Keychain item and its own settings.
        #expect(test.pairingStore().service == "com.example.money.devicesync.synctest")
        #expect(test.pairingStore().service != real.pairingStore().service)
        #expect(test.defaultsSuiteName == "com.example.money.synctest")
    }

    @Test func testProfileKeepsItsOwnKeyring() {
        let test = DeviceSyncTestProfile(arguments: ["-syncTestStore"], debugBuild: true)
        let real = DeviceSyncTestProfile.real
        #expect(test.keyringStore().service == "com.example.money.devicesync.synctest")
        #expect(real.keyringStore().service == "com.example.money.devicesync")
        #expect(real.keyringStore().service == KeychainSyncKeyringStore().service)
        #expect(test.keyringStore().service != real.keyringStore().service)
        // The same account in both: the service keeps them apart.
        #expect(test.keyringStore().account == "sync.keyring" && real.keyringStore().account == "sync.keyring")
        // A release build launched with the argument keeps the real keyring.
        let release = DeviceSyncTestProfile(arguments: ["-syncTestStore"], debugBuild: false)
        #expect(release.keyringStore().service == real.keyringStore().service)
    }

    // MARK: The made-up bank

    @Test func seedIsATinyObviouslyFakeBank() throws {
        let bank = DeviceSyncTestSeed.bank(today: today, now: t0)
        #expect(bank.item.id == "synctest-item")
        #expect(bank.item.institutionName == "Test Bank")
        #expect(bank.item.transactionsCursor == nil)
        #expect(!bank.item.isImported)

        #expect(bank.account.itemID == bank.item.id)
        #expect(bank.account.kind == .depository)
        #expect(bank.account.mask == nil)
        #expect(bank.account.name.hasPrefix("Test "))

        #expect((8...12).contains(bank.transactions.count))
        #expect(Set(bank.transactions.map(\.id)).count == bank.transactions.count)
        for t in bank.transactions {
            #expect(t.accountID == bank.account.id)
            #expect(t.id.hasPrefix("synctest-"))
            #expect(t.name.hasPrefix("Test "))
            #expect(t.merchantName?.hasPrefix("Test ") == true)
            #expect(t.day <= today && t.day >= today.adding(days: -30))
            #expect(t.note == nil)
            #expect(!t.pending)
        }
        let merchants = Set(bank.transactions.compactMap(\.merchantName))
        #expect(merchants.isSuperset(of: ["Test Coffee", "Test Grocer"]))
        // Money in as well as out, so the screens have both.
        #expect(bank.transactions.contains { $0.amountCents < 0 })
        #expect(bank.transactions.contains { $0.amountCents > 0 })

        // The same day gives the same bank: two runs never differ.
        let again = DeviceSyncTestSeed.bank(today: today, now: t0)
        #expect(again.transactions == bank.transactions)
    }

    @Test func seedFillsOnlyAnEmptyTestStore() async throws {
        let seeding = DeviceSyncTestProfile(arguments: ["-syncTestStore", "-syncTestSeed"], debugBuild: true)

        // Outside the test profile, or in it without the seed argument: nothing.
        for profile in [DeviceSyncTestProfile.real, DeviceSyncTestProfile(arguments: ["-syncTestStore"], debugBuild: true),
                        DeviceSyncTestProfile(arguments: ["-syncTestStore", "-syncTestSeed"], debugBuild: false)] {
            let store = try makeStore()
            try await store.bootstrap()
            #expect(try await DeviceSyncTestSeed.seed(store, profile: profile, role: .phone, today: today, now: t0) == false)
            #expect(try await store.loadLedger().items.isEmpty)
            #expect(try await store.loadLedger().transactions.isEmpty)
        }

        // An empty test store: the bank, its account and its rows, with the categories it already had.
        let store = try makeStore()
        try await store.bootstrap()
        let categories = try await store.loadLedger().categories
        // Only the iPhone seeds: the Mac's bank comes from it, so it never gets a Test Bank of its own.
        let macStore = try makeStore()
        try await macStore.bootstrap()
        #expect(try await DeviceSyncTestSeed.seed(macStore, profile: seeding, role: .mac, today: today, now: t0) == false)
        #expect(try await macStore.loadLedger().items.isEmpty)
        #expect(try await macStore.loadLedger().transactions.isEmpty)

        #expect(try await DeviceSyncTestSeed.seed(store, profile: seeding, role: .phone, today: today, now: t0))
        let seeded = try await store.loadLedger()
        let bank = DeviceSyncTestSeed.bank(today: today, now: t0)
        #expect(seeded.items.map(\.id) == ["synctest-item"])
        #expect(seeded.items.first?.transactionsCursor == nil)
        #expect(seeded.accounts.map(\.id) == [bank.account.id])
        #expect(Set(seeded.transactions.map(\.id)) == Set(bank.transactions.map(\.id)))
        #expect(seeded.categories.map(\.id) == categories.map(\.id))

        // Never over data that's there: a second launch, or a store with anything in it, is left alone.
        #expect(try await DeviceSyncTestSeed.seed(store, profile: seeding, role: .phone, today: today.adding(days: 1),
                                                  now: t0) == false)
        #expect(try await store.loadLedger().transactions.count == bank.transactions.count)

        let withBank = try makeStore()
        try await withBank.bootstrap()
        try await withBank.upsertItem(Item(id: "other-item", institutionName: "Coffee Shop Bank"))
        #expect(try await DeviceSyncTestSeed.seed(withBank, profile: seeding, role: .phone, today: today, now: t0) == false)
        #expect(try await withBank.loadLedger().items.map(\.id) == ["other-item"])

        let withAsset = try makeStore()
        try await withAsset.bootstrap()
        try await withAsset.upsertManualAsset(ManualAsset(name: "Test Car", valueCents: 500_000, updatedAt: t0), day: today)
        #expect(try await DeviceSyncTestSeed.seed(withAsset, profile: seeding, role: .phone, today: today, now: t0) == false)
        #expect(try await withAsset.loadLedger().items.isEmpty)
    }
}
