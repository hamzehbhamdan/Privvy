import MoneyCore
import SwiftUI

struct AccountDetailView: View {
    @Environment(AppModel.self) private var app
    let accountID: String
    @State private var showCheck = false
    /// Switch positions shown right away; cleared once the saved value has caught up.
    @State private var includeShown: Bool?
    @State private var hiddenShown: Bool?
    /// This account's newest transactions, found once per data version instead of on every render.
    @State private var recent: [Transaction]?

    var body: some View {
        if let account = app.ledger.account(accountID) {
            Page(title: account.name) {
                header(account)
                settingsCard(account)
                historyCard(account)
                transactionsCard(account)
            }
            .inlineTitle()
            .sheet(isPresented: $showCheck) { AccountsStatementSheet(account: account).macSheet(width: 520, height: 600) }
            .task(id: app.insightsVersion) { recent = recentTransactions(account) }
        } else {
            Page(title: "Account") { Callout { Text("This account is no longer available.") } }
        }
    }

    private func header(_ a: Account) -> some View {
        Card(accountsSubtitle(a)) {
            Text(app.ledger.items.first { $0.id == a.itemID }?.institutionName ?? "")
                .font(Typography.sub).foregroundStyle(Theme.muted)
        } content: {
            VStack(alignment: .leading, spacing: 4) {
                Text(a.currentCents == nil ? "–" : Fmt.money(a.currentCents ?? 0))
                    .font(Typography.big)
                    .foregroundStyle(a.kind.isLiability ? Theme.rust : Theme.ink)
                Text(a.kind.isLiability ? "Amount owed" : "Balance")
                    .font(Typography.tiny).foregroundStyle(Theme.muted)
                if let asOf = a.balanceAsOf {
                    Text("As of \(Fmt.ago(asOf))").font(Typography.tiny).foregroundStyle(Theme.muted)
                }
            }
        }
    }

    private func settingsCard(_ a: Account) -> some View {
        Card("Settings") {
            EmptyView()
        } content: {
            VStack(spacing: 4) {
                Toggle("Include in net worth", isOn: Binding(
                    get: { includeShown ?? a.includeInNetWorth },
                    set: { v in
                        includeShown = v
                        Task { await app.setAccount(a.id, includeInNetWorth: v); includeShown = nil }
                    }))
                Toggle("Hide this account", isOn: Binding(
                    get: { hiddenShown ?? a.isHidden },
                    set: { v in
                        hiddenShown = v
                        Task { await app.setAccount(a.id, isHidden: v); hiddenShown = nil }
                    }))
            }
            .font(Typography.body)
            .tint(Theme.accent)
        }
    }

    private func historyCard(_ a: Account) -> some View {
        let checks = app.ledger.historyChecks.filter { $0.accountID == a.id }.sorted { $0.day > $1.day }
        let largest = checks.max { abs($0.diffCents) < abs($1.diffCents) }
        return Card("History check",
                    info: "The app rebuilds past balances by walking back from today through your transactions.\n\nIt then compares the result with balances known independently: ones saved by earlier syncs, card statements, and statement balances you enter.\n\nWithin $1.00 counts as a match. \"Timing\" means the balances around it match, so every transaction is there and one only posted on another day.") {
            statusTag(a)
        } content: {
            VStack(alignment: .leading, spacing: 10) {
                switch a.historyStatus {
                case .verified:
                    Text("The rebuilt history agrees with the balances it was checked against.").font(Typography.sub).foregroundStyle(Theme.muted)
                case .drift:
                    let days = HistoryCheck.stretches(for: a, checks: checks, today: app.insights.today)
                    WarningBox(text: days.last.map { "Rebuilt history may be off \(Fmt.span($0, andEarlier: days.count > 1)). Those days are dashed in net worth." }
                               ?? "Rebuilt history disagrees with a known balance.")
                case .unchecked, .insufficient:
                    Text("Not yet checked. A check needs a known balance at least a week old. Syncs add one over time, or enter a statement balance.")
                        .font(Typography.sub).foregroundStyle(Theme.muted)
                }
                if let largest {
                    row("Largest difference", Fmt.money(abs(largest.diffCents)) + " on " + Fmt.short(largest.day))
                }
                if !checks.isEmpty {
                    Text("Anchors used").font(Typography.tiny).foregroundStyle(Theme.muted).padding(.top, 4)
                    ForEach(Array(checks.prefix(6)), id: \.day) { c in
                        let fit = HistoryCheck.fit(c, among: checks, today: app.insights.today)
                        HStack {
                            Text("\(Fmt.short(c.day)) · \(sourceLabel(c.anchorSource))")
                            Spacer()
                            Text(fitText(fit, c))
                                .foregroundStyle(fit == .match ? Theme.accent : fit == .timing ? Theme.muted : Theme.rust)
                                .monospacedDigit()
                            if c.anchorSource == .statement, app.receivedImportOwner(accountID: c.accountID) == nil {
                                Button {
                                    Task { await app.removeStatementBalance(accountID: c.accountID, day: c.day) }
                                } label: {
                                    Image(systemName: "xmark.circle.fill").foregroundStyle(Theme.faint)
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel("Remove statement balance for \(Fmt.short(c.day))")
                            }
                        }
                        .font(Typography.sub)
                    }
                    if checks.count > 6 {
                        Text("and \(checks.count - 6) older").font(Typography.tiny).foregroundStyle(Theme.muted)
                    }
                }
                if let device = app.receivedImportOwner(accountID: a.id) {
                    // An import from the other device: its statement balances are added there.
                    Text("Added on your \(device). Add statement balances there.")
                        .font(Typography.tiny).foregroundStyle(Theme.muted)
                        .padding(.top, 4)
                } else {
                    Button("Check history") { showCheck = true }
                        .buttonStyle(.pillGhost)
                        .padding(.top, 4)
                }
            }
        }
    }

    @ViewBuilder
    private func statusTag(_ a: Account) -> some View {
        switch a.historyStatus {
        case .verified: StatusTag(text: "Verified", tone: .good)
        case .drift: StatusTag(text: "Drift", tone: .warn)
        case .unchecked, .insufficient: StatusTag(text: "Not yet checked", tone: .neutral)
        }
    }

    private func fitText(_ fit: HistoryFit, _ c: HistoryCheckResult) -> String {
        switch fit {
        case .match: "Match"
        case .timing: "Timing, \(Fmt.money(abs(c.diffCents)))"
        case .off: "Off by \(Fmt.money(abs(c.diffCents)))"
        }
    }

    private func sourceLabel(_ s: SnapshotSource) -> String {
        switch s {
        case .live: "Earlier sync"
        case .assets: "Assets report"
        case .statement: "Statement"
        case .rebuilt: "Rebuilt"
        case .carried: "Carried"
        }
    }

    private func row(_ l: String, _ v: String) -> some View {
        HStack {
            Text(l).foregroundStyle(Theme.muted)
            Spacer()
            Text(v).foregroundStyle(Theme.ink).monospacedDigit()
        }
        .font(Typography.sub)
    }

    private func recentTransactions(_ a: Account) -> [Transaction] {
        Array(app.ledger.transactions.filter { $0.accountID == a.id }.sorted { ($0.day, $0.id) > ($1.day, $1.id) }.prefix(15))
    }

    private func transactionsCard(_ a: Account) -> some View {
        let rows = recent ?? recentTransactions(a)
        return Card("Recent transactions") {
            EmptyView()
        } content: {
            if rows.isEmpty {
                Callout { Text("No transactions for this account.") }
            } else {
                VStack(spacing: 0) {
                    ForEach(rows) { t in
                        let cat = app.insights.category(t.effectiveCategoryID)
                        MoneyRow(title: t.displayMerchant,
                                 subtitle: [Fmt.relative(t.day, today: app.insights.today), cat.name, t.pending ? "Pending" : nil]
                                    .compactMap { $0 }.joined(separator: " · "),
                                 dotColor: cat.color) {
                            Text(Fmt.money(-t.amountCents, signed: t.amountCents < 0))
                                .font(Typography.amount)
                                .foregroundStyle(t.amountCents < 0 ? Theme.accent : Theme.ink)
                        }
                    }
                }
            }
        }
    }
}

// MARK: Check history sheet

private struct AccountsStatementSheet: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    let account: Account
    @State private var date = Calendar.current.date(byAdding: .day, value: -30, to: Date()) ?? Date()
    @State private var amount = ""

    private var parsed: Cents? { Cents(dollars: amount) }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    DatePicker("Statement date", selection: $date, in: ...Date(), displayedComponents: .date)
                    TextField(account.kind.isLiability ? "Amount owed" : "Ending balance", text: $amount)
                        .keypad(.decimal)
                } footer: {
                    Text(account.kind.isLiability
                         ? "Enter the balance owed at the end of that day, as a positive number."
                         : "Enter the ending balance from a bank statement. The app compares it with the rebuilt balance for that day.")
                }
            }
            .navigationTitle("Check history")
            .inlineTitle()
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Check") {
                        guard let cents = parsed else { return }
                        let day = DayKey.today(now: date)
                        Task { await app.addStatementBalance(accountID: account.id, day: day, cents: cents) }
                        dismiss()
                    }
                    .disabled(parsed == nil)
                }
            }
        }
        .presentationDetents([.medium])
    }
}
