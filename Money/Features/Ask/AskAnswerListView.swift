import MoneyCore
import SwiftUI

/// An answer that names several things, as a short lead, one row per thing (its name and detail on the left, its
/// figure on the right) and what follows. The rows say the same as the answer's sentence, which Siri speaks and the
/// CLI prints.
struct AskAnswerListView: View {
    let list: AnswerList
    var size: CGFloat
    /// Each row gets a thin bar for its share of the biggest row: shown when a ranked chart of the same rows is left out.
    var shares = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if !list.lead.isEmpty { AskAnswerText(text: list.lead, font: .system(size: size)) }
            VStack(spacing: 0) {
                ForEach(Array(list.rows.enumerated()), id: \.offset) { i, row in
                    if i > 0 { Divider().overlay(Theme.line) }
                    rowView(row)
                }
            }
            if !list.after.isEmpty { AskAnswerText(text: list.after, font: .system(size: size)) }
        }
    }

    @Environment(\.dynamicTypeSize) private var typeSize

    private var biggest: Cents { max(list.rows.compactMap(\.cents).map(abs).max() ?? 1, 1) }

    private func rowView(_ row: AnswerRow) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            if typeSize.isAccessibilitySize {
                // At the largest sizes the amount would leave the name a sliver: it goes under the name instead.
                VStack(alignment: .leading, spacing: 2) {
                    name(row)
                    amount(row)
                }
            } else {
                HStack(alignment: .firstTextBaseline, spacing: 12) {
                    name(row)
                    Spacer(minLength: 8)
                    amount(row)?.fixedSize()
                }
            }
            // Under the whole row, so every bar measures against the same width.
            if shares { shareBar(row.cents) }
        }
        .padding(.vertical, Device.isMac ? 5 : 7)
        .accessibilityElement(children: .combine)
    }

    private func name(_ row: AnswerRow) -> some View {
        Text(Self.nameLine(row, size: size))
            .fixedSize(horizontal: false, vertical: true)
    }

    private func amount(_ row: AnswerRow) -> Text? {
        row.cents.map { cents in
            Text(Self.amount(cents, minus: row.minus))
                .font(.system(size: size, weight: .semibold))
                .monospacedDigit()
                .foregroundStyle(Theme.ink)
        }
    }

    /// A thin bar as long as the row's share of the biggest row, at least a sliver.
    private func shareBar(_ cents: Cents?) -> some View {
        GeometryReader { g in
            Capsule().fill(Theme.accent.opacity(0.5))
                .frame(width: max(3, g.size.width * CGFloat(Double(abs(cents ?? 0)) / Double(biggest))))
        }
        .frame(height: 3)
        .accessibilityHidden(true)
    }

    /// The row's name, then its detail (a share, a date, a count) smaller and grey on the same line. Both wrap.
    static func nameLine(_ row: AnswerRow, size: CGFloat) -> AttributedString {
        var name = AttributedString(row.label)
        name.font = .system(size: size)
        name.foregroundColor = Theme.ink
        guard !row.detail.isEmpty else { return name }
        var detail = AttributedString("\u{2002}" + row.detail)
        detail.font = .system(size: size * 0.8)
        detail.foregroundColor = Theme.muted
        return name + detail
    }

    /// The figure as the sentence writes it, with a minus sign for what's owed or taken away.
    static func amount(_ cents: Cents, minus: Bool) -> String {
        let s = MoneyFormat.string(abs(cents))
        return minus ? "\u{2212}" + s : s
    }
}
