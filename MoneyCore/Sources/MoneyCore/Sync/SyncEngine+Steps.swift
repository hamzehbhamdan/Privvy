import Foundation

// The per-item sync pipelines. Both mutate the in-memory `Item`; the caller persists it once at the end.

/// Everything one `/transactions/sync` loop returned, held in memory until the whole loop succeeds.
struct TransactionPages {
    var added: [PlaidTransaction] = []
    var modified: [PlaidTransaction] = []
    var removed: [String] = []
    var cursor: String = ""
    var status: String?

    mutating func append(_ page: TransactionsSyncResponse) {
        added += page.added
        modified += page.modified
        removed += page.removed.map(\.transactionId)
        cursor = page.nextCursor
        status = page.transactionsUpdateStatus
    }
}

extension SyncEngine {
    // MARK: Full

    /// `rebuild` re-downloads everything: the transaction loop starts from a nil cursor and replaces what is stored
    /// (for `onlyAccounts` when given; the full investment window only when one of them is an investment account).
    func fullSync(item: inout Item, token: String, deadline: Date?, progress: inout ItemProgress,
                  rebuild: Bool = false, onlyAccounts: Set<String>? = nil) async throws {
        let api = self.api
        let accounts = try await refreshItemAndAccounts(item: &item, token: token, deadline: deadline, progress: &progress)

        // Transactions: accumulate every page, apply once, save the cursor only after the loop succeeds.
        // A rebuild ignores the saved cursor; if the loop fails nothing is applied, so old rows and cursor stay.
        let pages = try await loadAllTransactionPages(token: token, startCursor: rebuild ? nil : item.transactionsCursor, deadline: deadline)
        try await applyTransactions(pages, item: &item, progress: &progress, replacing: rebuild, onlyAccounts: onlyAccounts)

        // Today's balances don't depend on anything below, so they are saved before the optional products.
        try await saveSnapshots(accounts)

        // The products below are optional: one failing (a 500, a rate limit, PRODUCT_NOT_READY) must not stop the
        // rest. Only a login problem, cancellation or the deadline ends the sync; anything else marks it incomplete.

        // Recurring streams (the Trial plan may not include them).
        do {
            let recurring = try await call(deadline) { try await api.getRecurring(accessToken: token) }
            try await store.replaceRecurring(itemID: item.id, streams: recurring.toDomain())
        } catch PlaidError.productUnavailable, PlaidError.productNotReady {
            // Ignore silently.
        } catch where Self.mustAbort(error) {
            throw error
        } catch {
            progress.optionalIncomplete = true
        }

        do {
            try await refreshLiabilities(item: &item, token: token, accounts: accounts, deadline: deadline, force: rebuild)
        } catch where Self.mustAbort(error) {
            throw error
        } catch {
            progress.optionalIncomplete = true
        }

        let investmentAccounts = accounts.filter { $0.kind == .investment }
        if !investmentAccounts.isEmpty {
            do {
                try await refreshHoldings(token: token, accountIDs: investmentAccounts.map(\.id), deadline: deadline)
            } catch where Self.mustAbort(error) {
                throw error
            } catch {
                progress.optionalIncomplete = true
            }
            let fullWindow = rebuild && (onlyAccounts.map { only in investmentAccounts.contains { only.contains($0.id) } } ?? true)
            do {
                try await refreshInvestmentTransactions(item: &item, token: token, accountIDs: investmentAccounts.map(\.id),
                                                        deadline: deadline, progress: &progress, full: fullWindow)
            } catch where Self.mustAbort(error) {
                throw error
            } catch {
                progress.optionalIncomplete = true
            }
        }
    }

    /// Errors that end a sync even in an optional step: sign-in needed, cancellation, the time limit.
    static func mustAbort(_ error: Error) -> Bool {
        if error is CancellationError || error is DeadlineReached { return true }
        if let plaid = error as? PlaidError, case .itemLoginRequired = plaid { return true }
        return false
    }

    /// `/item/get` then `/accounts/get`. Returns the mapped accounts (already saved).
    private func refreshItemAndAccounts(item: inout Item, token: String, deadline: Date?,
                                        progress: inout ItemProgress) async throws -> [Account] {
        let api = self.api
        let info = try await call(deadline) { try await api.getItem(accessToken: token) }
        if let body = info.item.error, body.errorCode != nil {
            let error = PlaidError(body: body)
            switch error {
            case .itemLoginRequired:
                throw error
            case .pendingExpiration:
                item.status = .pendingExpiration
                item.lastErrorCode = error.code
                progress.markedPendingExpiration = true
            default:
                break
            }
        }
        let response = try await call(deadline) { try await api.getAccounts(accessToken: token) }
        let asOf = now()
        let accounts = response.accounts.map { $0.toDomain(itemID: item.id, asOf: asOf) }
        try await store.upsertAccounts(accounts)
        return accounts
    }

    /// Loop `/transactions/sync` while `has_more`. A mid-loop failure discards everything and restarts from the
    /// last saved cursor, at most `syncRestartLimit` times.
    private func loadAllTransactionPages(token: String, startCursor: String?, deadline: Date?) async throws -> TransactionPages {
        let api = self.api
        let count = pageSize
        var restarts = 0
        while true {
            var pages = TransactionPages()
            var cursor = startCursor
            do {
                while true {
                    let page = try await call(deadline) { try await api.syncTransactions(accessToken: token, cursor: cursor, count: count) }
                    pages.append(page)
                    cursor = page.nextCursor
                    if !page.hasMore { return pages }
                }
            } catch let error as PlaidError where error.restart != .never && restarts < Self.syncRestartLimit {
                restarts += 1
                if error.restart == .afterDelay { try await sleep(Double(1 << restarts)) } // 2s, 4s, 8s
            }
        }
    }

    private func applyTransactions(_ pages: TransactionPages, item: inout Item, progress: inout ItemProgress,
                                   replacing: Bool = false, onlyAccounts: Set<String>? = nil) async throws {
        let added = pages.added.compactMap { $0.toDomain() }
        let modified = pages.modified.compactMap { $0.toDomain() }
        // Only replace when Plaid says the history is complete: a partial first download must not delete anything.
        if replacing && pages.status == "HISTORICAL_UPDATE_COMPLETE" {
            try await store.replaceTransactionHistory(itemID: item.id, added: added, modified: modified,
                                                      removedIDs: pages.removed, nextCursor: pages.cursor,
                                                      onlyAccounts: onlyAccounts)
        } else {
            try await store.applyTransactionSync(itemID: item.id, added: added, modified: modified,
                                                 removedIDs: pages.removed, nextCursor: pages.cursor)
        }
        item.transactionsCursor = pages.cursor
        progress.newTransactions += pages.added.count
        if pages.status == "HISTORICAL_UPDATE_COMPLETE" { item.historyComplete = true }
        if !item.historyComplete { progress.historyPending = true }
    }

    /// At most once per 24 hours per item (unless `force`), and only for items that have cards or loans.
    private func refreshLiabilities(item: inout Item, token: String, accounts: [Account], deadline: Date?,
                                    force: Bool = false) async throws {
        guard accounts.contains(where: { $0.kind.isLiability }) else { return }
        let current = now()
        if !force, let fetched = item.liabilitiesFetchedAt, current.timeIntervalSince(fetched) < Self.liabilitiesInterval { return }
        let api = self.api
        do {
            let response = try await call(deadline) { try await api.getLiabilities(accessToken: token) }
            try await store.upsertLiabilities(response.toDomain())
        } catch PlaidError.productUnavailable {
            // Not supported by this institution: still counts as the day's attempt.
        }
        item.liabilitiesFetchedAt = current
    }

    private func refreshHoldings(token: String, accountIDs: [String], deadline: Date?) async throws {
        let api = self.api
        do {
            let response = try await call(deadline) { try await api.getHoldings(accessToken: token) }
            try await store.replaceHoldings(accountIDs: accountIDs, holdings: response.holdings.map { $0.toDomain() },
                                            securities: response.securities.map { $0.toDomain() })
        } catch PlaidError.productUnavailable {
            // No investments product on this item.
        } catch PlaidError.productNotReady {
            // Holdings arrive with the next sync.
        }
    }

    /// Days of overlap re-read on every investment fetch, so rows added later the same day or settled late are caught.
    static let investmentOverlapDays = 14
    static let investmentHistoryDays = 730

    /// First fetch (or `full`): 730 days. Later: 14 days before the last fetch day, never earlier than 730 days back.
    /// The stored rows inside the window are replaced by what came back, so canceled trades disappear.
    /// The funds the rows name are saved with them.
    /// PRODUCT_NOT_READY is reported, not thrown.
    private func refreshInvestmentTransactions(item: inout Item, token: String, accountIDs: [String], deadline: Date?,
                                               progress: inout ItemProgress, full: Bool = false) async throws {
        let today = DayKey.today(now: now(), timeZone: timeZone)
        let earliest = today.adding(days: -Self.investmentHistoryDays)
        var start = earliest
        if !full, let through = item.investmentsSyncedThrough {
            start = max(earliest, through.adding(days: -Self.investmentOverlapDays))
        }
        do {
            let (txns, securities) = try await investmentTransactions(token: token, from: start, through: today, deadline: deadline)
            // An empty answer for the window is never taken as "everything was canceled": stored trades stay.
            if !txns.isEmpty {
                try await store.replaceInvestmentTxns(accountIDs: accountIDs, from: start, through: today, txns: txns, securities: securities)
            }
            item.investmentsHistoryComplete = true
            item.investmentsSyncedThrough = today
            if start > earliest {
                await readOlderTradesForTheirFunds(itemID: item.id, token: token, accountIDs: accountIDs, from: earliest,
                                                   through: start.adding(days: -1), deadline: deadline)
            }
        } catch PlaidError.productNotReady {
            progress.investmentsNotReady = true
        } catch PlaidError.productUnavailable {
            item.investmentsHistoryComplete = true
        }
    }

    /// Trades saved before the app kept the funds they name: the older days are read again for them, once per item each
    /// time the app opens. Rows are added and updated, none removed. It's an extra, so when it fails the sync goes on.
    private func readOlderTradesForTheirFunds(itemID: String, token: String, accountIDs: [String], from start: DayKey,
                                              through end: DayKey, deadline: Date?) async {
        guard !askedForSoldFunds.contains(itemID),
              (try? await store.hasTradesWithoutSecurity(accountIDs: accountIDs, since: start)) == true else { return }
        askedForSoldFunds.insert(itemID)
        guard let (txns, securities) = try? await investmentTransactions(token: token, from: start, through: end, deadline: deadline),
              !txns.isEmpty else { return }
        // An empty range to replace: `from` is after `through`.
        try? await store.replaceInvestmentTxns(accountIDs: accountIDs, from: end.adding(days: 1), through: end, txns: txns, securities: securities)
    }

    /// Every page of the trades from `start` through `end`, and the funds they name.
    private func investmentTransactions(token: String, from start: DayKey, through end: DayKey,
                                        deadline: Date?) async throws -> (txns: [InvestmentTxn], securities: [Security]) {
        let api = self.api
        let pageCount = 500
        var collected: [PlaidInvestmentTransaction] = []
        var securities: [String: PlaidSecurity] = [:]
        while true {
            let offset = collected.count
            let page = try await call(deadline) {
                try await api.getInvestmentTransactions(accessToken: token, start: start, end: end, offset: offset, count: pageCount)
            }
            collected += page.investmentTransactions
            for s in page.securities ?? [] { securities[s.securityId] = s }
            if page.investmentTransactions.isEmpty || collected.count >= page.totalInvestmentTransactions { break }
        }
        return (collected.compactMap { $0.toDomain() }, securities.values.map { $0.toDomain() })
    }

    // MARK: Light

    func lightSync(item: inout Item, token: String, deadline: Date?, progress: inout ItemProgress) async throws {
        let api = self.api
        let count = pageSize
        let accounts = try await refreshItemAndAccounts(item: &item, token: token, deadline: deadline, progress: &progress)

        let cursor = item.transactionsCursor
        let page = try await call(deadline) { try await api.syncTransactions(accessToken: token, cursor: cursor, count: count) }
        // A page that isn't the last one is thrown away: the foreground sync catches up from the saved cursor.
        if !page.hasMore {
            var pages = TransactionPages()
            pages.append(page)
            try await applyTransactions(pages, item: &item, progress: &progress)
            progress.historyPending = false
        } else {
            progress.lightPageDiscarded = true
        }

        try await saveSnapshots(accounts)
    }

    // MARK: Snapshots

    /// Today's live balance for every account that has a current balance (investment accounts too).
    func saveSnapshots(_ accounts: [Account]) async throws {
        let today = DayKey.today(now: now(), timeZone: timeZone)
        let snapshots = accounts.compactMap { account in
            account.currentCents.map { BalanceSnapshot(accountID: account.id, day: today, balanceCents: $0, source: .live) }
        }
        if !snapshots.isEmpty { try await store.upsertSnapshots(snapshots) }
    }
}
