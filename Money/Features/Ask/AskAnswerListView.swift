import MoneyCore
import SwiftUI

/// An answer that names several things, as a short lead, one row per thing (its name on the left, its figure on the
/// right) and what follows. The rows say the same as the answer's sentence, which Siri speaks and the CLI prints.
struct AskAnswerListView: View {
    let list: AnswerList
    var size: CGFloat

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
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

    private func rowView(_ row: AnswerRow) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(row.label)
                    .font(.system(size: size))
                    .foregroundStyle(Theme.ink)
                    .fixedSize(horizontal: false, vertical: true)
                if !row.detail.isEmpty {
                    Text(row.detail)
                        .font(.system(size: size * 0.8))
                        .foregroundStyle(Theme.muted)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 8)
            if let cents = row.cents {
                Text(Self.amount(cents, minus: row.minus))
                    .font(.system(size: size, weight: .semibold))
                    .monospacedDigit()
                    .foregroundStyle(Theme.ink)
            }
        }
        .padding(.vertical, Device.isMac ? 6 : 9)
        .accessibilityElement(children: .combine)
    }

    /// The figure as the sentence writes it, with a minus sign for what's owed or taken away.
    static func amount(_ cents: Cents, minus: Bool) -> String {
        let s = MoneyFormat.string(abs(cents))
        return minus ? "\u{2212}" + s : s
    }
}
