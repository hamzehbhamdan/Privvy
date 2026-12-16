import MoneyCore
import SwiftUI

/// Ask: pick a topic, then one of its questions, then change the question's green words from lists. Code works out
/// every answer from the person's own numbers. A sheet on iPhone; on the Mac, a panel beside the page.
struct AskView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @Environment(\.isPresented) private var isPresented

    enum Step: Hashable {
        case topics
        case topic(QuestionTopic)
        /// A question open with its answer.
        case answer(QuestionKind)
    }

    /// A question as its topic lists it: its kind, its default choices and its sentence.
    struct Shown: Hashable {
        var kind: QuestionKind
        var reading: Reading
        var sentence: [SentencePart]
    }

    @State private var step: Step = .topics
    /// The open question's choices.
    @State private var reading = Reading()
    @State private var questions: Questions?
    /// Bumps each time `questions` is built again, so the open answer is worked out again.
    @State private var version = 0
    /// Each topic's questions that this person's data can answer. Nil while they're being worked out.
    @State private var shown: [QuestionTopic: [Shown]]?
    /// Bumps when a place list is saved or forgotten.
    @State private var listChanges = 0
    /// Typing: the words in the field, whether Apple Intelligence is working, and what came of the last question.
    @State private var typedText = ""
    @State private var typedBusy = false
    @State private var typedResult: AskTypedResult?
    @State private var typedTask: Task<Void, Never>?
    /// The words being matched, put back in the field if the match is stopped by new numbers or by closing Ask.
    @State private var typedPending = ""
    /// The open answer came from typing: Back goes to Topics, where the field is.
    @State private var fromTyping = false
    /// The open answer is the question a typed one was read as ("Answering:").
    @State private var answering = false

    private struct BuildKey: Hashable {
        var insights: Int
        var demo: Bool
        var lists: Int
    }

    var body: some View {
        Group {
            switch step {
            case .topics:
                AskTopicsView(shown: shown, close: close, typing: typingView) { step = .topic($0) }
            case .topic(let topic):
                AskQuestionsView(topic: topic, questions: shown?[topic] ?? [], close: close) {
                    step = .topics
                } open: { q in
                    reading = q.reading
                    fromTyping = false
                    answering = false
                    step = .answer(q.kind)
                }
            case .answer(let kind):
                if let questions {
                    AskAnswerView(kind: kind, questions: questions, version: version, reading: $reading, close: close,
                                  answering: answering, backTitle: fromTyping ? "Topics" : nil) {
                        step = fromTyping ? .topics : .topic(kind.topic)
                    } listsChanged: {
                        listChanges += 1
                    }
                } else {
                    ProgressView().controlSize(.small).padding(.top, 40)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(Theme.page)
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
        // Built when Ask opens, again on new numbers (a sync, an edit, the demo starting) and after a list changes.
        .task(id: BuildKey(insights: app.insightsVersion, demo: app.isDemo, lists: listChanges)) { await build() }
        // Starting or ending the demo: its numbers and lists and the real ones never mix.
        .onChange(of: app.isDemo) {
            step = .topics
            reading = Reading()
            shown = nil
            questions = nil
            resetTyping()
        }
        // Typing turned off, or Apple Intelligence gone: no field, and nothing left of the last question.
        .onChange(of: app.typingAvailable) { if !app.typingAvailable { resetTyping() } }
        // New numbers: a match in progress stops, its words go back in the field, and no card keeps old numbers.
        .onChange(of: app.insightsVersion) {
            stopTyping(keepingWords: true)
            typedResult = nil
        }
        // Closing Ask stops a match; opening a topic while it works doesn't (this view stays, only its step changes).
        .background { Color.clear.onDisappear { stopTyping(keepingWords: true) } }
    }

    // MARK: Typing

    /// The field over Topics, when typing is on and Apple Intelligence can read the question.
    private var typingView: AskTypedView? {
        guard app.typingAvailable else { return nil }
        return AskTypedView(text: $typedText, busy: typedBusy, result: typedResult, send: sendTyped) { s, answered in
            reading = s.reading
            fromTyping = true
            answering = answered
            if answered { typedResult = nil }
            step = .answer(s.kind)
        }
    }

    /// Stops a match in progress. `keepingWords` puts the words being matched back in the field.
    private func stopTyping(keepingWords: Bool) {
        typedTask?.cancel()
        typedTask = nil
        if typedBusy && keepingWords { typedText = typedPending }
        typedBusy = false
        typedPending = ""
    }

    private func resetTyping() {
        stopTyping(keepingWords: false)
        typedResult = nil
        typedText = ""
        fromTyping = false
        answering = false
    }

    /// Asks the words in the field: Apple Intelligence picks which of the questions it was, and code answers. The
    /// words aren't kept; they're gone from the field as soon as they're sent.
    private func sendTyped() {
        let text = typedText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !typedBusy, app.typingAvailable, let questions else { return }
        typedPending = text
        typedText = ""
        typedResult = nil
        typedBusy = true
        // Same calls as the measured eval (tools/ask-eval NarrowEval), and as Siri and `finances ask`: TypoFixer reads
        // the words, TypedAsk answers.
        typedTask = Task {
            let outcome = await AskTyping.ask(text, questions)
            var result: AskTypedResult?
            var open: (QuestionKind, Reading)?
            switch outcome {
            case .answered(let kind, let r, _):
                open = (kind, r)
                result = .answered(Shown(kind: kind, reading: r, sentence: questions.sentence(kind, r)))
            case .reply(let words):
                result = .reply(words)
            case .didYouMean(let kind, let r):
                result = .didYouMean(Shown(kind: kind, reading: r, sentence: questions.sentence(kind, r)))
            case .askBack(let kind, let back):
                // Asked back: the answers to tap wait here; nothing opens until one is picked.
                result = .askBack(back.question, back.choices.map { c in
                    AskBackChoice(label: c.label, shown: Shown(kind: kind, reading: c.reading, sentence: questions.sentence(kind, c.reading)))
                })
            case .cantAnswer(_, let lead, let suggested):
                var suggestions: [Shown] = []
                for kind in suggested {
                    guard let r = await questions.defaultReading(kind) else { continue }
                    suggestions.append(Shown(kind: kind, reading: r, sentence: questions.sentence(kind, r)))
                }
                result = .cantAnswer(lead, suggestions)
            }
            guard !Task.isCancelled else { return }
            typedBusy = false
            typedPending = ""
            typedResult = result
            // Still on Topics: open the answer. Anywhere else the screen stays; the result waits on Topics.
            if let (kind, r) = open, step == .topics {
                typedResult = nil
                reading = r
                fromTyping = true
                answering = true
                step = .answer(kind)
            }
        }
    }

    /// On iPhone, Ask is a sheet with a close button. On the Mac it's a panel the toolbar's sparkles button closes.
    private var close: (() -> Void)? {
        isPresented && !Device.isMac ? { dismiss() } : nil
    }

    /// The questions on the numbers as they are now. An open question keeps its choices, taken again from the new
    /// lists, so its answer is worked out from the new numbers (a balance as it is now, not as it was).
    private func build() async {
        let q = await app.questions()
        guard !Task.isCancelled else { return }
        if case .answer(let kind) = step { reading = Self.refreshed(reading, kind, in: q) }
        questions = q
        version += 1
        let list = await Self.shownQuestions(q)
        guard !Task.isCancelled else { return }
        shown = list
    }

    /// Each topic's questions this person's data can answer, with their default choices.
    static func shownQuestions(_ q: Questions) async -> [QuestionTopic: [Shown]] {
        var out: [QuestionTopic: [Shown]] = [:]
        for topic in QuestionTopic.allCases {
            var list: [Shown] = []
            for kind in await q.shownKinds(in: topic) {
                guard let r = await q.defaultReading(kind) else { continue }
                list.append(Shown(kind: kind, reading: r, sentence: q.sentence(kind, r)))
            }
            out[topic] = list
        }
        return out
    }

    /// The reading with each blank set again to the same choice from `q`'s lists, which hold today's figures.
    static func refreshed(_ r: Reading, _ kind: QuestionKind, in q: Questions) -> Reading {
        var r = r
        for case .blank(let b) in q.sentence(kind, r) {
            if let now = q.options(for: b.slot, in: kind, r).first(where: { BlankPicker.isSame($0, b.value) }) {
                r = q.setting(r, b.slot, to: now, in: kind)
            }
        }
        return r
    }
}

// MARK: - Pieces the Ask screens share

/// Ask's text at the app's sizes (`Typography`), growing with the person's text size (Dynamic Type) on iPhone.
private struct AskFont: ViewModifier {
    @ScaledMetric(relativeTo: .body) private var scale: CGFloat = 1
    let size: CGFloat
    let weight: Font.Weight
    let design: Font.Design

    func body(content: Content) -> some View {
        content.font(.system(size: size * scale, weight: weight, design: design))
    }
}

extension View {
    /// `phone` points on iPhone and `mac` on the Mac, at the default text size.
    func askFont(_ phone: CGFloat, mac: CGFloat, weight: Font.Weight = .regular, design: Font.Design = .default) -> some View {
        modifier(AskFont(size: Device.isMac ? mac : phone, weight: weight, design: design))
    }
}

/// The way back up a step: to the topics, or to a topic's questions.
struct AskBackButton: View {
    let title: String
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: "chevron.left").font(.system(size: Device.isMac ? 12 : 15, weight: .semibold))
                Text(title)
            }
            .askFont(15, mac: 13, weight: .medium)
            .foregroundStyle(Theme.accent)
            .frame(minHeight: Device.isMac ? 28 : 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Back to \(title)")
    }
}

/// Closes Ask on iPhone.
struct AskCloseButton: View {
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: "xmark").font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Theme.muted).frame(width: 30, height: 30)
                .background(Theme.fill, in: .circle)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Close")
    }
}

/// An answer as paragraphs and bullet lines, with its money figures in bold. Lines starting with "- ", "• ", "* "
/// or "1. " become bullets (a lone one stays plain); stray markdown bold is removed. Blank lines are dropped so
/// spacing stays even.
struct AskAnswerText: View {
    let text: String
    var font: Font = Typography.body

    private enum Line: Hashable { case para(String), bullet(String) }

    private var lines: [Line] {
        let lines = parsed
        // A lone bullet reads better as plain text.
        guard lines.filter({ if case .bullet = $0 { true } else { false } }).count == 1 else { return lines }
        return lines.map { if case .bullet(let t) = $0 { .para(t) } else { $0 } }
    }

    private var parsed: [Line] {
        text.replacingOccurrences(of: "**", with: "")
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
            .map { line in
                for marker in ["- ", "• ", "* "] where line.hasPrefix(marker) {
                    return .bullet(String(line.dropFirst(marker.count)))
                }
                if let r = line.range(of: #"^\d{1,2}[.)] "#, options: .regularExpression) {
                    return .bullet(String(line[r.upperBound...]))
                }
                return .para(line)
            }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
                switch line {
                case .para(let t):
                    Text(Self.boldFigures(t))
                case .bullet(let t):
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text("•").foregroundStyle(Theme.muted)
                        Text(Self.boldFigures(t))
                    }
                }
            }
        }
        .font(font).foregroundStyle(Theme.ink)
        .lineSpacing(3)
        .fixedSize(horizontal: false, vertical: true)
    }

    /// The line with its money figures ("$1,234.56", "-$12.00", "$200") in bold.
    static func boldFigures(_ line: String) -> AttributedString {
        var out = AttributedString()
        var rest = line[...]
        while let m = rest.firstMatch(of: #/[-+]?\$\d[\d,]*(?:\.\d{2})?/#) {
            out += AttributedString(String(rest[rest.startIndex..<m.range.lowerBound]))
            var figure = AttributedString(String(rest[m.range]))
            figure.inlinePresentationIntent = .stronglyEmphasized
            out += figure
            rest = rest[m.range.upperBound...]
        }
        out += AttributedString(String(rest))
        return out
    }
}
