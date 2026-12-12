import Foundation

/// The one path from a store to what's shown: a bank refresh (`refresh`), `Recompute` (categories, transfers, history,
/// net worth days), `Insights`, then whatever shows them (`Hooks.publish`: screens, widgets, notifications). The Sync
/// button, every edit, the app's own reads and the background bank refresh all run it, so their numbers are built the
/// same way. One pass at a time per store: a run asked for during a pass waits for it and for one more pass, which
/// covers every run asked for meanwhile and recomputes if any of them asked to.
@MainActor
public final class LedgerPipeline {
    /// A pass's numbers, for `Hooks.publish`.
    public struct Pass: Sendable {
        public let insights: Insights
        /// Merchants the rules couldn't place, when the pass recomputed; nil when it only read the store.
        public let needsModel: [String]?
        /// Every run this pass covers came from the background refresh: nothing waits on the screen for it.
        public let background: Bool
    }

    public struct Hooks {
        /// Items another device owns: their rows keep the categories they came with.
        public var received: @MainActor () -> Set<String> = { [] }
        /// Cached daily closes for the investment backfill, for the ledger being recomputed.
        public var prices: @Sendable (Ledger) async -> MarketPrices = { _ in MarketPrices() }
        /// Shows a pass's numbers.
        public var publish: @MainActor (Pass) async -> Void = { _ in }
        /// A recompute that didn't finish. The numbers are already marked out of date.
        public var failed: @MainActor (Error) -> Void = { _ in }

        public init(received: @escaping @MainActor () -> Set<String> = { [] },
                    prices: @escaping @Sendable (Ledger) async -> MarketPrices = { _ in MarketPrices() },
                    publish: @escaping @MainActor (Pass) async -> Void = { _ in },
                    failed: @escaping @MainActor (Error) -> Void = { _ in }) {
            self.received = received
            self.prices = prices
            self.publish = publish
            self.failed = failed
        }
    }

    public nonisolated static let versionKey = "recompute.version"
    public nonisolated static let dayKey = "recompute.day"

    public let store: any LedgerStore & SyncStore
    /// Where the pipeline version and day of the last recompute are kept. Nil keeps none (a demo, rebuilt each time).
    private let defaults: UserDefaults?
    private let hooks: Hooks
    private let today: () -> DayKey
    private let now: () -> Date

    public init(store: any LedgerStore & SyncStore, defaults: UserDefaults?, hooks: Hooks,
                today: @escaping () -> DayKey = { DayKey.today() }, now: @escaping () -> Date = Date.init) {
        self.store = store
        self.defaults = defaults
        self.hooks = hooks
        self.today = today
        self.now = now
    }

    /// The stored numbers came from an older pipeline, an earlier day (history needs today's point) or a recompute
    /// that didn't happen. Never for a pipeline that keeps no record.
    public var isStale: Bool {
        guard let defaults else { return false }
        return defaults.integer(forKey: Self.versionKey) != Recompute.version
            || defaults.string(forKey: Self.dayKey) != today().description
    }

    /// The next pass recomputes, whenever it runs: new data reached the store and nothing rebuilt from it yet.
    public func markStale() {
        defaults?.removeObject(forKey: Self.dayKey)
    }

    /// Recomputes and shows the numbers. False when the recompute failed (`Hooks.failed` has heard why).
    @discardableResult
    public func recompute(background: Bool = false) async -> Bool {
        (try? await run(recompute: true, background: background)) != nil
    }

    /// Reads and shows the stored numbers, with no recompute; a pass under way that recomputes doesn't cover it, since
    /// what it read may be older than the caller's change.
    public func load() async throws {
        try await run(recompute: false, background: false)
    }

    /// A bank refresh, then a recompute. With a deadline (the background refresh) and under 3 seconds left, the
    /// numbers are only marked out of date, so the next pass rebuilds them.
    public func refresh(_ engine: SyncEngine, mode: SyncMode, deadline: Date? = nil) async -> SyncReport {
        let report = await engine.syncAll(mode: mode, deadline: deadline)
        if let deadline, now() >= deadline.addingTimeInterval(-3) {
            markStale()
        } else {
            await recompute(background: deadline != nil)
        }
        return report
    }

    /// Waits for the pass under way, and any queued behind it.
    public func settled() async {
        _ = await tail?.result
    }

    // MARK: One pass at a time

    /// The last pass started or queued.
    private var tail: Task<Void, Error>?
    /// `tail` hasn't begun: a run asked for now joins it instead of queueing another.
    private var tailWaiting = false
    private var tailRecomputes = false
    private var tailInBackground = false

    private func run(recompute: Bool, background: Bool) async throws {
        if let tail, tailWaiting {
            tailRecomputes = tailRecomputes || recompute
            tailInBackground = tailInBackground && background
            return try await tail.value
        }
        let previous = tail
        tailWaiting = true
        tailRecomputes = recompute
        tailInBackground = background
        let task = Task {
            _ = await previous?.result
            tailWaiting = false
            try await pass(recompute: tailRecomputes, background: tailInBackground)
        }
        tail = task
        try await task.value
    }

    private func pass(recompute: Bool, background: Bool) async throws {
        let today = today()
        do {
            let ledger: Ledger
            var needsModel: [String]?
            if recompute {
                let summary: Recompute.Summary
                (ledger, summary) = try await Recompute.run(store: store, today: today, now: now(), prices: hooks.prices,
                                                            keepCategoriesForItems: hooks.received())
                needsModel = summary.needsModel
                defaults?.set(Recompute.version, forKey: Self.versionKey)
                defaults?.set(today.description, forKey: Self.dayKey)
            } else {
                ledger = try await store.loadLedger()
            }
            let days = try await store.loadNetWorthDays()
            let insights = await Task.detached(priority: .userInitiated) {
                Insights(ledger: ledger, netWorthDays: days, today: today)
            }.value
            await hooks.publish(Pass(insights: insights, needsModel: needsModel, background: background))
        } catch {
            if recompute {
                markStale()
                hooks.failed(error)
            }
            throw error
        }
    }
}
