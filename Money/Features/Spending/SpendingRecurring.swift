import MoneyCore
import SwiftUI

struct SpendingRecurringSection: View {
    @Environment(AppModel.self) private var app
    @State private var month: MonthKey?
    @State private var selectedDay: DayKey?

    var body: some View {
        let ins = app.insights
        let m = month ?? ins.currentMonth
        let status = ins.billStatus(month: m)
        let income = ins.payroll.expected(month: m, today: ins.today)
        calendarCard(ins, month: m, status: status, income: income)
        listCards(ins, month: m, status: status)
        subscriptionsCard(ins)
    }

    // MARK: Calendar

    private func dotColor(_ s: ChargeState) -> Color {
        switch s {
        case .paid: Theme.accent
        case .upcoming: Theme.muted
        case .overdue: Theme.rust
        }
    }

    private func calendarCard(_ ins: Insights, month m: MonthKey, status: [StreamMonthStatus], income: [ExpectedDeposit]) -> some View {
        let byDay = Dictionary(grouping: status, by: \.expectedDay)
        let incomeDays = Set(income.map(\.day))
        let lead = m.firstDay.weekday
        let cells: [Int?] = Array(repeating: nil, count: lead) + (1...m.daysInMonth).map { Optional($0) }
        let columns = Array(repeating: GridItem(.flexible(), spacing: 0), count: 7)
        return Card("Calendar", info: "Dots mark days a recurring charge is expected: green is paid, gray is coming up, red is late. A ring marks an expected paycheck. Tap a day to see its charges.") {
            HStack {
                Button { shift(-1, from: m) } label: { Image(systemName: "chevron.left").frame(width: 32, height: 32) }
                Spacer()
                Text(Fmt.month(m)).font(.system(size: 15, weight: .semibold)).foregroundStyle(Theme.ink)
                Spacer()
                Button { shift(1, from: m) } label: { Image(systemName: "chevron.right").frame(width: 32, height: 32) }
            }
            .foregroundStyle(Theme.ink)
            LazyVGrid(columns: columns, spacing: 6) {
                ForEach(Array(["S", "M", "T", "W", "T", "F", "S"].enumerated()), id: \.offset) { _, d in
                    Text(d).font(Typography.tiny).foregroundStyle(Theme.muted)
                }
                ForEach(Array(cells.enumerated()), id: \.offset) { _, c in
                    if let day = c {
                        let key = DayKey(m.year, m.month, day)
                        dayCell(ins, key: key, items: byDay[key] ?? [], hasIncome: incomeDays.contains(key))
                    } else {
                        Color.clear.frame(height: 40)
                    }
                }
            }
            HStack(spacing: 14) {
                legend(Theme.accent, "Paid")
                legend(Theme.muted, "Upcoming")
                legend(Theme.rust, "Late")
                HStack(spacing: 5) {
                    Circle().stroke(Theme.accent, lineWidth: 1.5).frame(width: 8, height: 8)
                    Text("Paycheck").font(Typography.tiny).foregroundStyle(Theme.muted)
                }
            }
            if let d = selectedDay, d.monthKey == m {
                let items = byDay[d] ?? []
                let pay = income.filter { $0.day == d }
                if items.isEmpty && pay.isEmpty {
                    Callout { Text("Nothing expected on \(Fmt.long(d)).") }
                } else {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(Fmt.long(d)).font(.system(size: 12, weight: .medium)).foregroundStyle(Theme.muted)
                        ForEach(items, id: \.stream.id) { s in
                            NavigationLink(value: SpendingRoute.bill(s.stream.id)) {
                                HStack {
                                    Circle().fill(dotColor(s.state)).frame(width: 8, height: 8)
                                    Text(s.stream.merchant).font(Typography.body).foregroundStyle(Theme.ink).lineLimit(1)
                                    Spacer()
                                    Text(Fmt.money(s.paid?.amountCents ?? s.stream.typicalCents)).font(Typography.amount).foregroundStyle(Theme.ink)
                                }
                            }
                            .buttonStyle(.plain)
                        }
                        ForEach(pay, id: \.day) { p in
                            HStack {
                                Circle().stroke(Theme.accent, lineWidth: 1.5).frame(width: 8, height: 8)
                                Text("Paycheck").font(Typography.body).foregroundStyle(Theme.ink)
                                Spacer()
                                Text(Fmt.money(p.cents)).font(Typography.amount).foregroundStyle(Theme.accent)
                            }
                        }
                    }
                    .padding(12).frame(maxWidth: .infinity, alignment: .leading)
                    .background(Theme.fill, in: .rect(cornerRadius: 14))
                }
            }
        }
    }

    private func dayCell(_ ins: Insights, key: DayKey, items: [StreamMonthStatus], hasIncome: Bool) -> some View {
        let isToday = key == ins.today
        let selected = selectedDay == key
        return Button { selectedDay = selected ? nil : key } label: {
            VStack(spacing: 4) {
                Text("\(key.day)").font(.system(size: 14, weight: isToday ? .semibold : .regular).monospacedDigit())
                    .foregroundStyle(isToday ? Theme.accent : Theme.ink)
                HStack(spacing: 3) {
                    ForEach(Array(items.prefix(3).enumerated()), id: \.offset) { _, s in
                        Circle().fill(dotColor(s.state)).frame(width: 6, height: 6)
                    }
                    if hasIncome { Circle().stroke(Theme.accent, lineWidth: 1.5).frame(width: 6, height: 6) }
                }
                .frame(height: 6)
            }
            .frame(maxWidth: .infinity).frame(height: 40)
            .background(selected ? Theme.accentSoft : .clear, in: .rect(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).stroke(isToday ? Theme.accent.opacity(0.5) : .clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func legend(_ color: Color, _ text: String) -> some View {
        HStack(spacing: 5) {
            Circle().fill(color).frame(width: 8, height: 8)
            Text(text).font(Typography.tiny).foregroundStyle(Theme.muted)
        }
    }

    private func shift(_ n: Int, from m: MonthKey) {
        selectedDay = nil
        month = m.adding(months: n)
    }

    // MARK: Lists

    private func stateTag(_ s: StreamMonthStatus?) -> some View {
        Group {
            switch s?.state {
            case .paid: StatusTag(text: "Paid", tone: .good)
            case .overdue: StatusTag(text: "Late", tone: .bad)
            case .upcoming: StatusTag(text: "Upcoming")
            case nil: EmptyView()
            }
        }
    }

    @ViewBuilder
    private func streamRows(_ streams: [RecurringStream], status: [StreamMonthStatus], ins: Insights) -> some View {
        ForEach(streams) { s in
            // The latest due day this month that's late, else the next one coming up, else the last one paid.
            let mine = status.filter { $0.stream.id == s.id }
            let st = mine.last { $0.state == .overdue } ?? mine.first { $0.state == .upcoming } ?? mine.last
            NavigationLink(value: SpendingRoute.bill(s.id)) {
                MoneyRow(title: s.merchant, subtitle: subtitle(s, status: st), dotColor: ins.category(s.categoryID).color) {
                    VStack(alignment: .trailing, spacing: 4) {
                        Text(Fmt.money(s.typicalCents)).font(Typography.amount).foregroundStyle(Theme.ink)
                        stateTag(st)
                    }
                }
            }
            .buttonStyle(.plain)
        }
    }

    private func subtitle(_ s: RecurringStream, status: StreamMonthStatus? = nil) -> String {
        var parts = [spendingCadenceLabel(s.cadence)]
        if let st = status, st.state == .overdue {
            parts.append("was due \(Fmt.short(st.expectedDay))")
        } else if let n = s.nextDay {
            parts.append("next \(Fmt.short(n))")
        }
        if s.amountVaries { parts.append("amount varies") }
        return parts.joined(separator: " · ")
    }

    @ViewBuilder
    private func listCards(_ ins: Insights, month m: MonthKey, status: [StreamMonthStatus]) -> some View {
        let bills = ins.bills.filter { !$0.isSubscription }
            .sorted { ($0.nextDay ?? $0.lastDay) < ($1.nextDay ?? $1.lastDay) }
        let subs = ins.bills.filter(\.isSubscription)
            .sorted { spendingMonthlyCents($0) > spendingMonthlyCents($1) }
        let inflows = ins.incomeStreams
        Card("Bills", warning: Fmt.month(m)) {
            if bills.isEmpty { Text("No recurring bills found.").font(Typography.sub).foregroundStyle(Theme.muted) }
            streamRows(bills, status: status, ins: ins)
        }
        Card("Subscriptions", warning: Fmt.month(m)) {
            if subs.isEmpty { Text("No subscriptions found.").font(Typography.sub).foregroundStyle(Theme.muted) }
            streamRows(subs, status: status, ins: ins)
        }
        Card("Income") {
            if let p = ins.payroll.schedule {
                MoneyRow(title: "Paycheck", subtitle: "\(spendingCadenceLabel(p.cadence)) · last \(Fmt.short(p.lastDay))", dotColor: Theme.accent) {
                    Text(Fmt.money(p.typicalCents)).font(Typography.amount).foregroundStyle(Theme.accent)
                }
            }
            ForEach(inflows) { s in
                NavigationLink(value: SpendingRoute.bill(s.id)) {
                    MoneyRow(title: s.merchant, subtitle: subtitle(s), dotColor: Theme.accent) {
                        Text(Fmt.money(s.typicalCents)).font(Typography.amount).foregroundStyle(Theme.accent)
                    }
                }
                .buttonStyle(.plain)
            }
            if ins.payroll.schedule == nil && inflows.isEmpty {
                Text("No recurring income found.").font(Typography.sub).foregroundStyle(Theme.muted)
            }
        }
    }

    private func subscriptionsCard(_ ins: Insights) -> some View {
        let subs = ins.bills.filter(\.isSubscription)
        let total = subs.reduce(Cents(0)) { $0 + spendingMonthlyCents($1) }
        let ai = subs.filter { KnownSubscriptions.isAITool($0.merchant) }
        let aiTotal = ai.reduce(Cents(0)) { $0 + spendingMonthlyCents($1) }
        return Card("Subscription total", info: "Each subscription converted to a monthly cost. Yearly plans are divided by 12.") {
            HStack(alignment: .firstTextBaseline) {
                Text(Fmt.money(total)).font(Typography.big).foregroundStyle(Theme.ink)
                Text("a month").font(Typography.sub).foregroundStyle(Theme.muted)
            }
            HStack {
                Circle().fill(Theme.palette[4]).frame(width: 8, height: 8)
                Text("AI tools").font(Typography.body).foregroundStyle(Theme.ink)
                Text("\(ai.count)").font(Typography.tiny).foregroundStyle(Theme.muted)
                Spacer()
                Text(Fmt.money(aiTotal)).font(Typography.amount).foregroundStyle(Theme.ink)
            }
            HStack {
                Circle().fill(Theme.faint).frame(width: 8, height: 8)
                Text("Everything else").font(Typography.body).foregroundStyle(Theme.ink)
                Spacer()
                Text(Fmt.money(total - aiTotal)).font(Typography.amount).foregroundStyle(Theme.ink)
            }
        }
    }
}
