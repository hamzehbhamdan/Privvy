import MoneyCore
import SwiftUI
import WidgetKit

/// Net worth with the last month's change and a sparkline (spec 12).
struct NetWorthWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "NetWorth", provider: MoneyProvider()) { entry in
            NetWorthView(entry: entry)
                .containerBackground(Theme.card, for: .widget)
                .widgetURL(WidgetLink.home)
        }
        .configurationDisplayName("Net worth")
        .description("Your net worth and how it moved over the last month.")
        .supportedFamilies([.systemSmall, .systemMedium, .accessoryRectangular])
    }
}

struct NetWorthView: View {
    @Environment(\.widgetFamily) private var family
    let entry: MoneyEntry

    var body: some View {
        if let s = entry.snapshot {
            switch family {
            case .accessoryRectangular:
                VStack(alignment: .leading, spacing: 1) {
                    Text("Net worth").font(.system(size: 12, weight: .semibold))
                    Text(Fmt.money(s.netWorthCents, cents: false))
                        .font(.system(size: 17, weight: .semibold).monospacedDigit()).privacySensitive()
                    if let change = s.monthChangeCents {
                        Text("\(Fmt.money(change, cents: false, signed: true)) this month")
                            .font(.system(size: 12)).privacySensitive()
                    }
                }
            case .systemMedium:
                HStack(alignment: .top, spacing: 16) {
                    VStack(alignment: .leading, spacing: 0) {
                        WidgetLabel(text: "Net worth")
                        WidgetAmount(cents: s.netWorthCents, size: 28).padding(.top, 2)
                        change(s).padding(.top, 2)
                        Spacer(minLength: 4)
                        WidgetFooter(snapshot: s, day: entry.day)
                    }
                    Sparkline(values: s.spark)
                        .padding(.vertical, 8)
                        .privacySensitive()
                }
            default:
                VStack(alignment: .leading, spacing: 0) {
                    WidgetLabel(text: "Net worth")
                    WidgetAmount(cents: s.netWorthCents, size: 24).padding(.top, 2)
                    change(s).padding(.top, 1)
                    Sparkline(values: s.spark).padding(.vertical, 8).privacySensitive()
                    WidgetFooter(snapshot: s, day: entry.day)
                }
            }
        } else if family == .accessoryRectangular {
            Text("Open Finances to update").font(.system(size: 13))
        } else {
            WidgetEmpty(compact: family == .systemSmall)
        }
    }

    @ViewBuilder
    private func change(_ s: WidgetSnapshot) -> some View {
        if let c = s.monthChangeCents {
            VStack(alignment: .leading, spacing: 0) {
                Text("\(Fmt.money(c, cents: false, signed: true)) in a month")
                    .foregroundStyle(c >= 0 ? Theme.accent : Theme.rust)
                    .privacySensitive()
                if s.monthChangeCashOnly {
                    Text("Cash and debts only").foregroundStyle(Theme.muted)
                }
            }
            .font(.system(size: 12, weight: .medium).monospacedDigit())
            .lineLimit(1)
        }
    }
}
