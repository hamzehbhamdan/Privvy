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
    /// Bumps each time `insights` is replaced. Ask starts a new model session when it changes.
    private(set) var insightsVersion = 0
    private(set) var isSyncing = false
    /// True while a bank link sheet is open or finishing, so a second tap can't start another session.
    private(set) var isLinking = false
    /// Short-lived message for the toast.
    var toast: String?
    /// Demo shows made-up banks from a separate in-memory store; your real data and keys stay untouched.
    private(set) var isDemo = AppProfile.defaults.bool(forKey: AppModel.demoKey)
    /// Real data always comes from Plaid Production. `.demo` only while a demo is showing.
    var mode: PlaidMode { isDemo ? .demo : .production }
    /// Which merchants a phrase like "coffee" covers, as the on-device model judged them. Answers about demo
    /// merchants stay in memory and never reach the file real answers are kept in.
    private let realMatcher = MerchantMatcher(persistent: true)
    private let demoMatcher = MerchantMatcher(persistent: false)
    var merchantMatcher: MerchantMatcher { isDemo ? demoMatcher : realMatcher }
    /// Ask's past chats. The demo's stay in memory, apart from the real ones.
    private let realAskHistory = AskHistory(persistent: true)
    private let demoAskHistory = AskHistory(persistent: false)
    var askHistory: AskHistory { isDemo ? demoAskHistory : realAskHistory }

    /// Settings: keep Ask's chats or not. Off deletes the saved ones. Can't change during a demo, which mustn't
    /// touch real data.
    var keepsAskHistory: Bool {
        get { realAskHistory.enabled }
        set {
            guard !isDemo else { return }
            realAskHistory.enabled = newValue
            demoAskHistory.enabled = newValue
        }
    }

    func clearAskHistory() {
        guard !isDemo else { return }
        realAskHistory.removeAll()
    }
    private(set) var needsModelMerchants: [String] = []
    /// Low-confidence model guesses waiting for a human (spec 8.2). Not applied.
    private(set) var aiReview: [MerchantMapping] = []
    /// Merchants already sent to the model this launch, so a low-confidence answer isn't asked again in a loop.
    private var askedModel: Set<String> = []
    private(set) var isCategorizing = false
    /// Merchants sorted so far and in all, while the person's Ollama model sorts them again.
    private(set) var sortingProgress: SortingProgress?
    struct SortingProgress: Equatable { var done: Int; var total: Int }
    /// The person's own Ollama model, on the Mac (Settings › Intelligence). Off unless they turn it on.
    let ollama = OllamaRuntime()
    /// Every merchant with its totals, rebuilt on each reload.
    private(set) var merchants: [MerchantSummary] = []
    /// Rule suggestions the user said "Not now" to, by merchant key.
    private(set) var dismissedSuggestions: Set<String> = Set(AppProfile.defaults.stringArray(forKey: AppModel.dismissedSuggestionsKey) ?? [])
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
    /// Why the real store couldn't open, if it couldn't. Money doesn't run on a store that won't save.
    private let storeOpenError: String?
    /// False when the Keychain can't be used, so linking is refused (a bank link couldn't be kept).
    private let keychainUsable: Bool
    private var demoContainer: ModelContainer?

    /// Old builds kept a Demo/Sandbox/Production choice here; only Production remains.
    nonisolated static let legacyModeKey = "plaid.mode"
    nonisolated static let demoKey = "demo.active"
    /// Merchants whose "always" suggestion was dismissed. Synced between devices, one by one.
    static let dismissedSuggestionsKey = "rules.dismissed"

    /// Sync with the other device (iCloud or Nearby). Never runs in a demo.
    let deviceSync = DeviceSyncController(canHoldBankLinks: !Device.isMac)
    /// What sync reads and writes: always the real store and matcher, never the demo's.
    var syncedStore: StoreActor { realStore }
    var syncedMerchantMatcher: MerchantMatcher { realMatcher }
    /// On the Mac with sync on, banks belong to the iPhone: linking, fixing, refreshing and removing them happen there.
    var banksLiveOnPhone: Bool { Device.isMac && !DeviceSyncPolicy.macMayUsePlaid(mode: deviceSync.mode) }
    /// The store a background bank refresh writes to: the app's own, never a second actor on the same file, whose save
    /// could land between sync's check of the store and its write. Nil when the store didn't open.
    var backgroundRefreshStore: StoreActor? { storeOpenError == nil ? realStore : nil }

    /// This device holds the bank's Plaid sign-in: it was linked here. A bank without one is a copy from the iPhone (on
    /// a Mac whose sync was turned off or undone): it's removed from the store only, with no Plaid call. A Keychain read
    /// that fails counts as signed in, so Plaid is never skipped by mistake.
    func hasPlaidSignIn(_ itemID: String) -> Bool {
        do { return try vault.accessToken(itemID: itemID) != nil } catch { return true }
    }

    /// Some bank here was linked on this device (Delete all data then disconnects it at Plaid).
    var hasBanksLinkedHere: Bool {
        !banksLiveOnPhone && ledger.items.contains { !$0.isImported && hasPlaidSignIn($0.id) }
    }

    init() {
        var openError: String?
        do {
            // The sync test profile (Debug, `-syncTestStore`) opens its own store; see `AppProfile`.
            container = try MoneyContainer.make(url: AppProfile.storeURL())
        } catch {
            // Nothing is saved to this stand-in store, so `performLoad` refuses to open instead of letting you link into it.
            log.error("Store failed to open")
            openError = error.localizedDescription
            container = try! MoneyContainer.make(inMemory: true)
        }
        storeOpenError = openError
        realStore = StoreActor(modelContainer: container)
        store = realStore
        // The sync test profile never reads or writes the person's Plaid keys and bank sign-ins.
        keychainUsable = AppProfile.isSyncTest || KeychainVault.isUsable()
        vault = keychainUsable && !AppProfile.isSyncTest ? KeychainVault() : InMemoryVault()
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
        // The sync test profile shares the app's temporary folder with the real one: it leaves the real exports alone.
        if !AppProfile.isSyncTest { ExportFiles.purge() }
        if let storeOpenError {
            phase = .failed("Couldn't open your data: \(storeOpenError)\nClose Finances and open it again. Nothing was changed.")
            return
        }
        do {
            try await realStore.bootstrap()
            try await dropLegacyNonProductionData()
            // Debug, `-syncTestStore -syncTestSeed`: an empty test store on the iPhone gets a small made-up bank (never a
            // real store, never the Mac, which gets its banks from the iPhone).
            _ = try await DeviceSyncTestSeed.seed(realStore, profile: AppProfile.syncTest, role: deviceSync.role, today: today,
                                                  now: Date())
            #if DEBUG
            if ProcessInfo.processInfo.arguments.contains("-demo") { isDemo = true }
            #endif
            if isDemo {
                phase = .ready
                if !(await enterDemo()) {
                    // The demo wouldn't build: go back to the real data instead of sitting on an empty demo.
                    leaveDemoState()
                    rebuildEngine()
                    try await reload()
                }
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
        if phase == .ready {
            // A merge the app stopped in the middle of is settled before anything below recomputes.
            await deviceSync.settleAtLaunch(app: self)
            deviceSync.start(app: self)
        }
        #if DEBUG
        if !started, phase == .ready, ProcessInfo.processInfo.arguments.contains("-notifyNow") {
            await MoneyNotifier.debugFire(insights: insights, prefs: notificationPrefs)
        }
        #endif
        guard !started, phase == .ready, !isDemo else { return }
        started = true
        await runDueChecks()
    }

    /// Syncs when the data is stale, else recomputes when the pipeline or the day changed, else just notifies.
    private func runDueChecks() async {
        if hasLinkedItems, SyncEngine.isSyncDue(lastSync: oldestSyncAt, now: Date()) {
            await refresh()
        } else if needsRecomputeOnLaunch {
            await recompute()
        } else {
            await notify()
        }
    }

    /// Last Plaid sync (newest linked item), for "Updated ..." labels. Imported statements never sync.
    var lastSyncAt: Date? { ledger.items.filter { !$0.isImported }.compactMap(\.lastSyncAt).max() }
    /// The stalest linked item (nil if one never synced). Sync is due by this, so one fresh item doesn't hide a stale one.
    private var oldestSyncAt: Date? {
        let linked = ledger.items.filter { !$0.isImported }
        if linked.contains(where: { $0.lastSyncAt == nil }) { return nil }
        return linked.compactMap(\.lastSyncAt).min()
    }
    var hasLinkedItems: Bool { ledger.items.contains { !$0.isImported } }

    /// The app came back to the front: a new day since the last reload moves "today" for every screen.
    func refreshIfDayChanged() async {
        guard phase == .ready, !isSyncing, DayKey.today() != insights.today else { return }
        if needsRecomputeOnLaunch { await recompute() } else { try? await reload() }
    }

    private func rebuildEngine() {
        // The sync test profile never talks to Plaid.
        guard !isDemo, !AppProfile.isSyncTest else { return }
        engine = try? PlaidClientFactory.make(mode: .production, store: realStore, vault: vault)
    }

    /// Data saved under the old Demo or Sandbox choice isn't real, so it's cleared once. Production data is kept.
    private func dropLegacyNonProductionData() async throws {
        let defaults = AppProfile.defaults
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
    /// `loaded` is a ledger the caller just read from the store (the recompute pipeline's), so it isn't read twice.
    /// Overlapping reloads: only the newest one's result is shown.
    func reload(loaded: Ledger? = nil) async throws {
        reloadGeneration += 1
        let generation = reloadGeneration
        let store = store
        let today = today
        let (ledger, days): (Ledger, [NetWorthDay])
        if let loaded {
            (ledger, days) = (loaded, try await store.loadNetWorthDays())
        } else {
            (ledger, days) = try await (store.loadLedger(), store.loadNetWorthDays())
        }
        let (fresh, merchantList) = await Task.detached(priority: .userInitiated) {
            let ins = Insights(ledger: ledger, netWorthDays: days, today: today)
            // Same rows as the lists: hidden and uncounted accounts stay out of merchant totals.
            return (ins, MerchantDirectory.build(rows: ins.countedRows))
        }.value
        guard generation == reloadGeneration else { return }
        insights = fresh
        insightsVersion += 1
        merchants = merchantList
        budgetGeneration += 1
        for month in Set(recentBudgetMonths).union([fresh.currentMonth, fresh.currentMonth.previous]) { startBudget(month) }
        let mapped = Set(ledger.merchantMap.filter { $0.source != .model }.map(\.normalizedMerchant))
        aiReview.removeAll { mapped.contains($0.normalizedMerchant) }
        updateWidgets()
        Task { await notify() }
        // Siri phrases name the person's own categories ("how much did I spend on groceries"); never merchants. Not
        // the sync test profile's made-up ones.
        if !AppProfile.isSyncTest { MoneyShortcuts.updateAppShortcutParameters() }
        // Describe new merchants now, so "how much did I spend on coffee?" only waits for the quick step.
        let matcher = merchantMatcher, summary = fresh.summary, day = fresh.today
        Task.detached(priority: .utility) {
            await matcher.prepare(summary.merchantCandidates(in: DayRange(day.adding(days: -364), day)))
        }
        // Something may have changed: sync sends it if the other device lacks it (ignored in a demo, and during a
        // merge's own reload).
        deviceSync.noteLocalChange()
    }

    // MARK: Notifications

    /// Reschedules the weekly recap and shows new alerts from the current numbers. Never for demo data, nor in the
    /// sync test profile.
    func notify() async {
        guard !isDemo, !AppProfile.isSyncTest, phase == .ready, !ledger.accounts.isEmpty else { return }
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
    private var reloadGeneration = 0
    /// Months a screen asked for lately; only these (plus this and last month) are rebuilt after a reload.
    private var recentBudgetMonths: [MonthKey] = []
    private var budgetGeneration = 0
    /// Month -> generation being computed.
    private var budgetLoading: [MonthKey: Int] = [:]

    func isBudgetFresh(_ month: MonthKey) -> Bool { budgetCache[month]?.generation == budgetGeneration }

    /// Starts computing a month's budget if it isn't cached for the current ledger. Safe to call often.
    func loadBudget(_ month: MonthKey) {
        recentBudgetMonths.removeAll { $0 == month }
        recentBudgetMonths.append(month)
        if recentBudgetMonths.count > 3 { recentBudgetMonths.removeFirst() }
        startBudget(month)
    }

    private func startBudget(_ month: MonthKey) {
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
    var widgetsEnabled: Bool = AppProfile.defaults.object(forKey: AppModel.widgetsKey) as? Bool ?? true {
        didSet {
            AppProfile.defaults.set(widgetsEnabled, forKey: Self.widgetsKey)
            updateWidgets()
        }
    }

    /// Writes the widget snapshot (aggregates only) to the App Group and asks WidgetKit to reload. The sync test
    /// profile leaves the widgets (and the snapshot they read) as the real profile left them.
    func updateWidgets() {
        guard !AppProfile.isSyncTest else { return }
        let insights = insights, isDemo = mode == .demo, enabled = widgetsEnabled
        // Built and written off the main actor, one after another so an older snapshot never lands last.
        let previous = widgetTask
        widgetTask = Task.detached(priority: .utility) {
            await previous?.value
            Self.writeWidgetSnapshot(insights: insights, isDemo: isDemo, enabled: enabled)
        }
    }
    private var widgetTask: Task<Void, Never>?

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
        let d = AppProfile.defaults
        return d.integer(forKey: Self.recomputeVersionKey) != Recompute.version
            || d.string(forKey: Self.recomputeDayKey) != today.description
    }

    private var recomputeTask: Task<Void, Never>?
    private var recomputeDirty = false

    /// Runs the post-sync pipeline, then reloads. One run at a time: a call that arrives during a run asks for
    /// one more pass afterwards (so it sees its own edit) and waits for it.
    func recompute() async {
        if let recomputeTask {
            recomputeDirty = true
            await recomputeTask.value
            return
        }
        let task = Task {
            repeat {
                recomputeDirty = false
                await recomputeOnce()
            } while recomputeDirty
            recomputeTask = nil
        }
        recomputeTask = task
        await task.value
    }

    private func recomputeOnce() async {
        do {
            let prices = await Self.marketPrices(ledger: insights.ledger, isDemo: isDemo)
            // Rows the other device owns keep the categories they came with.
            let received: Set<String> = isDemo ? [] : deviceSync.receivedItemIDs
            let (ledger, summary) = try await Recompute.run(store: store, today: today, now: Date(), prices: prices,
                                                            keepCategoriesForItems: received)
            if !isDemo {
                AppProfile.defaults.set(Recompute.version, forKey: Self.recomputeVersionKey)
                AppProfile.defaults.set(today.description, forKey: Self.recomputeDayKey)
            }
            needsModelMerchants = summary.needsModel
            try await reload(loaded: ledger)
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
    /// `recomputeAnyway`: the caller changed a price setting, so the numbers are rebuilt even if nothing new arrived.
    func refreshPrices(recomputeAnyway: Bool = false) async {
        let ledger = insights.ledger
        guard ledger.accounts.contains(where: { $0.kind == .investment }) else {
            if recomputeAnyway { await recompute() }
            return
        }
        var list = [PriceHistory.sp500]
        if PriceHistory.backfillEnabled && !isDemo {
            list += Set(InvestmentBackfill.tickersNeedingPrices(holdings: ledger.holdings, securities: ledger.securities).values)
        }
        let fetched = await PriceHistory.shared.refresh(list)
        if fetched || recomputeAnyway { await recompute() }
    }

    // MARK: Sync

    /// Full foreground sync, from the Sync button in Accounts (and after linking). Scheduled syncs run in the background.
    func refresh() async {
        guard !isSyncing else { return }
        if isDemo { show("Demo data doesn't sync."); return }
        if banksLiveOnPhone || AppProfile.isSyncTest {
            // The Mac's banks come from the iPhone: sync with it instead of Plaid. The sync test profile never talks
            // to Plaid on either device, so its Sync is the other device's.
            isSyncing = true
            defer { isSyncing = false }
            await deviceSync.syncNow()
            return
        }
        guard let engine else {
            show(PlaidClientError.missingCredentials(mode.environment ?? .production).localizedDescription)
            return
        }
        isSyncing = true
        defer { isSyncing = false }
        let report = await engine.syncAll(mode: .full)
        await recompute()
        let failed = report.outcomes.filter { if case .success = $0.result { false } else { true } }
        if let first = failed.first {
            show("\(first.institutionName): \(message(for: first.result))")
        } else if report.newTransactions > 0 {
            show("\(report.newTransactions) new transactions")
        }
        deviceSync.noteLocalChange()
    }

    /// Settings: download every linked account's full history again and rebuild from it. Slow, so it only runs on request.
    func resyncAllHistory() async {
        guard !isSyncing else { return }
        if isDemo { show("Demo data doesn't sync."); return }
        if banksLiveOnPhone { show("Do this on your iPhone."); return }
        guard let engine else {
            show(PlaidClientError.missingCredentials(mode.environment ?? .production).localizedDescription)
            return
        }
        guard ledger.items.contains(where: { !$0.isImported }) else { show("No linked accounts to download."); return }
        isSyncing = true
        defer { isSyncing = false }
        let report = await engine.syncAll(mode: .rebuild)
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

    @ObservationIgnored private var coverageCache: (version: Int, map: [String: AccountCoverage])?

    /// What the app holds for each account, built once per ledger version (not on every render).
    func accountCoverage() -> [String: AccountCoverage] {
        if let coverageCache, coverageCache.version == insightsVersion { return coverageCache.map }
        let map = AccountCoverage.build(ledger)
        coverageCache = (insightsVersion, map)
        return map
    }

    /// Settings → Account history: downloads one account's history again (`SyncEngine.resetAccount`) and rebuilds.
    func resetAccount(_ account: Account) async {
        guard !isSyncing else { return }
        if isDemo { show("Demo data doesn't sync."); return }
        if banksLiveOnPhone { show("Do this on your iPhone."); return }
        guard let engine else {
            show(PlaidClientError.missingCredentials(mode.environment ?? .production).localizedDescription)
            return
        }
        let before = accountCoverage()[account.id] ?? AccountCoverage(accountID: account.id)
        isSyncing = true
        defer { isSyncing = false }
        do {
            let outcome = try await engine.resetAccount(account.id, itemID: account.itemID)
            await recompute()
            let after = accountCoverage()[account.id] ?? AccountCoverage(accountID: account.id)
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
    /// `app` is the running model: with sync on, one sync cycle follows a refresh that went through.
    nonisolated static func backgroundSync(deadline: Date, app: AppModel) async -> Bool {
        // Never in the sync test profile (it doesn't schedule this either): it doesn't talk to Plaid.
        guard !AppProfile.isSyncTest else { return false }
        // Always the real store, even while a demo is showing in the app, and the app's own actor for it, so every
        // save goes through the one counter sync checks before it writes.
        guard let store = await app.backgroundRefreshStore else { return false }
        let vault: any SecretVault = KeychainVault()
        guard let engine = try? PlaidClientFactory.make(mode: .production, store: store, vault: vault) else { return false }
        let report = await engine.syncAll(mode: .light, deadline: deadline)
        // During a demo the widgets keep the demo numbers; real totals return when the demo ends.
        let demoShowing = AppProfile.defaults.bool(forKey: demoKey)
        if !demoShowing, Date() < deadline.addingTimeInterval(-3) {
            let today = DayKey.today()
            let current = (try? await store.loadLedger()) ?? Ledger()
            let prices = await marketPrices(ledger: current, isDemo: false)
            // Rows the Mac owns (its imports) keep the categories they came with.
            let received = DeviceSyncController.receivedItemsInBackground()
            if let (ledger, _) = try? await Recompute.run(store: store, today: today, now: Date(), prices: prices,
                                                         keepCategoriesForItems: received),
               let days = try? await store.loadNetWorthDays() {
                let enabled = AppProfile.defaults.object(forKey: widgetsKey) as? Bool ?? true
                let insights = Insights(ledger: ledger, netWorthDays: days, today: today)
                writeWidgetSnapshot(insights: insights, isDemo: false, enabled: enabled)
                if !ledger.accounts.isEmpty {
                    await MoneyNotifier.update(insights: insights, prefs: NotificationPrefs.load())
                }
            }
        }
        let ok = report.storeError == nil
        // Sync after the refresh, in the time left (spec: upload and fetch, or a Nearby try). Its outcome never changes
        // the refresh's.
        if ok, !demoShowing, DeviceSyncController.savedMode() != .off {
            await app.syncAfterBackgroundRefresh(deadline: deadline)
        }
        return ok
    }

    /// After a background bank refresh, with sync on: one sync cycle before `deadline`, cancelled if the background
    /// task expires first. A launch in the background hasn't loaded anything yet, so the store is loaded first.
    func syncAfterBackgroundRefresh(deadline: Date) async {
        guard !isDemo, deviceSync.isOn else { return }
        if phase == .starting { await load() }
        guard phase == .ready, !isDemo else { return }
        deviceSync.start(app: self, inBackground: true)
        await deviceSync.backgroundCycle(deadline: deadline)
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
        guard !isLinking else { return }
        if isDemo || isBuildingDemo {
            show("End the demo in Settings to link a real bank.")
            return
        }
        if banksLiveOnPhone {
            show("Do this on your iPhone.")
            return
        }
        guard keychainUsable else {
            show("Finances can't use the Keychain right now, so it can't keep a bank connection. Restart your \(Device.noun) and try again.")
            return
        }
        guard let engine else {
            show(PlaidClientError.missingCredentials(mode.environment ?? .production).localizedDescription)
            return
        }
        isLinking = true
        defer { isLinking = false }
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
                    // With the recovery key on, the sealed bank logins in iCloud take the new bank.
                    await deviceSync.bankLoginsChanged()
                }
                if isSyncing {
                    // A sync is already running and doesn't include this bank.
                    show("\(name) is saved. Sync again to import it.")
                } else {
                    await refresh()
                }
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
        guard !isSyncing else {
            show("Wait for the sync to finish, then try again.")
            return
        }
        if !isDemo, !id.hasPrefix(Item.importPrefix), banksLiveOnPhone {
            show("Do this on your iPhone.")
            return
        }
        do {
            // The sync test profile's made-up bank isn't at Plaid: it's only removed from the test store. Nor is a bank
            // with no sign-in here (the iPhone's, on a Mac whose sync is off or was undone): a local copy.
            if isDemo || id.hasPrefix(Item.importPrefix) || AppProfile.isSyncTest || !hasPlaidSignIn(id) {
                try await store.deleteItem(id: id)
            } else {
                guard let engine else {
                    show(PlaidClientError.missingCredentials(mode.environment ?? .production).localizedDescription)
                    return
                }
                try await engine.removeItem(id: id)
            }
            // The other device removes it too (never for the demo's banks).
            if !isDemo {
                deviceSync.recordRemoval(itemID: id)
                await deviceSync.bankLoginsChanged()
            }
            await recompute()
        } catch {
            show(error.localizedDescription)
        }
    }

    // MARK: Demo

    private var isBuildingDemo = false

    /// Shows made-up banks so you can show the app without showing your money. Real data stays in its store.
    /// The real numbers leave the screen first; demo mode starts only once the demo is built.
    func startDemo() async {
        guard !isDemo, !isBuildingDemo, !isSyncing else { return }
        // Sync stops first (a cycle under way finishes): the demo's data never syncs.
        await deviceSync.pause()
        await recomputeTask?.value
        clearShownState()
        if await enterDemo() {
            show("Demo on. Your real data is hidden, not changed.")
        } else {
            // It didn't build: the real data comes back as it was.
            try? await reload()
            deviceSync.resume()
        }
    }

    func endDemo() async {
        guard isDemo else { return }
        leaveDemoState()
        clearShownState()
        rebuildEngine()
        try? await reload()
        deviceSync.start(app: self)
        deviceSync.resume()
        show("Demo off.")
        await runDueChecks()
    }

    /// Back to the real store and the saved "demo off" choice.
    private func leaveDemoState() {
        isDemo = false
        AppProfile.defaults.set(false, forKey: Self.demoKey)
        reloadGeneration += 1
        store = realStore
        demoContainer = nil
        resetDerivedState()
    }

    /// Empties what the screens show, so numbers from the other store never linger while one loads.
    private func clearShownState() {
        reloadGeneration += 1
        insights = Insights(ledger: Ledger(), netWorthDays: [], today: today)
        insightsVersion += 1
        budgetGeneration += 1
        resetDerivedState()
    }

    /// Builds the demo ledger in memory through the normal link and sync path, with a throwaway vault. Demo mode
    /// (`isDemo`, the saved choice) switches on only when it's ready; on failure nothing has changed.
    private func enterDemo() async -> Bool {
        isBuildingDemo = true
        isSyncing = true
        defer { isBuildingDemo = false; isSyncing = false }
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
            await recomputeTask?.value
            demoContainer = container
            store = demoStore
            engine = nil
            isDemo = true
            AppProfile.defaults.set(true, forKey: Self.demoKey)
            reloadGeneration += 1
            resetDerivedState()
            await recompute()
            return true
        } catch {
            show("Demo data failed to load: \(error.localizedDescription)")
            return false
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
        merchants = []
        accountResets = [:]
        aiReview = []
        needsModelMerchants = []
        askedModel = []
    }

    // MARK: Settings

    func saveCredentials(clientID: String, secret: String, environment: PlaidEnvironment) {
        guard !isDemo else {
            show("End the demo to change your Plaid keys.")
            return
        }
        guard keychainUsable else {
            show("Finances can't use the Keychain right now, so it can't save keys. Restart your \(Device.noun) and try again.")
            return
        }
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

    /// Saves an edit from the transaction sheet. `category` is set only when the user changed it or chose "Always"
    /// (a category saved here is pinned as the user's own); `note` is set only when it changed, and "" clears it.
    func saveTransactionEdit(_ transaction: Transaction, category: CategoryID?, note: String?, always: Bool) async {
        do {
            if let category {
                try await store.setTransactionCategory(id: transaction.id, categoryID: category, note: note)
                if always {
                    try await store.upsertRule(Categorizer.ruleForAlways(transaction, category: category))
                }
            } else if let note {
                try await store.setTransactionNote(id: transaction.id, note: note)
            } else {
                return
            }
            await recompute()
        } catch {
            show(error.localizedDescription)
        }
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
        if let device = receivedImportOwner(accountID: accountID) {
            show("Added on your \(device). Add statement balances there.")
            return
        }
        do {
            try await store.upsertSnapshots([BalanceSnapshot(accountID: accountID, day: day, balanceCents: cents, source: .statement)])
            await recompute()
        } catch {
            show(error.localizedDescription)
        }
    }

    /// Removes a statement balance entered by mistake; the account is checked again without it.
    func removeStatementBalance(accountID: String, day: DayKey) async {
        if let device = receivedImportOwner(accountID: accountID) {
            show("Added on your \(device). Remove statement balances there.")
            return
        }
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
        AppProfile.defaults.set(Array(dismissedSuggestions), forKey: Self.dismissedSuggestionsKey)
        deviceSync.noteLocalChange()
    }

    /// Sync: the dismissed suggestions as the other device has them too.
    func replaceDismissedSuggestions(_ merchants: Set<String>) {
        guard merchants != Set(AppProfile.defaults.stringArray(forKey: Self.dismissedSuggestionsKey) ?? []) else { return }
        dismissedSuggestions = merchants
        if merchants.isEmpty {
            AppProfile.defaults.removeObject(forKey: Self.dismissedSuggestionsKey)
        } else {
            AppProfile.defaults.set(merchants.sorted(), forKey: Self.dismissedSuggestionsKey)
        }
    }

    /// Confirms or corrects an Apple Intelligence category. Saved as your own mapping, so the model won't change it.
    func confirmMerchant(_ merchant: String, as category: CategoryID) async {
        aiReview.removeAll { $0.normalizedMerchant == merchant }
        await saveMerchantMappings([MerchantMapping(normalizedMerchant: merchant, categoryID: category, source: .user,
                                                    confidence: .high, updatedAt: Date())])
    }

    /// Asks the model again about every merchant still uncategorized, including ones it was unsure about. With
    /// Ollama on, the person's own model does it.
    func categorizeRemaining() async {
        if ollama.usable {
            await sortWithOllama(needsModelMerchants)
            return
        }
        askedModel.subtract(needsModelMerchants)
        await categorizeWithModel()
        if !isCategorizing { show(needsModelMerchants.isEmpty ? "Everything has a category" : "Categories updated") }
    }

    /// Sorts every merchant a model placed, and every one still waiting, again with the person's Ollama model.
    /// Rules and the person's own choices aren't touched. Sure answers replace the old ones; unsure ones wait in
    /// Needs a look and leave the old category as it was.
    func sortAgainWithOllama() async {
        let placed = ledger.merchantMap.filter { $0.source == .model }.map(\.normalizedMerchant)
        await sortWithOllama(placed + needsModelMerchants)
    }

    private func sortWithOllama(_ merchants: [String]) async {
        let all = Array(Set(merchants))
        guard ollama.usable, !isCategorizing else { return }
        guard !all.isEmpty else { show("Nothing to sort"); return }
        isCategorizing = true
        sortingProgress = SortingProgress(done: 0, total: all.count)
        defer {
            isCategorizing = false
            sortingProgress = nil
            ollama.release(.sorting)
        }
        do {
            try await ollama.prepare(.sorting)
        } catch {
            show("Couldn't start \(ollama.engine.name): \(error.localizedDescription)")
            return
        }
        let before = Dictionary(ledger.merchantMap.map { ($0.normalizedMerchant, $0.categoryID) }, uniquingKeysWith: { a, _ in a })
        let result = await MerchantCategorizer.categorize(merchants: all, ledger: ledger, engine: ollama.engine) { done, total in
            self.sortingProgress = SortingProgress(done: done, total: total)
        }
        // An unsure answer that agrees with the category already there needs no look.
        let asked = Set(all)
        aiReview = aiReview.filter { !asked.contains($0.normalizedMerchant) }
            + result.review.filter { before[$0.normalizedMerchant] != $0.categoryID }
        let updates = result.apply.filter { before[$0.normalizedMerchant] != $0.categoryID }
        if !updates.isEmpty { await saveMerchantMappings(updates) }
        let name = ollama.engine.name
        let placed = updates.filter { before[$0.normalizedMerchant] == nil }.count
        let changed = updates.count - placed
        if result.apply.isEmpty && result.review.isEmpty {
            show("\(name) didn't answer. Try again, or pick a smaller model.")
        } else if updates.isEmpty {
            show("\(name) agreed with every category")
        } else {
            let parts = [changed > 0 ? "changed \(changed) of \(all.count - placed) categories" : nil,
                         placed > 0 ? "sorted \(placed) new merchant\(placed == 1 ? "" : "s")" : nil].compactMap { $0 }
            show("\(name) " + parts.joined(separator: " and "))
        }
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
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("Finances-\(stamp).moneybackup")
        try data.write(to: url, options: .privateFile)
        return url
    }

    func importBackup(from url: URL, password: String) async throws {
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        let data = try Data(contentsOf: url)
        let payload = try await Task.detached { try BackupCodec.decode(data, password: password) }.value
        let before = isDemo ? [] : try await store.loadItems()
        try await store.importPayload(payload)
        // What this device owned and the backup doesn't hold: the other device lets its copy go.
        if !isDemo { deviceSync.restoredBackup(before: before, after: try await store.loadItems()) }
        try await reload()
        show("Backup restored. Sign in to each bank again to resume syncing.")
    }

    /// Removes every bank linked here at Plaid first (slots are not freed). If any can't be disconnected, nothing is
    /// deleted, so no Plaid Item is left without its token. Then the store, the Keychain and the saved settings.
    func deleteAllData() async {
        guard !isDemo else { show("End the demo first."); return }
        guard !isSyncing, !isLinking else { show("Wait for the sync to finish, then try again."); return }
        // Sync stops first. On the Mac with sync on, the banks are the iPhone's: Plaid is left to it.
        let banksAreThePhones = banksLiveOnPhone
        let syncWasOn = deviceSync.isOn
        await deviceSync.turnOff(removeSyncedBanks: false)
        isSyncing = true
        defer { isSyncing = false }
        // Stopped part way: sync is off by now (with Nearby, the pairing is gone), so the message says so.
        let stopped: (String) -> String = { [deviceSync] message in
            DeviceSyncWording.deleteAllStopped(message, turnedSyncOff: syncWasOn, otherDevice: deviceSync.otherDevice)
        }
        // The sync test profile's banks are made up: nothing at Plaid to disconnect. A bank with no sign-in here is a
        // copy of the iPhone's (a Mac whose sync was off or undone): deleted with the rest, no Plaid keys needed.
        let linked = banksAreThePhones || AppProfile.isSyncTest
            ? [] : DeviceSyncDeleteAll.banksToDisconnect(ledger.items, linkedHere: { hasPlaidSignIn($0) })
        let engine = self.engine
        if !linked.isEmpty && engine == nil {
            show(stopped(PlaidClientError.missingCredentials(mode.environment ?? .production).localizedDescription))
            return
        }
        do {
            // What the store held is read before any bank goes (removing one at Plaid deletes it from the store), so
            // sync's records get an owner's removal of each: the other device lets its copies go.
            let outcome = try await DeviceSyncDeleteAll.run(store: store, banks: linked) { id in
                try await engine?.removeItem(id: id)
            }
            deviceSync.deletedAllData(outcome)
            if !outcome.failed.isEmpty {
                // Banks removed before the failure are already gone, so show what is left.
                try? await reload()
                let names = outcome.failed.map(\.institutionName)
                show(stopped("Couldn't disconnect \(names.joined(separator: ", ")). Nothing was deleted. Try again when you're online."))
                return
            }
            if let problem = outcome.storeError {
                try? await reload()
                show(stopped("Couldn't delete everything: \(problem)"))
                return
            }
            try await store.bootstrap()
            try vault.removeAll()
        } catch {
            try? await reload()
            show(stopped("Couldn't delete everything: \(error.localizedDescription)"))
            return
        }
        MoneyNotifier.clear()
        MoneyNotifier.forgetHistory()
        ImportLibrary.delete()
        // The price cache is shared with the real profile (public closes only): the sync test profile leaves it.
        if !AppProfile.isSyncTest { await PriceHistory.shared.clear() }
        await realMatcher.removeAll()
        realAskHistory.removeAll()
        let defaults = AppProfile.defaults
        defaults.removeObject(forKey: Self.dismissedSuggestionsKey)
        defaults.removeObject(forKey: Self.recomputeVersionKey)
        defaults.removeObject(forKey: Self.recomputeDayKey)
        dismissedSuggestions = []
        recentBudgetMonths = []
        resetDerivedState()
        rebuildEngine()
        do {
            try await reload()
            show("All data deleted.")
        } catch {
            show("Deleted, but the screens couldn't refresh: \(error.localizedDescription)")
        }
    }

    // MARK: Helpers

    func show(_ message: String) {
        toast = message
        let current = message
        // Longer messages (errors, "couldn't ...") stay up a bit longer.
        let seconds = message.count > 45 ? 6.0 : 3.5
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(seconds))
            if toast == current { toast = nil }
        }
    }
}
