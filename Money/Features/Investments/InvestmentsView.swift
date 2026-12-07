import Charts
import MoneyCore
import SwiftUI

struct InvestmentsView: View {
    @Environment(AppModel.self) private var app

    private var ledger: Ledger { app.ledger }
    private var accounts: [Account] {
        ledger.accounts.filter { $0.kind == .investment && !$0.isHidden }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }
    private var securities: [String: Security] { Dictionary(ledger.securities.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a }) }

    private func holdings(_ a: Account) -> [Holding] {
        ledger.holdings.filter { $0.accountID == a.id }.sorted { $0.valueCents > $1.valueCents }
    }
    /// Reported balance, falling back to the sum of holdings.
    private func total(_ a: Account) -> Cents {
        a.currentCents ?? holdings(a).reduce(0) { $0 + $1.valueCents }
    }

    var body: some View {
        Page(title: "Investments") {
            if accounts.isEmpty {
                emptyState
            } else {
                totalCard
                allocationCard
                ForEach(accounts) { holdingsCard($0) }
                transactionsCard
            }
        }
    }

    private var emptyState: some View {
        Card("Investments") {
            VStack(spacing: 8) {
                Image(systemName: "chart.pie").font(.system(size: 28)).foregroundStyle(Theme.faint)
                Text("No investment accounts yet").font(.system(size: 15, weight: .medium)).foregroundStyle(Theme.ink)
                Text("Link a brokerage or retirement account from Accounts and your holdings will show up here.")
                    .font(Typography.sub).foregroundStyle(Theme.muted).multilineTextAlignment(.center)
            }
            .frame(maxWidth: .infinity).padding(.vertical, 16)
        }
    }

    // MARK: Total

    private var totalCard: some View {
        let sum = accounts.reduce(Cents(0)) { $0 + total($1) }
        let change = changeSince()
        return Card("Total invested",
                    info: "Reported balances across your investment accounts. The change compares with the earliest reading in the last 30 days and includes any money you added or withdrew, not only market moves.") {
            Text(Fmt.money(sum, cents: false)).font(Typography.big).foregroundStyle(Theme.ink)
            if let change {
                let up = change.delta >= 0
                Text("\(Fmt.money(change.delta, cents: false, signed: true)) since \(Fmt.short(change.since))")
                    .font(Typography.sub.monospacedDigit())
                    .foregroundStyle(up ? Theme.accent : Theme.rust)
            } else {
                Text("Change appears after a few days of readings.").font(Typography.sub).foregroundStyle(Theme.muted)
            }
            HStack {
                Text("\(accounts.count) account\(accounts.count == 1 ? "" : "s")")
                Text("·")
                Text("\(ledger.holdings.count) holding\(ledger.holdings.count == 1 ? "" : "s")")
            }
            .font(Typography.tiny).foregroundStyle(Theme.muted)
        }
    }

    private func changeSince() -> (delta: Cents, since: DayKey)? {
        let days = app.insights.netWorthDays
        guard let latest = days.last(where: { $0.investmentsCents != nil }), let now = latest.investmentsCents else { return nil }
        let cutoff = latest.day.adding(days: -30)
        guard let base = days.first(where: { $0.day >= cutoff && $0.day < latest.day && $0.investmentsCents != nil }),
              let was = base.investmentsCents else { return nil }
        return (now - was, base.day)
    }

    // MARK: Allocation

    private struct Slice: Identifiable {
        let id: String
        let value: Cents
        let color: Color
    }

    static func assetClass(_ type: String?) -> String {
        switch type?.lowercased() {
        case "etf": "ETFs"
        case "equity": "Stocks"
        case "mutual fund": "Mutual funds"
        case "fixed income": "Bonds"
        case "cash": "Cash"
        case "cryptocurrency": "Crypto"
        case "derivative": "Options"
        case .some(let t) where !t.isEmpty && t != "other": t.capitalized
        default: "Other"
        }
    }

    private var slices: [Slice] {
        var byClass: [String: Cents] = [:]
        for h in ledger.holdings where accounts.contains(where: { $0.id == h.accountID }) {
            byClass[Self.assetClass(securities[h.securityID]?.type), default: 0] += h.valueCents
        }
        return byClass.filter { $0.value > 0 }.sorted { $0.value > $1.value }.enumerated().map {
            Slice(id: $1.key, value: $1.value, color: Theme.palette[$0 % Theme.palette.count])
        }
    }

    @ViewBuilder private var allocationCard: some View {
        let s = slices
        let sum = max(s.reduce(Cents(0)) { $0 + $1.value }, 1)
        if !s.isEmpty {
            Card("Allocation", info: "Holdings grouped by the security type your broker reports.") {
                HStack(spacing: 18) {
                    Chart(s) { x in
                        SectorMark(angle: .value("Value", Fmt.dollars(x.value)), innerRadius: .ratio(0.62), angularInset: 1.5)
                            .foregroundStyle(x.color)
                            .cornerRadius(3)
                    }
                    .chartLegend(.hidden)
                    .frame(width: 130, height: 130)
                    VStack(spacing: 8) {
                        ForEach(s) { x in
                            HStack(spacing: 8) {
                                Circle().fill(x.color).frame(width: 9, height: 9)
                                Text(x.id).font(Typography.sub).foregroundStyle(Theme.ink)
                                Spacer(minLength: 4)
                                Text(Fmt.percent(Double(x.value) / Double(sum))).font(Typography.sub.monospacedDigit())
                                    .foregroundStyle(Theme.muted)
                            }
                        }
                    }
                }
            }
        }
    }

    // MARK: Holdings

    private func holdingsCard(_ a: Account) -> some View {
        let hs = holdings(a)
        let sum = hs.reduce(Cents(0)) { $0 + $1.valueCents }
        let reported = total(a)
        let differs = !hs.isEmpty && abs(reported - sum) > 100
        return Card(a.name, info: nil, trailing: {
            Text(Fmt.money(reported, cents: false)).font(Typography.amount).foregroundStyle(Theme.ink)
        }) {
            if let mask = a.mask {
                Text("\(a.subtype?.uppercased() ?? "Investment") ····\(mask)").font(Typography.tiny).foregroundStyle(Theme.muted)
            }
            if differs {
                WarningBox(text: "\(a.name) reports \(Fmt.money(reported)), but its holdings add up to \(Fmt.money(sum)). The difference is usually cash or a position the broker does not list.")
            }
            if hs.isEmpty {
                Text("No holdings reported for this account.").font(Typography.sub).foregroundStyle(Theme.muted)
            } else {
                VStack(spacing: 0) {
                    ForEach(Array(hs.enumerated()), id: \.element.securityID) { i, h in
                        if i > 0 { Divider().overlay(Theme.line) }
                        holdingRow(h)
                    }
                }
            }
        }
    }

    private func holdingRow(_ h: Holding) -> some View {
        let sec = securities[h.securityID]
        let gain = h.costBasisCents.map { h.valueCents - $0 }
        return VStack(alignment: .leading, spacing: 3) {
            HStack(alignment: .firstTextBaseline) {
                Text(sec?.ticker ?? sec?.name ?? "Unknown").font(.system(size: 15, weight: .semibold)).foregroundStyle(Theme.ink)
                Text(Self.assetClass(sec?.type)).font(Typography.tiny).foregroundStyle(Theme.muted)
                Spacer()
                Text(Fmt.money(h.valueCents)).font(Typography.amount).foregroundStyle(Theme.ink)
            }
            if let name = sec?.name, sec?.ticker != nil {
                Text(name).font(Typography.tiny).foregroundStyle(Theme.muted).lineLimit(1)
            }
            HStack {
                Text("\(Self.qty(h.quantity)) × \(Self.price(h.price))")
                if let d = h.priceAsOf { Text("as of \(Fmt.short(d))") }
                Spacer()
                if let gain, let basis = h.costBasisCents {
                    Text("\(Fmt.money(gain, cents: false, signed: true)) vs \(Fmt.money(basis, cents: false)) cost")
                        .foregroundStyle(gain >= 0 ? Theme.accent : Theme.rust)
                }
            }
            .font(Typography.tiny.monospacedDigit()).foregroundStyle(Theme.muted)
        }
        .padding(.vertical, 10)
    }

    private static func qty(_ q: Decimal) -> String {
        let f = NumberFormatter()
        f.numberStyle = .decimal
        f.maximumFractionDigits = 4
        return f.string(from: q as NSDecimalNumber) ?? "\(q)"
    }

    private static func price(_ p: Decimal) -> String {
        let f = NumberFormatter()
        f.numberStyle = .currency
        f.currencyCode = "USD"
        return f.string(from: p as NSDecimalNumber) ?? "\(p)"
    }

    // MARK: Transactions

    @ViewBuilder private var transactionsCard: some View {
        let ids = Set(accounts.map(\.id))
        let rows = ledger.investmentTxns.filter { ids.contains($0.accountID) }
            .sorted { ($0.day, $1.id) > ($1.day, $0.id) }.prefix(12)
        if !rows.isEmpty {
            Card("Recent activity") {
                VStack(spacing: 0) {
                    ForEach(Array(rows.enumerated()), id: \.element.id) { i, t in
                        if i > 0 { Divider().overlay(Theme.line) }
                        txnRow(t)
                    }
                }
            }
        }
    }

    private func txnRow(_ t: InvestmentTxn) -> some View {
        let sec = t.securityID.flatMap { securities[$0] }
        let kind = Self.kindLabel(t)
        // Plaid sign: positive amount = money out of the account into a purchase.
        let inflow = t.amountCents < 0
        let account = ledger.accounts.first { $0.id == t.accountID }?.name ?? ""
        return MoneyRow(title: sec?.ticker ?? sec?.name ?? kind,
                        subtitle: "\(kind) · \(Fmt.short(t.day)) · \(account)") {
            Text(Fmt.money(abs(t.amountCents)))
                .font(Typography.amount)
                .foregroundStyle(kind == "Dividend" || (inflow && kind != "Buy") ? Theme.accent : Theme.ink)
        }
    }

    private static func kindLabel(_ t: InvestmentTxn) -> String {
        let sub = (t.subtype ?? "").lowercased()
        if sub.contains("dividend") { return "Dividend" }
        switch t.type.lowercased() {
        case "buy": return "Buy"
        case "sell": return "Sell"
        case "cash": return sub.isEmpty ? "Cash" : sub.capitalized
        case "fee": return "Fee"
        case "transfer": return "Transfer"
        default: return t.type.capitalized
        }
    }
}
