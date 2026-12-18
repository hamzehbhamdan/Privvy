import MoneyCore
import SwiftUI

/// One message in Ask's conversation. The person's words sit on the right. The app's sit on the left: its friendly
/// line and code's message as one paragraph, then the answer card or the buttons under it. Buttons work only on the
/// latest reply, while it's open; older ones stay to read, dimmed.
struct ChatMessageView: View {
    let message: AskChatMessage
    /// The answer to show as a card: its question, as read. Nil while an old answer is read again.
    let card: Binding<ChatAbove>?
    let questions: Questions?
    let version: Int
    /// This reply's buttons work.
    let live: Bool
    /// This answer's green words can change: it's the answer a follow-up builds on. Older answers read plain.
    var editable = false
    /// The "How did I do?" row's buttons work (nothing is being worked out).
    var feedbackEnabled = true
    /// The "How did I do?" row shows: this is the latest answer and it has its words.
    var showsFeedback = true
    var tap: (Int) -> Void
    /// Yes (true) or No (false) to "How did I do?".
    var feedback: (Bool) -> Void = { _ in }
    var listsChanged: () -> Void

    var body: some View {
        if message.from == .person {
            HStack {
                Spacer(minLength: 48)
                Text(message.text)
                    .askFont(15, mac: 13.5)
                    .foregroundStyle(Theme.ink)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 14).padding(.vertical, 9)
                    .background(Theme.accentSoft, in: .rect(cornerRadius: 18))
                    .textSelection(.enabled)
            }
            .accessibilityElement(children: .combine)
            .accessibilityLabel("You: \(message.text)")
        } else {
            VStack(alignment: .leading, spacing: 10) {
                if message.turn == "answer" {
                    if let line = message.line { said(line) }
                    if let card, let questions {
                        AskAnswerView(kind: card.wrappedValue.kind, questions: questions, version: version,
                                      reading: card.reading, answering: true, editable: editable, listsChanged: listsChanged)
                    } else {
                        said(message.text)
                    }
                    if message.asksHowDidIDo && showsFeedback { howDidIDo }
                } else {
                    said([message.line, message.text].compactMap { $0 }.joined(separator: " "))
                    buttons
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    /// A small, quiet row under an answer shown while unsure. Not blocking: nothing waits on it.
    private var howDidIDo: some View {
        HStack(spacing: 8) {
            Text("How did I do?")
                .askFont(13, mac: 12)
                .foregroundStyle(Theme.muted)
            smallButton("Yes", label: "Yes, that answered my question") { feedback(true) }
            smallButton("No", label: "No, that was not my question") { feedback(false) }
        }
        .disabled(!feedbackEnabled)
        .accessibilityElement(children: .contain)
    }

    private func smallButton(_ title: String, label: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .askFont(13, mac: 12, weight: .medium)
                .foregroundStyle(Theme.ink)
                .padding(.horizontal, 12).padding(.vertical, 5)
                .frame(minHeight: Device.isMac ? 24 : 30)
                .background(Theme.card, in: .capsule)
                .overlay(Capsule().stroke(Theme.line))
                .contentShape(.capsule)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }

    private func said(_ text: String) -> some View {
        Text(text)
            .askFont(15, mac: 13.5)
            .foregroundStyle(Theme.ink)
            .multilineTextAlignment(.leading)
            .fixedSize(horizontal: false, vertical: true)
            .textSelection(.enabled)
    }

    @ViewBuilder private var buttons: some View {
        let choices = message.choices
        if !choices.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                ForEach(Array(choices.enumerated()), id: \.offset) { i, label in
                    switch message.turn {
                    case "guesses" where i == choices.count - 1, "confirm" where i == 1:
                        quiet(label) { tap(i) }
                    case "cantAnswer":
                        chip(label) { tap(i) }
                    default:
                        strong(label) { tap(i) }
                    }
                }
            }
            .disabled(!live)
            .opacity(live ? 1 : 0.5)
        }
    }

    /// A question to tap: a guess, an answer to a question back, Yes.
    private func strong(_ label: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(label)
                .askFont(14, mac: 12.5, weight: .semibold)
                .foregroundStyle(Theme.accent)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 12).padding(.vertical, 7)
                .frame(maxWidth: .infinity, minHeight: Device.isMac ? 28 : 40, alignment: .leading)
                .background(Theme.accentSoft, in: .rect(cornerRadius: 12))
                .contentShape(.rect(cornerRadius: 12))
        }
        .buttonStyle(.plain)
    }

    /// The way out: Something else, No.
    private func quiet(_ label: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(label)
                .askFont(14, mac: 12.5, weight: .medium)
                .foregroundStyle(Theme.ink)
                .padding(.horizontal, 14).padding(.vertical, 7)
                .frame(minHeight: Device.isMac ? 28 : 36)
                .background(Theme.card, in: .capsule)
                .overlay(Capsule().stroke(Theme.line))
                .contentShape(.capsule)
        }
        .buttonStyle(.plain)
    }

    /// A question that can be asked instead.
    private func chip(_ label: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(label)
                .askFont(13.5, mac: 12.5)
                .foregroundStyle(Theme.ink)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 12).padding(.vertical, 7)
                .frame(minHeight: Device.isMac ? 28 : 36)
                .background(Theme.card, in: .capsule)
                .overlay(Capsule().stroke(Theme.line))
                .contentShape(.capsule)
        }
        .buttonStyle(.plain)
    }
}
