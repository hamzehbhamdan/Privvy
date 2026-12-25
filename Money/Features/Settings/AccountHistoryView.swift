import MoneyCore
import SwiftUI

/// Settings → Account history: every account, how much the app holds for it and how far back it goes.
struct AccountHistoryView: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        let ledger = app.ledger
        let coverage = app.accountCoverage()
        Page(title: "Account history") {
            Callout {
                Text("Banks send up to two years of transactions the first time an account is connected, then only what changed. \(Device.Tap) an account to see what it holds or download it again.")
            }
            ForEach(ledger.items.filter { !$0.isImported }) { item in
                let accounts = ledger.accounts.filter { $0.itemID == item.id }
                if !accounts.isEmpty {
                    Card(item.institutionName, warning: itemStatus(item)) {
                        VStack(spacing: 0) {
                            ForEach(accounts) { a in row(a, coverage[a.id]) }
                        }
                    }
                }
            }
            let imported = ledger.accounts.filter { a in ledger.items.first { $0.id == a.itemID }?.isImported ?? false }
            if !imported.isEmpty {
                Card("Imported from statements") {
                    VStack(spacing: 0) {
                        ForEach(imported) { a in row(a, coverage[a.id]) }
                    }
                }
            }
            if !ledger.manualAssets.isEmpty {
                Card("Manual assets") {
                    VStack(spacing: 0) {
                        ForEach(ledger.manualAssets) { m in
                            let values = ledger.manualValues(m)
                            NavigationLink { ManualAssetDetailView(assetID: m.id) } label: {
                                MoneyRow(title: m.name, subtitle: manualSubtitle(values)) {
                                    Image(systemName: "chevron.right").font(.system(size: 13, weight: .semibold))
                                        .foregroundStyle(Theme.faint)
                                }
                                .contentShape(.rect)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
        }
    }

    private func row(_ a: Account, _ c: AccountCoverage?) -> some View {
        NavigationLink { AccountHistoryDetailView(accountID: a.id) } label: {
            MoneyRow(title: a.name + (a.mask.map { " ••\($0)" } ?? ""), subtitle: c.map(accountHistorySummary) ?? "Nothing yet") {
                Image(systemName: "chevron.right").font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.faint)
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
    }

    private func itemStatus(_ item: Item) -> String {
        var parts: [String] = []
        if item.lastSyncAt != nil { parts.append("synced \(Fmt.ago(item.lastSyncAt))") }
        if !item.historyComplete { parts.append("still sending history") }
        return parts.joined(separator: ", ")
    }

    private func manualSubtitle(_ values: [BalanceSnapshot]) -> String {
        guard let first = values.first else { return "No values" }
        return "\(values.count) \(values.count == 1 ? "value" : "values") · since \(Fmt.dated(first.day))"
    }
}

/// "1,204 transactions · back to Dec 9, 2024".
func accountHistorySummary(_ c: AccountCoverage) -> String {
    var parts: [String] = []
    if c.transactions > 0 { parts.append(countText(c.transactions, "transaction")) }
    if c.investmentTxns > 0 { parts.append(countText(c.investmentTxns, "transaction")) }
    if parts.isEmpty, c.readings > 0 { parts.append(countText(c.readings, "balance")) }
    if let from = c.historyFrom { parts.append("back to \(Fmt.dated(from))") }
    return parts.isEmpty ? "Nothing yet" : parts.joined(separator: " · ")
}

func countText(_ n: Int, _ one: String) -> String {
    "\(n.formatted()) \(n == 1 ? one : one + "s")"
}

/// One account: what the app holds for it, how far back its balance goes, and a reset.
struct AccountHistoryDetailView: View {
    @Environment(AppModel.self) private var app
    let accountID: String
    @State private var confirmReset = false

    var body: some View {
        let ledger = app.ledger
        if let a = ledger.account(accountID) {
            let c = app.accountCoverage()[a.id] ?? AccountCoverage(accountID: a.id)
            let item = ledger.items.first { $0.id == a.itemID }
            Page(title: a.name) {
                backCard(a, c)
                dataCard(a, c)
                if let item {
                    if item.isImported {
                        Card("Statements") {
                            Text("This account comes from imported statements. Import another statement from Accounts to add more.")
                                .font(Typography.sub).foregroundStyle(Theme.muted)
                        }
                    } else {
                        resetCard(a, item)
                    }
                }
            }
        } else {
            Page(title: "Account") {
                Callout { Text("This account isn't connected any more.") }
            }
        }
    }

    // MARK: How far back

    private func backCard(_ a: Account, _ c: AccountCoverage) -> some View {
        let bankLike = a.kind == .depository || a.kind.isLiability
        return Card("How far back", info: bankLike
                    ? "Past balances are worked out by walking back from today's balance through every transaction, so the history starts at the first one the bank sent. A quiet checking, savings or card account goes back at least 90 days before its first sync, since its bank shares that much and the balance didn't move. They're checked against balances saved by syncs and statements."
                    : "Past values come from balances saved by syncs, statements and the account's trades and transfers.") {
            VStack(alignment: .leading, spacing: 8) {
                if let from = c.historyFrom {
                    Text(Fmt.dated(from)).font(Typography.big).foregroundStyle(Theme.ink)
                    let days = app.insights.today.days(since: from)
                    Text("\(days.formatted()) days of history").font(Typography.sub).foregroundStyle(Theme.muted)
                } else {
                    Text("No history yet").font(Typography.body).foregroundStyle(Theme.muted)
                }
                if bankLike {
                    switch a.historyStatus {
                    case .verified:
                        Text("Agrees with the balances it's been checked against.").font(Typography.sub).foregroundStyle(Theme.muted)
                    case .drift:
                        let days = HistoryCheck.stretches(for: a, checks: app.ledger.historyChecks, today: app.insights.today)
                        WarningBox(text: days.last.map { "May be off \(Fmt.span($0, andEarlier: days.count > 1)). Those days are dashed in net worth." }
                                   ?? "Disagrees with a balance it reported.")
                    case .unchecked, .insufficient:
                        Text("Not checked yet: that needs a saved balance at least a week old.")
                            .font(Typography.sub).foregroundStyle(Theme.muted)
                    }
                }
            }
        }
    }

    // MARK: What's here

    private func dataCard(_ a: Account, _ c: AccountCoverage) -> some View {
        Card("What's here") {
            VStack(alignment: .leading, spacing: 8) {
                if c.transactions > 0 || a.kind != .investment {
                    stat("Transactions", c.transactions.formatted())
                    if let first = c.firstDay, let last = c.lastDay {
                        stat("Dates", "\(Fmt.dated(first)) to \(Fmt.dated(last))")
                    }
                    if c.pending > 0 { stat("Pending", c.pending.formatted()) }
                }
                if a.kind == .investment {
                    stat("Investment transactions", c.investmentTxns.formatted())
                    if let first = c.firstInvestmentDay { stat("Since", Fmt.dated(first)) }
                    stat("Holdings", c.holdings.formatted())
                }
                stat("Balances saved by syncs", c.readings.formatted())
                if let first = c.firstReading { stat("First saved", Fmt.dated(first)) }
                if c.statements > 0 || a.kind.isLiability { stat("Statement balances", c.statements.formatted()) }
            }
        }
    }

    // MARK: Reset

    private func resetCard(_ a: Account, _ item: Item) -> some View {
        Card("Download again", info: "Plaid sends a bank's history for all its accounts together, so the whole download runs again. Only this account's transactions are replaced; the bank's other accounts just get anything new.") {
            VStack(alignment: .leading, spacing: 12) {
                Text("Replaces this account's transactions with everything \(item.institutionName) sends now, up to two years. Your categories, notes and rules are kept.")
                    .font(Typography.sub).foregroundStyle(Theme.muted)
                if let reset = app.accountResets[a.id] { resetResult(reset) }
                if app.isSyncing {
                    HStack(spacing: 8) {
                        ProgressView()
                        Text("Downloading\u{2026}").font(Typography.sub).foregroundStyle(Theme.muted)
                    }
                } else {
                    Button("Reset this account") { confirmReset = true }
                        .buttonStyle(.pillGhost)
                        .disabled(app.isDemo)
                }
                if app.isDemo {
                    Text("Demo data doesn't sync.").font(Typography.tiny).foregroundStyle(Theme.muted)
                }
            }
        }
        .confirmationDialog("Download \(a.name) again?", isPresented: $confirmReset, titleVisibility: .visible) {
            Button("Reset this account") { Task { await app.resetAccount(a) } }
        } message: {
            Text("Its transactions are replaced with what \(item.institutionName) sends now. Categories, notes and rules are kept.")
        }
    }

    private func resetResult(_ r: AppModel.AccountReset) -> some View {
        Callout {
            VStack(alignment: .leading, spacing: 4) {
                if let problem = r.problem {
                    Text("Didn't finish \(Fmt.ago(r.at)): \(problem)")
                } else {
                    Text("Downloaded again \(Fmt.ago(r.at)).")
                    Text(change("transaction", r.before.transactions, r.after.transactions))
                    if r.before.investmentTxns + r.after.investmentTxns > 0 {
                        Text(change("investment transaction", r.before.investmentTxns, r.after.investmentTxns))
                    }
                    if let from = r.after.historyFrom { Text("Now back to \(Fmt.dated(from)).") }
                }
            }
        }
    }

    /// "1,204 transactions, 12 more than before."
    private func change(_ one: String, _ before: Int, _ after: Int) -> String {
        let delta = after - before
        let tail = delta == 0 ? "same as before" : "\(abs(delta).formatted()) \(delta > 0 ? "more" : "fewer") than before"
        return "\(countText(after, one)), \(tail)."
    }

    private func stat(_ label: String, _ value: String) -> some View {
        HStack {
            Text(label).foregroundStyle(Theme.muted)
            Spacer()
            Text(value).foregroundStyle(Theme.ink).monospacedDigit()
        }
        .font(Typography.sub)
    }
}
