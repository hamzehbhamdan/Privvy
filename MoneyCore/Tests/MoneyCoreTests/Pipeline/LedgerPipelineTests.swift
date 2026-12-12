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

    final class Shown { var passes: [LedgerPipeline.Pass] = [] }

    static func pipeline(_ store: StoreActor, _ defaults: Defaults?, shown: Shown,
                         prices: @escaping @Sendable (Ledger) async -> MarketPrices = { _ in MarketPrices() }) -> LedgerPipeline {
        LedgerPipeline(store: store, defaults: defaults?.store,
                       hooks: .init(prices: prices, publish: { shown.passes.append($0) }),
                       today: { Self.today }, now: { Self.noon })
    }

    /// What a pass shows, in a form two passes can be compared by.
    static func shown(_ i: Insights) -> [String] {
        i.summary.rows.map { "\($0.txn.id) \($0.categoryID.rawValue) \($0.flow)" }
            + i.netWorthDays.map { "\($0.day) \($0.totalCents)" }
    }

    /// The Sync button's refresh (full) and the background one (light, with time left) show the same numbers, and both
    /// record that the stored numbers are this pipeline's, today's.
    @Test func foregroundAndBackgroundRefreshShowTheSameNumbers() async throws {
        let (fgStore, fgEngine) = try await Self.synced()
        let (bgStore, bgEngine) = try await Self.synced()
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
        #expect(Self.shown(fg.insights) == Self.shown(bg.insights) && !Self.shown(fg.insights).isEmpty)
        #expect(WidgetSnapshot.make(insights: fg.insights, isDemo: false, now: Self.noon)
            == WidgetSnapshot.make(insights: bg.insights, isDemo: false, now: Self.noon))
        for defaults in [fgDefaults, bgDefaults] {
            #expect(defaults.store.integer(forKey: LedgerPipeline.versionKey) == Recompute.version)
            #expect(defaults.store.string(forKey: LedgerPipeline.dayKey) == Self.today.description)
        }
        #expect(!foreground.isStale && !background.isStale)
    }

    /// A background refresh with under 3 seconds left stores the banks' news without rebuilding from it, and marks the
    /// numbers out of date so the next pass does.
    @Test func aRefreshOutOfTimeLeavesTheNumbersMarkedOutOfDate() async throws {
        let (store, engine) = try await Self.synced()
        let defaults = Defaults(), shown = Shown()
        let pipeline = Self.pipeline(store, defaults, shown: shown)
        await pipeline.recompute()
        #expect(!pipeline.isStale)
        _ = await pipeline.refresh(engine, mode: .light, deadline: Self.noon.addingTimeInterval(2))
        #expect(shown.passes.count == 1 && pipeline.isStale)
    }

    /// A pipeline that keeps no record (the demo's) is never out of date and records nothing.
    @Test func aPipelineWithoutSettingsKeepsNoRecord() async throws {
        let (store, _) = try await Self.synced()
        let shown = Shown()
        let pipeline = Self.pipeline(store, nil, shown: shown)
        #expect(!pipeline.isStale)
        await pipeline.recompute()
        pipeline.markStale()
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
        for _ in 0..<20 { await Task.yield() }
        await gate.open()
        let (a, b, c) = (await first.value, await second.value, await third.value)
        #expect(a && b && c)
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
        for _ in 0..<20 { await Task.yield() }
        let again = Task { await pipeline.recompute() }
        for _ in 0..<20 { await Task.yield() }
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
