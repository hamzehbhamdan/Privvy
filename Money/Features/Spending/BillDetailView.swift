import MoneyCore
import SwiftUI

/// One recurring bill or deposit: when it's due, where it's paid from, and every charge behind it.
struct BillDetailView: View {
    @Environment(AppModel.self) private var app
    let id: String
    @State private var editing: Transaction?
    @State private var limit = 24
    @State private var memo = Memo<InsightsStamp, Detail>()

    /// A bill's charges and how each one is classified. Found once per change in the data, not on every redraw.
    private struct Detail {
        var charges: [Transaction]
        var flows: [String: FlowClass]
    }

    private func detail(_ s: RecurringStream, _ ins: Insights) -> Detail {
        memo.get(app.stamp) {
            // Charges from hidden or uncounted accounts stay out, like everywhere else.
            let skip = ins.uncountedAccountIDs
            let charges = ins.charges(of: s).filter { !skip.contains($0.accountID) }
            let ids = Set(charges.map(\.id))
            let flows = Dictionary(ins.summary.rows.filter { ids.contains($0.txn.id) }.map { ($0.txn.id, $0.flow) },
                                   uniquingKeysWith: { a, _ in a })
            return Detail(charges: charges, flows: flows)
        }
    }

    var body: some View {
        let ins = app.insights
        let stream = (ins.bills + ins.incomeStreams).first { $0.id == id }
        Page(title: stream?.merchant ?? "Recurring") {
            if let s = stream {
                let found = detail(s, ins)
                let charges = found.charges
                scheduleCard(s, ins, latest: charges.first)
                Card("Charges", warning: charges.isEmpty ? nil : "\(charges.count)",
                     info: "The payments this bill is matched to. A bill counts as paid when one of these lands within half a period of its due day.") {
                    if charges.isEmpty {
                        Text("No charges found yet.").font(Typography.sub).foregroundStyle(Theme.muted)
                    } else {
                        SpendingGroupedRows(rows: charges.prefix(limit).map { ($0, found.flows[$0.id]) }, today: ins.today, showCategory: false) {
                            editing = $0
                        }
                        if charges.count > limit {
                            Button("Show more") { limit += 24 }.buttonStyle(.pillGhost).frame(maxWidth: .infinity)
                        }
                    }
                }
            } else {
                Card("Not active") {
                    Text("This no longer looks recurring: it missed two due days in a row.")
                        .font(Typography.sub).foregroundStyle(Theme.muted)
                }
            }
        }
        .sheet(item: $editing) { SpendingEditSheet(txn: $0).macSheet(width: 460, height: 620) }
    }

    private func scheduleCard(_ s: RecurringStream, _ ins: Insights, latest: Transaction?) -> some View {
        let account = s.accountID.flatMap { ins.ledger.account($0) }
        return Card(s.direction == .outflow ? "Usually" : "Usually receive") {
            HStack(alignment: .firstTextBaseline) {
                Text(Fmt.money(s.typicalCents)).font(Typography.big).foregroundStyle(Theme.ink)
                if s.amountVaries { Text("varies").font(Typography.sub).foregroundStyle(Theme.muted) }
            }
            HStack(spacing: 18) {
                stat("How often", spendingCadenceLabel(s.cadence))
                stat("Due", billDueText(s))
                if let n = s.nextDay { stat("Next", Fmt.dated(n, today: ins.today)) }
            }
            if let account {
                let mask = account.mask.map { " ••\($0)" } ?? ""
                Text("\(s.direction == .outflow ? "Paid from" : "Paid into") \(account.name)\(mask)")
                    .font(Typography.sub).foregroundStyle(Theme.muted)
            }
            if let wording = latest?.name, wording.localizedCaseInsensitiveCompare(s.merchant) != .orderedSame {
                Text("Shows at your bank as “\(wording)”").font(Typography.tiny).foregroundStyle(Theme.muted)
            }
        }
    }

    private func stat(_ label: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label).font(Typography.tiny).foregroundStyle(Theme.muted)
            Text(value).font(.system(size: 15, weight: .medium)).monospacedDigit().foregroundStyle(Theme.ink)
        }
    }
}

/// "the 1st and 15th", "the 28th", "Fridays".
func billDueText(_ s: RecurringStream) -> String {
    func ordinal(_ n: Int) -> String {
        let suffix = (11...13).contains(n % 100) ? "th" : (n % 10 == 1 ? "st" : n % 10 == 2 ? "nd" : n % 10 == 3 ? "rd" : "th")
        return "\(n)\(suffix)"
    }
    let ref = s.nextDay ?? s.lastDay
    switch s.cadence {
    case .weekly: return "\(DayKey.weekdayNames[ref.weekday])s"
    case .biweekly: return "Every other \(DayKey.weekdayNames[ref.weekday])"
    case .semimonthly:
        let d = s.daysOfMonth.count == 2 ? s.daysOfMonth : [ref.day]
        return "The " + d.map(ordinal).joined(separator: " and ")
    case .monthly, .quarterly: return "The " + ordinal(s.daysOfMonth.first ?? ref.day)
    case .yearly: return Fmt.short(ref)
    case .unknown: return "Varies"
    }
}
