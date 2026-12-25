import Foundation

/// Orchestrates Plaid → store. One engine per app session; items sync independently and one failure
/// never stops the others. Access tokens live in the vault only, never in the store.
public actor SyncEngine {
    nonisolated let api: any PlaidAPI
    nonisolated let store: any SyncStore
    nonisolated let vault: any SecretVault
    nonisolated let now: @Sendable () -> Date
    nonisolated let sleep: @Sendable (TimeInterval) async throws -> Void
    nonisolated let timeZone: TimeZone
    nonisolated let pageSize: Int
    nonisolated let redirectURI: String?
    nonisolated let backoff: BackoffPolicy

    static let syncRestartLimit = 3
    static let rateLimitTries = 3
    static let liabilitiesInterval: TimeInterval = 24 * 3600
    static let staleSyncInterval: TimeInterval = 6 * 3600

    /// Consecutive not-ready results per item (drives `BackoffPolicy`). In memory: it only matters while the app is open.
    var notReadyAttempts: [String: Int] = [:]
    /// Items whose older trades were read again for the funds they name (`readOlderTradesForTheirFunds`).
    /// In memory: a bank that never names one is asked once each time the app opens, not on every sync.
    var askedForSoldFunds: Set<String> = []

    /// - Parameters:
    ///   - now: injected clock; the engine never calls `Date()` itself.
    ///   - sleep: injected so tests don't wait out rate-limit backoff.
    ///   - pageSize: `/transactions/sync` page size, 500 at most (Plaid's limit).
    public init(api: any PlaidAPI, store: any SyncStore, vault: any SecretVault,
                now: @escaping @Sendable () -> Date = { Date() },
                sleep: @escaping @Sendable (TimeInterval) async throws -> Void = { try await Task.sleep(for: .seconds($0)) },
                timeZone: TimeZone = .current, pageSize: Int = 500, redirectURI: String? = nil,
                backoff: BackoffPolicy = BackoffPolicy()) {
        self.api = api
        self.store = store
        self.vault = vault
        self.now = now
        self.sleep = sleep
        self.timeZone = timeZone
        self.pageSize = min(max(pageSize, 1), 500)
        self.redirectURI = redirectURI
        self.backoff = backoff
    }

    // MARK: Scheduling

    /// True when the last sync is older than 6 hours (or there was none).
    public nonisolated static func isSyncDue(lastSync: Date?, now: Date) -> Bool {
        guard let lastSync else { return true }
        return now.timeIntervalSince(lastSync) > staleSyncInterval
    }

    // MARK: Sync

    /// Sync every item. `deadline` bounds the whole run (background budget); checked before each Plaid call.
    public func syncAll(mode: SyncMode, deadline: Date? = nil) async -> SyncReport {
        let started = now()
        var report = SyncReport(mode: mode, startedAt: started, finishedAt: started, outcomes: [], stoppedForDeadline: false)
        let items: [Item]
        do {
            items = try await store.loadItems()
        } catch {
            report.storeError = PlaidError.redact(error.localizedDescription)
            report.finishedAt = now()
            return report
        }

        for item in items where !item.isImported {
            if let deadline, now() >= deadline {
                report.stoppedForDeadline = true
                break
            }
            let (outcome, hitDeadline) = await syncItem(item, mode: mode, deadline: deadline)
            report.outcomes.append(outcome)
            if hitDeadline {
                report.stoppedForDeadline = true
                break
            }
            if Task.isCancelled { break }
        }
        report.finishedAt = now()
        return report
    }

    /// Sync a single item. Used after linking and for "retry" buttons.
    public func sync(itemID: String, mode: SyncMode = .full, deadline: Date? = nil) async throws -> ItemSyncOutcome {
        guard let item = try await store.loadItems().first(where: { $0.id == itemID }) else {
            throw SyncError.itemNotFound(itemID)
        }
        return await syncItem(item, mode: mode, deadline: deadline).0
    }

    /// Downloads one account's history again. Plaid sends a bank login's history as a whole, so its item is
    /// re-downloaded from a nil cursor, but only this account's stored rows are replaced: the other accounts at the
    /// bank just get what's new or changed. Its card statement is fetched again, and for an investment account the
    /// full investment window. Categories, notes and rules are kept.
    public func resetAccount(_ accountID: String, itemID: String) async throws -> ItemSyncOutcome {
        guard let item = try await store.loadItems().first(where: { $0.id == itemID }), !item.isImported else {
            throw SyncError.itemNotFound(itemID)
        }
        return await syncItem(item, mode: .rebuild, deadline: nil, onlyAccounts: [accountID]).0
    }

    struct DeadlineReached: Error {}

    /// One sync of an item at a time, whichever engine runs it (`SyncStore.beginItemSync`): two runs on one item would
    /// each apply the pages they fetched from the same cursor, and the later save would put back an older cursor, status
    /// or a pending row the newer pages had replaced. A refused sync does nothing for that bank, and its message says
    /// when the background refresh (a light sync) holds it, so a Sync it skipped is known to be worth repeating.
    private func syncItem(_ original: Item, mode: SyncMode, deadline: Date?,
                          onlyAccounts: Set<String>? = nil) async -> (ItemSyncOutcome, Bool) {
        if let holder = await store.beginItemSync(original.id, mode: mode) {
            let message = holder == .light
                ? "Already syncing in the background, so it was skipped. Try again in a moment."
                : "Already syncing. Try again in a moment."
            return (ItemSyncOutcome(itemID: original.id, institutionName: original.institutionName,
                                    result: .failed(message: message), newTransactions: 0), false)
        }
        let result = await syncClaimed(original, mode: mode, deadline: deadline, onlyAccounts: onlyAccounts)
        await store.endItemSync(original.id)
        return result
    }

    private func syncClaimed(_ original: Item, mode: SyncMode, deadline: Date?,
                             onlyAccounts: Set<String>?) async -> (ItemSyncOutcome, Bool) {
        var item = original
        var progress = ItemProgress()
        func outcome(_ result: ItemSyncResult) -> ItemSyncOutcome {
            ItemSyncOutcome(itemID: item.id, institutionName: item.institutionName, result: result,
                            newTransactions: progress.newTransactions)
        }

        do {
            guard let token = try vault.accessToken(itemID: item.id) else {
                throw SyncError.missingAccessToken(itemID: item.id)
            }
            switch mode {
            case .full: try await fullSync(item: &item, token: token, deadline: deadline, progress: &progress)
            case .rebuild: try await fullSync(item: &item, token: token, deadline: deadline, progress: &progress, rebuild: true,
                                              onlyAccounts: onlyAccounts)
            case .light: try await lightSync(item: &item, token: token, deadline: deadline, progress: &progress)
            }
            if !progress.markedPendingExpiration {
                item.status = .ok
                item.lastErrorCode = nil
            }
            // A discarded background page means nothing was brought up to date: keep the old time so the
            // foreground catch-up isn't held off for 6 hours.
            if !progress.lightPageDiscarded { item.lastSyncAt = now() }
            try await store.upsertItem(item)

            if progress.historyPending || progress.investmentsNotReady || progress.optionalIncomplete || progress.lightPageDiscarded {
                return (outcome(.notReady(retryAfter: nextRetryDate(itemID: item.id))), false)
            }
            notReadyAttempts[item.id] = nil
            return (outcome(.success), false)
        } catch is DeadlineReached {
            try? await store.upsertItem(item)
            return (outcome(.failed(message: "Stopped at the time limit. The rest will sync next time.")), true)
        } catch is CancellationError {
            return (outcome(.failed(message: "Sync was cancelled.")), true)
        } catch let error as PlaidError {
            let result = await handle(plaidError: error, item: &item)
            return (outcome(result), false)
        } catch let error as SyncError {
            return (outcome(.failed(message: error.errorDescription ?? "Sync failed.")), false)
        } catch {
            return (outcome(.failed(message: "Couldn't save data: \(PlaidError.redact(error.localizedDescription))")), false)
        }
    }

    private func handle(plaidError error: PlaidError, item: inout Item) async -> ItemSyncResult {
        let result: ItemSyncResult
        switch error {
        case .itemLoginRequired:
            item.status = .loginRequired
            result = .loginRequired
        case .pendingExpiration:
            item.status = .pendingExpiration
            result = .loginRequired
        case .productNotReady:
            result = .notReady(retryAfter: nextRetryDate(itemID: item.id))
        case .invalidAccessToken:
            item.status = .error
            result = .failed(message: error.userMessage)
        case .institutionUnavailable:
            result = .failed(message: "\(item.institutionName) isn't responding right now. Showing your last synced data.")
        default:
            result = .failed(message: error.userMessage)
        }
        item.lastErrorCode = error.code
        try? await store.upsertItem(item)
        return result
    }

    private func nextRetryDate(itemID: String) -> Date {
        let attempt = (notReadyAttempts[itemID] ?? 0) + 1
        notReadyAttempts[itemID] = attempt
        return backoff.retryDate(from: now(), attempt: attempt)
    }

    // MARK: Shared helpers

    /// Per-item scratch state shared by the full and light paths.
    struct ItemProgress {
        var newTransactions = 0
        var historyPending = false
        var investmentsNotReady = false
        var markedPendingExpiration = false
        /// An optional product (recurring, liabilities, holdings, investment trades) failed this run.
        var optionalIncomplete = false
        /// A background sync's single page had more behind it and was thrown away.
        var lightPageDiscarded = false
    }

    func checkDeadline(_ deadline: Date?) throws {
        try Task.checkCancellation()
        if let deadline, now() >= deadline { throw DeadlineReached() }
    }

    /// One Plaid call with a deadline check up front and exponential backoff on rate limits (3 tries).
    func call<T: Sendable>(_ deadline: Date?, _ operation: () async throws -> T) async throws -> T {
        var attempt = 0
        while true {
            try checkDeadline(deadline)
            do {
                return try await operation()
            } catch PlaidError.rateLimited where attempt < Self.rateLimitTries - 1 {
                attempt += 1
                try await sleep(Double(1 << attempt)) // 2s, 4s
            }
        }
    }
}
