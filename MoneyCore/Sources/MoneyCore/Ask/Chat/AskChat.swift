import Foundation

/// The conversation engine: each message plus where the conversation stands gives the next turn. Code decides every
/// turn, in this order: the open question's reply, small talk and out of scope, a follow-up to the question above, a
/// learned wording (so a learned wording never beats a change to the answer above), then typed Ask (guesses where it
/// isn't sure).
public struct AskChat: Sendable {
    /// The turn for a message, the state after it, a wording to learn (a guess was picked, or Yes to "How did I do?") and
    /// a wording to reject (No to it), for the caller to save.
    public typealias Reply = (ChatTurn, ChatState, learned: (normalized: String, kind: QuestionKind)?,
                              rejected: (normalized: String, kind: QuestionKind)?)

    let typed: TypedAsk
    let learned: LearnedWordings

    /// How sure the classifier must be of a kind for it to be offered as a guess.
    public static let guessFloor = 0.1
    /// The classifier sureness at which words that form a whole question (a question frame or a question word) count as
    /// a question of their own, not a change to the answer above. Chosen by measurement on followups-dev1; it is not
    /// tied to the level typed Ask answers at. Words that are only details are asked first ("Same question for ...?")
    /// whatever the classifier thinks.
    public static let ownQuestionSure = 0.8

    public init(typed: TypedAsk, learned: LearnedWordings) {
        self.typed = typed
        self.learned = learned
    }

    /// The turn for `input`, the state after it, and a wording to learn (a guess was picked) for the caller to save.
    public func reply(to input: ChatInput, state: ChatState) async -> Reply {
        switch input {
        case .words(let text, let nq):
            if let open = state.open, let pick = Self.named(nq, text, in: open) {
                return choose(pick, state: state)
            }
            // "no", "none" or "neither" to open guesses is "Something else", not small talk's acknowledgement.
            if case .guesses? = state.open, Self.noneWords.contains(Self.plain(nq)) { return await reply(to: .somethingElse, state: state) }
            // A typed yes or no to a follow-up check is the button, before small talk can take it.
            if case .confirmFollowUp? = state.open {
                let said = Self.plain(nq)
                if Self.yesWords.contains(said) { return await reply(to: .yes, state: state) }
                if Self.noWords.contains(said) { return await reply(to: .no, state: state) }
            }
            return await message(ChatWords(text: text, normalized: nq), state: state, skipFollowUp: false)
        case .pick(let i):
            guard let open = state.open else { return nothingOpen(state) }
            guard let pick = Self.choice(i, in: open) else { return somethingElse(state) }
            return choose(pick, state: state)
        case .yes:
            if case .confirmFollowUp(let kind, let r, let a, _)? = state.open {
                return finish(.answer(kind, r, a, asksHowDidIDo: false), state: state, pending: nil)
            }
            return state.open == nil ? nothingOpen(state) : somethingElse(state)
        case .no:
            if case .confirmFollowUp? = state.open, let words = state.pending {
                return await message(words, state: state, skipFollowUp: true)
            }
            return state.open == nil ? nothingOpen(state) : somethingElse(state)
        case .somethingElse:
            return state.open == nil ? nothingOpen(state) : somethingElse(state)
        case .feedback(let yes):
            guard let feedback = state.feedback else {
                var next = state
                next.feedback = nil
                return (.notMatched(again: false), next, learned: nil, rejected: nil)
            }
            return yes ? feedbackYes(feedback, state: state) : await feedbackNo(feedback, state: state)
        }
    }

    // MARK: "How did I do?"

    /// The words are right as the shown type: learned, under the rules of a picked guess. Nothing is asked again.
    private func feedbackYes(_ feedback: ChatFeedback, state: ChatState) -> Reply {
        let words = feedback.words
        let out = finish(.reply("Thanks, I'll remember that.", topics: false), state: state, pending: nil)
        let learn = Self.learnable(words) && !learned.isRejected(words.normalized, kind: feedback.kind)
            ? (words.normalized, feedback.kind) : nil
        return (out.0, out.1, learned: learn, rejected: nil)
    }

    /// The words are not the shown type: the other guesses (never that type), and the words remembered as not it.
    private func feedbackNo(_ feedback: ChatFeedback, state: ChatState) async -> Reply {
        let out = await withoutRejected(feedback.words, state: state, shown: feedback.kind)
        return (out.0, out.1, learned: nil, rejected: (feedback.words.normalized, feedback.kind))
    }

    /// Guesses for `words` that leave out `shown` and every type already rejected for them, with the usual "Something
    /// else" left to the view; with none left, the general "not sure" decline.
    private func withoutRejected(_ words: ChatWords, state: ChatState, shown: QuestionKind) async -> Reply {
        let nq = words.normalized
        let all = await typed.guesses(words.text, normalized: nq, floor: Self.guessFloor, offered: nil, limit: 8,
                                      excluding: learned.rejectedKinds(nq).union([shown.id]))
        // Every guess offered is at the floor, not only the first.
        let guesses = Array(all.filter { $0.confidence >= Self.guessFloor }.prefix(3))
        if !guesses.isEmpty { return finish(.guesses(guesses), state: state, pending: words) }
        return finish(.cantAnswer(lead: "I'm not sure which question that is.", suggested: typed.questions.declineParts(shown)),
                      state: state, pending: nil)
    }

    // MARK: The open question

    private static let yesWords: Set<String> = ["yes", "yeah", "yep", "sure", "ok", "okay", "y", plain(ChatTurn.confirmYes)]
    private static let noWords: Set<String> = ["no", "nope", "n", "new question", plain(ChatTurn.confirmNo)]

    private static let noneWords: Set<String> = ["no", "nope", "none", "neither", "none of these", "neither of these"]

    private enum Pick {
        case guess(ChatGuess)
        case choice(AskBack.Choice, QuestionKind)
    }

    private static func choice(_ i: Int, in open: ChatTurn) -> Pick? {
        switch open {
        case .guesses(let list): return list.indices.contains(i) ? .guess(list[i]) : nil
        case .askBack(let kind, let back): return back.choices.indices.contains(i) ? .choice(back.choices[i], kind) : nil
        default: return nil
        }
    }

    /// Words that are exactly a choice's label or a guess's sentence (case, spacing and end punctuation ignored).
    private static func named(_ nq: String, _ text: String, in open: ChatTurn) -> Pick? {
        let wanted = Set([plain(nq), plain(text)])
        switch open {
        case .guesses(let list):
            return list.first { wanted.contains(plain($0.sentence)) }.map { .guess($0) }
        case .askBack(let kind, let back):
            return back.choices.first { wanted.contains(plain($0.label)) }.map { .choice($0, kind) }
        default: return nil
        }
    }

    private static func plain(_ s: String) -> String {
        var t = s.lowercased().split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
        while let last = t.last, ".?!,;:".contains(last) { t.removeLast() }
        return t
    }

    private func choose(_ pick: Pick, state: ChatState) -> Reply {
        switch pick {
        case .guess(let g):
            let out = finish(.answer(g.kind, g.reading, g.answer, asksHowDidIDo: false), state: state, pending: nil)
            // Only words that stood alone are learned: not a follow-up's ("what about groceries"). Words typed after an
            // answer are learned too: the follow-up check runs before a learned wording, so a learned bare detail
            // still asks "Same question for ...?" when it is a change to the answer above.
            let learn = state.pending.flatMap { Self.learnable($0) && !learned.isRejected($0.normalized, kind: g.kind) ? ($0.normalized, g.kind) : nil }
            return (out.0, out.1, learned: learn, rejected: nil)
        case .choice(let c, let kind):
            return finish(.answer(kind, c.reading, c.answer, asksHowDidIDo: false), state: state, pending: nil)
        }
    }

    private static func learnable(_ words: ChatWords) -> Bool {
        let said = words.normalized.lowercased().trimmingCharacters(in: .whitespaces)
        return !Questions.followUpOpeners.contains { said.hasPrefix($0) }
    }

    private func somethingElse(_ state: ChatState) -> Reply {
        var next = state
        next.open = nil
        next.pending = nil
        next.above = nil
        next.missesInARow += 1
        return (.notMatched(again: state.missesInARow >= 1), next, learned: nil, rejected: nil)
    }

    /// A pick, yes, no or "something else" with nothing open: shouldn't happen.
    private func nothingOpen(_ state: ChatState) -> Reply {
        var next = state
        next.open = nil
        next.pending = nil
        return (.notMatched(again: false), next, learned: nil, rejected: nil)
    }

    // MARK: A new message

    private func message(_ words: ChatWords, state: ChatState, skipFollowUp: Bool) async -> Reply {
        let (text, nq) = (words.text, words.normalized)
        let qs = typed.questions
        // Small talk and out of scope.
        if let fixed = typed.fixedReply(text) { return finish(replyTurn(fixed, for: text), state: state, pending: nil) }
        // A change to the question above.
        if !skipFollowUp, let above = state.above {
            let best = await typed.ranked(text).first
            switch await qs.followUp(nq, after: above.kind, above.reading, best: best, floor: Self.ownQuestionSure) {
            case .followUp(let r):
                if let lead = qs.beforeData(above.kind, r, nq) { return finish(.cantAnswer(lead: lead, suggested: qs.declineParts(above.kind)), state: state, pending: nil) }
                // Words already said not to be this question are not answered as it again.
                if learned.isRejected(nq, kind: above.kind) { return await withoutRejected(words, state: state, shown: above.kind) }
                if let a = await qs.answer(above.kind, r) { return finish(.answer(above.kind, r, a, asksHowDidIDo: false), state: state, pending: nil) }
            case .confirm(let r):
                if let lead = qs.beforeData(above.kind, r, nq) { return finish(.cantAnswer(lead: lead, suggested: qs.declineParts(above.kind)), state: state, pending: nil) }
                if learned.isRejected(nq, kind: above.kind) { return await withoutRejected(words, state: state, shown: above.kind) }
                if let a = await qs.answer(above.kind, r) {
                    let question = confirmQuestion(above, r)
                    return finish(.confirmFollowUp(above.kind, r, a, question: question), state: state, pending: words)
                }
            case .newQuestion:
                break
            }
        }
        // A wording learned from a picked guess (after the follow-up check, which decides first when an answer is above).
        if let kind = learned.kind(for: nq), !learned.isRejected(nq, kind: kind) {
            switch await typed.attempt(kind, text, normalized: nq, fill: false) {
            case .answer(let r, let a): return finish(.answer(kind, r, a, asksHowDidIDo: false), state: state, pending: nil)
            case .askBack(let back, _, _): return finish(.askBack(kind, back), state: state, pending: nil)
            case .missing, .declined: break
            }
        }
        // Typed Ask.
        switch await typed.ask(text, normalized: nq) {
        case .reply(let s):
            return finish(replyTurn(s, for: text), state: state, pending: nil)
        case .answered(let k, let r, let a, let unsure):
            if learned.isRejected(nq, kind: k) { return await withoutRejected(words, state: state, shown: k) }
            // An unsure answer keeps its words, for the "How did I do?" row under it.
            return finish(.answer(k, r, a, asksHowDidIDo: unsure), state: state, pending: unsure ? words : nil)
        case .askBack(let k, let b):
            if learned.isRejected(nq, kind: k) { return await withoutRejected(words, state: state, shown: k) }
            return finish(.askBack(k, b), state: state, pending: nil)
        case .didYouMean(let k, _):
            let guesses = await typed.guesses(text, normalized: nq, floor: Self.guessFloor, offered: k, excluding: learned.rejectedKinds(nq))
            if !guesses.isEmpty { return finish(.guesses(guesses), state: state, pending: words) }
            return finish(.cantAnswer(lead: "I'm not sure which question that is.", suggested: qs.declineParts(k)), state: state, pending: nil)
        case .cantAnswer(_, let lead, let suggested):
            // Only the general decline gets guesses; a specific reason is an honest answer that guesses would undercut.
            if lead == TypedAsk.generalDecline {
                let guesses = await typed.guesses(text, normalized: nq, floor: Self.guessFloor, offered: nil, excluding: learned.rejectedKinds(nq))
                if !guesses.isEmpty { return finish(.guesses(guesses), state: state, pending: words) }
            }
            return finish(.cantAnswer(lead: lead, suggested: suggested), state: state, pending: nil)
        }
    }

    /// A fixed reply, with the topics shown under it exactly when the small talk behind it offers suggestions.
    private func replyTurn(_ reply: String, for text: String) -> ChatTurn {
        .reply(reply, topics: SmallTalk.classify(text)?.offersSuggestions == true)
    }

    /// "Same question for last month?": the blanks that differ from the question above.
    private func confirmQuestion(_ above: ChatAbove, _ r: Reading) -> String {
        let qs = typed.questions
        let was = qs.sentence(above.kind, above.reading).compactMap { part -> Blank? in
            if case .blank(let b) = part { return b } else { return nil }
        }
        let changed = qs.sentence(above.kind, r).compactMap { part -> String? in
            guard case .blank(let b) = part else { return nil }
            guard !was.contains(where: { $0.slot == b.slot && $0.text == b.text }) else { return nil }
            for lead in ["in ", "at ", "on ", "for "] where b.text.hasPrefix(lead) { return String(b.text.dropFirst(lead.count)) }
            return b.text
        }
        guard !changed.isEmpty else { return "Same question as above?" }
        return "Same question for " + changed.joined(separator: " and ") + "?"
    }

    // MARK: State

    /// The state after `turn`: an answer sets `above` and clears the misses, a can't-answer clears `above`, and only
    /// guesses, a question back or a follow-up check stay open.
    private func finish(_ turn: ChatTurn, state: ChatState, pending: ChatWords?) -> Reply {
        var next = state
        next.open = nil
        next.pending = nil
        next.feedback = nil
        switch turn {
        case .answer(let k, let r, _, let asks):
            next.above = ChatAbove(kind: k, reading: r)
            next.missesInARow = 0
            if asks, let pending { next.feedback = ChatFeedback(words: pending, kind: k) }
        case .confirmFollowUp:
            next.open = turn
            next.pending = pending
        case .guesses:
            next.above = nil
            next.open = turn
            next.pending = pending
        case .askBack:
            next.above = nil
            next.open = turn
        case .cantAnswer:
            next.above = nil
        case .reply:
            break
        case .notMatched:
            next.above = nil
        }
        return (turn, next, learned: nil, rejected: nil)
    }
}
