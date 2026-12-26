import Foundation
import Testing
@testable import MoneyCore

/// The Sync button and the background bank refresh build their numbers through one `LedgerPipeline`.
@Suite("Ledger pipeline")
@MainActor
struct LedgerPipelineTests {
    nonisolated static let today = EndToEndTests.today
    nonisolated static let noon = EndToEndTests.noon

    /// The demo banks, linked and fully synced once, in a store of their own.
    static func synced() async throws -> (StoreActor, SyncEngine) {
        let store = StoreActor(modelContainer: try MoneyContainer.make(inMemory: true))
        try await store.bootstrap()
        let engine = try PlaidClientFactory.make(mode: .demo, store: store, vault: InMemoryVault(), now: { Self.noon },
                                                 demoToday: Self.today)
        _ = try await PlaidClientFactory.linkDemoInstitutions(engine: engine)
        _ = await engine.syncAll(mode: .full)
        return (store, engine)
    }

    /// Settings of their own, gone when the test ends.
    final class Defaults {
        let name = "LedgerPipelineTests.\(UUID().uuidString)"
        lazy var store = UserDefaults(suiteName: name)!
        deinit { UserDefaults().removePersistentDomain(forName: name) }
    }

    final class Shown {
        var passes: [LedgerPipeline.Pass] = []
        /// For each failed recompute, whether the person was to be told.
        var failures: [Bool] = []
    }

    static func pipeline(_ store: StoreActor, _ defaults: Defaults?, shown: Shown,
                         prices: @escaping @Sendable (Ledger) async -> MarketPrices = { _ in MarketPrices() }) -> LedgerPipeline {
        LedgerPipeline(store: store, defaults: defaults?.store, prices: prices, today: { Self.today }, now: { Self.noon },
                       failed: { _, tell in shown.failures.append(tell) }) {
            shown.passes.append($0)
        }
    }

    /// What a pass shows, in a form two passes can be compared by.
    static func shown(_ i: Insights) -> [String] {
        i.summary.rows.map { "\($0.txn.id) \($0.categoryID.rawValue) \($0.flow)" }
            + i.netWorthDays.map { "\($0.day) \($0.totalCents)" }
    }

    /// A charge the bank adds after the last sync, as both refreshes bring it.
    static let fresh = PlaidTransaction(transactionId: "fresh1", accountId: SyntheticBank.AccountIDs.graniteCard,
                                        amount: Decimal(string: "18.40")!, date: today.iso, name: "Corner Bean Coffee",
                                        pending: false)

    /// The Sync button's refresh (full) and the background one (light, with time left) bring the bank's new charge and
    /// show the same numbers built from it, and both record that the stored numbers are this pipeline's, today's.
    @Test func foregroundAndBackgroundRefreshShowTheSameNumbers() async throws {
        let (fgStore, fgEngine) = try await Self.synced()
        let (bgStore, bgEngine) = try await Self.synced()
        for engine in [fgEngine, bgEngine] {
            await (try #require(engine.api as? MockPlaidAPI)).appendTransactions([Self.fresh], institutionID: "ins_granite")
        }
        let fgDefaults = Defaults(), bgDefaults = Defaults()
        let fgShown = Shown(), bgShown = Shown()
        let foreground = Self.pipeline(fgStore, fgDefaults, shown: fgShown)
        let background = Self.pipeline(bgStore, bgDefaults, shown: bgShown)
        #expect(foreground.isStale && background.isStale)

        _ = await foreground.refresh(fgEngine, mode: .full)
        _ = await background.refresh(bgEngine, mode: .light, deadline: Self.noon.addingTimeInterval(30))

        let fg = try #require(fgShown.passes.only), bg = try #require(bgShown.passes.only)
        #expect(!fg.background && bg.background)
        #expect(fg.needsModel == bg.needsModel)
        #expect(Self.shown(fg.insights) == Self.shown(bg.insights))
        let charge = try #require(fg.insights.summary.rows.first { $0.txn.id == "fresh1" })
        #expect(fg.needsModel?.contains(MerchantNormalizer.normalize(charge.txn)) == true)
        #expect(WidgetSnapshot.make(insights: fg.insights, isDemo: false, now: Self.noon)
            == WidgetSnapshot.make(insights: bg.insights, isDemo: false, now: Self.noon))
        for defaults in [fgDefaults, bgDefaults] {
            #expect(defaults.store.integer(forKey: LedgerPipeline.versionKey) == Recompute.version)
            #expect(defaults.store.string(forKey: LedgerPipeline.dayKey) == Self.today.description)
        }
        #expect(!foreground.isStale && !background.isStale)
    }

    /// The line naming the investment account behind the dashes is there after a relaunch, which only reads the store,
    /// and goes by the same prices as the numbers.
    @Test func whyInvestmentsAreEstimatedSurvivesARelaunch() async throws {
        let (store, _) = try await Self.synced()
        let shown = Shown()
        await Self.pipeline(store, nil, shown: shown).recompute()
        try await Self.pipeline(store, nil, shown: shown).load()
        let gaps = shown.passes.map(\.insights.investmentGaps)
        #expect(gaps.count == 2 && gaps[0] == gaps[1])
        guard case .noPrices? = gaps[0].first?.estimate.reason else { Issue.record("no reason: \(gaps[0])"); return }

        // One fund still has no price, so only it is named.
        let ledger = try await store.loadLedger()
        let largest = try #require(ledger.holdings.max { $0.valueCents < $1.valueCents }), unpriced = largest.securityID
        let name = try #require(ledger.securities.first { $0.id == unpriced }?.name)
        let priced = Shown()
        let pipeline = Self.pipeline(store, nil, shown: priced, prices: { ledger in
            let days = DayRange(Self.today.adding(days: -730), Self.today).days
            return MarketPrices(bySecurity: Dictionary(ledger.holdings.map { h in
                (h.securityID, days.map { IndexClose(day: $0, close: NSDecimalNumber(decimal: h.price).doubleValue) })
            }, uniquingKeysWith: { a, _ in a }).filter { $0.key != unpriced })
        })
        await pipeline.recompute()
        try await pipeline.load()
        #expect(priced.passes.count == 2)
        for pass in priced.passes {
            let reasons = pass.insights.investmentGaps.map(\.estimate.reason)
            #expect(reasons.contains(.noPrices([name])))
            #expect(reasons.allSatisfy { if case .noPrices(let funds) = $0 { funds == [name] } else { true } })
        }
    }

    /// From the stored rows to the chart: the days before a deposit without an amount are estimates, and the jump it makes
    /// in the next reading is neither a gain nor cash the account had all along.
    @Test func aDepositWithoutAnAmountIsNeitherCertainNorAGain() async throws {
        let store = try await StoreFx.seeded()
        let today = Self.today, paidIn = today.adding(days: -2)
        try await store.upsertAccounts([Account(id: "brk", itemID: "item1", name: "Brokerage", kind: .investment, subtype: "brokerage",
                                                currentCents: 150_000)])
        // The chart starts with the bank's first row.
        try await store.applyTransactionSync(itemID: "item1", added: [StoreFx.txn("t", day: today.adding(days: -50))], modified: [],
                                             removedIDs: [], nextCursor: "c1")
        let fund = Security(id: "f", ticker: "FND", name: "Fund", type: "etf")
        let cash = Security(id: "c", ticker: "CUR:USD", name: "Cash", type: "cash")
        try await store.replaceHoldings(accountIDs: ["brk"], holdings: [
            Holding(accountID: "brk", securityID: "f", quantity: 10, price: 100, valueCents: 100_000),
            Holding(accountID: "brk", securityID: "c", quantity: 500, price: 1, valueCents: 50_000),
        ], securities: [fund, cash])
        func rows(_ deposit: InvestmentTxn) async throws {
            try await store.replaceInvestmentTxns(accountIDs: ["brk"], from: today.adding(days: -60), through: today, txns: [
                InvestmentTxn(id: "b", accountID: "brk", securityID: "f", day: today.adding(days: -30), type: "buy", quantity: 1,
                              price: 100, amountCents: 10_000), deposit,
            ], securities: [])
        }
        try await store.upsertSnapshots([(-4, 100_000), (-3, 100_000), (-2, 150_000), (-1, 150_000), (0, 150_000)].map {
            BalanceSnapshot(accountID: "brk", day: today.adding(days: $0.0), balanceCents: $0.1, source: .live)
        })
        let closes = DayRange(today.adding(days: -60), today).days.map { IndexClose(day: $0, close: 100) }
        func chart() async throws -> (growth: Double?, before: InvestmentsSource?) {
            let shown = Shown()
            await Self.pipeline(store, nil, shown: shown, prices: { _ in MarketPrices(bySecurity: ["f": closes]) }).recompute()
            let days = try #require(shown.passes.last).insights.netWorthDays
            let growth = days.compactMap(\.investmentsGrowth)
            return (growth.last, days.first { $0.day == today.adding(days: -10) }?.investmentsSource)
        }
        func deposit(_ cents: Cents, incomplete: Bool?) -> InvestmentTxn {
            InvestmentTxn(id: "d", accountID: "brk", day: paidIn, type: "cash", subtype: "deposit", quantity: 0, price: 0,
                          amountCents: cents, incomplete: incomplete)
        }
        try await rows(deposit(-50_000, incomplete: nil))
        let known = try await chart()
        #expect(known.growth == 1 && known.before == .rebuilt, "\(known)")
        try await rows(deposit(0, incomplete: true))
        let unknown = try await chart()
        #expect(unknown.growth == 1 && unknown.before == .estimated, "\(unknown)")
    }

    /// Out of date by the record a relaunched app reads (a new pipeline on the same settings), and by this one's.
    static func marked(_ pipeline: LedgerPipeline, _ store: StoreActor, _ defaults: Defaults) -> Bool {
        let relaunched = Self.pipeline(store, defaults, shown: Shown())
        #expect(pipeline.isStale == relaunched.isStale)
        return relaunched.isStale
    }

    /// A background refresh with under 3 seconds left saves the bank's news without rebuilding from it. The numbers stay
    /// marked out of date until a recompute: a read of the store doesn't clear the mark.
    @Test func aRefreshOutOfTimeLeavesTheNumbersMarked() async throws {
        let (store, engine) = try await Self.synced()
        let defaults = Defaults(), shown = Shown()
        let pipeline = Self.pipeline(store, defaults, shown: shown)
        await pipeline.recompute()
        #expect(!Self.marked(pipeline, store, defaults))
        _ = await pipeline.refresh(engine, mode: .light, deadline: Self.noon.addingTimeInterval(2))
        #expect(shown.passes.count == 1 && Self.marked(pipeline, store, defaults))
        try await pipeline.load()
        #expect(Self.marked(pipeline, store, defaults))
        await pipeline.recompute()
        #expect(!Self.marked(pipeline, store, defaults))
    }

    /// A recompute that fails leaves the numbers marked out of date until one finishes.
    @Test func aFailedRecomputeLeavesTheNumbersMarked() async throws {
        let (store, _) = try await Self.synced()
        let defaults = Defaults(), shown = Shown()
        let pipeline = Self.pipeline(store, defaults, shown: shown)
        await pipeline.recompute()
        await store.setBeforeSaveHook { throw StoreError.lastValue }
        await pipeline.recompute()
        #expect(shown.passes.count == 1 && Self.marked(pipeline, store, defaults))
        await store.setBeforeSaveHook(nil)
        await pipeline.recompute()
        #expect(shown.passes.count == 2 && !Self.marked(pipeline, store, defaults))
    }

    /// A failure that persists is told once, not on every recompute that meets it (each time the app comes to the
    /// front). A failure only the background refresh asked for is never told and doesn't count as told. Once a recompute
    /// finishes, the next failure is told again.
    @Test func aFailureThatPersistsIsToldOnce() async throws {
        let (store, _) = try await Self.synced()
        let defaults = Defaults(), shown = Shown()
        let pipeline = Self.pipeline(store, defaults, shown: shown)
        await store.setBeforeSaveHook { throw StoreError.lastValue }
        await pipeline.recompute(background: true)
        for _ in 0..<3 { await pipeline.recompute() }
        #expect(shown.failures == [false, true, false, false])
        #expect(shown.passes.isEmpty && Self.marked(pipeline, store, defaults))

        await store.setBeforeSaveHook(nil)
        await pipeline.recompute()
        #expect(shown.passes.count == 1 && !Self.marked(pipeline, store, defaults))
        await store.setBeforeSaveHook { throw StoreError.lastValue }
        await pipeline.recompute()
        await pipeline.recompute()
        #expect(shown.failures == [false, true, false, false, true, false])
    }

    /// Numbers recorded as current by an earlier recompute, and a pipeline whose next recompute waits at `gate`.
    static func recordedThenGated(_ store: StoreActor, _ defaults: Defaults, shown: Shown, gate: Gate) async -> LedgerPipeline {
        await pipeline(store, defaults, shown: Shown()).recompute()
        return pipeline(store, defaults, shown: shown, prices: { _ in await gate.pass(); return MarketPrices() })
    }

    /// A refresh cut off while it recomputes (iOS ends the background task) has already marked the numbers out of date,
    /// in the record a relaunch reads.
    @Test func aRefreshCutOffLeavesTheNumbersMarkedOutOfDate() async throws {
        let (store, engine) = try await Self.synced()
        let defaults = Defaults(), shown = Shown(), gate = Gate()
        let pipeline = await Self.recordedThenGated(store, defaults, shown: shown, gate: gate)
        #expect(!Self.marked(pipeline, store, defaults))
        let refresh = Task { await pipeline.refresh(engine, mode: .light, deadline: Self.noon.addingTimeInterval(30)) }
        await gate.firstInside()
        #expect(Self.marked(pipeline, store, defaults))
        await gate.open()
        _ = await refresh.value
        #expect(shown.passes.count == 1 && !Self.marked(pipeline, store, defaults))
    }

    /// A refresh cut off inside the bank sync, after a bank's transactions are saved, leaves the numbers marked. A
    /// recompute that runs meanwhile (an edit's) shows its numbers but doesn't record them as current, so an app ended
    /// right after it still finds the numbers marked at the next launch.
    @Test func aRefreshCutOffInTheBankSyncLeavesTheNumbersMarked() async throws {
        let (store, engine) = try await Self.synced()
        let defaults = Defaults(), shown = Shown(), gate = SleepGate()
        let pipeline = Self.pipeline(store, defaults, shown: shown)
        await pipeline.recompute()
        let mock = try #require(engine.api as? MockPlaidAPI)
        // The first bank waits out a rate limit on recurring streams, which come after its transactions.
        await mock.enqueueFailure(.rateLimited, on: .recurring)
        let paused = SyncEngine(api: mock, store: store, vault: engine.vault, now: { Self.noon },
                                sleep: { _ in await gate.wait() })
        let refresh = Task { await pipeline.refresh(paused, mode: .full, deadline: Self.noon.addingTimeInterval(2)) }
        while !(await gate.isWaiting) { await Task.yield() }
        #expect(Self.marked(pipeline, store, defaults) && !pipeline.needsRecompute)
        await pipeline.recompute()
        #expect(shown.passes.count == 2 && Self.marked(pipeline, store, defaults))
        await gate.release()
        _ = await refresh.value
        // Out of time for its own recompute: the next return to the front is asked for one.
        #expect(shown.passes.count == 2 && Self.marked(pipeline, store, defaults) && pipeline.needsRecompute)
        // Once no bank sync is under way, a recompute records the numbers again.
        await pipeline.recompute()
        #expect(shown.passes.count == 3 && !Self.marked(pipeline, store, defaults))
    }

    /// An account's reset is marked as a refresh is: an app ended while it downloads finds the numbers marked at the next
    /// launch, and the reset's own recompute clears the mark.
    @Test func aResetMarksTheNumbersUntilItsRecompute() async throws {
        let (store, engine) = try await Self.synced()
        let defaults = Defaults(), shown = Shown(), gate = SleepGate()
        let pipeline = Self.pipeline(store, defaults, shown: shown)
        await pipeline.recompute()
        #expect(!Self.marked(pipeline, store, defaults))
        let mock = try #require(engine.api as? MockPlaidAPI)
        // The bank waits out a rate limit on recurring streams, which come after its transactions.
        await mock.enqueueFailure(.rateLimited, on: .recurring)
        let paused = SyncEngine(api: mock, store: store, vault: engine.vault, now: { Self.noon },
                                sleep: { _ in await gate.wait() })
        let account = try #require(try await store.loadLedger().accounts.first { $0.kind == .depository })
        let reset = Task { try await pipeline.resetAccount(paused, accountID: account.id, itemID: account.itemID) }
        while !(await gate.isWaiting) { await Task.yield() }
        #expect(Self.marked(pipeline, store, defaults) && pipeline.isSyncingBanks)
        // Marked, but the reset recomputes once its download ends: a return to the front isn't asked for another.
        #expect(pipeline.isStale && !pipeline.needsRecompute)
        await pipeline.recompute()
        #expect(Self.marked(pipeline, store, defaults))
        await gate.release()
        #expect(try await reset.value.result == .success)
        #expect(shown.passes.count == 3 && !Self.marked(pipeline, store, defaults) && !pipeline.isSyncingBanks)
        #expect(!pipeline.needsRecompute)
    }

    /// A refresh is under way until its own recompute is done, not only while it syncs banks: a change it saved asks
    /// for its send once the categories that recompute writes are saved too.
    @Test func aRefreshIsUnderWayUntilItsRecomputeIsDone() async throws {
        let (store, engine) = try await Self.synced()
        let gate = Gate(), shown = Shown()
        let pipeline = Self.pipeline(store, Defaults(), shown: shown, prices: { _ in await gate.pass(); return MarketPrices() })
        #expect(!pipeline.isRefreshing)
        let refresh = Task { await pipeline.refresh(engine, mode: .light) }
        await gate.firstInside()
        #expect(pipeline.isRefreshing && !pipeline.isSyncingBanks)
        await gate.open()
        _ = await refresh.value
        #expect(!pipeline.isRefreshing && shown.passes.count == 1)
    }

    /// A pass that read the store before a refresh saved the bank's news can't clear the refresh's mark.
    @Test func aPassOlderThanTheBanksNewsLeavesTheMark() async throws {
        let (store, engine) = try await Self.synced()
        let defaults = Defaults(), shown = Shown(), gate = Gate()
        let pipeline = await Self.recordedThenGated(store, defaults, shown: shown, gate: gate)
        let early = Task { await pipeline.recompute() }
        await gate.firstInside()
        _ = await pipeline.refresh(engine, mode: .light, deadline: Self.noon.addingTimeInterval(2))
        await gate.open()
        await early.value
        #expect(shown.passes.count == 1 && Self.marked(pipeline, store, defaults))
    }

    /// A pipeline that keeps no record (the demo's) is never out of date by a record, and records nothing.
    @Test func aPipelineWithoutSettingsKeepsNoRecord() async throws {
        let (store, _) = try await Self.synced()
        let shown = Shown()
        let pipeline = Self.pipeline(store, nil, shown: shown)
        #expect(!pipeline.isStale)
        await pipeline.recompute()
        #expect(!pipeline.isStale && shown.passes.count == 1)
    }

    actor Gate {
        var calls = 0
        private var opened = false
        private var waiters: [CheckedContinuation<Void, Never>] = []
        private var entered: [CheckedContinuation<Void, Never>] = []

        /// The first caller waits here until `open()`.
        func pass() async {
            calls += 1
            guard calls == 1, !opened else { return }
            entered.forEach { $0.resume() }
            entered = []
            await withCheckedContinuation { waiters.append($0) }
        }
        func firstInside() async {
            if calls > 0 { return }
            await withCheckedContinuation { entered.append($0) }
        }
        func open() {
            opened = true
            waiters.forEach { $0.resume() }
            waiters = []
        }
    }

    /// Edits made while a recompute is under way, each followed by its own recompute: the runs queue behind it as one
    /// more pass, and the store ends as one recompute after the edits leaves it.
    @Test func overlappingRunsEndAsOneRun() async throws {
        let (store, _) = try await Self.synced()
        let (single, _) = try await Self.synced()
        let gate = Gate(), shown = Shown()
        let pipeline = Self.pipeline(store, Defaults(), shown: shown, prices: { _ in await gate.pass(); return MarketPrices() })

        let ledger = try await store.loadLedger()
        let account = try #require(ledger.accounts.first { $0.kind == .depository && $0.includeInNetWorth })
        let merchant = try #require(ledger.transactions.first { !$0.pending && $0.amountCents > 0 }.map(MerchantNormalizer.normalize))
        let rule = Rule(matchKind: .merchantEquals, matchValue: merchant, categoryID: .travel)
        func edit(_ s: StoreActor) async throws {
            try await s.updateAccountSettings(id: account.id, includeInNetWorth: false, isHidden: nil)
            try await s.upsertRule(rule)
        }

        let first = Task { await pipeline.recompute() }
        await gate.firstInside()
        try await edit(store)
        let second = Task { await pipeline.recompute() }
        let third = Task { await pipeline.recompute() }
        while pipeline.asked < 3 { await Task.yield() }
        await gate.open()
        _ = (await first.value, await second.value, await third.value)
        #expect(await gate.calls == 2 && shown.passes.count == 2)

        try await edit(single)
        let alone = Shown()
        await Self.pipeline(single, nil, shown: alone).recompute()
        let after = try await store.loadLedger(), expected = try await single.loadLedger()
        #expect(after.transactions.map { "\($0.id) \(String(describing: $0.categoryID))" }
            == expected.transactions.map { "\($0.id) \(String(describing: $0.categoryID))" })
        #expect(after.transactions.contains { MerchantNormalizer.normalize($0) == merchant && $0.categoryID == .travel })
        #expect(try await store.loadNetWorthDays() == single.loadNetWorthDays())
        #expect(Self.shown(try #require(shown.passes.last).insights) == Self.shown(try #require(alone.passes.only).insights))
    }

    /// A read asked for during a recompute isn't covered by it (the recompute may have read the store before the
    /// caller's change): it runs after, and a recompute asked for while it waits joins it.
    @Test func aReadDuringARecomputeRunsAfterIt() async throws {
        let (store, _) = try await Self.synced()
        let gate = Gate(), shown = Shown()
        let pipeline = Self.pipeline(store, nil, shown: shown, prices: { _ in await gate.pass(); return MarketPrices() })
        let first = Task { await pipeline.recompute() }
        await gate.firstInside()
        let read = Task { try await pipeline.load() }
        while pipeline.asked < 2 { await Task.yield() }
        let again = Task { await pipeline.recompute() }
        while pipeline.asked < 3 { await Task.yield() }
        await gate.open()
        _ = await first.value
        try await read.value
        _ = await again.value
        #expect(shown.passes.map { $0.needsModel != nil } == [true, true])
    }
}

extension Array {
    /// The one element, or nil when there are none or several.
    var only: Element? { count == 1 ? first : nil }
}
