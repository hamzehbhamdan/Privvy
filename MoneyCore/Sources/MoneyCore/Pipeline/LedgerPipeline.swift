import Foundation

/// The one path from a store to what's shown: a bank refresh (`refresh`), `Recompute` (categories, transfers, history,
/// net worth days), `Insights`, then whatever shows them (`publish`: screens, widgets, notifications). The Sync
/// button, every edit, the app's own reads and the background bank refresh all run it, so their numbers are built the
/// same way. One pass at a time per store: a run asked for during a pass waits for it and for one more pass, which
/// covers every run asked for meanwhile and recomputes if any of them asked to.
@MainActor
public final class LedgerPipeline {
    /// A pass's numbers, for `publish`.
    public struct Pass: Sendable {
        public let insights: Insights
        /// Merchants the rules couldn't place, when the pass recomputed; nil when it only read the store.
        public let needsModel: [String]?
        /// Every run this pass covers came from the background refresh: nothing waits on the screen for it.
        public let background: Bool
    }

    public nonisolated static let versionKey = "recompute.version"
    public nonisolated static let dayKey = "recompute.day"

    private let store: any LedgerStore & SyncStore
    private let defaults: UserDefaults?
    private let received: @MainActor () async -> Set<String>
    private let prices: @Sendable (Ledger) async -> MarketPrices
    private let today: () -> DayKey
    private let now: () -> Date
    private let failed: @MainActor (_ error: Error, _ tell: Bool) -> Void
    private let publish: @MainActor (Pass) async -> Void

    /// `defaults`: where the pipeline version and day of the last recompute are kept; nil keeps none (a demo, rebuilt
    /// each time). `received`: items another device owns, whose rows keep the categories they came with. `prices`:
    /// cached daily closes for the investment backfill, for the ledger being recomputed or shown. `failed`: a recompute that
    /// didn't finish, with the numbers already marked out of date, and whether to tell the person (`tell`).
    /// `publish`: shows a pass's numbers.
    public init(store: any LedgerStore & SyncStore, defaults: UserDefaults?,
                received: @escaping @MainActor () async -> Set<String> = { [] },
                prices: @escaping @Sendable (Ledger) async -> MarketPrices = { _ in MarketPrices() },
                today: @escaping () -> DayKey = { DayKey.today() }, now: @escaping () -> Date = Date.init,
                failed: @escaping @MainActor (_ error: Error, _ tell: Bool) -> Void = { _, _ in },
                publish: @escaping @MainActor (Pass) async -> Void) {
        (self.store, self.defaults, self.received, self.prices) = (store, defaults, received, prices)
        (self.today, self.now, self.failed, self.publish) = (today, now, failed, publish)
    }

    /// The stored numbers are out of date: they came from an older pipeline or an earlier day (history needs today's
    /// point), or new data reached the store and no recompute finished after it. The app recomputes when this is true
    /// at launch and when it comes to the front. The record is kept in `defaults`, so a launch after the app was ended
    /// mid-refresh still sees it. Never for a pipeline that keeps no record.
    public var isStale: Bool {
        guard let defaults else { return false }
        return defaults.integer(forKey: Self.versionKey) != Recompute.version
            || defaults.string(forKey: Self.dayKey) != today().description
    }

    /// Out of date (`isStale`) and no refresh is inside its bank sync. While one is, a recompute can't record the numbers
    /// as current and the refresh recomputes once its sync ends, so a return to the front or a CLI call doesn't start
    /// another each time.
    public var needsRecompute: Bool { isStale && banksSyncing == 0 }

    /// Bumped by `markStale`: a pass records the numbers as current only when nothing marked them since it began.
    private var marks = 0
    /// Refreshes inside their bank sync. While any is, no pass records the numbers as current: the sync can save a
    /// bank's news after the pass read the store, and an app ended before the refresh's second mark would keep that
    /// record.
    private var banksSyncing = 0

    /// A failed recompute was told and none has finished since. A failure is told once, not again on every pass that
    /// meets it (the app recomputes marked numbers each time it comes to the front), and never for a pass only the
    /// background refresh asked for, whose news would wait unseen for the app to come back.
    private var toldFailure = false

    /// New data is reaching the store, or a recompute didn't finish: out of date until a later recompute finishes.
    private func markStale() {
        marks += 1
        defaults?.removeObject(forKey: Self.dayKey)
    }

    /// Recomputes and shows the numbers. A failure goes to `failed`.
    public func recompute(background: Bool = false) async {
        _ = try? await run(recompute: true, background: background)
    }

    /// Reads and shows the stored numbers. A pass under way that recomputes doesn't cover it, since what it read may be
    /// older than the caller's change.
    public func load() async throws {
        try await run(recompute: false, background: false)
    }

    /// A bank refresh, then a recompute. The numbers are marked out of date before the bank sync starts and again once
    /// it ends, and no pass records them as current in between (nor one that read the store before the second mark),
    /// so a refresh whose recompute doesn't run (under 3 seconds left before `deadline`, the background refresh's),
    /// fails or is cut off leaves them marked, even when an edit recomputed during its bank sync.
    public func refresh(_ engine: SyncEngine, mode: SyncMode, deadline: Date? = nil) async -> SyncReport {
        refreshes += 1
        defer { refreshes -= 1 }
        let report = await syncing { await engine.syncAll(mode: mode, deadline: deadline) }
        if deadline.map({ now() < $0.addingTimeInterval(-3) }) ?? true {
            await recompute(background: deadline != nil)
        }
        return report
    }

    /// One account's history downloaded again (`SyncEngine.resetAccount`), then a recompute, marked as a refresh's bank
    /// sync is. A reset that throws (no such bank) leaves the first mark, for the next recompute to clear.
    public func resetAccount(_ engine: SyncEngine, accountID: String, itemID: String) async throws -> ItemSyncOutcome {
        refreshes += 1
        defer { refreshes -= 1 }
        let outcome = try await syncing { try await engine.resetAccount(accountID, itemID: itemID) }
        await recompute()
        return outcome
    }

    /// A refresh or an account's reset is inside its bank sync. Delete all data waits for it to end.
    public var isSyncingBanks: Bool { banksSyncing > 0 }

    /// A refresh or an account's reset runs, its own recompute included: sync sends what it saved once this ends, so
    /// the other device gets the new rows with the categories that recompute gives them, in one send.
    public var isRefreshing: Bool { refreshes > 0 }
    private var refreshes = 0

    /// Runs a bank sync between the two marks, with no pass recording the numbers while it runs.
    private func syncing<Result>(_ sync: () async throws -> Result) async rethrows -> Result {
        markStale()
        banksSyncing += 1
        let result: Result
        do {
            result = try await sync()
        } catch {
            banksSyncing -= 1
            throw error
        }
        banksSyncing -= 1
        markStale()
        return result
    }

    /// Waits for the pass under way, and any queued behind it.
    public func settled() async {
        _ = await tail?.result
    }

    // MARK: One pass at a time

    /// Runs asked for so far (tests wait on it).
    private(set) var asked = 0
    /// The last pass started or queued.
    private var tail: Task<Void, Error>?
    /// `tail` hasn't begun: a run asked for now joins it instead of queueing another.
    private var tailWaiting = false
    private var tailRecomputes = false
    private var tailInBackground = false

    private func run(recompute: Bool, background: Bool) async throws {
        asked += 1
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
        let today = today(), mark = marks
        do {
            let ledger: Ledger
            var needsModel: [String]?
            let closes: MarketPrices
            if recompute {
                let summary: Recompute.Summary
                (ledger, summary) = try await Recompute.run(store: store, today: today, now: now(), prices: prices,
                                                            keepCategoriesForItems: received())
                needsModel = summary.needsModel
                closes = summary.prices
                if marks == mark && banksSyncing == 0 {
                    defaults?.set(Recompute.version, forKey: Self.versionKey)
                    defaults?.set(today.description, forKey: Self.dayKey)
                }
            } else {
                ledger = try await store.loadLedger()
                closes = await prices(ledger)
            }
            let days = try await store.loadNetWorthDays()
            let insights = await Task.detached(priority: .userInitiated) {
                Insights(ledger: ledger, netWorthDays: days, today: today, prices: closes)
            }.value
            await publish(Pass(insights: insights, needsModel: needsModel, background: background))
            if recompute { toldFailure = false }
        } catch {
            if recompute {
                markStale()
                let tell = !background && !toldFailure
                if tell { toldFailure = true }
                failed(error, tell)
            }
            throw error
        }
    }
}
