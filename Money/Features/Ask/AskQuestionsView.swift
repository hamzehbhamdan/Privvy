import MoneyCore
import SwiftUI

/// A topic's questions in an empty conversation, each as its sentence with its green words at their defaults.
/// Tapping one asks it.
struct AskQuestionsView: View {
    let topic: QuestionTopic
    let questions: [AskView.Shown]
    var back: () -> Void
    var open: (AskView.Shown) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                AskBackButton(title: "Topics", action: back)
                Spacer(minLength: 0)
            }
            Text(topic.title)
                .askFont(20, mac: 17, weight: .medium, design: .serif)
                .foregroundStyle(Theme.ink)
                .accessibilityAddTraits(.isHeader)
            VStack(spacing: 0) {
                ForEach(Array(questions.enumerated()), id: \.element.kind.id) { i, q in
                    if i > 0 { Divider().overlay(Theme.line) }
                    row(q)
                }
            }
            .background(Theme.card, in: .rect(cornerRadius: Theme.cardRadius))
            .overlay(RoundedRectangle(cornerRadius: Theme.cardRadius).stroke(Theme.line))
        }
    }

    private func row(_ q: AskView.Shown) -> some View {
        Button { open(q) } label: {
            HStack(spacing: 10) {
                Text(Self.marked(q.sentence))
                    .askFont(15, mac: 13.5)
                    .foregroundStyle(Theme.ink)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Image(systemName: "chevron.right")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Theme.faint)
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, 16).padding(.vertical, 12)
            .frame(minHeight: Device.isMac ? 40 : 52)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    /// The sentence with its blanks in green, bold and dotted underneath, as words that can be changed.
    static func marked(_ parts: [SentencePart]) -> AttributedString {
        var out = AttributedString()
        for part in parts {
            switch part {
            case .words(let w):
                out += AttributedString(w)
            case .blank(let b):
                var blank = AttributedString(b.text)
                blank.foregroundColor = Theme.accent
                blank.inlinePresentationIntent = .stronglyEmphasized
                blank.underlineStyle = Text.LineStyle(pattern: .dot, color: Theme.accent)
                out += blank
            }
        }
        return out
    }
}
