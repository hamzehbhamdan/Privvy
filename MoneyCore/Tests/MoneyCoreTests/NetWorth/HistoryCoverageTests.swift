import Foundation
import Testing
@testable import MoneyCore

/// How far back a bank or card account's balance is known: quiet days its bank covers count, days it may not share don't.
@Suite struct HistoryCoverageTests {
    let today = DayKey(2026, 12, 25)
    /// The account's first live reading, saved by the sync that linked it.
    let linked = DayKey(2026, 12, 6)
    var floor: DayKey { linked.adding(days: -90) }

    func item(_ id: String = "item", complete: Bool = true) -> Item {
        Item(id: id, institutionName: "Harbor Bank", historyComplete: complete)
    }

    func account(_ kind: AccountKind = .depository, item: String = "item") -> Account {
        Account(id: "a", itemID: item, name: "Spare Checking", kind: kind, currentCents: 10_000)
    }

    func txn(_ id: String, _ day: DayKey, pending: Bool = false) -> Transaction {
        NWFixture.txn(id, "a", day, 1_000, pending: pending)
    }

    func start(_ account: Account, item: Item? = nil, _ txns: [Transaction], snapshots: [BalanceSnapshot]? = nil) -> DayKey? {
        HistoryCoverage.starts(accounts: [account], items: [item ?? self.item()], transactions: txns,
                               snapshots: snapshots ?? [NWFixture.snap("a", linked, 10_000), NWFixture.snap("a", today, 10_000)],
                               today: today)["a"]
    }

    @Test func aQuietAccountIsKnownNinetyDaysBeforeItsFirstReading() {
        #expect(start(account(), [txn("t", DayKey(2026, 11, 3))]) == floor)
        #expect(start(account(.credit), [txn("t", DayKey(2026, 11, 3))]) == floor)
    }

    @Test func anOlderTransactionReachesFurther() {
        #expect(start(account(), [txn("t", DayKey(2026, 11, 3)), txn("old", DayKey(2026, 1, 9))]) == DayKey(2026, 1, 9))
    }

    /// A busy account's history that begins all at once looks cut off by the bank, not quiet.
    @Test func aBusyAccountStartsAtItsFirstTransaction() {
        let first = DayKey(2026, 11, 3)
        let busy = (0..<10).map { txn("t\($0)", first.adding(days: $0 * 3)) }
        #expect(start(account(), busy) == first)
        #expect(start(account(), Array(busy.dropLast())) == floor)
    }

    @Test func accountsWhoseBankMayHaveMoreToSendStartAtTheirFirstTransaction() {
        let first = DayKey(2026, 11, 3), txns = [txn("t", first)]
        #expect(start(account(), item: item(complete: false), txns) == first)
        // An imported file says nothing about the days before its first row.
        #expect(start(account(item: Item.importPrefix + "x"), item: item(Item.importPrefix + "x"), txns) == first)
        // A loan's balance moves without transactions.
        #expect(start(account(.loan), txns) == first)
        #expect(start(account(), txns, snapshots: []) == first)
        #expect(start(account(), txns, snapshots: [NWFixture.snap("a", linked, 10_000, .statement)]) == first)
    }

    @Test func pendingAndFutureTransactionsAreNoHistory() {
        #expect(start(account(), []) == nil)
        #expect(start(account(), [txn("p", DayKey(2026, 12, 24), pending: true), txn("f", DayKey(2026, 12, 28))]) == nil)
    }

    @Test func accountsWhoseBalanceMovesOnItsOwnStartAtTheirFirstTransaction() {
        let first = DayKey(2026, 11, 3)
        func from(_ subtype: String?) -> DayKey? {
            var a = account()
            a.subtype = subtype
            return start(a, [txn("t", first)])
        }
        #expect(from("cd") == first && from("hsa") == first)
        #expect(from("checking") == floor && from("savings") == floor && from("money market") == floor)
    }

    /// Recomputes a quiet account next to a card with a longer history, where the chart starts. Returns the quiet
    /// account, the days and the reasons for the dashes.
    func recomputed(currentCents: Cents, _ txns: [Transaction], readings: [(back: ClosedRange<Int>, cents: Cents)])
        async throws -> (account: Account, days: [NetWorthDay], gaps: [NetWorthHistoryGap]) {
        let store = StoreActor(modelContainer: try MoneyContainer.make(inMemory: true))
        try await store.bootstrap()
        try await store.upsertItem(item())
        var a = account()
        a.currentCents = currentCents
        try await store.upsertAccounts([a, Account(id: "card", itemID: "item", name: "Harbor Rewards", kind: .credit, currentCents: 0)])
        let older = [NWFixture.txn("c1", "card", today.adding(days: -340), 500), NWFixture.txn("c2", "card", today.adding(days: -339), -500)]
        try await store.applyTransactionSync(itemID: "item", added: txns + older, modified: [], removedIDs: [], nextCursor: "c1")
        try await store.upsertItem(item())
        try await store.upsertSnapshots(readings.flatMap { r in r.back.map { NWFixture.snap("a", today.adding(days: -$0), r.cents) } })
        let (ledger, _) = try await Recompute.run(store: store, today: today, now: Date(timeIntervalSince1970: 0))
        let days = try await store.loadNetWorthDays()
        return (try #require(ledger.accounts.first { $0.id == "a" }), days, Insights(ledger: ledger, netWorthDays: days, today: today).historyGaps)
    }

    /// The bank never sent a withdrawal of 60 days ago: the readings from before it say so, though the account's only
    /// transaction came later.
    @Test func readingsOnQuietDaysAreCheckedToo() async throws {
        let interest = NWFixture.txn("t", "a", today.adding(days: -24), -1_200)
        let missing = try await recomputed(currentCents: 501_200, [interest],
                                           readings: [(0...24, 501_200), (25...60, 500_000), (61...200, 2_000_000)])
        #expect(missing.account.historyStatus == .drift)
        #expect(missing.days.last { $0.approximate }?.day == today.adding(days: -61))
        #expect(missing.gaps.map(\.reason) == [.doesNotMatch])

        let quiet = try await recomputed(currentCents: 501_200, [interest], readings: [(0...24, 501_200), (25...200, 500_000)])
        #expect(quiet.account.historyStatus == .verified)
        #expect(quiet.days.last { $0.approximate }?.day == today.adding(days: -291))
    }

    /// Readings from the quiet days also settle whether the balance counts pending charges.
    @Test func readingsOnQuietDaysSettlePendingCharges() async throws {
        let txns = [NWFixture.txn("t", "a", today.adding(days: -2), 1_000), NWFixture.txn("p", "a", today, 500, pending: true)]
        let r = try await recomputed(currentCents: 9_500, txns, readings: [(3...30, 11_000)])
        #expect(r.account.currentIncludesPending == .yes)
        #expect(r.account.historyStatus == .verified)
    }

    /// The chart, the line under it and Account history go by the same day.
    @Test func theChartItsReasonAndAccountHistoryAgree() async throws {
        let store = StoreActor(modelContainer: try MoneyContainer.make(inMemory: true))
        try await store.bootstrap()
        try await store.upsertItem(item())
        var card = Account(id: "card", itemID: "item", name: "Harbor Rewards", kind: .credit, currentCents: 20_000)
        card.currentIncludesPending = .no
        try await store.upsertAccounts([account(), card])
        try await store.applyTransactionSync(itemID: "item",
                                             added: [txn("t", DayKey(2026, 11, 3)), NWFixture.txn("c", "card", DayKey(2026, 1, 5), 500)],
                                             modified: [], removedIDs: [], nextCursor: "c1")
        try await store.upsertItem(item())
        try await store.upsertSnapshots([NWFixture.snap("a", linked, 10_000), NWFixture.snap("card", linked, 20_000)])
        let (ledger, _) = try await Recompute.run(store: store, today: today, now: Date(timeIntervalSince1970: 0))
        let days = try await store.loadNetWorthDays()
        #expect(days.last { $0.approximate }?.day == floor.adding(days: -1))
        let gaps = Insights(ledger: ledger, netWorthDays: days, today: today).historyGaps
        #expect(gaps == [NetWorthHistoryGap(from: nil, before: floor, accountID: "a", accountName: "Spare Checking",
                                            reason: .historyStarts)])
        #expect(AccountCoverage.build(ledger, today: today)["a"]?.historyFrom == floor)
        #expect(AccountCoverage.build(ledger, today: today)["card"]?.historyFrom == DayKey(2026, 1, 5))
    }
}
