import Foundation
import Testing
@testable import MoneyCore

@Suite("Backup codec")
struct BackupCodecTests {
    static func payload() -> BackupPayload {
        BackupPayload(exportedAt: Date(timeIntervalSince1970: 1_700_000_000),
                      items: [StoreFx.item], accounts: [StoreFx.account], transactions: [StoreFx.txn("t1")],
                      categories: Category.seed,
                      holdings: [Holding(accountID: "acc1", securityID: "s", quantity: Decimal(string: "12.345678")!, price: Decimal(string: "250.123")!, valueCents: 1)],
                      budgets: [BudgetPlan(month: MonthKey(year: 2026, month: 3), lines: [.dining: 5], createdBy: .user)])
    }

    @Test func roundTrip() throws {
        let p = Self.payload()
        let data = try BackupCodec.encode(p, password: "correct horse", rounds: 1_000)
        let back = try BackupCodec.decode(data, password: "correct horse")
        #expect(back.items == p.items && back.accounts == p.accounts && back.transactions == p.transactions)
        #expect(back.holdings == p.holdings && back.budgets == p.budgets && back.exportedAt == p.exportedAt)
        #expect(back.categories == p.categories)
    }

    @Test func envelopeShape() throws {
        let data = try BackupCodec.encode(Self.payload(), password: "pw", rounds: 1_000)
        let obj = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(obj["format"] as? String == "money-backup" && obj["version"] as? Int == 1)
        #expect(obj["kdf"] as? String == "pbkdf2-sha256" && obj["rounds"] as? Int == 1_000)
        #expect(Data(base64Encoded: obj["salt"] as! String)?.count == 16)
        #expect(Data(base64Encoded: obj["nonce"] as! String)?.count == 12)
        #expect(!String(decoding: data, as: UTF8.self).contains("Test Bank"))
    }

    @Test func defaultRoundsIs600k() { #expect(BackupCodec.defaultRounds == 600_000) }

    @Test func wrongPassword() throws {
        let data = try BackupCodec.encode(Self.payload(), password: "right", rounds: 1_000)
        #expect(throws: BackupError.wrongPassword) { try BackupCodec.decode(data, password: "wrong") }
    }

    @Test func tamperedCiphertextFails() throws {
        let data = try BackupCodec.encode(Self.payload(), password: "pw", rounds: 1_000)
        var obj = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        var ct = try #require(Data(base64Encoded: obj["ciphertext"] as! String))
        ct[ct.startIndex + 5] ^= 0x01
        obj["ciphertext"] = ct.base64EncodedString()
        let bad = try JSONSerialization.data(withJSONObject: obj)
        #expect(throws: BackupError.self) { try BackupCodec.decode(bad, password: "pw") }
    }

    @Test func tamperedRoundsFails() throws {
        let data = try BackupCodec.encode(Self.payload(), password: "pw", rounds: 1_000)
        var obj = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        obj["rounds"] = 1_001
        let bad = try JSONSerialization.data(withJSONObject: obj)
        #expect(throws: BackupError.self) { try BackupCodec.decode(bad, password: "pw") }
    }

    @Test func garbageIsMalformed() {
        #expect(throws: BackupError.malformed) { try BackupCodec.decode(Data("nope".utf8), password: "pw") }
    }

    @Test func exportImportThroughStore() async throws {
        let s = try await StoreFx.seeded()
        try await s.applyTransactionSync(itemID: "item1", added: [StoreFx.txn("a"), StoreFx.txn("b")], modified: [], removedIDs: [], nextCursor: "c5")
        try await s.upsertManualAsset(ManualAsset(name: "Car", valueCents: 5, updatedAt: Date(timeIntervalSince1970: 1)), day: DayKey(2026, 1, 1))
        try await s.replaceRecurring(itemID: "item1", streams: [RecurringStream(id: "r", merchant: "A", cadence: .monthly, typicalCents: 1, lastDay: DayKey(2026, 1, 1), source: .plaid)])
        try await s.replaceNetWorthDays([NetWorthDay(day: DayKey(2026, 1, 1), totalCents: 1, cashCents: 1, investmentsCents: nil, investmentsSource: .none)])
        let before = try await s.loadLedger()
        let data = try BackupCodec.encode(try await s.exportPayload(), password: "pw", rounds: 1_000)

        let fresh = try StoreFx.makeStore()
        try await fresh.importPayload(try BackupCodec.decode(data, password: "pw"))
        let after = try await fresh.loadLedger()
        #expect(after.transactions == before.transactions && after.accounts == before.accounts)
        #expect(after.categories == before.categories && after.manualAssets == before.manualAssets)
        #expect(after.snapshots == before.snapshots && after.recurring == before.recurring)
        #expect(try await fresh.loadNetWorthDays().count == 1)
        let item = try #require(after.items.first)
        #expect(item.status == .loginRequired && item.lastErrorCode == "RELINK_AFTER_IMPORT" && item.transactionsCursor == nil)
    }
}

/// The rule `AppLock` applies when the app comes back to the front.
@Suite("App lock policy")
struct AppLockPolicyTests {
    let now = ContinuousClock.now

    func away(_ seconds: Duration, timeout: Duration = AppLockPolicy.defaultTimeout) -> Bool {
        AppLockPolicy.shouldLock(backgroundedAt: now - seconds, now: now, timeout: timeout)
    }

    @Test func fiveMinutesByDefault() { #expect(AppLockPolicy.defaultTimeout == .seconds(300)) }
    @Test func neverBackgroundedStaysOpen() { #expect(!AppLockPolicy.shouldLock(backgroundedAt: nil, now: now)) }
    @Test func shortBackgroundStaysOpen() {
        #expect(!away(.seconds(299)))
        #expect(!away(.seconds(300) - .nanoseconds(1)))
        #expect(!away(.zero))
    }
    @Test func atTimeoutLocks() {
        #expect(away(.seconds(300)))
        #expect(away(.seconds(3 * 3600)))
    }
    /// The Mac's "Lock after" setting.
    @Test func customTimeout() {
        #expect(away(.seconds(10), timeout: .seconds(5)))
        #expect(!away(.seconds(59), timeout: .seconds(60)))
        #expect(away(.seconds(3600), timeout: .seconds(3600)))
    }
    @Test func clockGoingBackwardsLocks() {
        #expect(AppLockPolicy.shouldLock(backgroundedAt: now + .seconds(60), now: now))
        #expect(AppLockPolicy.shouldLock(backgroundedAt: now + .nanoseconds(1), now: now))
    }
}

@Suite("Vaults")
struct VaultTests {
    static func exercise(_ v: any SecretVault) throws {
        #expect(try v.plaidCredentials(for: .sandbox) == nil)
        let c = PlaidCredentials(clientID: "id", secret: "sec", environment: .sandbox)
        try v.setPlaidCredentials(c)
        #expect(try v.plaidCredentials(for: .sandbox) == c)
        #expect(try v.plaidCredentials(for: .production) == nil)
        try v.setPlaidCredentials(PlaidCredentials(clientID: "id2", secret: "sec2", environment: .sandbox))
        #expect(try v.plaidCredentials(for: .sandbox)?.secret == "sec2")

        #expect(try v.accessToken(itemID: "i") == nil)
        try v.setAccessToken("tok", itemID: "i")
        #expect(try v.accessToken(itemID: "i") == "tok")
        try v.removeAccessToken(itemID: "i")
        #expect(try v.accessToken(itemID: "i") == nil)

        let u = try v.clientUserID()
        #expect(try v.clientUserID() == u && UUID(uuidString: u) != nil)

        try v.setAccessToken("tok", itemID: "j")
        try v.removeAll()
        #expect(try v.accessToken(itemID: "j") == nil && v.hasNoCredentials)
    }

    @Test func inMemory() throws { try Self.exercise(InMemoryVault()) }

    @Test(.enabled(if: KeychainVault.isUsable(), "Keychain needs an entitled process"))
    func realKeychain() throws {
        let v = KeychainVault(service: "com.example.money.tests.\(UUID().uuidString)")
        defer { try? v.removeAll() }
        try Self.exercise(v)
    }
}

private extension SecretVault {
    var hasNoCredentials: Bool { ((try? plaidCredentials(for: .sandbox)) ?? nil) == nil }
}
