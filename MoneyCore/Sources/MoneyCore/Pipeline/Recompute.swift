import Foundation

/// Everything that runs after a sync or a user edit, in order:
/// categorize → match transfers → flag duplicates → local recurring → rebuild and check history → net worth days.
/// Reads one `Ledger`, writes results through `LedgerStore`/`SyncStore`, and returns the fresh ledger.
public enum Recompute {
    /// Bumped when stored results (net worth days, checks) are computed differently, so the app reruns the
    /// pipeline once after an update instead of showing old numbers until the next sync.
    public static let version = 15

    /// Item id that local (non-Plaid) recurring streams are stored under.
    public static let localRecurringItemID = "local"

    public struct Summary: Sendable {
        public var categorized = 0
        public var transferPairs = 0
        public var localStreams = 0
        public var netWorthDays = 0
        /// Normalized merchants the on-device model could help with (v1.2).
        public var needsModel: [String] = []
        /// The closes the investment backfill used.
        public var prices = MarketPrices()
    }

    /// `keepCategoriesForItems`: items (banks, imported statements) another device owns (sync). Their rows keep the
    /// category they came with, and their merchants aren't offered to the model; transfers, duplicates and net worth
    /// still cover them. Their accounts are found in the ledger loaded here, so an account a merge just wrote counts.
    /// `prices`: cached closes for the investment backfill, for the ledger loaded here.
    public static func run(store: some LedgerStore & SyncStore, today: DayKey, now: Date,
                           prices: @Sendable (Ledger) async -> MarketPrices = { _ in MarketPrices() },
                           keepCategoriesForItems receivedItems: Set<String> = []) async throws -> (Ledger, Summary) {
        var ledger = try await store.loadLedger()
        let prices = await prices(ledger)
        var summary = Summary()
        summary.prices = prices

        // 1. Categorize. `Categorizer` decides every row, including keeping a category the user set by hand.
        let keptAccounts: Set<String> = receivedItems.isEmpty ? [] : Set(ledger.accounts.filter { receivedItems.contains($0.itemID) }.map(\.id))
        let own = keptAccounts.isEmpty ? ledger.transactions : ledger.transactions.filter { !keptAccounts.contains($0.accountID) }
        let result = Categorizer.categorize(own, rules: ledger.rules, merchantMap: ledger.merchantMap,
                                          liabilityAccountIDs: Set(ledger.accounts.filter { $0.kind.isLiability }.map(\.id)))
        let byID = Dictionary(ledger.transactions.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let changed = result.assignments.filter { id, value in
            guard let t = byID[id] else { return false }
            return t.categoryID != value.0 || t.categorySource != value.1
        }
        if !changed.isEmpty {
            let handSet = changed.keys.reduce(into: [String: CategoryID]()) { $0[$1] = byID[$1]?.userCategoryID }
            try await store.applyCategorization(changed, ifHandSetIs: handSet)
        }
        summary.categorized = changed.count
        summary.needsModel = result.needsModel
        for i in ledger.transactions.indices {
            if let a = changed[ledger.transactions[i].id] {
                ledger.transactions[i].categoryID = a.0
                ledger.transactions[i].categorySource = a.1
            }
        }

        // 2. Transfers and duplicates.
        let pairs = TransferMatcher.match(ledger.transactions, categories: ledger.categories, accounts: ledger.accounts)
        try await store.setTransferPairs(pairs)
        summary.transferPairs = pairs.count / 2
        let dups = DuplicateDetector.possibleDuplicates(ledger.transactions)
        try await store.setPossibleDuplicates(dups)
        for i in ledger.transactions.indices {
            ledger.transactions[i].transferPairID = pairs[ledger.transactions[i].id]
            ledger.transactions[i].possibleDuplicate = dups.contains(ledger.transactions[i].id)
        }

        // 3. Local recurring fallback (Plaid's Recurring product isn't on the Trial plan).
        let local = RecurringDetector.detect(ledger.transactions, today: today, categories: ledger.categories)
        try await store.replaceRecurring(itemID: localRecurringItemID, streams: local)
        summary.localStreams = local.count

        // 4. History rebuild and per-account check (spec 7.6a, 7.6c).
        var anchors = ledger.snapshots.filter { $0.source != .rebuilt && $0.source != .carried }
        anchors += ledger.liabilities.compactMap(HistoryCheck.statementAnchor(for:))
        var checks: [HistoryCheckResult] = []
        let coverage = HistoryCoverage.starts(accounts: ledger.accounts, items: ledger.items, transactions: ledger.transactions,
                                              snapshots: ledger.snapshots, today: today)
        var uncertain: [String: [HistoryStretch]] = [:]
        for account in ledger.accounts where account.kind == .depository || account.kind.isLiability {
            let mine = ledger.transactions.filter { $0.accountID == account.id }
            let knownFrom = coverage[account.id]
            let inferred = HistoryRebuild.inferPendingInclusion(account: account, transactions: mine, anchors: anchors, today: today,
                                                                knownFrom: knownFrom)
            let pending = inferred == .unknown ? account.currentIncludesPending : inferred
            let history = HistoryRebuild.rebuild(account: account, transactions: mine, today: today, startBalanceOverride: pending,
                                                 knownFrom: knownFrom)
            let outcome = HistoryCheck.evaluate(account: account, history: history, anchors: anchors, today: today, checkedAt: now)
            if outcome.status != account.historyStatus || outcome.reliableFrom != account.historyReliableFrom
                || pending != account.currentIncludesPending {
                try await store.updateAccountHistory(id: account.id, pending: pending, status: outcome.status,
                                                     reliableFrom: outcome.reliableFrom)
            }
            if let idx = ledger.accounts.firstIndex(where: { $0.id == account.id }) {
                ledger.accounts[idx].currentIncludesPending = pending
                ledger.accounts[idx].historyStatus = outcome.status
                ledger.accounts[idx].historyReliableFrom = outcome.reliableFrom
            }
            checks += outcome.results
            uncertain[account.id] = HistoryCheck.stretches(outcome.results, today: today)
        }
        let evaluated = Set(ledger.accounts.filter { $0.kind == .depository || $0.kind.isLiability }.map(\.id))
        try await store.replaceHistoryChecks(checks, forAccounts: evaluated)

        // 5. Net worth days.
        let manualSnaps = ledger.snapshots.filter(\.isManualAssetValue)
        let pendingOverrides = Dictionary(uniqueKeysWithValues: ledger.accounts.map { ($0.id, $0.currentIncludesPending) })
        let (cash, cashBefore) = CashSeries.buildWithOpening(accounts: ledger.accounts, transactions: ledger.transactions,
                                                             manualAssets: ledger.manualAssets, manualSnapshots: manualSnaps,
                                                             today: today, pendingOverrides: pendingOverrides,
                                                             categories: ledger.categories,
                                                             investmentTxns: ledger.investmentTxns)
        let investIDs = Set(ledger.accounts.filter { $0.kind == .investment }.map(\.id))
        let invSnaps = ledger.snapshots.filter { investIDs.contains($0.accountID) && $0.source == .live }
        let backfillStart = InvestmentBackfill.windowStart(
            cashStart: cash.keys.min() ?? today, anchors: ledger.snapshots.filter { investIDs.contains($0.accountID) },
            today: today)
        let backfill = InvestmentBackfill.rebuild(ledger, prices: prices, from: backfillStart, today: today)
        // Money in and out of each investment account, so its return isn't moved by deposits (`InvestmentReturns`).
        var flows: [String: [DayKey: Cents]] = [:]
        var unknownFlows: [String: Set<DayKey>] = [:]
        var withoutFlowData: Set<String> = []
        for account in ledger.accounts where account.kind == .investment {
            let mine = ledger.investmentTxns.filter { $0.accountID == account.id }
            if mine.isEmpty { withoutFlowData.insert(account.id); continue }
            flows[account.id] = InvestmentReturns.flows(account: account, txns: mine, securities: ledger.securities,
                                                        from: backfillStart, today: today)
            unknownFlows[account.id] = InvestmentReturns.unknownFlowDays(account: account, txns: mine, securities: ledger.securities,
                                                                         from: backfillStart, today: today)
        }
        let days = NetWorthSeries.build(cash: cash, accounts: ledger.accounts, investmentSnapshots: invSnaps,
                                        coverageStarts: coverage, uncertain: uncertain, backfill: backfill, cashBefore: cashBefore,
                                        investmentFlows: flows, unknownFlows: unknownFlows, withoutFlowData: withoutFlowData, today: today)
        try await store.replaceNetWorthDays(days)
        summary.netWorthDays = days.count

        ledger = try await store.loadLedger()
        return (ledger, summary)
    }
}
