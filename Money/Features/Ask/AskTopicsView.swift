import MoneyCore
import SwiftUI

/// Ask's first step: the seven topics, each with how many of its questions this person's data can answer.
struct AskTopicsView: View {
    /// Each topic's questions. Nil while they're being worked out.
    let shown: [QuestionTopic: [AskView.Shown]]?
    var close: (() -> Void)?
    /// The field for typing a question, when typing is on.
    var typing: AskTypedView?
    var pick: (QuestionTopic) -> Void

    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                HStack(alignment: .top, spacing: 8) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Ask")
                            .askFont(30, mac: 24, weight: .medium, design: .serif)
                            .foregroundStyle(Theme.ink)
                            .accessibilityAddTraits(.isHeader)
                        Text("What would you like to know about?")
                            .askFont(15, mac: 13.5)
                            .foregroundStyle(Theme.muted)
                    }
                    Spacer(minLength: 0)
                    if let close { AskCloseButton(action: close) }
                }
                if let typing { typing }
                topics
                Text("Every answer is worked out on this \(Device.model) from your own numbers.")
                    .askFont(12, mac: 11.5)
                    .foregroundStyle(Theme.muted)
                    .padding(.horizontal, 4)
            }
            .padding(.horizontal, 20).padding(.top, 22).padding(.bottom, 24)
        }
    }

    /// Two to a row, with Planning across the bottom; one to a row at the largest text sizes.
    @ViewBuilder private var topics: some View {
        if typeSize.isAccessibilitySize {
            VStack(spacing: 12) {
                ForEach(QuestionTopic.allCases, id: \.self) { button($0, wide: true) }
            }
        } else {
            Grid(horizontalSpacing: 12, verticalSpacing: 12) {
                ForEach([[QuestionTopic.spending, .income], [.accounts, .netWorth], [.budget, .bills]], id: \.self) { row in
                    GridRow {
                        ForEach(row, id: \.self) { button($0, wide: false) }
                    }
                }
                GridRow {
                    button(.planning, wide: true).gridCellColumns(2)
                }
            }
        }
    }

    private func button(_ topic: QuestionTopic, wide: Bool) -> some View {
        let kinds = shown?[topic]
        let layout = wide ? AnyLayout(HStackLayout(alignment: .center, spacing: 12))
                          : AnyLayout(VStackLayout(alignment: .leading, spacing: 10))
        return Button { pick(topic) } label: {
            layout {
                Image(systemName: Self.icon(topic))
                    .font(.system(size: 17, weight: .medium))
                    .foregroundStyle(Theme.accent)
                    .frame(width: 38, height: 38)
                    .background(Theme.accentSoft, in: .rect(cornerRadius: 12))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(topic.title)
                        .askFont(16, mac: 14.5, weight: .semibold)
                        .foregroundStyle(Theme.ink)
                    if let kinds {
                        Text(Self.count(topic, kinds))
                            .askFont(12.5, mac: 11.5)
                            .foregroundStyle(Theme.muted)
                    } else {
                        ProgressView().controlSize(.small)
                    }
                }
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
                if wide { Spacer(minLength: 0) }
            }
            .padding(16)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(Theme.card, in: .rect(cornerRadius: Theme.cardRadius))
            .overlay(RoundedRectangle(cornerRadius: Theme.cardRadius).stroke(Theme.line))
            .contentShape(.rect(cornerRadius: Theme.cardRadius))
        }
        .buttonStyle(.plain)
        .disabled(kinds?.isEmpty ?? true)
        .opacity(kinds?.isEmpty == true ? 0.55 : 1)
    }

    /// "10 questions"; Planning names its three.
    static func count(_ topic: QuestionTopic, _ kinds: [AskView.Shown]) -> String {
        guard !kinds.isEmpty else { return "No questions yet" }
        let count = kinds.count == 1 ? "1 question" : "\(kinds.count) questions"
        guard topic == .planning else { return count }
        let named = ["afford": "afford", "runway": "savings", "payFrom": "paying from an account"]
        return count + ": " + kinds.compactMap { named[$0.kind.id] }.joined(separator: ", ")
    }

    static func icon(_ topic: QuestionTopic) -> String {
        switch topic {
        case .spending: "receipt"
        case .income: "tray.and.arrow.down"
        case .accounts: "building.columns"
        case .netWorth: "chart.line.uptrend.xyaxis"
        case .budget: "chart.pie"
        case .bills: "calendar"
        case .planning: "target"
        }
    }
}
