import Foundation
@testable import MoneyCore

/// `ask-eval facts`: what the synthetic world holds on the fixed day, for writing questions. Synthetic data only.
enum Facts {
    static func print(_ ins: Insights) async {
        let data = AskData(insights: ins)
        let m = ins.today.monthKey
        func money(_ c: Cents) -> String { MoneyFormat.string(c) }
        Swift.print("Today \(ins.today.iso)")
        Swift.print("\nAccounts:")
        for a in ins.ledger.accounts {
            Swift.print("  \(a.name) kind=\(a.kind.rawValue) subtype=\(a.subtype ?? "-") current=\(money(a.currentCents ?? 0)) nw=\(a.includeInNetWorth)")
        }
        Swift.print("  " + data.accounts().sentence)
        Swift.print("\nLiabilities:")
        for l in ins.ledger.liabilities { Swift.print("  \(l)") }
        Swift.print("\nCategories (spending kind) by month, last 13 months:")
        let months = (0..<13).reversed().map { m.adding(months: -$0) }
        let cats = ins.ledger.categories.filter { $0.kind == .spending }
        for c in cats {
            let values = months.map { k -> Cents in
                let r = DayRange(k.firstDay, min(k.lastDay, ins.today))
                return ins.summary.spendingByCategory(range: r)[c.id] ?? 0
            }
            guard values.contains(where: { $0 != 0 }) else { continue }
            Swift.print("  \(c.id.rawValue) (\(c.name)): " + values.map { money($0) }.joined(separator: " "))
        }
        Swift.print("  TOTAL: " + months.map { k in money(ins.summary.totalSpending(range: DayRange(k.firstDay, min(k.lastDay, ins.today)))) }.joined(separator: " "))
        Swift.print("  INCOME: " + months.map { k in money(ins.summary.cashFlow(range: DayRange(k.firstDay, min(k.lastDay, ins.today))).income) }.joined(separator: " "))
        Swift.print("\nIncome lines last 12 months:")
        let year = DayRange(m.adding(months: -12).firstDay, ins.today)
        for l in ins.summary.income(range: year) { Swift.print("  \(ins.category(l.categoryID).name) \(money(l.cents)) x\(l.count)") }
        Swift.print("\nMerchants (last 12 months, biggest first):")
        for c in ins.summary.merchantCandidates(in: year).prefix(80) {
            Swift.print("  \(c.name) [\(c.key)] \(money(c.cents))")
        }
        Swift.print("\nBills / recurring:")
        for b in ins.bills { Swift.print("  \(b.merchant) \(money(b.typicalCents)) \(b.cadence) sub=\(b.isSubscription) active=\(b.isActive) dir=\(b.direction) next=\(b.nextDay?.iso ?? "-")") }
        for b in ins.incomeStreams { Swift.print("  income: \(b.merchant) \(money(b.typicalCents)) \(b.cadence) next=\(b.nextDay?.iso ?? "-")") }
        Swift.print("\nSentences:")
        for r in [data.subscriptions(), data.recurring(upcomingDays: 7), data.recurring(upcomingDays: 30),
                  data.budgetStatus(month: m.string), data.budgetStatus(month: m.adding(months: -1).string),
                  data.netWorth(range: "1Y"), data.netWorth(range: "1M"), data.investments(),
                  data.cashFlow(months: 6), data.income(from: "", to: ""),
                  data.categoryBreakdown(from: m.adding(months: -1).firstDay.iso, to: m.adding(months: -1).lastDay.iso),
                  data.topMerchants(from: m.adding(months: -1).firstDay.iso, to: m.adding(months: -1).lastDay.iso, limit: 5)] {
            Swift.print("  [\(r.tool)] \(r.detail)\n")
        }
    }
}
