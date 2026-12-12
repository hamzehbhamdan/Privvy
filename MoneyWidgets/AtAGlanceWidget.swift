import MoneyCore
import SwiftUI
import WidgetKit

/// Safe to spend, net worth and what's coming up in the next 7 days.
struct AtAGlanceWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "AtAGlance", provider: MoneyProvider()) { entry in
            AtAGlanceView(entry: entry)
                .containerBackground(Theme.card, for: .widget)
                .widgetURL(WidgetLink.spending)
        }
        .configurationDisplayName("At a glance")
        .description("Safe to spend today and the bills and pay coming up this week.")
        .supportedFamilies([.systemMedium, .systemLarge])
    }
}

struct AtAGlanceView: View {
    @Environment(\.widgetFamily) private var family
    let entry: MoneyEntry

    var body: some View {
        if let s = entry.snapshot {
            if family == .systemLarge { large(s) } else { medium(s) }
        } else {
            WidgetEmpty()
        }
    }

    private func medium(_ s: WidgetSnapshot) -> some View {
        HStack(alignment: .top, spacing: 14) {
            VStack(alignment: .leading, spacing: 0) {
                safeToSpend(s, size: 26)
                Spacer(minLength: 4)
                if let b = s.budget {
                    BudgetBar(budget: b)
                    Text("\(Fmt.money(b.spentCents, cents: false)) of \(Fmt.money(b.planTotalCents, cents: false))")
                        .font(.system(size: 11).monospacedDigit()).foregroundStyle(Theme.muted)
                        .privacySensitive()
                        .padding(.top, 4)
                    Spacer(minLength: 4)
                }
                WidgetFooter(snapshot: s, day: entry.day)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            VStack(alignment: .leading, spacing: 6) {
                WidgetLabel(text: "Next 7 days")
                upcomingRows(s, limit: 3)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func large(_ s: WidgetSnapshot) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            safeToSpend(s, size: 30)
            if let b = s.budget {
                VStack(alignment: .leading, spacing: 6) {
                    BudgetBar(budget: b)
                    HStack {
                        Text("Spent \(Fmt.money(b.spentCents, cents: false))").privacySensitive()
                        Spacer()
                        Text("Plan \(Fmt.money(b.planTotalCents, cents: false))").privacySensitive()
                    }
                    .font(.system(size: 12).monospacedDigit())
                    .foregroundStyle(Theme.muted)
                }
            }
            Divider().overlay(Theme.line)
            HStack(alignment: .center, spacing: 14) {
                VStack(alignment: .leading, spacing: 2) {
                    WidgetLabel(text: "Net worth")
                    WidgetAmount(cents: s.netWorthCents, size: 20)
                    if let c = s.monthChangeCents {
                        Text("\(Fmt.money(c, cents: false, signed: true)) in a month\(s.monthChangeCashOnly ? " (cash)" : "")")
                            .font(.system(size: 11.5, weight: .medium).monospacedDigit())
                            .foregroundStyle(c >= 0 ? Theme.accent : Theme.rust)
                            .lineLimit(1)
                            .privacySensitive()
                    }
                }
                Sparkline(values: s.spark).frame(height: 44).privacySensitive()
            }
            Divider().overlay(Theme.line)
            VStack(alignment: .leading, spacing: 8) {
                WidgetLabel(text: "Next 7 days")
                upcomingRows(s, limit: 4)
            }
            Spacer(minLength: 0)
            WidgetFooter(snapshot: s, day: entry.day)
        }
    }

    @ViewBuilder
    private func safeToSpend(_ s: WidgetSnapshot, size: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            WidgetLabel(text: "Safe today")
            if let b = s.budget, let perDay = s.safePerDay(on: entry.day) {
                WidgetAmount(cents: perDay, size: size, color: b.freeToSpendCents < 0 ? Theme.rust : Theme.ink)
                HStack(spacing: 5) {
                    Circle().fill(b.statusColor).frame(width: 6, height: 6)
                    Text(b.statusText).foregroundStyle(b.statusColor)
                    Text("·").foregroundStyle(Theme.faint)
                    Text("\(Fmt.money(b.freeToSpendCents, cents: false)) left").foregroundStyle(Theme.muted).privacySensitive()
                }
                .font(.system(size: 12, weight: .medium).monospacedDigit())
                .lineLimit(1)
            } else {
                Text("Open Finances for this month").font(.system(size: 13)).foregroundStyle(Theme.muted)
            }
        }
    }

    @ViewBuilder
    private func upcomingRows(_ s: WidgetSnapshot, limit: Int) -> some View {
        let items = Array(s.upcoming(from: entry.day).prefix(limit))
        if items.isEmpty {
            Text("Nothing due").font(.system(size: 12.5)).foregroundStyle(Theme.muted)
        } else {
            ForEach(items) { item in
                HStack(spacing: 6) {
                    Text(dayLabel(item.day))
                        .font(.system(size: 11, weight: .medium).monospacedDigit())
                        .foregroundStyle(Theme.muted)
                        .frame(width: 34, alignment: .leading)
                    Text(item.title).font(.system(size: 12.5)).foregroundStyle(Theme.ink).lineLimit(1)
                    Spacer(minLength: 4)
                    Text(item.kind == "income" ? Fmt.money(item.cents, cents: false, signed: true) : Fmt.money(item.cents, cents: false))
                        .font(.system(size: 12.5, weight: .semibold).monospacedDigit())
                        .foregroundStyle(item.kind == "income" ? Theme.accent : Theme.ink)
                        .privacySensitive()
                }
            }
        }
    }

    private func dayLabel(_ raw: Int) -> String {
        let d = DayKey(raw: raw)
        if d == entry.day { return "Today" }
        if d == entry.day.adding(days: 1) { return "Tmrw" }
        return DayKey.weekdayNames[d.weekday].prefix(3).description
    }
}
