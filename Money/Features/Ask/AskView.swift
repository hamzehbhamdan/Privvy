import FoundationModels
import MoneyCore
import SwiftUI

/// One question and its answer in the transcript.
struct AskMessage: Identifiable, Equatable {
    let id = UUID()
    var question: String
    var answer: String = ""
    var chips: [String] = []
    var charts: [AskChart] = []
    /// True when the answer was worked out directly from the numbers instead of by the model.
    var computedDirectly = false
    /// A greeting, thanks or similar, answered without the model. Left out of the recap a new session gets.
    var smallTalk = false
    /// Questions to tap next (after a greeting or "what can you do").
    var followUps: [String] = []
    var pending = true
}

@MainActor @Observable
final class AskModel {
    private(set) var messages: [AskMessage] = []
    private(set) var thinking = false

    private var session: LanguageModelSession?
    private var log = AskToolLog()
    private var exchangesInSession = 0
    /// The data version the session's tools were built from.
    private var sessionVersion = 0
    /// Start a fresh session after this many exchanges so the 4,096 token window never fills (spec 8.1, 8.4).
    static let maxExchangesPerSession = 6

    static let suggestions = [
        "How much did I spend on dining this month?",
        "What's due in the next week?",
        "How has my net worth changed this year?",
        "Am I on track with my budget?",
        "Chart my spending by month",
    ]

    func ask(_ raw: String, insights: Insights, version: Int = 0) async {
        let question = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !question.isEmpty, !thinking else { return }
        let message = AskMessage(question: question)
        let id = message.id
        let before = messages.last
        messages.append(message)
        thinking = true
        defer { thinking = false }
        let data = AskData(insights: insights)
        // A sync or edit since the session began means its tools hold old numbers: start over.
        if session != nil, version != sessionVersion { session = nil }
        sessionVersion = version

        // The chat can be cleared while the answer is being worked out; a result for a gone message is dropped.
        func update(_ change: (inout AskMessage) -> Void) {
            guard let i = messages.firstIndex(where: { $0.id == id }) else { return }
            change(&messages[i])
        }

        if let talk = SmallTalk.classify(question), !(talk == .acknowledgement && Self.asked(before)) {
            // "hi", "thanks", "what can you do": a reply of its own, never a figure from the last question.
            let asked = Set(messages.map(\.question))
            update {
                $0.answer = talk.reply
                $0.smallTalk = true
                $0.computedDirectly = true
                if talk.offersSuggestions { $0.followUps = Array(Self.suggestions.filter { !asked.contains($0) }.prefix(3)) }
            }
        } else if let r = AskFallback.chart(question, data: data), let chart = r.chart {
            // A plain chart request: draw it and describe it from the same numbers, so the words can't disagree.
            update {
                $0.answer = r.sentence
                $0.charts = [chart]
                $0.computedDirectly = true
            }
        } else if AIAvailability.isAvailable, let r = await askModel(question, data: data) {
            update {
                $0.answer = Self.repaired(r.text, results: r.results)
                $0.chips = r.results.filter { $0.chart == nil }.map(\.chip)
                $0.charts = Array(r.results.compactMap(\.chart).suffix(2))
            }
        } else if let r = AskFallback.answer(question, data: data) {
            update {
                $0.answer = r.text
                $0.chips = r.results.filter { $0.chart == nil }.map(\.chip)
                $0.charts = r.results.compactMap(\.chart)
                $0.computedDirectly = true
            }
        } else {
            update {
                $0.answer = AIAvailability.isAvailable
                    ? "I couldn't answer that just now. Try asking in a different way."
                    : AskFallback.help
            }
        }
        update { $0.pending = false }
    }

    /// True when that answer ended with a question, so "yes" or "no" is a reply to it.
    private static func asked(_ previous: AskMessage?) -> Bool {
        previous?.answer.trimmingCharacters(in: .whitespacesAndNewlines).hasSuffix("?") ?? false
    }

    /// A reply with no words in it (the model sometimes answers "- $82.98") becomes the tool's own sentence,
    /// which is built from the same numbers.
    static func repaired(_ text: String, results: [AskResult]) -> String {
        let words = text.split { !$0.isLetter }.filter { $0.count > 1 }
        let plain = results.filter { $0.chart == nil }
        guard words.count < 2, plain.count == 1 else { return text }
        return plain[0].sentence
    }

    func reset() {
        messages = []
        session = nil
        exchangesInSession = 0
    }

    // MARK: Model path

    private func askModel(_ question: String, data: AskData) async -> (text: String, results: [AskResult])? {
        for attempt in 0..<2 {
            if session == nil || exchangesInSession >= Self.maxExchangesPerSession || attempt > 0 {
                startSession(data: data)
            }
            _ = log.drain()
            log.question = question
            do {
                let response = try await session!.respond(to: question, options: GenerationOptions(temperature: 0.2))
                exchangesInSession += 1
                let results = log.drain()
                return (response.content, results)
            } catch let error as LanguageModelSession.GenerationError {
                if case .exceededContextWindowSize = error { session = nil; continue }
                return nil
            } catch {
                return nil
            }
        }
        return nil
    }

    private func startSession(data: AskData) {
        log = AskToolLog()
        // Carry a short recap of the last two exchanges into the new session.
        let recap = messages.dropLast().filter { !$0.answer.isEmpty && !$0.smallTalk }.suffix(2)
            .map { "Q: \($0.question) A: \($0.answer.prefix(160))" }.joined(separator: "\n")
        let today = data.today
        var text = """
        You answer questions about the user's personal finances using tools. Today is \(today.iso).
        Reply only to the newest message. Never repeat an earlier answer unless the user asks for it again. \
        If the newest message is small talk or isn't about money, reply in one short friendly sentence without \
        calling any tool, and say you can help with spending, budgets, bills, balances and net worth. \
        For questions about money, call a tool to get the numbers. Answer in 1 to 3 full sentences using only \
        numbers the tools return; a single number always goes in a sentence that says what it is. \
        When the answer names three or more items (merchants, categories, accounts, bills, transactions), \
        write one short lead sentence, then put each item on its own line starting with "- ". \
        Otherwise write a single short paragraph with no line breaks. Don't use bold, headings or tables. \
        Never add, subtract or estimate numbers yourself. If a question is outside the data, say so. \
        When the user asks to show, see, chart, plot, break down or compare spending, income, net worth or investments \
        over time or by category or merchant, call showChart, \
        then reply with one short sentence and don't repeat the chart's values. \
        Keep any caveat a tool states (for example, that investments are only tracked from a date). \
        Dates passed to tools are yyyy-mm-dd; months are yyyy-mm. "This month" means \(today.monthKey.firstDay.iso) to \(today.iso). \
        Spending categories: \(data.categoryNames).
        """
        if !recap.isEmpty { text += "\nEarlier in this chat:\n\(recap)" }
        let tools: [any Tool] = [
            SpendingTool(data: data, log: log), TopMerchantsTool(data: data, log: log),
            BudgetStatusTool(data: data, log: log), NetWorthTool(data: data, log: log),
            RecurringTool(data: data, log: log), AccountsTool(data: data, log: log),
            FindTransactionsTool(data: data, log: log), ShowChartTool(data: data, log: log),
        ]
        session = LanguageModelSession(tools: tools, instructions: text)
        exchangesInSession = 0
    }
}

struct AskView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @Environment(\.isPresented) private var isPresented
    @State private var model = AskModel()
    @State private var draft = ""
    @FocusState private var focused: Bool

    var body: some View {
        VStack(spacing: 0) {
            header
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        if let reason = AIAvailability.unavailableReason {
                            Callout {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(reason)
                                    Text("The questions below still work. Answers are worked out directly from your numbers on this device.")
                                }
                            }
                        }
                        if model.messages.isEmpty { suggestions }
                        ForEach(model.messages) { m in
                            exchange(m).id(m.id)
                        }
                        if model.thinking {
                            HStack(spacing: 8) {
                                ProgressView().controlSize(.small)
                                Text("Looking at your numbers").font(Typography.sub).foregroundStyle(Theme.muted)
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
            }
            inputBar
        }
        .background(Theme.page)
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
        #if DEBUG
        .task {
            try? await Task.sleep(for: .seconds(5))
            for n in AskView.debugQuestionIndexes where (1...AskModel.suggestions.count).contains(n) {
                while model.thinking { try? await Task.sleep(for: .milliseconds(100)) }
                await model.ask(AskModel.suggestions[n - 1], insights: app.insights, version: app.insightsVersion)
            }
            // `-askText "question|question"` sends free text, for simulator checks.
            let a = ProcessInfo.processInfo.arguments
            if let i = a.firstIndex(of: "-askText"), i + 1 < a.count {
                for q in a[i + 1].split(separator: "|") {
                    while model.thinking { try? await Task.sleep(for: .milliseconds(100)) }
                    await model.ask(String(q), insights: app.insights, version: app.insightsVersion)
                }
            }
        }
        #endif
    }

    private var header: some View {
        HStack {
            Text("Ask").font(Typography.title(30)).foregroundStyle(Theme.ink)
            Spacer()
            if !model.messages.isEmpty {
                Button("New chat") { model.reset() }
                    .font(Typography.sub).foregroundStyle(Theme.muted)
                    .disabled(model.thinking)
            }
            if isPresented {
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

    private var suggestions: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Try asking").font(Typography.tiny).foregroundStyle(Theme.muted)
            ForEach(AskModel.suggestions, id: \.self) { s in
                Button { send(s) } label: {
                    Text(s)
                        .font(Typography.body).foregroundStyle(Theme.ink)
                        .multilineTextAlignment(.leading)
                        .padding(.horizontal, 14).padding(.vertical, 11)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Theme.card, in: .rect(cornerRadius: 14))
                        .overlay(RoundedRectangle(cornerRadius: 14).stroke(Theme.line))
                }
                .buttonStyle(.plain)
            }
        }
    }

    private func exchange(_ m: AskMessage) -> some View {
        VStack(alignment: .trailing, spacing: 10) {
            Text(m.question)
                .font(Typography.body).foregroundStyle(Theme.ink)
                .padding(.horizontal, 14).padding(.vertical, 10)
                .background(Theme.accentSoft, in: .rect(cornerRadius: 16))
                .frame(maxWidth: 320, alignment: .trailing)
            if !m.answer.isEmpty {
                VStack(alignment: .leading, spacing: 10) {
                    AskAnswerText(text: m.answer)
                    ForEach(m.charts) { AskChartView(chart: $0) }
                    if !m.chips.isEmpty {
                        AskFlowLayout(spacing: 6) {
                            ForEach(Array(m.chips.enumerated()), id: \.offset) { _, c in
                                Text(c).font(Typography.tiny).foregroundStyle(Theme.muted)
                                    .padding(.horizontal, 10).padding(.vertical, 5)
                                    .background(Theme.fill, in: .capsule)
                            }
                        }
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
        let insights = app.insights, version = app.insightsVersion
        Task { await model.ask(q, insights: insights, version: version) }
    }
}

/// Wrapping row of small chips.
struct AskFlowLayout: Layout {
    var spacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        arrange(proposal.width ?? 300, subviews).size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let r = arrange(bounds.width, subviews)
        for (i, p) in r.origins.enumerated() {
            // Propose the measured (width-capped) size so a long chip wraps instead of running off the card.
            subviews[i].place(at: CGPoint(x: bounds.minX + p.x, y: bounds.minY + p.y), proposal: ProposedViewSize(r.sizes[i]))
        }
    }

    private func arrange(_ width: CGFloat, _ subviews: Subviews) -> (size: CGSize, origins: [CGPoint], sizes: [CGSize]) {
        var x: CGFloat = 0, y: CGFloat = 0, rowH: CGFloat = 0, maxW: CGFloat = 0
        var origins: [CGPoint] = []
        var sizes: [CGSize] = []
        for s in subviews {
            var sz = s.sizeThatFits(.init(width: width, height: nil))
            sz.width = min(sz.width, width)
            sizes.append(sz)
            if x > 0, x + sz.width > width { x = 0; y += rowH + spacing; rowH = 0 }
            origins.append(CGPoint(x: x, y: y))
            x += sz.width + spacing
            rowH = max(rowH, sz.height)
            maxW = max(maxW, x - spacing)
        }
        return (CGSize(width: maxW, height: y + rowH), origins, sizes)
    }
}

#if DEBUG
extension AskView {
    /// `-askQuestion 1,2` (1 to 4) auto-sends suggestions, for simulator screenshots.
    static var debugQuestionIndexes: [Int] {
        let a = ProcessInfo.processInfo.arguments
        guard let i = a.firstIndex(of: "-askQuestion"), i + 1 < a.count else { return [] }
        return a[i + 1].split(separator: ",").compactMap { Int($0) }
    }
}
#endif


/// An answer as paragraphs and bullet lines. Lines starting with "- ", "• ", "* " or "1. " become bullets (a lone one stays plain);
/// stray markdown bold is removed. Blank lines are dropped so spacing stays even.
struct AskAnswerText: View {
    let text: String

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
                    Text(t)
                case .bullet(let t):
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text("•").foregroundStyle(Theme.muted)
                        Text(t)
                    }
                }
            }
        }
        .font(Typography.body).foregroundStyle(Theme.ink)
        .fixedSize(horizontal: false, vertical: true)
    }
}
