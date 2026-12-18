import MoneyCore
import SwiftUI

/// Ask: a conversation about the person's money. Type a question, or tap one of today's questions; code works out
/// every answer from their own numbers, and asks back, offers a few guesses or says why when it can't. Apple
/// Intelligence may add a short friendly line, never a figure. A sheet on iPhone; on the Mac, a panel beside the page.
struct AskView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @Environment(\.isPresented) private var isPresented

    /// A question as its topic lists it: its kind, its default choices and its sentence.
    struct Shown: Hashable {
        var kind: QuestionKind
        var reading: Reading
        var sentence: [SentencePart]
    }

    /// "Something else", the last button under guesses.
    static let somethingElse = "Something else"

    @State private var questions: Questions?
    /// Bumps each time `questions` is built again, so the answers are worked out again.
    @State private var version = 0
    /// Each topic's questions that this person's data can answer. Nil while they're being worked out.
    @State private var shown: [QuestionTopic: [Shown]]?
    /// Bumps when a place list is saved or forgotten.
    @State private var listChanges = 0
    /// The demo's conversations: in memory while the demo runs, never written.
    @State private var demoStore = AskChatStore(file: nil)
    /// The conversation open now. A new one isn't stored until its first message.
    @State private var conversationID = UUID()
    @State private var opened = false
    /// Where the conversation stands: the answer just above, and what's open.
    @State private var chat = ChatState()
    /// Each answer's question as read, by message. Changing a green word changes it and answers again in place.
    @State private var cards: [UUID: ChatAbove] = [:]
    /// The questions a can't-answer suggested, by message.
    @State private var suggested: [UUID: [QuestionKind]] = [:]
    /// The reply whose buttons work: the latest, while it's open.
    @State private var liveID: UUID?
    /// The answer `chat.above` came from: the one card whose green words can change (a follow-up builds on it).
    @State private var aboveID: UUID?
    /// The topic opened from the suggestions.
    @State private var topic: QuestionTopic?
    @State private var text = ""
    @State private var busy = false
    @State private var showList = false
    @FocusState private var focused: Bool

    private struct BuildKey: Hashable {
        var insights: Int
        var demo: Bool
        var lists: Int
    }

    private var store: AskChatStore { app.isDemo ? demoStore : app.askChats }
    private var messages: [AskChatMessage] { store.conversation(conversationID)?.messages ?? [] }
    /// The latest message from the app: the only answer whose "How did I do?" row shows.
    private var latestAppID: UUID? { messages.last(where: { $0.from == .app })?.id }

    var body: some View {
        VStack(spacing: 0) {
            header
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        if messages.isEmpty { welcome.id("top") }
                        ForEach(messages) { m in
                            ChatMessageView(message: m, card: cardBinding(m), questions: questions, version: version,
                                            live: m.id == liveID && !busy, editable: m.id == aboveID,
                                            feedbackEnabled: !busy, showsFeedback: m.id == latestAppID && m.askedWords != nil, tap: { tap($0, on: m) },
                                            feedback: { feedback($0, on: m) }, listsChanged: {
                                listChanges += 1
                            })
                            .id(m.id)
                            .task(id: version) { await reread(m) }
                        }
                        // Topics to pick from: under a reply that matched nothing, and under one that offers them.
                        if let last = messages.last, last.id == liveID, !busy, Self.showsTopics(last) {
                            suggestions
                        }
                        if busy {
                            LoadingRow(text: "Looking at your numbers").id("busy")
                        }
                        Color.clear.frame(height: 1).id("end")
                    }
                    .padding(.horizontal, 20).padding(.top, 8).padding(.bottom, 16)
                }
                .scrollDismissesKeyboard(.interactively)
                .onChange(of: messages.count) { withAnimation { proxy.scrollTo("end", anchor: .bottom) } }
                .onChange(of: busy) { withAnimation { proxy.scrollTo("end", anchor: .bottom) } }
                // An empty conversation opens at its top (the welcome can be taller than the screen); a chat at its end.
                .onChange(of: conversationID) {
                    if messages.isEmpty { proxy.scrollTo("top", anchor: .top) } else { proxy.scrollTo("end", anchor: .bottom) }
                }
            }
            if app.typingAvailable { field }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(Theme.page)
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
        #if os(iOS)
        .sheet(isPresented: $showList) { list.presentationDetents([.medium, .large]) }
        #endif
        // Built when Ask opens, again on new numbers (a sync, an edit, the demo starting) and after a list changes.
        .task(id: BuildKey(insights: app.insightsVersion, demo: app.isDemo, lists: listChanges)) { await build() }
        // Starting or ending the demo: its numbers, lists and conversations and the real ones never mix.
        .onChange(of: app.isDemo) {
            questions = nil
            shown = nil
            demoStore = AskChatStore(file: nil)
            opened = false
            open(UUID())
        }
        // Every conversation went at once (Settings): nothing on screen builds on one of them.
        .onChange(of: store.generation) { open(UUID()) }
        // The open one was deleted on the other device (sync): anything said next starts a new one, never into a
        // conversation that's gone.
        .onChange(of: store.isDeleted(conversationID)) { _, gone in if gone { open(UUID()) } }
    }

    /// A message the topics show under: one that matched nothing, or a reply that offers them ("What can you do?").
    static func showsTopics(_ m: AskChatMessage) -> Bool {
        m.from == .app && (m.turn == "notMatched" || m.turn == "replyTopics")
    }

    // MARK: Header, welcome, field

    private var header: some View {
        HStack(spacing: 10) {
            Button { showList = true } label: {
                Image(systemName: "list.bullet")
                    .font(.system(size: Device.isMac ? 14 : 17, weight: .medium))
                    .foregroundStyle(Theme.accent)
                    .frame(width: Device.isMac ? 28 : 40, height: Device.isMac ? 28 : 40)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(busy)
            .accessibilityLabel("Conversations")
            #if os(macOS)
            .popover(isPresented: $showList, arrowEdge: .bottom) { list.frame(width: 300, height: 420) }
            #endif
            Spacer(minLength: 0)
            Text("Ask")
                .askFont(17, mac: 14, weight: .semibold)
                .foregroundStyle(Theme.ink)
                .accessibilityAddTraits(.isHeader)
            Spacer(minLength: 0)
            Button { open(UUID()) } label: {
                Image(systemName: "square.and.pencil")
                    .font(.system(size: Device.isMac ? 14 : 17, weight: .medium))
                    .foregroundStyle(Theme.accent)
                    .frame(width: Device.isMac ? 28 : 40, height: Device.isMac ? 28 : 40)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(busy || messages.isEmpty)
            .accessibilityLabel("New conversation")
            if let close { AskCloseButton(action: close) }
        }
        .padding(.horizontal, 14).padding(.top, Device.isMac ? 8 : 12).padding(.bottom, 4)
    }

    private var list: some View {
        ConversationListView(store: store, current: conversationID) { open($0) } new: {
            open(UUID())
        } delete: { id in
            store.delete(id)
            if id == conversationID { open(UUID()) }
        }
    }

    /// An empty conversation: what Ask is for, and the field below. The topics wait until a reply offers them (one that
    /// matched nothing, "Something else", "What can you do?"), unless typed questions can't be read here at all: then
    /// they're the only way to ask, so they show at once.
    private var welcome: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                Text("What would you like to know?")
                    .askFont(26, mac: 21, weight: .medium, design: .serif)
                    .foregroundStyle(Theme.ink)
                Text(app.typingAvailable ? "Ask about your money in your own words." : "Pick a question.")
                    .askFont(15, mac: 13.5)
                    .foregroundStyle(Theme.muted)
            }
            LanguageAssetCard(typingAvailable: app.typingAvailable)
            if !app.typingAvailable { suggestions }
            Text("Every answer is worked out on this \(Device.model) from your own numbers. Conversations stay on your own devices until you delete them.")
                .askFont(12, mac: 11.5)
                .foregroundStyle(Theme.muted)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.top, 8)
        .task { LanguageAsset.shared.refresh() }
    }

    /// Today's topics, or one topic's questions.
    @ViewBuilder private var suggestions: some View {
        if let topic {
            AskQuestionsView(topic: topic, questions: shown?[topic] ?? []) { self.topic = nil } open: { ask($0) }
        } else {
            AskTopicsView(shown: shown) { topic = $0 }
        }
    }

    private var canSend: Bool { !busy && questions != nil && !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    private var field: some View {
        HStack(spacing: 8) {
            TextField("Ask about your money", text: $text)
                .askFont(15, mac: 13.5)
                .focused($focused)
                .submitLabel(.send)
                // The keyboard stays up after a send, ready for a follow-up.
                .onSubmit {
                    if canSend { send() }
                    focused = true
                }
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
        .padding(.horizontal, 16).padding(.vertical, 10)
        .background(Theme.page)
        .overlay(alignment: .top) { Divider().overlay(Theme.line) }
    }

    // MARK: Conversations

    /// Opens conversation `id` (a new one when it isn't stored). Nothing open carries over; the answer just above is
    /// read again from its sentence, so a follow-up can build on it.
    private func open(_ id: UUID) {
        conversationID = id
        chat = ChatState()
        cards = [:]
        suggested = [:]
        liveID = nil
        aboveID = nil
        topic = nil
        if let last = store.conversation(id)?.messages.last, last.from == .app, last.turn == "answer", let questions {
            Task {
                guard let above = await questions.above(from: last), conversationID == id else { return }
                cards[last.id] = above
                chat.above = above
                aboveID = last.id
            }
        }
    }

    /// Reads an old answer's sentence again, so its card shows (on today's numbers).
    private func reread(_ m: AskChatMessage) async {
        guard m.from == .app, m.turn == "answer", cards[m.id] == nil, let questions,
              let above = await questions.above(from: m) else { return }
        cards[m.id] = above
    }

    private func cardBinding(_ m: AskChatMessage) -> Binding<ChatAbove>? {
        guard m.turn == "answer", let now = cards[m.id] else { return nil }
        let id = conversationID
        return Binding {
            cards[m.id] ?? now
        } set: { new in
            cards[m.id] = new
            if let questions {
                store.update(m.id, in: id) { $0.sentence = SentencePart.plain(questions.sentence(new.kind, new.reading)) }
            }
            // The answer a follow-up builds on changed: it builds on it as it is now. A "Same question for...?" check
            // still open was for the question as it was, so it closes.
            if m.id == aboveID {
                chat.above = new
                if case .confirmFollowUp = chat.open {
                    chat.open = nil
                    chat.pending = nil
                    liveID = nil
                }
            }
        }
    }

    // MARK: Asking

    /// The person's words, as a message in the conversation.
    private func say(_ words: String) {
        if store.isDeleted(conversationID) { open(UUID()) }
        store.append(AskChatMessage(from: .person, at: Date(), text: words, turn: "person"), to: conversationID)
    }

    private func send() {
        let words = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !words.isEmpty, !busy, let questions else { return }
        text = ""
        topic = nil
        say(words)
        reply(to: .words(words, normalized: AskTyping.normalized(words, questions)), words: words)
    }

    /// A button under reply `m`: a guess, Something else, an answer to a question back, Yes or No, or a question
    /// suggested instead.
    private func tap(_ i: Int, on m: AskChatMessage) {
        guard !busy, m.id == liveID, m.choices.indices.contains(i) else { return }
        let label = m.choices[i]
        switch m.turn {
        case "guesses":
            say(label)
            reply(to: i == m.choices.count - 1 ? .somethingElse : .pick(i), words: label)
        case "askBack":
            say(label)
            reply(to: .pick(i), words: label)
        case "confirm":
            say(label)
            reply(to: i == 0 ? .yes : .no, words: label)
        case "cantAnswer":
            guard let kinds = suggested[m.id], kinds.indices.contains(i), let questions else { return }
            let kind = kinds[i]
            Task {
                guard let r = await questions.defaultReading(kind) else { return }
                ask(Shown(kind: kind, reading: r, sentence: questions.sentence(kind, r)))
            }
        default:
            break
        }
    }

    /// Yes or No under answer `m` ("How did I do?"): asked once, so the row goes for good (stored). The row is only on
    /// the latest answer. The words are the ones the engine kept with it (the live state's, as they are) or, after the
    /// conversation was reopened, the ones stored on the answer: never the nearest message above, which can be a
    /// button's label.
    private func feedback(_ yes: Bool, on m: AskChatMessage) {
        guard !busy, m.asksHowDidIDo, m.id == latestAppID, let questions, let kindID = m.kindID,
              let kind = QuestionKind.named(kindID), let asked = m.askedWords else { return }
        store.update(m.id, in: conversationID) { $0.asksHowDidIDo = false }
        if m.id != liveID || chat.feedback == nil {
            chat.feedback = ChatFeedback(words: ChatWords(text: asked, normalized: AskTyping.normalized(asked, questions)), kind: kind)
        }
        reply(to: .feedback(yes), words: asked)
    }

    /// The engine's turn for `input`, added to the conversation. Code decides; the friendly line comes after.
    private func reply(to input: ChatInput, words: String) {
        guard let questions else { return }
        busy = true
        liveID = nil
        let id = conversationID
        let store = store
        let state = chat
        Task {
            let setup = await KindModels.shared.current()
            let typed = KindModels.typedAsk(setup, questions, model: AppleQuestionModel(), apple: AIAvailability.isAvailable)
            let (turn, next, learned, rejected) = await AskChat(typed: typed, learned: store.learned).reply(to: input, state: state)
            if let learned { store.learn(learned.normalized, kind: learned.kind, in: id) }
            if let rejected { store.reject(rejected.normalized, kind: rejected.kind, in: id) }
            var m = Self.message(for: turn, questions)
            // The words an unsure answer asks about stay on it, for its row.
            if m.asksHowDidIDo { m.askedWords = next.feedback?.words.text }
            store.append(m, to: id)
            busy = false
            // Gone (deleted while it was worked out): nothing on screen builds on it.
            guard conversationID == id, store.conversation(id) != nil else { return }
            chat = next
            if case .answer = turn { aboveID = m.id } else if next.above == nil { aboveID = nil }
            switch turn {
            case .answer(let kind, let r, _, _): cards[m.id] = ChatAbove(kind: kind, reading: r)
            case .cantAnswer(_, let kinds): suggested[m.id] = kinds
            default: break
            }
            liveID = m.id
            friendly(m, words: words, in: id)
        }
    }

    /// A question tapped from the suggestions: asked as if typed, and answered at once.
    private func ask(_ s: Shown) {
        guard !busy, let questions else { return }
        topic = nil
        say(SentencePart.plain(s.sentence))
        busy = true
        liveID = nil
        let id = conversationID
        let store = store
        Task {
            let a = await questions.answer(s.kind, s.reading)
            let text = a?.text ?? questions.unansweredLine(s.kind) ?? "This question can't be answered with your data."
            let m = AskChatMessage(from: .app, at: Date(), text: text, turn: "answer", kindID: s.kind.id,
                                   sentence: SentencePart.plain(s.sentence))
            store.append(m, to: id)
            busy = false
            // Gone (deleted while it was worked out): nothing on screen builds on it.
            guard conversationID == id, store.conversation(id) != nil else { return }
            cards[m.id] = ChatAbove(kind: s.kind, reading: s.reading)
            chat = ChatState(above: a == nil ? nil : ChatAbove(kind: s.kind, reading: s.reading))
            aboveID = a == nil ? nil : m.id
            liveID = m.id
        }
    }

    /// Apple Intelligence's short line before code's message, kept only if it passes `ChatLine`'s checks within the
    /// deadline. Not on answers (the card speaks) or fixed replies.
    private func friendly(_ m: AskChatMessage, words: String, in id: UUID) {
        guard AIAvailability.isAvailable, ["guesses", "askBack", "cantAnswer"].contains(m.turn),
              let questions else { return }
        let names = Set(TypoFixer.fullNames(questions))
        let store = store
        Task {
            guard let line = await ChatLine.friendly(AppleChatPhrasing(), turn: m.turn, message: m.text, words: words,
                                                     names: names) else { return }
            store.update(m.id, in: id) { $0.line = line }
        }
    }

    /// The stored message for an engine turn: code's words, the question an answer was read as, and the buttons'
    /// labels.
    static func message(for turn: ChatTurn, _ qs: Questions) -> AskChatMessage {
        let now = Date()
        switch turn {
        case .answer(let kind, let r, let a, let asks):
            return AskChatMessage(from: .app, at: now, text: a.text, turn: "answer", kindID: kind.id,
                                  sentence: SentencePart.plain(qs.sentence(kind, r)), asksHowDidIDo: asks)
        case .askBack(let kind, let back):
            return AskChatMessage(from: .app, at: now, text: back.question, turn: "askBack", kindID: kind.id,
                                  choices: back.choices.map(\.label))
        case .guesses(let list):
            return AskChatMessage(from: .app, at: now, text: turn.message, turn: "guesses",
                                  choices: list.map(\.sentence) + [somethingElse])
        case .confirmFollowUp(let kind, let r, _, let question):
            return AskChatMessage(from: .app, at: now, text: question, turn: "confirm", kindID: kind.id,
                                  sentence: SentencePart.plain(qs.sentence(kind, r)),
                                  choices: [ChatTurn.confirmYes, ChatTurn.confirmNo])
        case .cantAnswer(let lead, let kinds):
            return AskChatMessage(from: .app, at: now, text: lead, turn: "cantAnswer", choices: kinds.map(\.suggestion))
        case .reply(let words, let topics):
            // "What can you do?": the topics follow it (`showsTopics`).
            return AskChatMessage(from: .app, at: now, text: words, turn: topics ? "replyTopics" : "reply")
        case .notMatched:
            return AskChatMessage(from: .app, at: now, text: turn.message, turn: "notMatched")
        }
    }

    /// On iPhone, Ask is a sheet with a close button. On the Mac it's a panel the toolbar's sparkles button closes.
    private var close: (() -> Void)? {
        isPresented && !Device.isMac ? { dismiss() } : nil
    }

    /// The questions on the numbers as they are now. Each answer keeps its choices, taken again from the new lists, so
    /// it's worked out from the new numbers (a balance as it is now, not as it was).
    private func build() async {
        let q = await app.questions()
        guard !Task.isCancelled else { return }
        cards = cards.mapValues { ChatAbove(kind: $0.kind, reading: Self.refreshed($0.reading, $0.kind, in: q)) }
        if let above = chat.above { chat.above = ChatAbove(kind: above.kind, reading: Self.refreshed(above.reading, above.kind, in: q)) }
        questions = q
        version += 1
        if !opened {
            opened = true
            open(store.conversations.first?.id ?? UUID())
        }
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
