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
    /// A sync, a bank's removal, Delete all data, a restore or a demo starting is under way, and the screens say
    /// "Syncing…". None of them starts while another runs.
    private(set) var isSyncing = false
    /// True while a bank link sheet is open or finishing, so a second tap can't start another session.
    private(set) var isLinking = false
    /// Short-lived message for the toast.
    var toast: String?
    /// Demo shows made-up banks from a session of its own, in memory; your real data and keys stay untouched.
    var isDemo: Bool { session.isDemo }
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
        askHistory.removeAll()
    }

    /// Ask's questions, on the numbers as they are now and the place lists the person has saved. Ask builds them
    /// again when it opens, when the numbers change and when a list changes.
    func questions() async -> Questions {
        let ins = insights, matcher = merchantMatcher
        let saved = await matcher.reviewedPhrases()
        return Questions(data: AskData(insights: ins, matcher: matcher),
                         savedLists: saved.map { (phrase: $0.key, title: $0.title) })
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
    /// Rule suggestions the user said "Not now" to, by merchant key: the saved ones, and during a demo the demo's too.
    private(set) var dismissedSuggestions = AppModel.savedDismissedSuggestions
    private static var savedDismissedSuggestions: Set<String> {
        Set(AppProfile.defaults.stringArray(forKey: dismissedSuggestionsKey) ?? [])
    }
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

    /// What the screens show and edit: the person's data (`real`), or a demo's. Picked in `init` and `switchSession` only.
    private(set) var session: LedgerSession!
    /// The person's data: what sync, Plaid, the background bank refresh and Delete all data use, even while a demo shows.
    @ObservationIgnored private(set) var real: LedgerSession!
    /// Keychain: Plaid keys and real access tokens. A demo is never handed it.
    let vault: any SecretVault
    private var engine: SyncEngine?
    /// Why the real store couldn't open, if it couldn't. Money doesn't run on a store that won't save.
    private let storeOpenError: String?
    /// False when the Keychain can't be used, so linking is refused (a bank link couldn't be kept).
    private let keychainUsable: Bool

    /// Old builds kept a Demo/Sandbox/Production choice here; only Production remains.
    nonisolated static let legacyModeKey = "plaid.mode"
    nonisolated static let demoKey = "demo.active"
    /// Merchants whose "always" suggestion was dismissed. Synced between devices, one by one.
    static let dismissedSuggestionsKey = "rules.dismissed"

    /// Sync with the other device (iCloud or Nearby). Never runs in a demo.
    let deviceSync = DeviceSyncController(canHoldBankLinks: !Device.isMac)
    /// What sync reads and writes: always the real store and matcher, never the demo's.
    var syncedStore: StoreActor { real.store }
    var syncedMerchantMatcher: MerchantMatcher { realMatcher }
    var isRefreshingBanks: Bool { real.pipeline.isRefreshing }
    /// On the Mac with sync on, banks belong to the iPhone: linking, fixing, refreshing and removing them happen there.
    /// `plaidHere`'s rule with the demo left out, so the screens say where banks live even while a demo shows.
    var banksLiveOnPhone: Bool { !ItemOwnership.plaidHere(demo: false, isMac: Device.isMac, mode: deviceSync.mode) }
    /// This device reaches Plaid (`ItemOwnership.plaidHere`).
    var plaidHere: Bool { ItemOwnership.plaidHere(demo: isDemo, isMac: Device.isMac, mode: deviceSync.mode) }

    /// Whose a bank or statement is here. A bank is this device's when the Keychain holds its Plaid sign-in, and a
    /// Keychain read that fails counts as signed in, so Plaid is never skipped by mistake. The sync test profile's banks
    /// are made up: never signed in.
    func ownership(of itemID: String) -> ItemOwnership {
        func signedIn() -> Bool {
            do { return try vault.accessToken(itemID: itemID) != nil } catch { return true }
        }
        return ItemOwnership(itemID: itemID, demo: isDemo) { !AppProfile.isSyncTest && signedIn() }
    }

    /// Some bank here syncs from this device (Delete all data then disconnects it at Plaid).
    var hasBanksLinkedHere: Bool {
        let plaidHere = plaidHere
        return ledger.items.contains { ownership(of: $0.id).mayRefresh(plaidHere: plaidHere) }
    }

    init() {
        var openError: String?
        let container: ModelContainer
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
        // The sync test profile never reads or writes the person's Plaid keys and bank sign-ins.
        keychainUsable = AppProfile.isSyncTest || KeychainVault.isUsable()
        vault = keychainUsable && !AppProfile.isSyncTest ? KeychainVault() : InMemoryVault()
        insights = Insights(ledger: Ledger(), netWorthDays: [], today: DayKey.today())
        real = LedgerSession(store: StoreActor(modelContainer: container), defaults: AppProfile.defaults, received: { [weak self] in
            // Rows the other device owns keep the categories they came with: the items sync holds as its, and the ones
            // it saved, which are all there is before sync starts (a background refresh at launch). The saved ones are
            // read from disk off the main actor.
            let saved = await Task.detached(priority: .userInitiated) { DeviceSyncController.receivedItemsInBackground() }.value
            return saved.union(self?.deviceSync.receivedItemIDs ?? [])
        }, pipeline: makePipeline)
        session = real
        // A demo left on shows as one (empty until `performLoad` builds it), never the real data. One whose store can't
        // be made leaves the real data showing, and the choice off.
        var demo = AppProfile.defaults.bool(forKey: Self.demoKey)
        #if DEBUG
        demo = demo || ProcessInfo.processInfo.arguments.contains("-demo")
        #endif
        if demo { switchSession(to: (try? LedgerSession(demoWith: makePipeline)) ?? real) }
    }

    /// A session's pipeline (`LedgerSession.MakePipeline`), showing its numbers here.
    private func makePipeline(_ source: StoreActor, defaults: UserDefaults?, received: @escaping @MainActor () async -> Set<String>,
                              tickers: Bool) -> LedgerPipeline {
        LedgerPipeline(
            store: source, defaults: defaults, received: received,
            prices: { ledger in await AppModel.marketPrices(ledger: ledger, tickers: tickers) },
            failed: { [weak self] error, tell in
                log.error("Recompute failed")
                if tell { self?.show("Couldn't update the numbers: \(error.localizedDescription)") }
            },
            publish: { [weak self] pass in await self?.apply(pass, from: source) })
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
            try await real.store.bootstrap()
            try await dropLegacyNonProductionData()
            // Debug, `-syncTestStore -syncTestSeed`: an empty test store on the iPhone gets a small made-up bank (never a
            // real store, never the Mac, which gets its banks from the iPhone).
            _ = try await DeviceSyncTestSeed.seed(real.store, profile: AppProfile.syncTest, role: deviceSync.role, today: today,
                                                  now: Date())
            rebuildEngine()
            if isDemo {
                phase = .ready
                // The screens say "Syncing…" while it builds.
                isSyncing = true
                let built = await enterDemo()
                isSyncing = false
                if built { return }
                // The demo wouldn't build: go back to the real data instead of sitting on an empty demo.
                switchSession(to: real)
            }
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

    /// Syncs when the data is stale, else recomputes when the numbers are out of date, else just notifies.
    private func runDueChecks() async {
        if hasLinkedItems, SyncEngine.isSyncDue(lastSync: oldestSyncAt, now: Date()) {
            await refresh()
        } else if numbersOutOfDate {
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

    /// The app came back to the front (on the Mac also at midnight, and before a CLI answer): numbers out of date (a
    /// new day, or a background refresh that couldn't rebuild them) are rebuilt, and a new day moves "today" for every
    /// screen.
    func refreshIfOutOfDate() async {
        guard phase == .ready, !isSyncing else { return }
        if numbersOutOfDate {
            await recompute()
        } else if DayKey.today() != insights.today {
            try? await reload()
        }
    }

    private func rebuildEngine() {
        // The sync test profile never talks to Plaid.
        guard !AppProfile.isSyncTest else { return }
        engine = try? PlaidClientFactory.make(mode: .production, store: real.store, vault: vault)
    }

    /// Data saved under the old Demo or Sandbox choice isn't real, so it's cleared once. Production data is kept.
    private func dropLegacyNonProductionData() async throws {
        let defaults = AppProfile.defaults
        let raw = defaults.string(forKey: Self.legacyModeKey)
        defaults.removeObject(forKey: Self.legacyModeKey)
        let items = try await real.store.loadItems()
        // The made-up banks are looked for too: a store can hold them with no Demo choice saved.
        let demoInstitutions = Set(SyntheticBank.allInstitutions.map(\.id))
        let hasDemoItems = items.contains { demoInstitutions.contains($0.institutionID ?? "") }
        guard hasDemoItems || (raw != nil && raw != PlaidMode.production.rawValue) else { return }
        for item in items { try? vault.removeAccessToken(itemID: item.id) }
        try await real.store.deleteAll()
        try await real.store.bootstrap()
    }

    /// Reads the store on screen and shows it, with no recompute (`LedgerPipeline.load`).
    func reload() async throws {
        try await session.pipeline.load()
    }

    /// Shows a pass's numbers when they're the session on screen's: never the real store's while a demo shows or
    /// builds, so the widgets keep the demo's numbers too. A pass the background refresh ran leaves Apple Intelligence
    /// and prices to the app's next own pass.
    private func apply(_ pass: LedgerPipeline.Pass, from source: StoreActor) async {
        func shown() -> Bool { source === session.store && (isDemo || !isBuildingDemo) }
        guard shown() else { return }
        let fresh = pass.insights
        if pass.background && phase != .ready {
            // A background refresh before the app has loaded: nothing is on screen, so only widgets and notifications.
            insights = fresh
            if let needsModel = pass.needsModel { needsModelMerchants = needsModel }
            updateWidgets()
            await notify()
            return
        }
        // Same rows as the lists: hidden and uncounted accounts stay out of merchant totals.
        let merchantList = await Task.detached(priority: .userInitiated) { MerchantDirectory.build(rows: fresh.countedRows) }.value
        guard shown() else { return }
        insights = fresh
        insightsVersion += 1
        merchants = merchantList
        if let needsModel = pass.needsModel { needsModelMerchants = needsModel }
        budgetGeneration += 1
        for month in Set(recentBudgetMonths).union([fresh.currentMonth, fresh.currentMonth.previous]) { startBudget(month) }
        let mapped = Set(fresh.ledger.merchantMap.filter { $0.source != .model }.map(\.normalizedMerchant))
        aiReview.removeAll { mapped.contains($0.normalizedMerchant) }
        updateWidgets()
        guard !pass.background else {
            // The background task ends when the pass does: the notifications are out before then.
            await notify()
            return
        }
        Task { await notify() }
        // Siri phrases name the person's own categories ("how much did I spend on groceries"); never merchants. Not
        // the sync test profile's made-up ones.
        if !AppProfile.isSyncTest { MoneyShortcuts.updateAppShortcutParameters() }
        // Describe new merchants now, so "how much did I spend on coffee?" only waits for the quick step.
        let matcher = merchantMatcher, summary = fresh.summary, day = fresh.today
        Task.detached(priority: .utility) {
            await matcher.prepare(summary.merchantCandidates(in: DayRange(day.adding(days: -364), day)))
        }
        if pass.needsModel != nil {
            Task { await categorizeWithModel() }
            Task { await refreshPrices() }
        }
    }

    // MARK: Notifications

    /// Reschedules the weekly recap and shows new alerts from the current numbers. Never for demo data, nor in the
    /// sync test profile. A background refresh notifies before the app has loaded.
    func notify() async {
        guard !isDemo, !AppProfile.isSyncTest, !ledger.accounts.isEmpty else { return }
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
                let (inputs, plan, budget) = ins.budgetParts(month: month)
                return BudgetSnapshot(generation: gen, inputs: inputs, plan: plan, budget: budget)
            }.value
            if budgetLoading[month] == gen { budgetLoading[month] = nil }
            guard gen == budgetGeneration else { return }
            budgetCache[month] = snap
        }
    }

    // MARK: How you ask

    nonisolated static let askModeKey = "askMode"

    /// Settings: how the person asks. Pick a question until they choose to type.
    var askMode: AskMode = AskMode(rawValue: AppProfile.defaults.string(forKey: AppModel.askModeKey) ?? "") ?? .pick {
        didSet { AppProfile.defaults.set(askMode.rawValue, forKey: Self.askModeKey) }
    }

    /// Whether Ask shows its field: typing is chosen and Apple Intelligence can read the question.
    var typingAvailable: Bool { askMode == .type && AIAvailability.isAvailable }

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
        guard !AppProfile.isSyncTest, let url = WidgetSnapshotFile.defaultURL else { return }
        let insights = insights, isDemo = isDemo, enabled = widgetsEnabled
        // Built and written off the main actor, one after another so an older snapshot never lands last.
        let previous = widgetTask
        widgetTask = Task.detached(priority: .utility) {
            await previous?.value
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
    }
    private var widgetTask: Task<Void, Never>?

    /// The numbers on screen are out of date and no bank sync is under way (`LedgerPipeline.needsRecompute`; never
    /// a demo's), and there's something to compute.
    private var numbersOutOfDate: Bool {
        !ledger.accounts.isEmpty && session.pipeline.needsRecompute
    }

    /// Recomputes the store on screen and shows it (`LedgerPipeline.recompute`): a call during a pass waits for one
    /// more, which sees its edit.
    func recompute() async {
        await session.pipeline.recompute()
    }

    // MARK: Prices

    /// Cached daily closes for the investment backfill: held tickers (when the session and the Settings switch allow;
    /// never in a demo) and the S&P 500. Reads the cache only; `refreshPrices` does the network.
    private nonisolated static func marketPrices(ledger: Ledger, tickers allowed: Bool) async -> MarketPrices {
        let useTickers = PriceHistory.backfillEnabled && allowed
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
        if !isDemo, !plaidHere || AppProfile.isSyncTest {
            // The Mac's banks come from the iPhone: sync with it instead of Plaid. The sync test profile never talks
            // to Plaid on either device, so its Sync is the other device's.
            isSyncing = true
            defer { isSyncing = false }
            await deviceSync.syncNow()
            return
        }
        guard let engine = plaid(demo: "Demo data doesn't sync.") else { return }
        isSyncing = true
        defer { isSyncing = false }
        let report = await real.pipeline.refresh(engine, mode: .full)
        if let problem = problem(in: report) {
            show(problem)
        } else if report.newTransactions > 0 {
            show("\(report.newTransactions) new transactions")
        }
    }

    /// Settings: download every linked account's full history again and rebuild from it. Slow, so it only runs on request.
    func resyncAllHistory() async {
        guard !isSyncing, let engine = plaid(demo: "Demo data doesn't sync.") else { return }
        guard hasLinkedItems else { show("No linked accounts to download."); return }
        isSyncing = true
        defer { isSyncing = false }
        let report = await real.pipeline.refresh(engine, mode: .rebuild)
        show(problem(in: report) ?? "All history downloaded again")
    }

    /// The Plaid engine for a bank action, or nil after saying why it can't run here: a demo (in `demo`'s words), the
    /// Mac while the iPhone holds the banks, the Keychain (`keychain`: linking, which keeps a sign-in) or missing keys.
    private func plaid(demo: String, keychain: Bool = false) -> SyncEngine? {
        if isDemo || isBuildingDemo { show(demo); return nil }
        if !plaidHere { show("Do this on your iPhone."); return nil }
        if keychain && !keychainUsable {
            show("Finances can't use the Keychain right now, so it can't keep a bank connection. Restart your \(Device.noun) and try again.")
            return nil
        }
        guard let engine else { show(Self.missingKeys); return nil }
        return engine
    }

    /// Real data comes only from Plaid Production, so its keys are the ones missing.
    private static let missingKeys = PlaidClientError.missingCredentials(.production).localizedDescription

    /// The first bank a sync didn't bring up to date, and why.
    private func problem(in report: SyncReport) -> String? {
        report.outcomes.first { if case .success = $0.result { false } else { true } }
            .map { "\($0.institutionName): \(message(for: $0.result))" }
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
        guard !isSyncing, let engine = plaid(demo: "Demo data doesn't sync.") else { return }
        let before = accountCoverage()[account.id] ?? AccountCoverage(accountID: account.id)
        isSyncing = true
        defer { isSyncing = false }
        do {
            let outcome = try await real.pipeline.resetAccount(engine, accountID: account.id, itemID: account.itemID)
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
        // Always the real store, even while a demo is showing in the app, and the app's own actor for it, never a second
        // actor on the same file, so every save goes through the one counter sync checks before it writes.
        guard app.storeOpenError == nil else { return false }
        let store = await app.real.store
        let vault: any SecretVault = KeychainVault()
        guard let engine = try? PlaidClientFactory.make(mode: .production, store: store, vault: vault) else { return false }
        // The real store's pipeline, as the Sync button's: during a demo the numbers are rebuilt but not shown, and the
        // widgets keep the demo's.
        let report = await app.real.pipeline.refresh(engine, mode: .light, deadline: deadline)
        let ok = report.storeError == nil
        // Sync after the refresh, in the time left (spec: upload and fetch, or a Nearby try). Its outcome never changes
        // the refresh's.
        if ok, DeviceSyncController.savedMode() != .off {
            await app.syncAfterBackgroundRefresh(deadline: deadline)
        }
        return ok
    }

    /// After a background bank refresh, with sync on and no demo: one sync cycle before `deadline`, cancelled if the
    /// background task expires first. A launch in the background hasn't loaded anything yet, so the store is loaded first.
    func syncAfterBackgroundRefresh(deadline: Date) async {
        guard !isDemo, deviceSync.isOn else { return }
        if phase == .starting { await load() }
        guard phase == .ready else { return }
        deviceSync.start(app: self, inBackground: true)
        await deviceSync.backgroundCycle(deadline: deadline)
    }

    /// Sends merchants the rules couldn't place to the on-device model, then applies high and medium answers. Answers
    /// that come back after the other session (a demo, or the real data) took the screen are about its merchants, so
    /// they're dropped.
    func categorizeWithModel() async {
        let pending = needsModelMerchants.filter { !askedModel.contains($0) }
        guard !pending.isEmpty, !isCategorizing, AIAvailability.isAvailable else { return }
        isCategorizing = true
        defer { isCategorizing = false }
        let s: LedgerSession = session
        askedModel.formUnion(pending.prefix(100))
        let result = await MerchantCategorizer.categorize(merchants: Array(pending.prefix(100)), ledger: ledger)
        guard session.store === s.store else { return }
        let reviewed = Set(result.review.map(\.normalizedMerchant))
        aiReview = aiReview.filter { !reviewed.contains($0.normalizedMerchant) } + result.review
        if !result.apply.isEmpty { await saveMerchantMappings(result.apply, to: s) }
    }

    // MARK: Linking

    func linkNewInstitution() async {
        await runLink(updateItemID: nil)
    }

    func relink(itemID: String) async {
        await runLink(updateItemID: itemID)
    }

    private func runLink(updateItemID: String?) async {
        guard !isLinking, let engine = plaid(demo: "End the demo in Settings to link a real bank.", keychain: true) else { return }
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
                    await deviceSync.core.bankLoginsChanged()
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
        // Busy until it's done, so no demo starts meanwhile. The session is taken once, as the bank is: sync's record
        // and the recompute follow the data the bank was removed from, never the screen into or out of a demo.
        isSyncing = true
        defer { isSyncing = false }
        let s: LedgerSession = session
        do {
            switch ownership(of: id).removal(plaidHere: plaidHere) {
            case .onIPhone:
                show("Do this on your iPhone.")
                return
            case .here:
                try await s.store.deleteItem(id: id)
            case .atPlaid:
                guard let engine else { show(Self.missingKeys); return }
                try await engine.removeItem(id: id)
            }
            // The other device removes it too (never for the demo's banks).
            if !s.isDemo {
                deviceSync.core.recordRemoval(itemID: id)
                await deviceSync.core.bankLoginsChanged()
            }
            await s.pipeline.recompute()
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
        // Busy before the first wait, until the demo shows or the real data is back: no sync, bank removal, Delete all
        // or restore starts meanwhile, nor a second demo.
        isBuildingDemo = true
        isSyncing = true
        defer { isBuildingDemo = false; isSyncing = false }
        // Sync stops first (a cycle under way finishes): the demo's data never syncs.
        await deviceSync.pause()
        await real.pipeline.settled()
        clearShownState()
        if await enterDemo() {
            show("Demo on. Your real data is hidden, not changed.")
        } else {
            // It didn't build: the real data comes back as it was. No demo is being built any more, so the real
            // pass is shown (`isSyncing` still keeps everything else waiting until it's back).
            isBuildingDemo = false
            try? await reload()
            deviceSync.resume()
        }
    }

    func endDemo() async {
        guard isDemo else { return }
        switchSession(to: real)
        try? await reload()
        deviceSync.start(app: self)
        deviceSync.resume()
        show("Demo off.")
        await runDueChecks()
    }

    /// Puts a session on screen, saved as the demo choice, with nothing from the one before left showing.
    private func switchSession(to new: LedgerSession) {
        session = new
        AppProfile.defaults.set(new.isDemo, forKey: Self.demoKey)
        dismissedSuggestions = Self.savedDismissedSuggestions
        clearShownState()
    }

    /// Empties what the screens show, so numbers from the other store never linger while one loads.
    private func clearShownState() {
        insights = Insights(ledger: Ledger(), netWorthDays: [], today: today)
        insightsVersion += 1
        budgetGeneration += 1
        resetDerivedState()
    }

    /// Builds a demo session (`LedgerSession.fillDemo`). Demo mode (the session on screen, and the saved choice)
    /// switches on only when it's ready; on failure nothing has changed. The caller says it's busy meanwhile.
    private func enterDemo() async -> Bool {
        do {
            let demo = try LedgerSession(demoWith: makePipeline)
            let sp500 = await PriceHistory.shared.cachedCloses(for: [PriceHistory.sp500])[PriceHistory.sp500] ?? []
            try await demo.fillDemo(today: today, sp500: sp500)
            await real.pipeline.settled()
            switchSession(to: demo)
            await demo.pipeline.recompute()
            return true
        } catch {
            show("Demo data failed to load: \(error.localizedDescription)")
            return false
        }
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
        guard category != nil || note != nil else { return }
        await edit { store in
            if let category {
                try await store.setTransactionCategory(id: transaction.id, categoryID: category, note: note)
                if always {
                    try await store.upsertRule(Categorizer.ruleForAlways(transaction, category: category))
                }
            } else if let note {
                try await store.setTransactionNote(id: transaction.id, note: note)
            }
        }
    }

    /// Writes to the store on screen, then recomputes that session's numbers, even if the other one (a demo starting or
    /// ending) took the screen meanwhile. A write that fails is shown and recomputes nothing.
    private func edit(_ write: (StoreActor) async throws -> Void) async {
        let s: LedgerSession = session
        do {
            try await write(s.store)
            await s.pipeline.recompute()
        } catch {
            show(error.localizedDescription)
        }
    }

    func setAccount(_ id: String, includeInNetWorth: Bool? = nil, isHidden: Bool? = nil) async {
        await edit { try await $0.updateAccountSettings(id: id, includeInNetWorth: includeInNetWorth, isHidden: isHidden) }
    }

    /// Enter a statement balance to check an account's rebuilt history (spec 7.6c).
    func addStatementBalance(accountID: String, day: DayKey, cents: Cents) async {
        if let device = receivedImportOwner(accountID: accountID) {
            show("Added on your \(device). Add statement balances there.")
            return
        }
        await edit { try await $0.upsertSnapshots([BalanceSnapshot(accountID: accountID, day: day, balanceCents: cents, source: .statement)]) }
    }

    /// Removes a statement balance entered by mistake; the account is checked again without it.
    func removeStatementBalance(accountID: String, day: DayKey) async {
        if let device = receivedImportOwner(accountID: accountID) {
            show("Added on your \(device). Remove statement balances there.")
            return
        }
        await edit { try await $0.deleteStatementSnapshot(accountID: accountID, day: day) }
    }

    /// Adds an asset with its first value on `day`.
    func saveManualAsset(_ asset: ManualAsset, day: DayKey) async {
        await edit { try await $0.upsertManualAsset(asset, day: day) }
    }

    func deleteManualAsset(_ id: UUID) async {
        await edit { try await $0.deleteManualAsset(id: id) }
    }

    /// Sets a dated value; `replacing` is the row's old day when its date was edited.
    func setManualAssetValue(_ id: UUID, day: DayKey, cents: Cents, replacing oldDay: DayKey? = nil) async {
        await edit { try await $0.setManualAssetValue(id: id, day: day, valueCents: cents, replacing: oldDay) }
    }

    func deleteManualAssetValue(_ id: UUID, day: DayKey) async {
        let s: LedgerSession = session
        do {
            try await s.store.deleteManualAssetValue(id: id, day: day)
            await s.pipeline.recompute()
        } catch StoreError.lastValue {
            show("An asset needs at least one value.")
        } catch {
            show(error.localizedDescription)
        }
    }

    func updateManualAsset(_ id: UUID, name: String, includeInNetWorth: Bool) async {
        await edit { try await $0.updateManualAsset(id: id, name: name, includeInNetWorth: includeInNetWorth) }
    }

    func saveBudget(_ plan: BudgetPlan) async {
        let s: LedgerSession = session
        do {
            try await s.store.saveBudget(plan)
            try await s.pipeline.load()
        } catch {
            show(error.localizedDescription)
        }
    }

    /// Saves to `s`'s store and recomputes it: the session the answers were asked about, whichever shows now.
    func saveMerchantMappings(_ mappings: [MerchantMapping], to s: LedgerSession) async {
        try? await s.store.upsertMerchantMappings(mappings)
        await s.pipeline.recompute()
    }

    /// Saves new or edited rules, then recategorizes. A merchant rule replaces any earlier rule for the same merchant text.
    func saveRules(_ rules: [Rule]) async {
        let s: LedgerSession = session, saved = ledger.rules
        do {
            for r in rules {
                for old in Self.replacedRules(by: r, in: saved) { try await s.store.deleteRule(id: old.id) }
                try await s.store.upsertRule(r)
            }
            await s.pipeline.recompute()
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

    /// Saved and synced, except in a demo, whose dismissals go when it ends.
    func dismissSuggestion(_ merchant: String) {
        dismissedSuggestions.insert(merchant)
        guard !isDemo else { return }
        AppProfile.defaults.set(Array(dismissedSuggestions), forKey: Self.dismissedSuggestionsKey)
        deviceSync.noteLocalChange()
    }

    /// Sync: the dismissed suggestions as the other device has them too.
    func replaceDismissedSuggestions(_ merchants: Set<String>) {
        guard merchants != Self.savedDismissedSuggestions else { return }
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
                                                    confidence: .high, updatedAt: Date())], to: session)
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
        // `merchants` are this session's: answers that come back after the other one took the screen are dropped.
        let s: LedgerSession = session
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
        guard session.store === s.store else { return }
        // An unsure answer that agrees with the category already there needs no look.
        let asked = Set(all)
        aiReview = aiReview.filter { !asked.contains($0.normalizedMerchant) }
            + result.review.filter { before[$0.normalizedMerchant] != $0.categoryID }
        let updates = result.apply.filter { before[$0.normalizedMerchant] != $0.categoryID }
        if !updates.isEmpty { await saveMerchantMappings(updates, to: s) }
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
        let s: LedgerSession = session
        try? await s.store.deleteRule(id: id)
        await s.pipeline.recompute()
    }

    // MARK: Backup and delete

    func exportBackup(password: String) async throws -> URL {
        let payload = try await session.store.exportPayload(now: Date())
        let data = try await Task.detached { try BackupCodec.encode(payload, password: password) }.value
        let stamp = today.iso
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("Finances-\(stamp).moneybackup")
        try data.write(to: url, options: .privateFile)
        return url
    }

    /// Restores into the person's store (Settings offers it only outside a demo), and says how it went.
    func importBackup(from url: URL, password: String) async {
        guard !isDemo else { show("End the demo first."); return }
        guard !isSyncing else { show("Wait for the sync to finish, then try again."); return }
        // Busy until it's done, so no demo starts meanwhile: sync's record of what the backup dropped is kept.
        isSyncing = true
        defer { isSyncing = false }
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        do {
            let data = try Data(contentsOf: url)
            let payload = try await Task.detached { try BackupCodec.decode(data, password: password) }.value
            let before = try await real.store.loadItems()
            try await real.store.importPayload(payload)
            // What this device owned and the backup doesn't hold: the other device lets its copy go.
            deviceSync.core.restoredBackup(before: before, after: try await real.store.loadItems())
            try await reload()
            show("Backup restored. Sign in to each bank again to resume syncing.")
        } catch BackupError.wrongPassword, BackupError.malformed {
            show("Couldn't restore: wrong password or not a Finances backup.")
        } catch BackupError.unsupportedVersion {
            show("Couldn't restore: this backup is from a newer version of Finances.")
        } catch {
            show("Couldn't restore: \(error.localizedDescription)")
        }
    }

    /// Removes every bank linked here at Plaid first (slots are not freed). If any can't be disconnected, nothing is
    /// deleted, so no Plaid Item is left without its token. Then the store, the Keychain and the saved settings.
    func deleteAllData() async {
        guard !isDemo else { show("End the demo first."); return }
        // The background refresh doesn't set `isSyncing`; a bank it's syncing would be saved back after the delete.
        // (Removing a bank at Plaid takes its sync claim too, so one that starts meanwhile stops the delete instead.)
        guard !isSyncing, !isLinking, !real.pipeline.isSyncingBanks else {
            show("Wait for the sync to finish, then try again.")
            return
        }
        // What syncs from here is read before sync stops: on the Mac with sync on, the banks are the iPhone's and Plaid
        // is left to it. A bank with no sign-in here is a copy, deleted with the rest, no Plaid keys needed.
        let plaidHere = plaidHere
        let linked = DeviceSyncDeleteAll.banksToDisconnect(ledger.items) { ownership(of: $0).mayRefresh(plaidHere: plaidHere) }
        let syncWasOn = deviceSync.isOn
        // Busy before the first wait, so no demo starts meanwhile: sync's records of what went are kept.
        isSyncing = true
        defer { isSyncing = false }
        await deviceSync.turnOff(removeSyncedBanks: false)
        // A recompute under way (the background refresh's) finishes first, so it can't write back after the delete.
        await real.pipeline.settled()
        // Stopped part way: sync is off by now (with Nearby, the pairing is gone), so the message says so.
        let stopped: (String) -> String = { [deviceSync] message in
            DeviceSyncWording.deleteAllStopped(message, turnedSyncOff: syncWasOn, otherDevice: deviceSync.otherDevice)
        }
        let engine = self.engine
        if !linked.isEmpty && engine == nil {
            show(stopped(Self.missingKeys))
            return
        }
        do {
            // What the store held is read before any bank goes (removing one at Plaid deletes it from the store), so
            // sync's records get an owner's removal of each: the other device lets its copies go.
            let outcome = try await DeviceSyncDeleteAll.run(store: real.store, banks: linked) { id in
                try await engine?.removeItem(id: id)
            }
            deviceSync.core.deletedAllData(outcome)
            if !outcome.failed.isEmpty {
                // Banks removed before the failure are already gone, so show what is left.
                try? await reload()
                show(stopped(DeviceSyncWording.banksNotDisconnected(outcome)))
                return
            }
            if let problem = outcome.storeError {
                try? await reload()
                show(stopped("Couldn't delete everything: \(problem)"))
                return
            }
            try await real.store.bootstrap()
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
        defaults.removeObject(forKey: LedgerPipeline.versionKey)
        defaults.removeObject(forKey: LedgerPipeline.dayKey)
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

/// How the person asks: by picking a question, or by typing one (needs Apple Intelligence).
enum AskMode: String {
    case pick, type
}
