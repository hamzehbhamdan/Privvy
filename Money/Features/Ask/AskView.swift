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
        // Same calls as the measured eval (tools/ask-eval NarrowEval): TypoFixer reads the words, TypedAsk answers.
        let nq = AskTyping.normalized(text, questions)
        typedTask = Task {
            let outcome = await TypedAsk(questions: questions, model: AppleQuestionModel()).ask(text, normalized: nq)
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

// MARK: - Today's chat

/// Today's chat, no longer shown: Ask is the three steps above. Kept building until Task 12 removes it.
struct AskChatView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @Environment(\.isPresented) private var isPresented
    @State private var model = AskEngine(apple: AppleAskModel())
    @State private var draft = ""
    @FocusState private var focused: Bool
    /// The list of places being reviewed, and the answer it came from.
    @State private var reviewing: ReviewTarget?
    /// Past chats showing in place of this one.
    @State private var showingHistory = false

    struct ReviewTarget: Identifiable {
        let review: AskReview
        let message: UUID
        var id: String { review.phrase + message.uuidString }
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            if showingHistory {
                AskHistoryView(current: model.chatID, thinking: model.thinking) { chat in
                    model.open(chat)
                    showingHistory = false
                } deleted: { id in
                    if id == nil || id == model.chatID { model.reset() }
                }
            } else {
                chat
            }
        }
        .sheet(item: $reviewing) { t in
            PlaceListView(review: t.review) {
                let insights = app.insights, matcher = app.merchantMatcher
                let history = app.askHistory
                Task { await model.refresh(t.message, review: t.review, insights: insights, matcher: matcher, history: history) }
            }
            .macSheet(width: 520, height: 640)
        }
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
        // Closing the chat (or locking) frees the person's own model; it's loaded again on the next question.
        // Chats that couldn't be read at launch (the phone was locked) are read now.
        .onAppear { app.askHistory.loadIfNeeded() }
        .onDisappear { app.ollama.release(.ask) }
        // Starting or ending the demo: its chats and place lists and the real ones never mix.
        .onChange(of: app.isDemo) {
            model.reset()
            showingHistory = false
            reviewing = nil
        }
        #if DEBUG
        .task {
            try? await Task.sleep(for: .seconds(5))
            for n in AskChatView.debugQuestionIndexes where (1...AskEngine.suggestions.count).contains(n) {
                while model.thinking { try? await Task.sleep(for: .milliseconds(100)) }
                await model.ask(AskEngine.suggestions[n - 1], insights: app.insights, version: app.insightsVersion, matcher: app.merchantMatcher,
                                local: app.ollama.asker(.ask), history: app.askHistory)
            }
            // `-askText "question|question"` sends free text, for simulator checks.
            let a = ProcessInfo.processInfo.arguments
            if let i = a.firstIndex(of: "-askText"), i + 1 < a.count {
                for q in a[i + 1].split(separator: "|") {
                    while model.thinking { try? await Task.sleep(for: .milliseconds(100)) }
                    let started = Date()
                    await model.ask(String(q), insights: app.insights, version: app.insightsVersion, matcher: app.merchantMatcher,
                                    local: app.ollama.asker(.ask), history: app.askHistory)
                    // Made-up demo data only: prints each answer for checks run from Terminal.
                    if app.isDemo, let m = model.messages.last {
                        print("ASK [\(Int(Date().timeIntervalSince(started)))s] \(m.question)\n  by: \(m.answeredBy ?? (m.computedDirectly ? "worked out" : "Apple Intelligence"))\(m.note.map { " · note: \($0)" } ?? "")\n  \(m.answer.replacingOccurrences(of: "\n", with: "\n  "))\n  sources: \(m.sources.map { "\($0.title) \($0.value ?? "")" })\n  files: \((m.exports ?? []).map { "\($0.title) · \(DataExport(insights: app.insights).summary($0.request).detail)" })", terminator: "\n\n")
                        fflush(stdout)
                    }
                }
            }
        }
        #endif
    }

    /// The chat itself: questions and answers, starter questions while it's empty, and the input.
    private var chat: some View {
        VStack(spacing: 0) {
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        if let reason = AIAvailability.unavailableReason, !app.ollama.usable {
                            Callout {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(reason)
                                    Text("The questions below still work. Answers are worked out directly from your numbers on this device.")
                                }
                            }
                        }
                        ForEach(model.messages) { m in
                            exchange(m).id(m.id)
                        }
                        if model.thinking {
                            HStack(spacing: 8) {
                                ProgressView().controlSize(.small)
                                Text(progressText).font(Typography.sub).foregroundStyle(Theme.muted)
                            }
                            .id("thinking")
                        }
                    }
                    .padding(.horizontal, 20).padding(.top, 8).padding(.bottom, 16)
                }
                .scrollDismissesKeyboard(.interactively)
                .onChange(of: model.messages) {
                    if let last = model.messages.last { withAnimation { proxy.scrollTo(last.id, anchor: .bottom) } }
                }
                // A chat opened from the history starts at its last answer.
                .onAppear {
                    if let last = model.messages.last { proxy.scrollTo(last.id, anchor: .bottom) }
                }
            }
            if model.messages.isEmpty { suggestions }
            inputBar
        }
    }

    /// The line under a question while it's being answered.
    private var progressText: String {
        switch app.ollama.status {
        case .starting: "Starting Ollama"
        case .loading(let m): "Loading \(m) into memory"
        default: model.progress ?? "Looking at your numbers"
        }
    }

    private var header: some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 2) {
                Text(showingHistory ? "History" : "Ask").font(Typography.title(Device.isMac ? 24 : 30)).foregroundStyle(Theme.ink)
                if !showingHistory { engineLine }
            }
            Spacer()
            if showingHistory {
                Button("Done") { showingHistory = false }
                    .font(Typography.sub.weight(.semibold)).foregroundStyle(Theme.accent)
            } else {
                if app.askHistory.enabled {
                    Button { showingHistory = true } label: {
                        Image(systemName: "clock.arrow.circlepath").font(.system(size: 14, weight: .medium))
                            .foregroundStyle(Theme.muted).frame(width: 28, height: 28).contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .help("Chat history")
                    .accessibilityLabel("Chat history")
                }
                if !model.messages.isEmpty {
                    Button("New chat") { model.reset() }
                        .font(Typography.sub).foregroundStyle(Theme.muted)
                        .disabled(model.thinking)
                }
            }
            // On Mac, Ask is a panel beside the page; the toolbar's sparkles button closes it.
            if isPresented && !Device.isMac {
                Button { dismiss() } label: {
                    Image(systemName: "xmark").font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Theme.muted).frame(width: 30, height: 30)
                        .background(Theme.fill, in: .circle)
                }
                .accessibilityLabel("Close")
            }
        }
        .padding(.horizontal, 20).padding(.top, 22).padding(.bottom, 8)
    }

    /// Which model answers. On the Mac a new chat offers the choice; once it starts, this just names the model.
    @ViewBuilder private var engineLine: some View {
        #if os(macOS)
        if model.messages.isEmpty {
            AskEnginePicker()
        } else if app.ollama.usable || AIAvailability.isAvailable {
            Label("\(app.ollama.engine.name) on this Mac", systemImage: app.ollama.usable ? "cpu" : "sparkles")
                .font(Typography.tiny).foregroundStyle(Theme.muted)
                .help(app.ollama.usable
                      ? "Answers come from your own Ollama model. It's loaded when you ask and freed when you close Ask."
                      : "Answers come from Apple Intelligence, on this Mac.")
        }
        #endif
    }

    /// Starter questions, just above the input: slim capsules that fit their words.
    private var suggestions: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(AskEngine.suggestions, id: \.self) { s in
                Button { send(s) } label: {
                    Text(s)
                        .font(Typography.sub).foregroundStyle(Theme.ink)
                        .lineLimit(1)
                        .padding(.horizontal, 12).padding(.vertical, 7)
                        .background(Theme.card, in: .capsule)
                        .overlay(Capsule().stroke(Theme.line))
                }
                .buttonStyle(.plain)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 16).padding(.bottom, 2)
    }

    /// Where the answer's figures came from: icon, what, when and the figure. For a phrase like "coffee", a button
    /// to review which places count.
    private func sourceRow(_ s: AskSource, message: UUID) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            sourceLine(s)
            if let review = s.review {
                Button { reviewing = ReviewTarget(review: review, message: message) } label: {
                    Label(review.reviewed ? "Edit your \(review.name) list" : "Review places", systemImage: "checklist")
                        .font(Typography.sub).foregroundStyle(Theme.accent)
                }
                .buttonStyle(.plain)
                .padding(.leading, 36)
                .disabled(model.thinking)
            }
        }
    }

    private func sourceLine(_ s: AskSource) -> some View {
        HStack(spacing: 10) {
            Image(systemName: s.icon).font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.muted)
                .frame(width: 26, height: 26).background(Theme.fill, in: .circle)
            VStack(alignment: .leading, spacing: 1) {
                Text(s.title).font(Typography.sub).foregroundStyle(Theme.ink).lineLimit(1)
                Text(s.detail).font(Typography.tiny).foregroundStyle(Theme.muted).lineLimit(1)
                if let note = s.note {
                    Text(note).font(Typography.tiny).foregroundStyle(Theme.muted).lineLimit(2)
                }
            }
            Spacer(minLength: 8)
            if let v = s.value {
                Text(v).font(Typography.sub).foregroundStyle(Theme.ink).monospacedDigit().lineLimit(1)
            }
        }
        .accessibilityElement(children: .combine)
    }

    private func exchange(_ m: AskMessage) -> some View {
        VStack(alignment: .trailing, spacing: 10) {
            Text(m.question)
                .font(Typography.body).foregroundStyle(Theme.ink)
                .padding(.horizontal, 14).padding(.vertical, 10)
                .background(Theme.accentSoft, in: .rect(cornerRadius: 16))
                .frame(maxWidth: 320, alignment: .trailing)
            if m.stopped {
                Text("Stopped").font(Typography.tiny).foregroundStyle(Theme.muted)
            }
            if !m.answer.isEmpty {
                VStack(alignment: .leading, spacing: 10) {
                    if let note = m.note {
                        Label(note, systemImage: "exclamationmark.circle")
                            .font(Typography.tiny).foregroundStyle(Theme.muted)
                    }
                    AskAnswerText(text: m.answer)
                    ForEach(m.charts) { AskChartView(chart: $0) }
                    ForEach(m.exports ?? []) { AskExportCard(export: $0) }
                    if !m.sources.isEmpty {
                        Divider().overlay(Theme.line)
                        VStack(alignment: .leading, spacing: 8) {
                            ForEach(Array(m.sources.enumerated()), id: \.offset) { _, s in sourceRow(s, message: m.id) }
                        }
                    }
                    if let by = m.answeredBy {
                        Text("Answered by \(by) on this Mac").font(Typography.tiny).foregroundStyle(Theme.muted)
                    }
                    if !m.followUps.isEmpty {
                        VStack(alignment: .leading, spacing: 6) {
                            ForEach(m.followUps, id: \.self) { s in
                                Button { send(s) } label: {
                                    Text(s).font(Typography.sub).foregroundStyle(Theme.accent)
                                        .multilineTextAlignment(.leading)
                                        .padding(.horizontal, 12).padding(.vertical, 8)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                        .background(Theme.accentSoft, in: .rect(cornerRadius: 12))
                                }
                                .buttonStyle(.plain)
                                .disabled(model.thinking)
                            }
                        }
                    }
                }
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Theme.card, in: .rect(cornerRadius: 16))
                .overlay(RoundedRectangle(cornerRadius: 16).stroke(Theme.ink.opacity(0.05)))
            }
        }
        .frame(maxWidth: .infinity, alignment: .trailing)
    }

    private var inputBar: some View {
        HStack(spacing: 10) {
            TextField("Ask about your money", text: $draft, axis: .vertical)
                .lineLimit(1...3)
                .focused($focused)
                .submitLabel(.send)
                .onSubmit { send(draft) }
                .padding(.horizontal, 14).padding(.vertical, 10)
                .textFieldStyle(.plain)
                .background(Theme.card, in: .rect(cornerRadius: 20))
                .overlay(RoundedRectangle(cornerRadius: 20).stroke(Theme.line))
            Button { send(draft) } label: {
                Image(systemName: "arrow.up").font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(.white).frame(width: 40, height: 40)
                    .background(canSend ? Theme.accent : Theme.control, in: .circle)
            }
            .disabled(!canSend)
            .accessibilityLabel("Send")
        }
        .padding(.horizontal, 16).padding(.vertical, 10)
        .background(Theme.page)
    }

    private var canSend: Bool { !draft.trimmingCharacters(in: .whitespaces).isEmpty && !model.thinking }

    private func send(_ text: String) {
        let q = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty, !model.thinking else { return }
        draft = ""
        let insights = app.insights, version = app.insightsVersion, matcher = app.merchantMatcher
        let local = app.ollama.asker(.ask), history = app.askHistory
        Task { await model.ask(q, insights: insights, version: version, matcher: matcher, local: local, history: history) }
    }
}

#if DEBUG
extension AskChatView {
    /// `-askQuestion 1,2` (1 to 4) auto-sends suggestions, for simulator screenshots.
    static var debugQuestionIndexes: [Int] {
        let a = ProcessInfo.processInfo.arguments
        guard let i = a.firstIndex(of: "-askQuestion"), i + 1 < a.count else { return [] }
        return a[i + 1].split(separator: ",").compactMap { Int($0) }
    }
}
#endif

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
