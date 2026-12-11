// The answers the money rules that more than one place reads give on the synthetic bank. Moving a rule to a new owner
// must leave these numbers alone unless the move means to change them.
import Foundation
import Testing
@testable import MoneyCore

@Suite("Money rules golden")
struct MoneyRulesGoldenTests {
    static func noon(_ day: DayKey) -> Date {
        Date(timeIntervalSince1970: TimeInterval(day.daysSinceEpoch) * 86_400 + 12 * 3600)
    }

    /// The demo bank synced and recomputed as of `today`.
    static func demo(today: DayKey) async throws -> (store: StoreActor, insights: Insights) {
        let store = StoreActor(modelContainer: try MoneyContainer.make(inMemory: true))
        try await store.bootstrap()
        let engine = try PlaidClientFactory.make(mode: .demo, store: store, vault: InMemoryVault(),
                                                 now: { noon(today) }, demoToday: today)
        try await PlaidClientFactory.linkDemoInstitutions(engine: engine)
        _ = await engine.syncAll(mode: .full)
        let (ledger, _) = try await Recompute.run(store: store, today: today, now: noon(today))
        return (store, Insights(ledger: ledger, netWorthDays: try await store.loadNetWorthDays(), today: today))
    }

    static func with(_ ins: Insights, _ change: (inout Ledger) -> Void) -> Insights {
        var ledger = ins.ledger
        change(&ledger)
        return Insights(ledger: ledger, netWorthDays: ins.netWorthDays, today: ins.today)
    }

    // MARK: Net worth groups

    /// The synthetic bank has checking, savings, two cards and two investment accounts. Added: the depository
    /// subtypes that count as savings, a loan, an `.other` account, one left out of net worth, and a manual asset.
    static func everyKind(_ ins: Insights) -> Insights {
        with(ins) { l in
            l.accounts += [
                Account(id: "x_mm", itemID: "x", name: "Money Market", kind: .depository, subtype: "money market",
                        currentCents: 250_000),
                Account(id: "x_cd", itemID: "x", name: "Twelve Month CD", kind: .depository, subtype: "cd",
                        currentCents: 300_000),
                Account(id: "x_loan", itemID: "x", name: "Car Loan", kind: .loan, currentCents: 1_200_000),
                Account(id: "x_other", itemID: "x", name: "Health Savings", kind: .other, currentCents: 45_000),
                Account(id: "x_off", itemID: "x", name: "Left Out", kind: .depository, currentCents: 99_900,
                        includeInNetWorth: false),
            ]
            l.manualAssets.append(ManualAsset(id: UUID(uuidString: "00000000-0000-0000-0000-00000000CA45")!,
                                              name: "Car", valueCents: 1_800_000,
                                              updatedAt: Date(timeIntervalSince1970: 0)))
        }
    }

    @Test func netWorthGroups() async throws {
        let ins = Self.everyKind(try await Self.demo(today: DayKey(2026, 12, 15)).insights)
        let manual = "manual:00000000-0000-0000-0000-00000000CA45"

        let b = ins.netWorthBreakdown()
        // `.other` accounts count as checking, and manual assets as cash.
        #expect(b.checking == 1_692_192)
        #expect(b.savings == 3_508_334)
        #expect(b.cash == 1_800_000)
        #expect(b.investments == 6_648_651)
        #expect(b.owed == 1_456_130)
        #expect(b.checking + b.savings + b.cash + b.investments - b.owed == ins.netWorthCents)

        let p = NetWorthParts.build(ins)
        let groups = (p.assets + p.debts).map { g in "\(g.kind.rawValue) \(g.cents) " + g.lines.map(\.id).joined(separator: ",") }
        // `.other` accounts and manual assets are both other assets; cards and loans are apart.
        #expect(groups == ["cash 1647192 acc_checking", "savings 3508334 acc_savings,x_cd,x_mm",
                           "investments 6648651 acc_401k,acc_ira", "otherAssets 1845000 \(manual),x_other",
                           "cards 256130 acc_harbor,acc_granite", "loans 1200000 x_loan"])
        #expect(p.totalCents == ins.netWorthCents)

        // `finances networth` reads NetWorthParts: checking, savings, investments, other assets (`cashCents`), owed.
        let n = try CLIQueries.netWorth(CLIContext(insights: ins, today: ins.today, demo: true, lastSyncWithIPhone: nil),
                                        args: CLIArgs())
        #expect([n.checkingCents, n.savingsCents, n.investmentsCents, n.cashCents, n.owedCents]
                == [1_647_192, 3_508_334, 6_648_651, 1_845_000, 1_456_130])
    }

    // MARK: Category precedence

    /// Two Corner Bean Coffee rows get a category by hand, then a rule for the merchant is previewed and saved.
    @Test func handSetCategoryAndAMatchingRule() async throws {
        let today = DayKey(2026, 12, 15)
        let (store, ins) = try await Self.demo(today: today)
        let coffee = ins.ledger.transactions.filter { MerchantNormalizer.normalize($0) == "corner bean coffee" }
            .sorted { $0.id < $1.id }
        #expect(coffee.count == 232)
        let pinned = Array(coffee.prefix(2))
        for t in pinned { try await store.setTransactionCategory(id: t.id, categoryID: .groceries, note: nil) }
        let (handSet, _) = try await Recompute.run(store: store, today: today, now: Self.noon(today))
        let before = Dictionary(uniqueKeysWithValues: handSet.transactions.map { ($0.id, $0.categoryID) })

        let rule = Rule(matchKind: .merchantContains, matchValue: "corner bean", categoryID: .entertainment, priority: 10)
        let rows = Insights(ledger: handSet, netWorthDays: [], today: today).summary.rows
        let impact = RulePreview.impact(of: rule, rows: rows, existing: handSet.rules)
        #expect(impact.matched == 232)
        #expect(impact.changed == 230)   // the two rows set by hand keep their category
        #expect(impact.handSet == 2)
        #expect(impact.shadowed == 0)

        try await store.upsertRule(rule)
        let (after, summary) = try await Recompute.run(store: store, today: today, now: Self.noon(today))
        #expect(summary.categorized == 230)
        // What Recompute returns and what the store holds (what the next launch reads) agree.
        for ledger in [after, try await store.loadLedger()] {
            let byID = Dictionary(uniqueKeysWithValues: ledger.transactions.map { ($0.id, $0) })
            for t in pinned {
                let row = try #require(byID[t.id])
                #expect(row.userCategoryID == .groceries && row.categoryID == .groceries && row.categorySource == .user)
            }
            for t in coffee.dropFirst(2) {
                let row = try #require(byID[t.id])
                #expect(row.categoryID == .entertainment && row.categorySource == .rule)
            }
            let recategorized = ledger.transactions.filter { before[$0.id] != $0.categoryID }
            #expect(recategorized.count == 230)
            #expect(impact.changed == recategorized.count)
        }

        // A stored category that disagrees with the hand-set one (Undo first sync leaves such rows) settles at the next
        // recompute: the hand-set category, or the automatic one when none is set.
        let mismatched = pinned[0].id, userWithoutHandSet = coffee[2].id
        try await store.applyCategorization([mismatched: (.entertainment, .rule)], ifHandSetIs: [mismatched: .groceries])
        try await store.applyCategorization([userWithoutHandSet: (.gifts, .user)], ifHandSetIs: [:])
        let (settled, settledSummary) = try await Recompute.run(store: store, today: today, now: Self.noon(today))
        #expect(settledSummary.categorized == 2)
        for ledger in [settled, try await store.loadLedger()] {
            let byID = Dictionary(uniqueKeysWithValues: ledger.transactions.map { ($0.id, $0) })
            #expect(byID[mismatched]?.categoryID == .groceries && byID[mismatched]?.categorySource == .user)
            #expect(byID[userWithoutHandSet]?.categoryID == .entertainment && byID[userWithoutHandSet]?.categorySource == .rule)
        }
    }

    // MARK: Budget days left

    /// A month as the budget screens and `finances budget` show it: days left (today counts in the current month),
    /// safe per day and free to spend.
    struct Days: Equatable, CustomStringConvertible {
        var shown: Int, safePerDay: Cents, free: Cents
        init(_ shown: Int, _ safePerDay: Cents, _ free: Cents) { (self.shown, self.safePerDay, self.free) = (shown, safePerDay, free) }
        var description: String { "Days(\(shown), \(safePerDay), \(free))" }
    }

    static func days(_ ins: Insights, month: MonthKey) -> Days {
        let s = ins.budget(month: month).summary
        return Days(s.daysLeft, s.safePerDayCents, s.freeToSpendCents)
    }

    /// December (the current month), then November and January.
    static let wantMonths: [DayKey: [Days]] = [
        DayKey(2026, 12, 1): [Days(31, 5_008, 155_275), Days(0, 0, -26_406), Days(31, 11_290, 350_000)],
        DayKey(2026, 12, 15): [Days(17, 3_881, 65_993), Days(0, 0, -13_311), Days(31, 11_532, 357_500)],
        DayKey(2026, 12, 31): [Days(1, 0, -83_930), Days(0, 0, -15_563), Days(31, 12_016, 372_500)],
    ]

    /// The widget's safe per day from a snapshot written that day, on that day and on the 15th and 31st after it.
    static let wantWidget: [DayKey: [Cents?]] = [
        DayKey(2026, 12, 1): [5_008, 9_133, 155_275],
        DayKey(2026, 12, 15): [3_881, 65_993],
        DayKey(2026, 12, 31): [0],
    ]

    @Test(arguments: [DayKey(2026, 12, 1), DayKey(2026, 12, 15), DayKey(2026, 12, 31)])
    func budgetDaysLeft(today: DayKey) async throws {
        let ins = try await Self.demo(today: today).insights
        let dec = MonthKey(year: 2026, month: 12)
        #expect([dec, dec.previous, dec.next].map { Self.days(ins, month: $0) } == Self.wantMonths[today])
        let snapshot = WidgetSnapshot.make(insights: ins, isDemo: true, now: Self.noon(today))
        let days = [DayKey(2026, 12, 1), DayKey(2026, 12, 15), DayKey(2026, 12, 31)].filter { $0 >= today }
        #expect(days.map { snapshot.safePerDay(on: $0) } == Self.wantWidget[today])
        #expect(snapshot.safePerDay(on: today) == ins.budget(month: dec).summary.safePerDayCents)
        #expect(snapshot.safePerDay(on: DayKey(2027, 1, 1)) == nil)
    }

    // MARK: Counted accounts

    @Test func countedAccountsAgree() async throws {
        let ins = Self.with(try await Self.demo(today: DayKey(2026, 12, 15)).insights) { l in
            for i in l.accounts.indices where l.accounts[i].id == SyntheticBank.AccountIDs.savings { l.accounts[i].isHidden = true }
            for i in l.accounts.indices where l.accounts[i].id == SyntheticBank.AccountIDs.ira { l.accounts[i].includeInNetWorth = false }
            l.accounts.append(Account(id: "x_both", itemID: "x", name: "Hidden and left out", kind: .depository,
                                      includeInNetWorth: false, isHidden: true))
        }
        let classifier = SpendingClassifier(accounts: ins.ledger.accounts, categories: ins.ledger.categories)
        #expect(ins.uncountedAccountIDs == ["acc_ira", "acc_savings", "x_both"])
        for a in ins.ledger.accounts {
            #expect(ins.uncountedAccountIDs.contains(a.id) == !classifier.isCounted(accountID: a.id), "\(a.id)")
        }
        // An account the ledger doesn't know counts, and isn't listed as uncounted.
        #expect(classifier.isCounted(accountID: "x_unknown"))
        #expect(!ins.uncountedAccountIDs.contains("x_unknown"))
    }
}
