import MoneyCore
import SwiftUI

/// Ask's third step: the question, whose green words open their lists, and its answer, worked out again at once
/// whenever a word changes. An answer by a list of places names them and offers Check places.
struct AskAnswerView: View {
    let kind: QuestionKind
    let questions: Questions
    /// Bumps when `questions` is built again (new numbers, a list changed), so the answer is worked out again.
    let version: Int
    @Binding var reading: Reading
    var close: (() -> Void)?
    /// A typed question's answer: says it's the question that was answered, and where to tap to fix a misread.
    var answering = false
    /// What the way back is called, when it isn't the question's topic (Topics, for a typed question).
    var backTitle: String?
    var back: () -> Void
    /// A place list was saved or forgotten.
    var listsChanged: () -> Void

    enum Outcome {
        case working
        case unanswered
        case answered(QuestionAnswer)
    }

    struct Picking: Identifiable {
        let slot: BlankSlot
        var id: String { slot.rawValue }
    }

    @State private var outcome: Outcome = .working
    /// The blank whose list is open.
    @State private var picking: Picking?
    /// The place list open in Check places.
    @State private var reviewing: AskReview?
    @ScaledMetric(relativeTo: .body) private var scale: CGFloat = 1

    private struct Job: Hashable {
        var version: Int
        var kind: String
        var reading: Reading
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 8) {
                    AskBackButton(title: backTitle ?? kind.topic.title, action: back)
                    Spacer(minLength: 0)
                    if let close { AskCloseButton(action: close) }
                }
                question
                answer
            }
            .padding(.horizontal, 20).padding(.top, 14).padding(.bottom, 24)
            .sheet(item: $reviewing) { review in
                PlaceListView(review: review) { listsChanged() }
                    .macSheet(width: 520, height: 640)
            }
        }
        #if os(iOS)
        .sheet(item: $picking) { p in picker(p.slot) }
        #endif
        .task(id: Job(version: version, kind: kind.id, reading: reading)) {
            outcome = .working
            let a = await questions.answer(kind, reading)
            guard !Task.isCancelled else { return }
            outcome = a.map { Outcome.answered($0) } ?? .unanswered
        }
    }

    // MARK: The question

    private var sentenceSize: CGFloat { (Device.isMac ? 17 : 21) * scale }

    private var question: some View {
        let parts = questions.sentence(kind, reading)
        let blanks = parts.compactMap { part -> Blank? in if case .blank(let b) = part { b } else { nil } }
        return VStack(alignment: .leading, spacing: 8) {
            if answering {
                Text("Answering:")
                    .askFont(12, mac: 11.5)
                    .foregroundStyle(Theme.muted)
            }
            SentenceFlow(spacing: sentenceSize * 0.27, lineSpacing: 6) {
                ForEach(Self.pieces(parts)) { piece in
                    HStack(alignment: .firstTextBaseline, spacing: 0) {
                        ForEach(piece.tokens) { token in
                            if let b = token.blank { blankButton(b) } else { Text(token.text) }
                        }
                    }
                }
            }
            .font(.system(size: sentenceSize))
            .foregroundStyle(Theme.ink)
            // VoiceOver reads the question whole, then each green word as a button.
            .accessibilityRepresentation {
                VStack(alignment: .leading) {
                    Text(Self.plain(parts)).accessibilityAddTraits(.isHeader)
                    ForEach(blanks, id: \.slot) { b in
                        Button("\(BlankPicker.title(b.slot, kind)): \(b.text), change") { picking = Picking(slot: b.slot) }
                    }
                }
            }
            if !blanks.isEmpty {
                Text(answering ? "Not what you asked? \(Device.Tap) a green word to change it."
                               : "\(Device.Tap) a green word to change it.")
                    .askFont(12, mac: 11.5)
                    .foregroundStyle(Theme.muted)
            }
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.card, in: .rect(cornerRadius: Theme.cardRadius))
        .overlay(RoundedRectangle(cornerRadius: Theme.cardRadius).stroke(Theme.line))
    }

    private func blankButton(_ b: Blank) -> some View {
        Button { picking = Picking(slot: b.slot) } label: {
            Text(b.text)
                .fontWeight(.semibold)
                .foregroundStyle(Theme.accent)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 6).padding(.vertical, 3)
                .background(Theme.accentSoft, in: UnevenRoundedRectangle(topLeadingRadius: 6, topTrailingRadius: 6))
                .overlay(alignment: .bottom) { Rectangle().fill(Theme.accent).frame(height: 2) }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        #if os(macOS)
        .popover(isPresented: Binding(get: { picking?.slot == b.slot },
                                      set: { if !$0, picking?.slot == b.slot { picking = nil } }),
                 arrowEdge: .bottom) {
            picker(b.slot)
        }
        #endif
    }

    private func picker(_ slot: BlankSlot) -> some View {
        BlankPicker(kind: kind, slot: slot, questions: questions, reading: reading) { value in
            reading = questions.setting(reading, slot, to: value, in: kind)
            picking = nil
        } close: {
            picking = nil
        }
    }

    // MARK: The answer

    private var answer: some View {
        VStack(alignment: .leading, spacing: 12) {
            switch outcome {
            case .working:
                LoadingRow(text: "Looking at your numbers")
            case .unanswered:
                // Why, when it's something the person can see to (no paycheck found yet).
                Text(questions.unansweredLine(kind) ?? "This question can't be answered with your data.")
                    .font(.system(size: (Device.isMac ? 14 : 17) * scale))
                    .foregroundStyle(Theme.ink)
                    .fixedSize(horizontal: false, vertical: true)
            case .answered(let a):
                AskAnswerText(text: a.text, font: .system(size: (Device.isMac ? 14 : 17) * scale))
                if let chart = a.chart { AskChartView(chart: chart) }
                ForEach(a.places, id: \.review.phrase) { p in places(p, named: a.places.count > 1) }
            }
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.card, in: .rect(cornerRadius: Theme.cardRadius))
        .overlay(RoundedRectangle(cornerRadius: Theme.cardRadius).stroke(Theme.line))
    }

    /// Check places for a list the answer counted, and whether the person has checked it (saved it as theirs).
    private func places(_ p: PlacesUsed, named: Bool) -> some View {
        HStack(spacing: 10) {
            Button { reviewing = p.review } label: {
                Label(named ? "Check places for \(BlankPicker.capitalized(p.title))" : "Check places", systemImage: "checklist")
                    .askFont(15, mac: 13, weight: .semibold)
                    .foregroundStyle(Theme.accent)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(minHeight: Device.isMac ? 24 : 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            Spacer(minLength: 8)
            if p.checked { StatusTag(text: "Checked", tone: .good) }
        }
    }

    // MARK: Words and blanks

    /// What goes on the question's lines: a word, or a green word, with any punctuation that follows it with no
    /// space ("month?") kept on the same line.
    struct Piece: Identifiable {
        var id: Int
        var tokens: [Token]
    }

    struct Token: Identifiable {
        var id: Int
        var text: String
        var blank: Blank?
    }

    static func pieces(_ parts: [SentencePart]) -> [Piece] {
        var out: [Piece] = []
        var count = 0
        var spaced = true
        func add(_ text: String, _ blank: Blank?) {
            let token = Token(id: count, text: text, blank: blank)
            count += 1
            if spaced || out.isEmpty { out.append(Piece(id: out.count, tokens: [token])) } else { out[out.count - 1].tokens.append(token) }
            spaced = false
        }
        for part in parts {
            switch part {
            case .blank(let b): add(b.text, b)
            case .words(let w):
                var word = ""
                for ch in w {
                    if ch.isWhitespace {
                        if !word.isEmpty { add(word, nil); word = "" }
                        spaced = true
                    } else {
                        word.append(ch)
                    }
                }
                if !word.isEmpty { add(word, nil) }
            }
        }
        return out
    }

    /// The question as plain words, as Siri and `finances ask` say it too.
    static func plain(_ parts: [SentencePart]) -> String { SentencePart.plain(parts) }
}

/// Words and green words that wrap like a line of text: each piece goes on the line if it fits, else starts the
/// next, and the pieces on a line share a baseline. A piece wider than the line gets the line's width, so a long
/// green word wraps inside itself.
struct SentenceFlow: Layout {
    var spacing: CGFloat
    var lineSpacing: CGFloat

    private struct Placed {
        var origin: CGPoint
        var size: CGSize
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        arrange(proposal.width ?? .infinity, subviews).size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let r = arrange(bounds.width, subviews)
        for (view, p) in zip(subviews, r.placed) {
            view.place(at: CGPoint(x: bounds.minX + p.origin.x, y: bounds.minY + p.origin.y), proposal: ProposedViewSize(p.size))
        }
    }

    private func arrange(_ width: CGFloat, _ subviews: Subviews) -> (size: CGSize, placed: [Placed]) {
        var placed: [Placed] = []
        var baselines: [CGFloat] = []
        var lines: [[Int]] = [[]]
        var x: CGFloat = 0, widest: CGFloat = 0
        for (i, view) in subviews.enumerated() {
            var size = view.sizeThatFits(.unspecified)
            if size.width > width { size = view.sizeThatFits(ProposedViewSize(width: width, height: nil)) }
            baselines.append(view.dimensions(in: ProposedViewSize(size))[VerticalAlignment.firstTextBaseline])
            if !lines[lines.count - 1].isEmpty {
                if x + spacing + size.width > width {
                    lines.append([])
                    x = 0
                } else {
                    x += spacing
                }
            }
            placed.append(Placed(origin: CGPoint(x: x, y: 0), size: size))
            lines[lines.count - 1].append(i)
            x += size.width
            widest = max(widest, x)
        }
        var y: CGFloat = 0
        for (n, line) in lines.enumerated() where !line.isEmpty {
            let ascent = line.map { baselines[$0] }.max() ?? 0
            let descent = line.map { placed[$0].size.height - baselines[$0] }.max() ?? 0
            for i in line { placed[i].origin.y = y + ascent - baselines[i] }
            y += ascent + descent + (n < lines.count - 1 ? lineSpacing : 0)
        }
        return (CGSize(width: width.isFinite ? width : widest, height: y), placed)
    }
}
