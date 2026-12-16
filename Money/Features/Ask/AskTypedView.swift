import MoneyCore
import SwiftUI

/// What typed Ask shows under its field when the question isn't answered outright.
enum AskTypedResult: Equatable {
    /// Small talk or out of scope: the fixed reply.
    case reply(String)
    /// The check said no: the question it would have answered, to open or not.
    case didYouMean(AskView.Shown)
    /// Nothing to answer: what's wrong, and questions to try.
    case cantAnswer(String, [AskView.Shown])
    /// The question was answered while the person was looking at something else: it waits here to be opened.
    case answered(AskView.Shown)
    /// The words left one thing open that changes the figures: a short question, and its answers to tap.
    case askBack(String, [AskBackChoice])
}

/// One answer to a question asked back: its words, and the question (already answered) it opens.
struct AskBackChoice: Hashable {
    var label: String
    var shown: AskView.Shown
}

/// The typed way in, over Topics: a field, and under it what came of the last question. Apple Intelligence picks
/// which of the questions was asked; code works out the answer.
struct AskTypedView: View {
    @Binding var text: String
    /// Apple Intelligence is working on a question.
    let busy: Bool
    let result: AskTypedResult?
    var send: () -> Void
    /// A question was tapped; true when it's the one just answered.
    var open: (AskView.Shown, _ answered: Bool) -> Void

    @FocusState private var focused: Bool

    private var canSend: Bool { !busy && !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                TextField("Type a question", text: $text)
                    .askFont(15, mac: 13.5)
                    .focused($focused)
                    .disabled(busy)
                    .submitLabel(.send)
                    .onSubmit { if canSend { send() } }
                    .textFieldStyle(.plain)
                    .padding(.horizontal, 16)
                    .frame(minHeight: Device.isMac ? 34 : 44)
                    .background(Theme.card, in: .capsule)
                    .overlay(Capsule().stroke(Theme.line))
                Button(action: send) {
                    Image(systemName: "arrow.up").font(.system(size: Device.isMac ? 13 : 17, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: Device.isMac ? 34 : 44, height: Device.isMac ? 34 : 44)
                        .background(canSend ? Theme.accent : Theme.control, in: .circle)
                }
                .buttonStyle(.plain)
                .disabled(!canSend)
                .accessibilityLabel("Send")
            }
            Label("Apple Intelligence reads · code answers", systemImage: "sparkles")
                .askFont(12, mac: 11.5)
                .foregroundStyle(Theme.muted)
                .padding(.horizontal, 4)
            if busy {
                LoadingRow(text: "Looking at your numbers")
            } else if let result {
                card(result)
            }
        }
    }

    @ViewBuilder private func card(_ result: AskTypedResult) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            switch result {
            case .reply(let words):
                sayWords(words)
            case .answered(let shown):
                sayWords("Your answer is ready.")
                Button { open(shown, true) } label: {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Answering:")
                            .askFont(12, mac: 11.5)
                            .foregroundStyle(Theme.muted)
                        Text(AskAnswerView.plain(shown.sentence))
                            .askFont(14, mac: 12.5, weight: .semibold)
                            .foregroundStyle(Theme.accent)
                            .multilineTextAlignment(.leading)
                    }
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 12).padding(.vertical, 8)
                    .frame(maxWidth: .infinity, minHeight: Device.isMac ? 28 : 44, alignment: .leading)
                    .background(Theme.accentSoft, in: .rect(cornerRadius: 12))
                    .contentShape(.rect(cornerRadius: 12))
                }
                .buttonStyle(.plain)
            case .didYouMean(let shown):
                sayWords("I can't answer that yet.")
                Button { open(shown, false) } label: {
                    Text("Did you mean: \(AskAnswerView.plain(shown.sentence))")
                        .askFont(14, mac: 12.5, weight: .semibold)
                        .foregroundStyle(Theme.accent)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, 12).padding(.vertical, 8)
                        .frame(maxWidth: .infinity, minHeight: Device.isMac ? 28 : 44, alignment: .leading)
                        .background(Theme.accentSoft, in: .rect(cornerRadius: 12))
                        .contentShape(.rect(cornerRadius: 12))
                }
                .buttonStyle(.plain)
            case .askBack(let question, let choices):
                sayWords(question)
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(choices, id: \.label) { choice in
                        Button { open(choice.shown, true) } label: {
                            Text(choice.label)
                                .askFont(14, mac: 12.5, weight: .semibold)
                                .foregroundStyle(Theme.accent)
                                .multilineTextAlignment(.leading)
                                .fixedSize(horizontal: false, vertical: true)
                                .padding(.horizontal, 12).padding(.vertical, 8)
                                .frame(maxWidth: .infinity, minHeight: Device.isMac ? 28 : 44, alignment: .leading)
                                .background(Theme.accentSoft, in: .rect(cornerRadius: 12))
                                .contentShape(.rect(cornerRadius: 12))
                        }
                        .buttonStyle(.plain)
                    }
                }
            case .cantAnswer(let why, let suggestions):
                sayWords(why)
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(suggestions, id: \.kind.id) { s in
                        Button { open(s, false) } label: {
                            Text(s.kind.suggestion)
                                .askFont(13.5, mac: 12.5)
                                .foregroundStyle(Theme.ink)
                                .multilineTextAlignment(.leading)
                                .fixedSize(horizontal: false, vertical: true)
                                .padding(.horizontal, 12).padding(.vertical, 7)
                                .frame(minHeight: Device.isMac ? 28 : 44)
                                .background(Theme.card, in: .capsule)
                                .overlay(Capsule().stroke(Theme.line))
                                .contentShape(.capsule)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.card, in: .rect(cornerRadius: Theme.cardRadius))
        .overlay(RoundedRectangle(cornerRadius: Theme.cardRadius).stroke(Theme.line))
    }

    private func sayWords(_ text: String) -> some View {
        Text(text)
            .askFont(15, mac: 13.5)
            .foregroundStyle(Theme.ink)
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// Settings: how you ask, as two choices with a line each. Type a question is dimmed, with the reason, when Apple
/// Intelligence isn't available.
struct AskModeChoice: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            choice(.pick, "Pick a question",
                   "Pick a topic, then a question, and tap any green word to change it. Worked out on your \(Device.isMac ? "Mac" : "phone").",
                   enabled: true)
            choice(.type, "Type a question",
                   "Type in your own words. Apple Intelligence matches it to one of the questions and shows which one it answered.",
                   enabled: AIAvailability.isAvailable,
                   reason: AIAvailability.isAvailable ? nil : AIAvailability.unavailableReason)
        }
    }

    private func choice(_ mode: AskMode, _ title: String, _ note: String, enabled: Bool, reason: String? = nil) -> some View {
        let on = app.askMode == mode
        return Button { app.askMode = mode } label: {
            HStack(alignment: .top, spacing: 12) {
                Circle()
                    .strokeBorder(on ? Theme.accent : Theme.control, lineWidth: 2)
                    .background(Circle().fill(on ? Theme.accent : .clear).padding(5))
                    .frame(width: 22, height: 22)
                    .padding(.top, 1)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text(title).font(Typography.body.weight(.semibold)).foregroundStyle(Theme.ink)
                    Text(note).font(Typography.sub).foregroundStyle(Theme.muted)
                    if let reason { Text(reason).font(Typography.tiny).foregroundStyle(Theme.muted) }
                }
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
            }
            .padding(.vertical, 8)
            .contentShape(Rectangle())
            .opacity(enabled ? 1 : 0.55)
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}
