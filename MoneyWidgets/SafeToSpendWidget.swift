import MoneyCore
import SwiftUI
import WidgetKit

/// Safe to spend today (spec 12): Home Screen small, and Lock Screen rectangular, circular and inline.
struct SafeToSpendWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "SafeToSpend", provider: MoneyProvider()) { entry in
            SafeToSpendView(entry: entry)
                .containerBackground(Theme.card, for: .widget)
                .widgetURL(WidgetLink.budget)
        }
        .configurationDisplayName("Safe to spend")
        .description("How much you can spend today and still stay on budget.")
        .supportedFamilies([.systemSmall, .accessoryRectangular, .accessoryCircular, .accessoryInline])
    }
}

struct SafeToSpendView: View {
    @Environment(\.widgetFamily) private var family
    let entry: MoneyEntry

    var body: some View {
        if let s = entry.snapshot, let budget = s.budget, let perDay = s.safePerDay(on: entry.day) {
            switch family {
            case .accessoryInline:
                Text("\(Fmt.money(perDay, cents: false)) safe today").privacySensitive()
            case .accessoryCircular:
                Gauge(value: min(Double(budget.spentCents), Double(max(budget.planTotalCents, 1))),
                      in: 0...Double(max(budget.planTotalCents, 1))) {
                    Text("Day")
                } currentValueLabel: {
                    Text(Fmt.compact(perDay)).privacySensitive()
                }
                .gaugeStyle(.accessoryCircularCapacity)
            case .accessoryRectangular:
                VStack(alignment: .leading, spacing: 1) {
                    Text("Safe to spend").font(.system(size: 12, weight: .semibold))
                    Text("\(Fmt.money(perDay, cents: false)) today")
                        .font(.system(size: 17, weight: .semibold).monospacedDigit()).privacySensitive()
                    Text("\(Fmt.money(budget.freeToSpendCents, cents: false)) left this month")
                        .font(.system(size: 12)).privacySensitive()
                }
            default:
                small(s, budget: budget, perDay: perDay)
            }
        } else if family == .accessoryInline {
            Text("Open Finances to update")
        } else if family == .accessoryCircular || family == .accessoryRectangular {
            Image(systemName: "dollarsign.circle")
        } else {
            WidgetEmpty(compact: true)
        }
    }

    private func small(_ s: WidgetSnapshot, budget: WidgetSnapshot.Budget, perDay: Cents) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            WidgetLabel(text: "Safe today")
            WidgetAmount(cents: perDay, size: 30, color: budget.freeToSpendCents < 0 ? Theme.rust : Theme.ink)
                .padding(.top, 2)
            Spacer(minLength: 6)
            HStack(spacing: 4) {
                Text(budget.freeToSpendCents < 0 ? "Over by" : "Left")
                Text(Fmt.money(abs(budget.freeToSpendCents), cents: false)).monospacedDigit().privacySensitive()
            }
            .font(.system(size: 12.5, weight: .medium))
            .foregroundStyle(budget.freeToSpendCents < 0 ? Theme.rust : Theme.ink)
            BudgetBar(budget: budget).padding(.vertical, 6)
            WidgetFooter(snapshot: s, day: entry.day)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}
