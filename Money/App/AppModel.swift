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
    private(set) var mode: PlaidMode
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

    // MARK: Dependencies

    let store: StoreActor
    let vault: any SecretVault
    private var engine: SyncEngine?
    private let container: ModelContainer

    nonisolated static let modeKey = "plaid.mode"

    init() {
        #if DEBUG
        let defaultMode = PlaidMode.demo
        #else
        let defaultMode = PlaidMode.production
        #endif
        mode = UserDefaults.standard.string(forKey: Self.modeKey).flatMap(PlaidMode.init(rawValue:)) ?? defaultMode
        do {
            container = try MoneyContainer.make()
        } catch {
            log.error("Store failed to open; falling back to memory")
            container = try! MoneyContainer.make(inMemory: true)
        }
        store = StoreActor(modelContainer: container)
        vault = KeychainVault.isUsable() ? KeychainVault() : InMemoryVault()
        insights = Insights(ledger: Ledger(), netWorthDays: [], today: DayKey.today())
    }

    var today: DayKey { DayKey.today() }
    var ledger: Ledger { insights.ledger }
    var hasItems: Bool { !ledger.items.isEmpty }

    // MARK: Startup

    func start() async {
        do {
            try await store.bootstrap()
            rebuildEngine()
            try await reload()
            phase = .ready
            if mode == .demo && !hasItems {
                await resetDemo()
            } else if hasItems, SyncEngine.isSyncDue(lastSync: lastSyncAt, now: Date()) {
                await refresh()
            }
        } catch {
            phase = .failed("Couldn't open your data: \(error.localizedDescription)")
        }
    }

    var lastSyncAt: Date? { ledger.items.compactMap(\.lastSyncAt).max() }

    private func rebuildEngine() {
        engine = try? PlaidClientFactory.make(mode: mode, store: store, vault: vault)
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
        let mapped = Set(ledger.merchantMap.filter { $0.source != .model }.map(\.normalizedMerchant))
        aiReview.removeAll { mapped.contains($0.normalizedMerchant) }
        updateWidgets()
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

    /// Runs the post-sync pipeline, then reloads.
    func recompute() async {
        do {
            let (_, summary) = try await Recompute.run(store: store, today: today, now: Date())
            needsModelMerchants = summary.needsModel
            try await reload()
            Task { await categorizeWithModel() }
        } catch {
            show("Couldn't update the numbers: \(error.localizedDescription)")
        }
    }

    // MARK: Sync

    /// Full foreground sync (pull to refresh). Demo mode regenerates the synthetic data.
    func refresh() async {
        guard !isSyncing else { return }
        if mode == .demo { await resetDemo(); return }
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
        guard let raw = UserDefaults.standard.string(forKey: modeKey), let mode = PlaidMode(rawValue: raw), mode != .demo,
              let container = try? MoneyContainer.make() else { return false }
        let store = StoreActor(modelContainer: container)
        let vault: any SecretVault = KeychainVault()
        guard let engine = try? PlaidClientFactory.make(mode: mode, store: store, vault: vault) else { return false }
        let report = await engine.syncAll(mode: .light, deadline: deadline)
        if Date() < deadline.addingTimeInterval(-3) {
            let today = DayKey.today()
            if let (ledger, _) = try? await Recompute.run(store: store, today: today, now: Date()),
               let days = try? await store.loadNetWorthDays() {
                let enabled = UserDefaults.standard.object(forKey: widgetsKey) as? Bool ?? true
                writeWidgetSnapshot(insights: Insights(ledger: ledger, netWorthDays: days, today: today),
                                    isDemo: false, enabled: enabled)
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
        if mode == .demo {
            show("Demo mode uses made-up banks. Switch to Sandbox or Production in Settings to link a real one.")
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
            if mode == .demo {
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

    func resetDemo() async {
        isSyncing = true
        defer { isSyncing = false }
        do {
            for item in ledger.items { try? vault.removeAccessToken(itemID: item.id) }
            try await store.deleteAll()
            try await store.bootstrap()
            let demo = try PlaidClientFactory.make(mode: .demo, store: store, vault: vault)
            try await PlaidClientFactory.linkDemoInstitutions(engine: demo)
            _ = await demo.syncAll(mode: .full)
            try await store.upsertManualAsset(ManualAsset(name: "Cash on hand", valueCents: 150_000, updatedAt: Date()),
                                              day: today.adding(days: -60))
            await recompute()
        } catch {
            show("Demo data failed to load: \(error.localizedDescription)")
        }
    }

    // MARK: Settings and modes

    func setMode(_ newMode: PlaidMode) async {
        guard newMode != mode else { return }
        // Different environments hold different data, so switching starts clean. Plaid keys are kept.
        for item in ledger.items { try? vault.removeAccessToken(itemID: item.id) }
        try? await store.deleteAll()
        try? await store.bootstrap()
        mode = newMode
        UserDefaults.standard.set(newMode.rawValue, forKey: Self.modeKey)
        rebuildEngine()
        try? await reload()
        if newMode == .demo { await resetDemo() }
    }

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

    func saveManualAsset(_ asset: ManualAsset) async {
        do {
            try await store.upsertManualAsset(asset, day: today)
            await recompute()
        } catch {
            show(error.localizedDescription)
        }
    }

    func deleteManualAsset(_ id: UUID) async {
        try? await store.deleteManualAsset(id: id)
        await recompute()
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
        if mode != .demo, let engine {
            for item in ledger.items { try? await engine.removeItem(id: item.id) }
        }
        try? vault.removeAll()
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
