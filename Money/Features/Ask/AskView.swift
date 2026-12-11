import MoneyCore
import SwiftUI

struct AskView: View {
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
        // Starting or ending the demo: its chats and the real ones never mix.
        .onChange(of: app.isDemo) {
            model.reset()
            showingHistory = false
        }
        #if DEBUG
        .task {
            try? await Task.sleep(for: .seconds(5))
            for n in AskView.debugQuestionIndexes where (1...AskEngine.suggestions.count).contains(n) {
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
