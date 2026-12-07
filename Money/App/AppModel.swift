import Foundation
import MoneyCore
import OSLog
import SwiftData
import SwiftUI
import WidgetKit

private let log = Logger(subsystem: "com.example.money", category: "app")

/// The app's single source of truth. Owns the store, the vault and the sync engine, and publishes `insights`
/// (precomputed views of the ledger) for the screens. Views never call the network; they call methods here.
@Observable
@MainActor
final class AppModel {
    enum Phase: Equatable { case starting, ready, failed(String) }

    // MARK: Published state

    private(set) var phase: Phase = .starting
    private(set) var insights: Insights
    private(set) var isSyncing = false
    private(set) var lastReport: SyncReport?
    /// Short-lived message for the toast.
    var toast: String?
    /// Demo shows made-up banks from a separate in-memory store; your real data and keys stay untouched.
    private(set) var isDemo = UserDefaults.standard.bool(forKey: AppModel.demoKey)
    /// Real data always comes from Plaid Production. `.demo` only while a demo is showing.
    var mode: PlaidMode { isDemo ? .demo : .production }
    private(set) var needsModelMerchants: [String] = []
    /// Low-confidence model guesses waiting for a human (spec 8.2). Not applied.
    private(set) var aiReview: [MerchantMapping] = []
    /// Merchants already sent to the model this launch, so a low-confidence answer isn't asked again in a loop.
    private var askedModel: Set<String> = []
    private(set) var isCategorizing = false
    /// Every merchant with its totals, rebuilt on each reload.
    private(set) var merchants: [MerchantSummary] = []
    /// Rule suggestions the user said "Not now" to, by merchant key.
    private(set) var dismissedSuggestions: Set<String> = Set(UserDefaults.standard.stringArray(forKey: "rules.dismissed") ?? [])
    /// Weekly recap and alert switches (Settings → Notifications).
    private(set) var notificationPrefs = NotificationPrefs.load()
    /// Set when iOS has notifications for Money turned off, so Settings can say where to turn them on.
    private(set) var notificationsDenied = false
    /// A tapped notification: the tab to show and, for an alert, the charge to open.
    struct OpenRequest: Equatable, Identifiable {
        let id = UUID()
        let tab: Tab
        let transactionID: String?
    }
    var openRequest: OpenRequest?

    // MARK: Dependencies

    /// The store screens read: the real one, or the demo's in-memory one.
    private(set) var store: StoreActor
    private let realStore: StoreActor
    /// Keychain: Plaid keys and real access tokens. Demo never writes here.
    let vault: any SecretVault
    private var engine: SyncEngine?
    private let container: ModelContainer
    private var demoContainer: ModelContainer?

    /// Old builds kept a Demo/Sandbox/Production choice here; only Production remains.
    nonisolated static let legacyModeKey = "plaid.mode"
    nonisolated static let demoKey = "demo.active"

    init() {
        do {
            container = try MoneyContainer.make()
        } catch {
            log.error("Store failed to open; falling back to memory")
            container = try! MoneyContainer.make(inMemory: true)
        }
        realStore = StoreActor(modelContainer: container)
        store = realStore
        vault = KeychainVault.isUsable() ? KeychainVault() : InMemoryVault()
        insights = Insights(ledger: Ledger(), netWorthDays: [], today: DayKey.today())
    }

    var today: DayKey { DayKey.today() }
    var ledger: Ledger { insights.ledger }
    var hasItems: Bool { !ledger.items.isEmpty }

    // MARK: Startup

    private var loadTask: Task<Void, Never>?
    private var started = false

    /// Opens the store and loads the ledger (or the demo). Safe to call more than once: later calls wait for the
    /// first. Siri and Shortcuts call this without a window; the window calls `start()`, which also syncs when due.
    func load() async {
        if let loadTask { await loadTask.value; return }
        let task = Task { await performLoad() }
        loadTask = task
        await task.value
    }

    private func performLoad() async {
        do {
            try await realStore.bootstrap()
            try await dropLegacyNonProductionData()
            #if DEBUG
            if ProcessInfo.processInfo.arguments.contains("-demo") { isDemo = true }
            #endif
            if isDemo {
                phase = .ready
                await loadDemo()
                return
            }
            rebuildEngine()
            try await reload()
            phase = .ready
        } catch {
            phase = .failed("Couldn't open your data: \(error.localizedDescription)")
        }
    }

    func start() async {
        await load()
        #if DEBUG
        if !started, phase == .ready, ProcessInfo.processInfo.arguments.contains("-notifyNow") {
            await MoneyNotifier.debugFire(insights: insights, prefs: notificationPrefs)
        }
        #endif
        guard !started, phase == .ready, !isDemo else { return }
        started = true
        if hasLinkedItems, SyncEngine.isSyncDue(lastSync: lastSyncAt, now: Date()) {
            await refresh()
        } else if needsRecomputeOnLaunch {
            await recompute()
        } else {
            await notify()
        }
    }

    /// Last Plaid sync. Imported statements don't count; they never sync.
    var lastSyncAt: Date? { ledger.items.filter { !$0.isImported }.compactMap(\.lastSyncAt).max() }
    var hasLinkedItems: Bool { ledger.items.contains { !$0.isImported } }

    private func rebuildEngine() {
        engine = try? PlaidClientFactory.make(mode: .production, store: realStore, vault: vault)
    }

    /// Data saved under the old Demo or Sandbox choice isn't real, so it's cleared once. Production data is kept.
    private func dropLegacyNonProductionData() async throws {
        let defaults = UserDefaults.standard
        let raw = defaults.string(forKey: Self.legacyModeKey)
        defaults.removeObject(forKey: Self.legacyModeKey)
        let items = try await realStore.loadItems()
        // Debug builds used to default to Demo without saving the choice, so also look for the made-up banks.
        let demoInstitutions: Set<String> = ["ins_lakeshore", "ins_granite", "ins_harbor", "ins_summit", "ins_northpoint"]
        let hasDemoItems = items.contains { demoInstitutions.contains($0.institutionID ?? "") }
        guard hasDemoItems || (raw != nil && raw != PlaidMode.production.rawValue) else { return }
        for item in items { try? vault.removeAccessToken(itemID: item.id) }
        try await realStore.deleteAll()
        try await realStore.bootstrap()
    }

    /// Reloads the ledger and recomputes insights off the main actor.
    func reload() async throws {
        let store = store
        let today = today
        let (ledger, days) = try await (store.loadLedger(), store.loadNetWorthDays())
        let (fresh, merchantList) = await Task.detached(priority: .userInitiated) {
            let ins = Insights(ledger: ledger, netWorthDays: days, today: today)
            return (ins, MerchantDirectory.build(rows: ins.summary.rows))
        }.value
        insights = fresh
        merchants = merchantList
        budgetGeneration += 1
        for month in Set(budgetCache.keys).union([fresh.currentMonth, fresh.currentMonth.previous]) { loadBudget(month) }
        let mapped = Set(ledger.merchantMap.filter { $0.source != .model }.map(\.normalizedMerchant))
        aiReview.removeAll { mapped.contains($0.normalizedMerchant) }
        updateWidgets()
        Task { await notify() }
    }

    // MARK: Notifications

    /// Reschedules the weekly recap and shows new alerts from the current numbers. Never for demo data.
    func notify() async {
        guard !isDemo, phase == .ready, !ledger.accounts.isEmpty else { return }
        await MoneyNotifier.update(insights: insights, prefs: notificationPrefs)
    }

    /// Saves new switches. Turning the recap or alerts on asks iOS for permission first; if it's refused the switch
    /// goes back off. Alerts start from today, so turning them on never brings up old charges.
    func setNotificationPrefs(_ new: NotificationPrefs) async {
        let old = notificationPrefs
        var new = new
        notificationPrefs = new
        let turningOn = (new.recap && !old.recap) || (new.alerts && !old.alerts)
        if turningOn {
            let allowed = await MoneyNotifier.requestPermission()
            notificationsDenied = !allowed
            if !allowed {
                new.recap = new.recap && old.recap
                new.alerts = new.alerts && old.alerts
                notificationPrefs = new
            }
        }
        if new.alerts && !old.alerts && !isDemo { MoneyNotifier.startAlerts(insights: insights, prefs: new) }
        if !new.recap && old.recap { MoneyNotifier.clear(recap: true, alerts: false) }
        new.save()
        await notify()
    }

    /// Whether iOS still allows Money's notifications (checked when Settings appears).
    func refreshNotificationStatus() async {
        guard notificationPrefs.recap || notificationPrefs.alerts else { notificationsDenied = false; return }
        notificationsDenied = !(await MoneyNotifier.isAuthorized())
    }

    // MARK: Budget (computed off the main actor)

    /// Budget numbers for a month, built in the background. Kept after the ledger changes (marked stale by
    /// `generation`) so screens show the last numbers while new ones compute.
    struct BudgetSnapshot: Sendable {
        let generation: Int
        let inputs: BudgetInputs
        let plan: BudgetPlan
        let budget: BudgetMonth
    }

    private(set) var budgetCache: [MonthKey: BudgetSnapshot] = [:]
    private var budgetGeneration = 0
    /// Month -> generation being computed.
    private var budgetLoading: [MonthKey: Int] = [:]

    func isBudgetFresh(_ month: MonthKey) -> Bool { budgetCache[month]?.generation == budgetGeneration }

    /// Starts computing a month's budget if it isn't cached for the current ledger. Safe to call often.
    func loadBudget(_ month: MonthKey) {
        let gen = budgetGeneration
        guard !isBudgetFresh(month), budgetLoading[month] != gen else { return }
        budgetLoading[month] = gen
        let ins = insights
        Task {
            let snap = await Task.detached(priority: .utility) {
                let inputs = ins.budgetInputs(month: month)
                let plan = ins.plan(for: month)
                return BudgetSnapshot(generation: gen, inputs: inputs, plan: plan,
                                      budget: BudgetEngine.evaluate(inputs, plan: plan.lines))
            }.value
            if budgetLoading[month] == gen { budgetLoading[month] = nil }
            guard gen == budgetGeneration else { return }
            budgetCache[month] = snap
        }
    }

    // MARK: Widgets

    nonisolated static let widgetsKey = "widgets.enabled"

    /// Whether widgets may show amounts. Off removes the snapshot file, so widgets show nothing private.
    var widgetsEnabled: Bool = UserDefaults.standard.object(forKey: AppModel.widgetsKey) as? Bool ?? true {
        didSet {
            UserDefaults.standard.set(widgetsEnabled, forKey: Self.widgetsKey)
            updateWidgets()
        }
    }

    /// Writes the widget snapshot (aggregates only) to the App Group and asks WidgetKit to reload.
    func updateWidgets() {
        Self.writeWidgetSnapshot(insights: insights, isDemo: mode == .demo, enabled: widgetsEnabled)
    }

    nonisolated static func writeWidgetSnapshot(insights: Insights, isDemo: Bool, enabled: Bool) {
        guard let url = WidgetSnapshotFile.defaultURL else { return }
        if enabled && !insights.ledger.items.isEmpty {
            do {
                try WidgetSnapshotFile.write(WidgetSnapshot.make(insights: insights, isDemo: isDemo, now: Date()), to: url)
            } catch {
                log.error("Widget snapshot write failed")
            }
        } else {
            WidgetSnapshotFile.delete(at: url)
        }
        WidgetCenter.shared.reloadAllTimelines()
    }

    private static let recomputeVersionKey = "recompute.version"
    private static let recomputeDayKey = "recompute.day"

    /// True when stored results came from an older pipeline or an earlier day (history needs today's point),
    /// and there's something to compute.
    private var needsRecomputeOnLaunch: Bool {
        guard !isDemo, !ledger.accounts.isEmpty else { return false }
        let d = UserDefaults.standard
        return d.integer(forKey: Self.recomputeVersionKey) != Recompute.version
            || d.string(forKey: Self.recomputeDayKey) != today.description
    }

    /// Runs the post-sync pipeline, then reloads.
    func recompute() async {
        do {
            let prices = await Self.marketPrices(ledger: insights.ledger, isDemo: isDemo)
            let (_, summary) = try await Recompute.run(store: store, today: today, now: Date(), prices: prices)
            if !isDemo {
                UserDefaults.standard.set(Recompute.version, forKey: Self.recomputeVersionKey)
                UserDefaults.standard.set(today.description, forKey: Self.recomputeDayKey)
            }
            needsModelMerchants = summary.needsModel
            try await reload()
            Task { await categorizeWithModel() }
            Task { await refreshPrices() }
        } catch {
            show("Couldn't update the numbers: \(error.localizedDescription)")
        }
    }

    // MARK: Prices

    /// Cached daily closes for the investment backfill: held tickers (when allowed, never in a demo) and the S&P 500.
    /// Reads the cache only; `refreshPrices` does the network.
    nonisolated static func marketPrices(ledger: Ledger, isDemo: Bool) async -> MarketPrices {
        let useTickers = PriceHistory.backfillEnabled && !isDemo
        let tickers = useTickers ? InvestmentBackfill.tickersNeedingPrices(holdings: ledger.holdings, securities: ledger.securities) : [:]
        let cache = await PriceHistory.shared.cachedCloses(for: Array(Set(tickers.values)) + [PriceHistory.sp500])
        var bySecurity: [String: [IndexClose]] = [:]
        for (sid, t) in tickers { if let c = cache[t] { bySecurity[sid] = c } }
        return MarketPrices(bySecurity: bySecurity, index: cache[PriceHistory.sp500])
    }

    /// Fetches stale or missing closes, then reruns the pipeline if anything new arrived.
    /// Only when there are investment accounts; tickers only with the Settings switch on.
    func refreshPrices() async {
        let ledger = insights.ledger
        guard ledger.accounts.contains(where: { $0.kind == .investment }) else { return }
        var list = [PriceHistory.sp500]
        if PriceHistory.backfillEnabled && !isDemo {
            list += Set(InvestmentBackfill.tickersNeedingPrices(holdings: ledger.holdings, securities: ledger.securities).values)
        }
        if await PriceHistory.shared.refresh(list) { await recompute() }
    }

    // MARK: Sync

    /// Full foreground sync, from the Sync button in Accounts (and after linking). Scheduled syncs run in the background.
    func refresh() async {
        guard !isSyncing else { return }
        if isDemo { show("Demo data doesn't sync."); return }
        guard let engine else {
            show(PlaidClientError.missingCredentials(mode.environment ?? .production).localizedDescription)
            return
        }
        isSyncing = true
        defer { isSyncing = false }
        let report = await engine.syncAll(mode: .full)
        lastReport = report
        await recompute()
        let failed = report.outcomes.filter { if case .success = $0.result { false } else { true } }
        if let first = failed.first {
            show("\(first.institutionName): \(message(for: first.result))")
        } else if report.newTransactions > 0 {
            show("\(report.newTransactions) new transactions")
        }
    }

    /// Settings: download every linked account's full history again and rebuild from it. Slow, so it only runs on request.
    func resyncAllHistory() async {
        guard !isSyncing else { return }
        if isDemo { show("Demo data doesn't sync."); return }
        guard let engine else {
            show(PlaidClientError.missingCredentials(mode.environment ?? .production).localizedDescription)
            return
        }
        guard ledger.items.contains(where: { !$0.isImported }) else { show("No linked accounts to download."); return }
        isSyncing = true
        defer { isSyncing = false }
        let report = await engine.syncAll(mode: .rebuild)
        lastReport = report
        await recompute()
        let failed = report.outcomes.filter { if case .success = $0.result { false } else { true } }
        if let first = failed.first {
            show("\(first.institutionName): \(message(for: first.result))")
        } else {
            show("All history downloaded again")
        }
    }

    /// The last reset of each account this session, for its Account history page.
    struct AccountReset: Equatable {
        var before: AccountCoverage
        var after: AccountCoverage
        var at: Date
        /// Why it didn't finish, when it didn't.
        var problem: String?
    }
    private(set) var accountResets: [String: AccountReset] = [:]

    /// Settings → Account history: downloads one account's history again (`SyncEngine.resetAccount`) and rebuilds.
    func resetAccount(_ account: Account) async {
        guard !isSyncing else { return }
        if isDemo { show("Demo data doesn't sync."); return }
        guard let engine else {
            show(PlaidClientError.missingCredentials(mode.environment ?? .production).localizedDescription)
            return
        }
        let before = AccountCoverage.build(ledger)[account.id] ?? AccountCoverage(accountID: account.id)
        isSyncing = true
        defer { isSyncing = false }
        do {
            let outcome = try await engine.resetAccount(account.id, itemID: account.itemID)
            await recompute()
            let after = AccountCoverage.build(ledger)[account.id] ?? AccountCoverage(accountID: account.id)
            let problem: String? = if case .success = outcome.result { nil } else { message(for: outcome.result) }
            accountResets[account.id] = AccountReset(before: before, after: after, at: Date(), problem: problem)
            show(problem.map { "\(outcome.institutionName): \($0)" } ?? "\(account.name) downloaded again")
        } catch {
            show(error.localizedDescription)
        }
    }

    func message(for result: ItemSyncResult) -> String {
        switch result {
        case .success: "Up to date"
        case .loginRequired: "Sign in again to keep this account syncing."
        case .notReady: "Still importing history. Try again in a few minutes."
        case .failed(let m): m
        }
    }

    /// Light background sync (BGAppRefreshTask). Runs without the UI.
    nonisolated static func backgroundSync(deadline: Date) async -> Bool {
        // Always the real store, even while a demo is showing in the app.
        guard let container = try? MoneyContainer.make() else { return false }
        let store = StoreActor(modelContainer: container)
        let vault: any SecretVault = KeychainVault()
        guard let engine = try? PlaidClientFactory.make(mode: .production, store: store, vault: vault) else { return false }
        let report = await engine.syncAll(mode: .light, deadline: deadline)
        // During a demo the widgets keep the demo numbers; real totals return when the demo ends.
        let demoShowing = UserDefaults.standard.bool(forKey: demoKey)
        if !demoShowing, Date() < deadline.addingTimeInterval(-3) {
            let today = DayKey.today()
            let prices = await marketPrices(ledger: (try? await store.loadLedger()) ?? Ledger(), isDemo: false)
            if let (ledger, _) = try? await Recompute.run(store: store, today: today, now: Date(), prices: prices),
               let days = try? await store.loadNetWorthDays() {
                let enabled = UserDefaults.standard.object(forKey: widgetsKey) as? Bool ?? true
                let insights = Insights(ledger: ledger, netWorthDays: days, today: today)
                writeWidgetSnapshot(insights: insights, isDemo: false, enabled: enabled)
                if !ledger.accounts.isEmpty {
                    await MoneyNotifier.update(insights: insights, prefs: NotificationPrefs.load())
                }
            }
        }
        return report.storeError == nil
    }

    /// Sends merchants the rules couldn't place to the on-device model, then applies high and medium answers.
    func categorizeWithModel() async {
        let pending = needsModelMerchants.filter { !askedModel.contains($0) }
        guard !pending.isEmpty, !isCategorizing, AIAvailability.isAvailable else { return }
        isCategorizing = true
        defer { isCategorizing = false }
        askedModel.formUnion(pending.prefix(100))
        let result = await MerchantCategorizer.categorize(merchants: Array(pending.prefix(100)), ledger: ledger)
        let reviewed = Set(result.review.map(\.normalizedMerchant))
        aiReview = aiReview.filter { !reviewed.contains($0.normalizedMerchant) } + result.review
        if !result.apply.isEmpty { await saveMerchantMappings(result.apply) }
    }

    // MARK: Linking

    func linkNewInstitution() async {
        await runLink(updateItemID: nil)
    }

    func relink(itemID: String) async {
        await runLink(updateItemID: itemID)
    }

    private func runLink(updateItemID: String?) async {
        if isDemo {
            show("End the demo in Settings to link a real bank.")
            return
        }
        guard let engine else {
            show(PlaidClientError.missingCredentials(mode.environment ?? .production).localizedDescription)
            return
        }
        do {
            let token = try await engine.createLinkToken(updateItemID: updateItemID)
            switch await LinkPresenter.open(linkToken: token) {
            case .success(let publicToken, let institutionID, let name):
                if let updateItemID {
                    try await engine.markReauthenticated(itemID: updateItemID)
                    show("\(name) is reconnected.")
                } else {
                    _ = try await engine.completeLink(publicToken: publicToken, institutionID: institutionID, institutionName: name)
                    show("\(name) linked. Importing history can take a few minutes.")
                }
                await refresh()
            case .exited(let message):
                if let message { show(message) }
            case .failed(let message):
                show(message)
            }
        } catch {
            show(error.localizedDescription)
        }
    }

    func removeItem(id: String) async {
        do {
            if isDemo || id.hasPrefix(Item.importPrefix) {
                try await store.deleteItem(id: id)
            } else {
                try await engine?.removeItem(id: id)
            }
            await recompute()
        } catch {
            show(error.localizedDescription)
        }
    }

    // MARK: Demo

    /// Shows made-up banks so you can show the app without showing your money. Real data stays in its store.
    func startDemo() async {
        guard !isDemo else { return }
        isDemo = true
        UserDefaults.standard.set(true, forKey: Self.demoKey)
        await loadDemo()
        show("Demo on. Your real data is hidden, not changed.")
    }

    func endDemo() async {
        guard isDemo else { return }
        isDemo = false
        UserDefaults.standard.set(false, forKey: Self.demoKey)
        store = realStore
        demoContainer = nil
        resetDerivedState()
        rebuildEngine()
        try? await reload()
        show("Demo off.")
    }

    /// Builds the demo ledger in memory through the normal link and sync path, with a throwaway vault.
    private func loadDemo() async {
        isSyncing = true
        defer { isSyncing = false }
        do {
            let container = try MoneyContainer.make(inMemory: true)
            let demoStore = StoreActor(modelContainer: container)
            try await demoStore.bootstrap()
            let demo = try PlaidClientFactory.make(mode: .demo, store: demoStore, vault: InMemoryVault())
            try await PlaidClientFactory.linkDemoInstitutions(engine: demo)
            _ = await demo.syncAll(mode: .full)
            let cash = ManualAsset(name: "Cash on hand", valueCents: 120_000, updatedAt: Date())
            try await demoStore.upsertManualAsset(cash, day: today.adding(days: -120))
            try await demoStore.setManualAssetValue(id: cash.id, day: today.adding(days: -70), valueCents: 180_000, replacing: nil)
            try await demoStore.setManualAssetValue(id: cash.id, day: today.adding(days: -25), valueCents: 150_000, replacing: nil)
            try await addDemoInvestmentHistory(demoStore)
            demoContainer = container
            store = demoStore
            engine = nil
            resetDerivedState()
            await recompute()
        } catch {
            show("Demo data failed to load: \(error.localizedDescription)")
        }
    }

    /// A year of made-up daily readings for the demo's investment accounts, ending at today's balance, so the
    /// investment charts have something to show. Walked back from today: each day undoes that day's market move
    /// and then the money that came in that day (the IRA's contributions, the 401(k)'s paycheck buys), so the
    /// time-weighted return reads like the market and deposits don't. The market is the S&P 500's own closes when
    /// they're cached (the demo holds index funds), with a little tracking noise; otherwise about 10% a year with
    /// wiggles.
    private func addDemoInvestmentHistory(_ demoStore: StoreActor) async throws {
        let ledger = try await demoStore.loadLedger()
        var snapshots: [BalanceSnapshot] = []
        let start = today.adding(days: -365)
        let sp500 = await PriceHistory.shared.cachedCloses(for: [PriceHistory.sp500])[PriceHistory.sp500] ?? []
        let closeOn = Dictionary(sp500.map { ($0.day, $0.close) }, uniquingKeysWith: { _, b in b })
        func close(onOrBefore day: DayKey) -> Double? {
            (0..<7).lazy.compactMap { closeOn[day.adding(days: -$0)] }.first
        }
        for (index, account) in ledger.accounts.enumerated() where account.kind == .investment {
            guard let now = account.currentCents, now > 0 else { continue }
            let flows = InvestmentReturns.flows(account: account, txns: ledger.investmentTxns, securities: ledger.securities,
                                                from: start, today: today)
            var seed = UInt64(index + 1) &* 0x9E37_79B9_7F4A_7C15
            var wiggle = 0.0
            var value = Double(now)
            for back in 0..<365 {
                let day = today.adding(days: -back)
                if back > 0 {
                    snapshots.append(BalanceSnapshot(accountID: account.id, day: day, balanceCents: Cents(value.rounded()),
                                                     source: .live))
                }
                seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
                let noise = Double(seed >> 33) / Double(1 << 31) - 0.5
                let market: Double
                if let now = close(onOrBefore: day), let before = close(onOrBefore: day.adding(days: -1)), before > 0 {
                    market = now / before - 1 + (closeOn[day] == nil ? 0 : noise * 0.002)
                } else {
                    wiggle = wiggle * 0.6 + noise * 0.014
                    market = 0.10 / 365 + wiggle
                }
                // End of `day` = (end of the day before + money in) × (1 + market), so step back through both.
                value = max(0, value / (1 + market) - Double(flows[day] ?? 0))
            }
        }
        try await demoStore.upsertSnapshots(snapshots)
    }

    /// Clears values computed from the other store so nothing from it shows for a moment.
    private func resetDerivedState() {
        budgetCache = [:]
        aiReview = []
        needsModelMerchants = []
        askedModel = []
        lastReport = nil
    }

    // MARK: Settings

    func saveCredentials(clientID: String, secret: String, environment: PlaidEnvironment) {
        do {
            try vault.setPlaidCredentials(PlaidCredentials(clientID: clientID.trimmingCharacters(in: .whitespacesAndNewlines),
                                                           secret: secret.trimmingCharacters(in: .whitespacesAndNewlines),
                                                           environment: environment))
            rebuildEngine()
            show("Saved \(environment.rawValue) keys to the Keychain.")
        } catch {
            show("Couldn't save keys: \(error.localizedDescription)")
        }
    }

    func hasCredentials(_ environment: PlaidEnvironment) -> Bool {
        (try? vault.plaidCredentials(for: environment)) != nil
    }

    // MARK: Edits

    /// Sets a transaction's category. `always` also writes a rule for the merchant.
    func setCategory(transaction: Transaction, to category: CategoryID?, note: String?, always: Bool) async {
        do {
            try await store.setTransactionCategory(id: transaction.id, categoryID: category, note: note)
            if always, let category {
                try await store.upsertRule(Categorizer.ruleForAlways(transaction, category: category))
            }
            await recompute()
        } catch {
            show(error.localizedDescription)
        }
    }

    func setNote(transaction: Transaction, note: String) async {
        try? await store.setTransactionCategory(id: transaction.id, categoryID: transaction.userCategoryID, note: note)
        try? await reload()
    }

    func setAccount(_ id: String, includeInNetWorth: Bool? = nil, isHidden: Bool? = nil) async {
        do {
            try await store.updateAccountSettings(id: id, includeInNetWorth: includeInNetWorth, isHidden: isHidden)
            await recompute()
        } catch {
            show(error.localizedDescription)
        }
    }

    /// Enter a statement balance to check an account's rebuilt history (spec 7.6c).
    func addStatementBalance(accountID: String, day: DayKey, cents: Cents) async {
        do {
            try await store.upsertSnapshots([BalanceSnapshot(accountID: accountID, day: day, balanceCents: cents, source: .statement)])
            await recompute()
        } catch {
            show(error.localizedDescription)
        }
    }

    /// Removes a statement balance entered by mistake; the account is checked again without it.
    func removeStatementBalance(accountID: String, day: DayKey) async {
        do {
            try await store.deleteStatementSnapshot(accountID: accountID, day: day)
            await recompute()
        } catch {
            show(error.localizedDescription)
        }
    }

    /// Adds an asset with its first value on `day`.
    func saveManualAsset(_ asset: ManualAsset, day: DayKey) async {
        do {
            try await store.upsertManualAsset(asset, day: day)
            await recompute()
        } catch {
            show(error.localizedDescription)
        }
    }

    func deleteManualAsset(_ id: UUID) async {
        do {
            try await store.deleteManualAsset(id: id)
            await recompute()
        } catch {
            show(error.localizedDescription)
        }
    }

    /// Sets a dated value; `replacing` is the row's old day when its date was edited.
    func setManualAssetValue(_ id: UUID, day: DayKey, cents: Cents, replacing oldDay: DayKey? = nil) async {
        do {
            try await store.setManualAssetValue(id: id, day: day, valueCents: cents, replacing: oldDay)
            await recompute()
        } catch {
            show(error.localizedDescription)
        }
    }

    func deleteManualAssetValue(_ id: UUID, day: DayKey) async {
        do {
            try await store.deleteManualAssetValue(id: id, day: day)
            await recompute()
        } catch StoreError.lastValue {
            show("An asset needs at least one value.")
        } catch {
            show(error.localizedDescription)
        }
    }

    func updateManualAsset(_ id: UUID, name: String, includeInNetWorth: Bool) async {
        do {
            try await store.updateManualAsset(id: id, name: name, includeInNetWorth: includeInNetWorth)
            await recompute()
        } catch {
            show(error.localizedDescription)
        }
    }

    func saveBudget(_ plan: BudgetPlan) async {
        do {
            try await store.saveBudget(plan)
            try await reload()
        } catch {
            show(error.localizedDescription)
        }
    }

    func saveMerchantMappings(_ mappings: [MerchantMapping]) async {
        try? await store.upsertMerchantMappings(mappings)
        await recompute()
    }

    /// Saves new or edited rules, then recategorizes. A merchant rule replaces any earlier rule for the same merchant text.
    func saveRules(_ rules: [Rule]) async {
        do {
            for r in rules {
                for old in Self.replacedRules(by: r, in: ledger.rules) { try await store.deleteRule(id: old.id) }
                try await store.upsertRule(r)
            }
            await recompute()
            show(rules.count == 1 ? "Rule saved" : "\(rules.count) rules saved")
        } catch {
            show(error.localizedDescription)
        }
    }

    /// "Always put this merchant in…": an exact-merchant rule, replacing any earlier one for the same merchant.
    func setMerchantCategory(_ merchant: String, to category: CategoryID) async {
        await saveRules([Categorizer.ruleForAlways(merchant: merchant, category: category)])
    }

    /// Saved merchant rules a new merchant rule takes over from: same merchant text, different rule.
    nonisolated static func replacedRules(by rule: Rule, in rules: [Rule]) -> [Rule] {
        let merchantKinds: Set<RuleMatchKind> = [.merchantEquals, .merchantContains]
        guard merchantKinds.contains(rule.matchKind) else { return [] }
        return rules.filter { $0.id != rule.id && merchantKinds.contains($0.matchKind) && $0.matchValue == rule.matchValue }
    }

    func dismissSuggestion(_ merchant: String) {
        dismissedSuggestions.insert(merchant)
        UserDefaults.standard.set(Array(dismissedSuggestions), forKey: "rules.dismissed")
    }

    /// Confirms or corrects an Apple Intelligence category. Saved as your own mapping, so the model won't change it.
    func confirmMerchant(_ merchant: String, as category: CategoryID) async {
        aiReview.removeAll { $0.normalizedMerchant == merchant }
        await saveMerchantMappings([MerchantMapping(normalizedMerchant: merchant, categoryID: category, source: .user,
                                                    confidence: .high, updatedAt: Date())])
    }

    /// Asks the model again about every merchant still uncategorized, including ones it was unsure about.
    func categorizeRemaining() async {
        askedModel.subtract(needsModelMerchants)
        await categorizeWithModel()
        if !isCategorizing { show(needsModelMerchants.isEmpty ? "Everything has a category" : "Categories updated") }
    }

    func deleteRule(_ id: UUID) async {
        try? await store.deleteRule(id: id)
        await recompute()
    }

    // MARK: Backup and delete

    func exportBackup(password: String) async throws -> URL {
        let payload = try await store.exportPayload(now: Date())
        let data = try await Task.detached { try BackupCodec.encode(payload, password: password) }.value
        let stamp = today.iso
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("Money-\(stamp).moneybackup")
        try data.write(to: url, options: [.atomic, .completeFileProtection])
        return url
    }

    func importBackup(from url: URL, password: String) async throws {
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        let data = try Data(contentsOf: url)
        let payload = try await Task.detached { try BackupCodec.decode(data, password: password) }.value
        try await store.importPayload(payload)
        try await reload()
        show("Backup restored. Sign in to each bank again to resume syncing.")
    }

    /// Removes every Item at Plaid (slots are not freed), the store, and all Keychain items.
    func deleteAllData() async {
        guard !isDemo else { show("End the demo first."); return }
        if let engine {
            for item in ledger.items { try? await engine.removeItem(id: item.id) }
        }
        try? vault.removeAll()
        MoneyNotifier.clear()
        MoneyNotifier.forgetHistory()
        ImportLibrary.delete()
        await PriceHistory.shared.clear()
        try? await store.deleteAll()
        try? await store.bootstrap()
        rebuildEngine()
        try? await reload()
        show("All data deleted.")
    }

    // MARK: Helpers

    func show(_ message: String) {
        toast = message
        let current = message
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(3.5))
            if toast == current { toast = nil }
        }
    }
}
