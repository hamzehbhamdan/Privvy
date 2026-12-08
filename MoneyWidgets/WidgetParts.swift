import MoneyCore
import SwiftUI
import WidgetKit

/// Shared pieces for the widgets. Amounts are `privacySensitive`, so the Lock Screen and StandBy hide them until
/// the phone is unlocked.
enum WidgetLink {
    static let home = URL(string: "money://home")!
    static let budget = URL(string: "money://budget")!
    static let spending = URL(string: "money://spending")!
}

struct WidgetLabel: View {
    let text: String
    var body: some View {
        Text(text.uppercased())
            .font(.system(size: 10.5, weight: .semibold))
            .tracking(0.6)
            .foregroundStyle(Theme.muted)
    }
}

struct WidgetAmount: View {
    let cents: Cents
    var size: CGFloat = 26
    var color: Color = Theme.ink

    var body: some View {
        Text(Fmt.money(cents, cents: false))
            .font(.system(size: size, weight: .semibold).monospacedDigit())
            .foregroundStyle(color)
            .minimumScaleFactor(0.6)
            .lineLimit(1)
            .privacySensitive()
    }
}

/// "Updated 9:41" or "Updated Dec 4", plus "Demo" for made-up data.
struct WidgetFooter: View {
    let snapshot: WidgetSnapshot
    let day: DayKey

    var body: some View {
        HStack(spacing: 4) {
            if snapshot.isDemo {
                Text("Demo").foregroundStyle(Theme.amber)
                Text("·").foregroundStyle(Theme.faint)
            }
            let when = snapshot.todayKey == day
                ? snapshot.writtenAt.formatted(date: .omitted, time: .shortened)
                : Fmt.short(snapshot.todayKey)
            // Short enough for a small widget: "Demo · 10:06 PM" or "Updated 10:06 PM".
            Text(snapshot.isDemo ? when : "Updated \(when)")
        }
        .font(.system(size: 10.5))
        .foregroundStyle(Theme.muted)
        .lineLimit(1)
    }
}

/// Shown when there's nothing to read: widgets turned off, no bank linked, or the phone not unlocked since restart.
struct WidgetEmpty: View {
    var compact = false
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Wordmark(size: compact ? 14 : 16)
            Spacer(minLength: 0)
            Text("Open Finances to update")
                .font(.system(size: compact ? 12 : 13))
                .foregroundStyle(Theme.muted)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

struct Wordmark: View {
    var size: CGFloat = 16
    var body: some View {
        HStack(spacing: 6) {
            Text("F")
                .font(.system(size: size * 0.55, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: size * 1.2, height: size * 1.2)
                .background(Theme.accent, in: .rect(cornerRadius: size * 0.33))
            Text("Finances").font(.system(size: size, weight: .medium, design: .serif)).foregroundStyle(Theme.ink)
        }
    }
}

struct BudgetBar: View {
    let budget: WidgetSnapshot.Budget
    var body: some View {
        GeometryReader { geo in
            let plan = max(Double(budget.planTotalCents), 1)
            let spent = min(Double(budget.spentCents) / plan, 1)
            let due = min(Double(budget.billsDueCents) / plan, 1 - spent)
            ZStack(alignment: .leading) {
                Capsule().fill(Theme.fill)
                HStack(spacing: 0) {
                    Rectangle().fill(budget.freeToSpendCents < 0 ? Theme.rust : Theme.accent).frame(width: geo.size.width * spent)
                    Rectangle().fill(Theme.accent.opacity(0.35)).frame(width: geo.size.width * due)
                }
                .clipShape(Capsule())
            }
        }
        .frame(height: 6)
    }
}

/// Net worth sparkline from the snapshot's daily values.
struct Sparkline: View {
    let values: [Cents]
    var body: some View {
        GeometryReader { geo in
            if values.count > 1, let lo = values.min(), let hi = values.max() {
                let span = max(Double(hi - lo), 1)
                Path { p in
                    for (i, v) in values.enumerated() {
                        let x = geo.size.width * Double(i) / Double(values.count - 1)
                        let y = geo.size.height * (1 - Double(v - lo) / span)
                        if i == 0 { p.move(to: CGPoint(x: x, y: y)) } else { p.addLine(to: CGPoint(x: x, y: y)) }
                    }
                }
                .stroke(Theme.accent, style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
            }
        }
    }
}

extension WidgetSnapshot.Budget {
    var statusText: String {
        switch status {
        case "onTrack": "On track"
        case "close": "Close"
        default: "Over pace"
        }
    }

    var statusColor: Color {
        switch status {
        case "onTrack": Theme.accent
        case "close": Theme.amber
        default: Theme.rust
        }
    }
}

extension WidgetFamily {
    var isLockScreen: Bool {
        #if os(iOS)
        [.accessoryCircular, .accessoryRectangular, .accessoryInline].contains(self)
        #else
        false
        #endif
    }

    var isInline: Bool {
        #if os(iOS)
        self == .accessoryInline
        #else
        false
        #endif
    }
}

/// Each widget's sizes. Lock Screen sizes are iPhone-only; the Mac shows the Home Screen sizes on the desktop.
enum WidgetSizes {
    #if os(iOS)
    static let safeToSpend: [WidgetFamily] = [.systemSmall, .accessoryRectangular, .accessoryCircular, .accessoryInline]
    static let netWorth: [WidgetFamily] = [.systemSmall, .systemMedium, .accessoryRectangular]
    #else
    static let safeToSpend: [WidgetFamily] = [.systemSmall]
    static let netWorth: [WidgetFamily] = [.systemSmall, .systemMedium]
    #endif
}
