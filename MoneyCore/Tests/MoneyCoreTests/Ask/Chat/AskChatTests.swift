import Testing
import Foundation
@testable import MoneyCore

/// `AskChat.reply`: the turn each message gets, in the spec's order.
@Suite struct AskChatTests {
    static let spend = "how much at greenleaf this month"

    static func typed(_ list: [KindGuess]) async throws -> TypedAsk {
        TypedAsk(questions: try await QuestionReadingTests.questions(), model: FakeModel(kind: nil),
                 classifier: FakeRanked(list: list), mode: .classifierCutoff(0.8))
    }

    static func chat(_ list: [KindGuess], learned: LearnedWordings = LearnedWordings()) async throws -> AskChat {
        AskChat(typed: try await typed(list), learned: learned)
    }

    static func words(_ s: String) -> ChatInput { .words(s, normalized: s) }

    static func kind(_ id: String) throws -> QuestionKind { try #require(QuestionKind.named(id)) }

    /// A state with `spend` answered above.
    static func stateAbove(_ chat: AskChat) async -> ChatState {
        let (_, s, _) = await chat.reply(to: words(spend), state: ChatState())
        return s
    }

    static func answerKind(_ t: ChatTurn) -> String? {
        if case .answer(let k, _, _) = t { return k.id } else { return nil }
    }

    static func guessKinds(_ t: ChatTurn) -> [String]? {
        if case .guesses(let g) = t { return g.map(\.kind.id) } else { return nil }
    }

    // MARK: Typed Ask

    @Test func sureAnswerIsAnswer() async throws {
        let chat = try await Self.chat([KindGuess(id: "spendOn", confidence: 0.95)])
        let (turn, state, learned) = await chat.reply(to: Self.words(Self.spend), state: ChatState())
        #expect(Self.answerKind(turn) == "spendOn")
        #expect(!turn.message.isEmpty)
        #expect(state.above?.kind.id == "spendOn")
        #expect(state.open == nil && state.pending == nil && state.missesInARow == 0)
        #expect(learned == nil)
    }

    @Test func unsureGivesThreeGuesses() async throws {
        let chat = try await Self.chat([KindGuess(id: "spendOn", confidence: 0.4), KindGuess(id: "spendTotal", confidence: 0.3),
                                        KindGuess(id: "topStores", confidence: 0.2)])
        let (turn, state, learned) = await chat.reply(to: Self.words(Self.spend), state: ChatState())
        #expect(Self.guessKinds(turn) == ["spendOn", "spendTotal", "topStores"])
        #expect(turn.message == "Did you mean one of these?")
        #expect(state.open == turn)
        #expect(state.pending == ChatWords(text: Self.spend, normalized: Self.spend))
        #expect(state.above == nil)
        #expect(learned == nil)
    }

    @Test func pickAnswersAndLearns() async throws {
        let chat = try await Self.chat([KindGuess(id: "spendOn", confidence: 0.4), KindGuess(id: "spendTotal", confidence: 0.3)])
        let (_, open, _) = await chat.reply(to: Self.words(Self.spend), state: ChatState())
        let (turn, state, learned) = await chat.reply(to: .pick(1), state: open)
        #expect(Self.answerKind(turn) == "spendTotal")
        #expect(learned?.normalized == Self.spend)
        #expect(learned?.kind.id == "spendTotal")
        #expect(state.above?.kind.id == "spendTotal")
        #expect(state.open == nil && state.pending == nil)
    }

    @Test func pickByTypingTheGuess() async throws {
        let chat = try await Self.chat([KindGuess(id: "spendOn", confidence: 0.4), KindGuess(id: "spendTotal", confidence: 0.3)])
        let (first, open, _) = await chat.reply(to: Self.words(Self.spend), state: ChatState())
        guard case .guesses(let list) = first else { Issue.record("no guesses"); return }
        let typed = list[1].sentence.uppercased()
        let (turn, state, learned) = await chat.reply(to: .words(typed, normalized: typed.lowercased()), state: open)
        #expect(Self.answerKind(turn) == "spendTotal")
        #expect(learned?.kind.id == "spendTotal")
        #expect(state.above?.kind.id == "spendTotal")
    }

    @Test func somethingElseThenAgain() async throws {
        let chat = try await Self.chat([KindGuess(id: "spendOn", confidence: 0.4)])
        let (_, open, _) = await chat.reply(to: Self.words(Self.spend), state: ChatState())
        let (t1, s1, _) = await chat.reply(to: .somethingElse, state: open)
        #expect(t1 == .notMatched(again: false))
        #expect(t1.message == "I couldn't match that one. Could you put it another way?")
        #expect(s1.missesInARow == 1 && s1.open == nil && s1.pending == nil)
        // New words get guesses again; Something else on those is the second miss in a row.
        let (g2, s2, _) = await chat.reply(to: Self.words("greenleaf lately"), state: s1)
        #expect(Self.guessKinds(g2) != nil)
        #expect(s2.missesInARow == 1)
        let (t3, s3, _) = await chat.reply(to: .somethingElse, state: s2)
        #expect(t3 == .notMatched(again: true))
        #expect(t3.message == "I still couldn't match that. You can pick a question from the topics below.")
        #expect(s3.missesInARow == 2)
    }

    @Test func answerResetsMisses() async throws {
        let chat = try await Self.chat([KindGuess(id: "spendOn", confidence: 0.95)])
        let state = ChatState(missesInARow: 2)
        let (turn, next, _) = await chat.reply(to: Self.words(Self.spend), state: state)
        #expect(Self.answerKind(turn) == "spendOn")
        #expect(next.missesInARow == 0)
    }

    @Test func freeTextWhileGuessesOpenIsNew() async throws {
        let chat = try await Self.chat([KindGuess(id: "spendOn", confidence: 0.4), KindGuess(id: "spendTotal", confidence: 0.3)])
        let (_, open, _) = await chat.reply(to: Self.words(Self.spend), state: ChatState())
        // A real question of its own: not a pick, and the guesses for the first words are gone.
        let balance = "what is the balance of my everyday checking"
        let (turn, state, learned) = await chat.reply(to: Self.words(balance), state: open)
        #expect(Self.guessKinds(turn) != nil, "\(turn)")
        #expect(state.pending == ChatWords(text: balance, normalized: balance))
        #expect(learned == nil)
    }

    // MARK: Follow-ups

    @Test func followUpAfterAnswer() async throws {
        let chat = try await Self.chat([KindGuess(id: "spendOn", confidence: 0.95)])
        let above = await Self.stateAbove(chat)
        let (turn, state, _) = await chat.reply(to: Self.words("and last month"), state: above)
        guard case .answer(let k, let r, _) = turn else { Issue.record("not an answer: \(turn)"); return }
        #expect(k.id == "spendOn")
        #expect(r.period?.words == "in November")
        #expect(r.period != above.above?.reading.period)
        #expect(state.above?.reading == r)
    }

    @Test func noFollowUpWithoutAnswerAbove() async throws {
        let chat = try await Self.chat([KindGuess(id: "spendOn", confidence: 0.4)])
        let (turn, state, _) = await chat.reply(to: Self.words("and last month"), state: ChatState())
        // No question above to change: typed Ask takes it, and isn't sure.
        #expect(Self.answerKind(turn) == nil)
        if case .confirmFollowUp = turn { Issue.record("a follow-up with nothing above") }
        #expect(state.above == nil)
    }

    @Test func bareFollowUpAsksFirstAndYesShowsIt() async throws {
        let first = try await Self.chat([KindGuess(id: "spendOn", confidence: 0.95)])
        let above = await Self.stateAbove(first)
        #expect(above.above != nil)
        let chat = try await Self.chat([KindGuess(id: "none", confidence: 0.9)])
        let (turn, open, _) = await chat.reply(to: Self.words("last month"), state: above)
        guard case .confirmFollowUp(let k, let r, _, let question) = turn else { Issue.record("no check: \(turn)"); return }
        #expect(k.id == "spendOn")
        #expect(question == "Same question for \(r.period?.words ?? "")?" || question.hasPrefix("Same question for "))
        #expect(turn.message == question)
        #expect(open.open == turn)
        #expect(open.pending == ChatWords(text: "last month", normalized: "last month"))
        #expect(open.above == above.above)
        let (yes, state, _) = await chat.reply(to: .yes, state: open)
        guard case .answer(_, let r2, _) = yes else { Issue.record("yes gave \(yes)"); return }
        #expect(r2 == r)
        #expect(state.above?.reading == r)
        #expect(state.open == nil && state.pending == nil)
    }

    /// A message with no joining word is a question of its own only when the classifier is sure of it (the level typed
    /// Ask answers at once); a middling guess is what the word-less follow-ups look like, so the chat asks first.
    @Test func middlingGuessWithoutAnOpenerStillAsksFirst() async throws {
        let first = try await Self.chat([KindGuess(id: "spendOn", confidence: 0.95)])
        let above = await Self.stateAbove(first)
        let chat = try await Self.chat([KindGuess(id: "spendTotal", confidence: 0.45), KindGuess(id: "spendOn", confidence: 0.3)])
        let (turn, _, _) = await chat.reply(to: Self.words("last month"), state: above)
        guard case .confirmFollowUp = turn else { Issue.record("no check: \(turn)"); return }
        // A whole question the classifier is sure of is that question, not a follow-up.
        let sure = try await Self.chat([KindGuess(id: "spendTotal", confidence: 0.9)])
        let (turn2, _, _) = await sure.reply(to: Self.words("how much did i spend last month"), state: above)
        #expect(Self.answerKind(turn2) != nil || Self.guessKinds(turn2) != nil, "\(turn2)")
    }

    @Test func noToConfirmAsksAsNew() async throws {
        // The classifier is only 5% sure "last month" is spendTotal when asked as a new question.
        let chat = try await Self.chat([KindGuess(id: "spendTotal", confidence: 0.05)])
        let first = try await Self.chat([KindGuess(id: "spendOn", confidence: 0.95)])
        let above = await Self.stateAbove(first)
        let (turn, open, _) = await chat.reply(to: Self.words("last month"), state: above)
        guard case .confirmFollowUp = turn else { Issue.record("no check: \(turn)"); return }
        let (next, state, learned) = await chat.reply(to: .no, state: open)
        // As a new question the classifier is only 5% sure (below the guess floor): no check again, no answer.
        guard case .cantAnswer(let lead, _) = next else { Issue.record("not a decline: \(next)"); return }
        #expect(lead == "I'm not sure which question that is.")
        #expect(state.open == nil && state.pending == nil)
        #expect(state.above == nil)
        #expect(learned == nil)
    }

    // MARK: Learned wordings

    @Test func learnedWordingGoesStraight() async throws {
        var learned = LearnedWordings()
        learned.learn(Self.spend, kind: try Self.kind("spendOn"), at: Date())
        // The classifier isn't sure; the learned wording is.
        let chat = try await Self.chat([KindGuess(id: "spendOn", confidence: 0.2)], learned: learned)
        let (turn, state, out) = await chat.reply(to: Self.words(Self.spend), state: ChatState())
        #expect(Self.answerKind(turn) == "spendOn")
        #expect(state.above?.kind.id == "spendOn")
        #expect(out == nil)
    }

    @Test func learnedKindThatCantAnswerFallsThrough() async throws {
        var learned = LearnedWordings()
        let words = "how much at greenleaf this month"
        // "afford" needs an amount; none is in these words.
        learned.learn(words, kind: try Self.kind("afford"), at: Date())
        let chat = try await Self.chat([KindGuess(id: "spendOn", confidence: 0.95)], learned: learned)
        let (turn, _, _) = await chat.reply(to: Self.words(words), state: ChatState())
        #expect(Self.answerKind(turn) == "spendOn")
    }

    // MARK: Fixed replies and declines

    @Test func smallTalkReplies() async throws {
        let chat = try await Self.chat([KindGuess(id: "spendOn", confidence: 0.95)])
        let (turn, state, _) = await chat.reply(to: Self.words("thanks"), state: ChatState(missesInARow: 1))
        #expect(turn == .reply(SmallTalk.classify("thanks")?.reply ?? "?", topics: false))
        #expect(state.missesInARow == 1)
    }

    @Test func smallTalkLeavesAboveAlone() async throws {
        let chat = try await Self.chat([KindGuess(id: "spendOn", confidence: 0.95)])
        let above = await Self.stateAbove(chat)
        let (_, state, _) = await chat.reply(to: Self.words("hello"), state: above)
        #expect(state.above == above.above)
    }

    @Test func outOfScopeReplies() async throws {
        let chat = try await Self.chat([KindGuess(id: "spendOn", confidence: 0.95)])
        let words = "what's my credit score"
        let (turn, _, _) = await chat.reply(to: Self.words(words), state: ChatState())
        #expect(turn == .reply(OutOfScope.creditScore.reply, topics: false))
    }

    @Test func specificDeclineGetsNoGuesses() async throws {
        // Something the app can't know: its own lead, not guesses, even with guesses to offer.
        let chat = try await Self.chat([KindGuess(id: "spendOn", confidence: 0.95), KindGuess(id: "spendTotal", confidence: 0.3)])
        let words = "why did my invoice client not pay me"
        let (turn, _, _) = await chat.reply(to: Self.words(words), state: ChatState())
        guard case .cantAnswer(let lead, let suggested) = turn else { Issue.record("not a decline: \(turn)"); return }
        #expect(lead != "I can't answer that yet." && !lead.isEmpty)
        #expect(!suggested.isEmpty)
        #expect(turn.message == lead)
    }

    @Test func cantAnswerClearsAbove() async throws {
        let chat = try await Self.chat([KindGuess(id: "spendOn", confidence: 0.95)])
        let above = await Self.stateAbove(chat)
        #expect(above.above != nil)
        let (turn, state, _) = await chat.reply(to: Self.words("why did my invoice client not pay me"), state: above)
        guard case .cantAnswer = turn else { Issue.record("not a decline: \(turn)"); return }
        #expect(state.above == nil)
    }

    @Test func noKindWithNoGuessesIsCantAnswer() async throws {
        let chat = try await Self.chat([KindGuess(id: "none", confidence: 0.9)])
        let (turn, state, _) = await chat.reply(to: Self.words("blue ocean strategy"), state: ChatState())
        guard case .cantAnswer(let lead, _) = turn else { Issue.record("not a decline: \(turn)"); return }
        #expect(lead == "I can't answer that yet.")
        #expect(state.above == nil && state.open == nil)
    }

    // MARK: A question back

    @Test func askBackPickAnswersWithoutLearning() async throws {
        let chat = try await Self.chat([KindGuess(id: "monthRank", confidence: 0.95)])
        let words = "was december my most expensive month"
        let (turn, open, _) = await chat.reply(to: Self.words(words), state: ChatState())
        guard case .askBack(let k, let back) = turn else { Issue.record("no question back: \(turn)"); return }
        #expect(k.id == "monthRank" && open.open == turn && open.pending == nil)
        #expect(turn.message == back.question)
        let (answer, state, learned) = await chat.reply(to: .pick(1), state: open)
        #expect(Self.answerKind(answer) == "monthRank")
        #expect(learned == nil)
        #expect(state.above?.reading == back.choices[1].reading)
        // Typing a choice's label picks it too.
        let label = back.choices[0].label
        let (byWords, _, _) = await chat.reply(to: Self.words(label), state: open)
        #expect(Self.answerKind(byWords) == "monthRank")
    }

    // MARK: Never crash

    @Test func inputsWithNothingOpenAreNotMatched() async throws {
        let chat = try await Self.chat([KindGuess(id: "spendOn", confidence: 0.95)])
        for input in [ChatInput.pick(0), .yes, .no, .somethingElse] {
            let (turn, state, learned) = await chat.reply(to: input, state: ChatState())
            #expect(turn == .notMatched(again: false))
            #expect(state.missesInARow == 0 && learned == nil)
        }
    }

    // MARK: Final review

    /// Words picked from guesses are learned whether or not an answer was above: the follow-up check runs before a
    /// learned wording, so a learned wording can't beat a change to the answer above.
    @Test func guessPickedAfterAnAnswerIsLearned() async throws {
        let chat = try await Self.chat([KindGuess(id: "spendOn", confidence: 0.4), KindGuess(id: "spendTotal", confidence: 0.3)])
        let q = try await QuestionReadingTests.questions()
        let kind = try Self.kind("spendOn")
        let above = ChatState(above: ChatAbove(kind: kind, reading: await q.read(Self.spend, for: kind, fill: nil)))
        let (first, open, _) = await chat.reply(to: Self.words("greenleaf lately"), state: above)
        #expect(Self.guessKinds(first) != nil)
        let (turn, _, learned) = await chat.reply(to: .pick(0), state: open)
        #expect(Self.answerKind(turn) == "spendOn")
        #expect(learned?.normalized == "greenleaf lately")
        #expect(learned?.kind.id == "spendOn")
    }

    /// A state with `spend` (spendOn) answered above, built without asking.
    static func spendOnAbove() async throws -> ChatState {
        let q = try await QuestionReadingTests.questions()
        let kind = try kind("spendOn")
        return ChatState(above: ChatAbove(kind: kind, reading: await q.read(spend, for: kind, fill: nil)))
    }

    /// A bare detail learned (as another kind) with no answer above must not beat the follow-up check once an answer
    /// is above: the check asks "Same question for last month?", it doesn't answer the learned kind at once.
    @Test func learnedBareDetailDoesNotBeatAFollowUp() async throws {
        var learned = LearnedWordings()
        learned.learn("last month", kind: try Self.kind("topStores"), at: Date())
        let chat = try await Self.chat([KindGuess(id: "spendTotal", confidence: 0.45), KindGuess(id: "spendOn", confidence: 0.3)], learned: learned)
        let (turn, state, _) = await chat.reply(to: Self.words("last month"), state: try await Self.spendOnAbove())
        guard case .confirmFollowUp(let k, _, _, _) = turn else { Issue.record("no check: \(turn)"); return }
        #expect(k.id == "spendOn")
        #expect(state.above?.kind.id == "spendOn")
    }

    /// With an answer above, words the follow-up rules call a new question still use a learned wording at once.
    @Test func learnedWordingAnswersAfterAnAnswerWhenItIsANewQuestion() async throws {
        var learned = LearnedWordings()
        let said = "how much did i spend last month"
        learned.learn(said, kind: try Self.kind("topStores"), at: Date())
        // The classifier is sure these words are a question of their own (spendTotal), so the follow-up rules call them
        // a new question; the learned wording then answers, not typed Ask.
        let chat = try await Self.chat([KindGuess(id: "spendTotal", confidence: 0.9)], learned: learned)
        let (turn, state, _) = await chat.reply(to: Self.words(said), state: try await Self.spendOnAbove())
        #expect(Self.answerKind(turn) == "topStores", "\(turn)")
        #expect(state.above?.kind.id == "topStores")
    }

    /// "No, a new question" skips the follow-up check, so a learned wording is used for the words.
    @Test func learnedWordingIsUsedAfterNoANewQuestion() async throws {
        var learned = LearnedWordings()
        learned.learn("last month", kind: try Self.kind("topStores"), at: Date())
        // First the check is asked (nothing learned yet in this chat), then the person says it's a new question.
        let asking = try await Self.chat([KindGuess(id: "spendTotal", confidence: 0.45), KindGuess(id: "spendOn", confidence: 0.3)])
        let (turn, open, _) = await asking.reply(to: Self.words("last month"), state: try await Self.spendOnAbove())
        guard case .confirmFollowUp = turn else { Issue.record("no check: \(turn)"); return }
        let chat = try await Self.chat([KindGuess(id: "spendTotal", confidence: 0.05)], learned: learned)
        let (next, _, _) = await chat.reply(to: .no, state: open)
        #expect(Self.answerKind(next) == "topStores", "\(next)")
    }

    /// An opener-led fragment is a follow-up's words, even with no answer above to change.
    @Test func guessPickedForAnOpenerLedFragmentLearnsNothing() async throws {
        let chat = try await Self.chat([KindGuess(id: "spendOn", confidence: 0.4), KindGuess(id: "spendTotal", confidence: 0.3)])
        let (first, open, _) = await chat.reply(to: Self.words("what about greenleaf lately"), state: ChatState())
        #expect(Self.guessKinds(first) != nil)
        let (turn, _, learned) = await chat.reply(to: .pick(0), state: open)
        #expect(Self.answerKind(turn) == "spendOn")
        #expect(learned == nil)
    }

    /// Small talk that offers suggestions (a greeting, "how are you", help) tells the app to show the topics under it.
    @Test func replyTopicsOnlyWhereTheReplyOffersSuggestions() async throws {
        let chat = try await Self.chat([KindGuess(id: "spendOn", confidence: 0.95)])
        for (said, topics) in [("what can you do", true), ("hello", true), ("how are you", true), ("???", true),
                               ("thanks", false), ("bye", false), ("ok", false), ("what's my credit score", false)] {
            let (turn, _, _) = await chat.reply(to: Self.words(said), state: ChatState())
            guard case .reply(let text, let shown) = turn else { Issue.record("\(said): not a fixed reply: \(turn)"); continue }
            #expect(shown == topics, "\(said)")
            #expect(!text.isEmpty && turn.message == text)
        }
    }

    @Test func noWhileGuessesAreOpenIsSomethingElse() async throws {
        let chat = try await Self.chat([KindGuess(id: "spendOn", confidence: 0.4), KindGuess(id: "spendTotal", confidence: 0.3)])
        let (_, open, _) = await chat.reply(to: Self.words(Self.spend), state: ChatState())
        for said in ["no", "No.", "none", "neither", "nope"] {
            let (turn, state, learned) = await chat.reply(to: Self.words(said), state: open)
            #expect(turn == .notMatched(again: false), "\(said): \(turn)")
            #expect(state.open == nil && state.pending == nil && state.missesInARow == 1 && learned == nil)
        }
    }

    // MARK: Fix round 1

    static let lookAhead = "when did i last pay my card"

    @Test func generalDeclineGetsGuesses() async throws {
        let chat = try await Self.chat([KindGuess(id: "none", confidence: 0.5), KindGuess(id: "spendOn", confidence: 0.3)])
        let (turn, _, _) = await chat.reply(to: Self.words(Self.spend), state: ChatState())
        #expect(Self.guessKinds(turn) == ["spendOn"])
    }

    @Test func lookAheadDeclineGetsNoGuesses() async throws {
        let chat = try await Self.chat([KindGuess(id: "cardPayment", confidence: 0.95), KindGuess(id: "spendTotal", confidence: 0.5)])
        let (turn, _, _) = await chat.reply(to: Self.words(Self.lookAhead), state: ChatState())
        guard case .cantAnswer(let lead, _) = turn else { Issue.record("not a decline: \(turn)"); return }
        #expect(lead == "I can only tell what's coming up, not what's already happened.")
        #expect(lead != TypedAsk.generalDecline)
    }

    /// A confirm open: S answered, then "last month".
    static func confirmOpen() async throws -> (AskChat, ChatState) {
        let first = try await chat([KindGuess(id: "spendOn", confidence: 0.95)])
        let above = await stateAbove(first)
        let chat = try await chat([KindGuess(id: "none", confidence: 0.9)])
        let (_, open, _) = await chat.reply(to: words("last month"), state: above)
        return (chat, open)
    }

    @Test func typedYesAnswersTheCheck() async throws {
        let (chat, open) = try await Self.confirmOpen()
        for yes in ["yes", "yeah", "yep", "sure", "ok", "okay", "y", ChatTurn.confirmYes.lowercased()] {
            let (turn, state, _) = await chat.reply(to: .words(yes, normalized: yes), state: open)
            guard case .answer(let k, let r, _) = turn else { Issue.record("\(yes) gave \(turn)"); return }
            #expect(k.id == "spendOn" && state.above?.reading == r)
        }
    }

    @Test func typedNoAsksAsNew() async throws {
        let (chat, open) = try await Self.confirmOpen()
        for no in ["no", "nope", "n", "new question", ChatTurn.confirmNo.lowercased()] {
            let (turn, state, _) = await chat.reply(to: .words(no, normalized: no), state: open)
            guard case .cantAnswer(let lead, _) = turn else { Issue.record("\(no) gave \(turn)"); return }
            #expect(lead == TypedAsk.generalDecline)
            #expect(state.open == nil)
        }
        #expect(ChatTurn.confirmYes == "Yes" && ChatTurn.confirmNo == "No, a new question")
    }

    @Test func followUpBeforeTheDataDeclines() async throws {
        let chat = try await Self.chat([KindGuess(id: "spendOn", confidence: 0.95)])
        let above = await Self.stateAbove(chat)
        let (turn, state, _) = await chat.reply(to: Self.words("and in 2019"), state: above)
        guard case .cantAnswer(let lead, let suggested) = turn else { Issue.record("not a decline: \(turn)"); return }
        #expect(lead.hasPrefix("Your data starts"))
        #expect(!suggested.isEmpty)
        #expect(state.above == nil)
    }

    @Test func confirmCopyReadsPlainly() async throws {
        let (_, open) = try await Self.confirmOpen()
        guard case .confirmFollowUp(_, _, _, let q)? = open.open else { Issue.record("no check"); return }
        #expect(q == "Same question for November?")
    }

    @Test func noFollowUpAfterGuesses() async throws {
        let chat = try await Self.chat([KindGuess(id: "spendOn", confidence: 0.95)])
        let above = await Self.stateAbove(chat)
        let unsure = try await Self.chat([KindGuess(id: "spendOn", confidence: 0.4), KindGuess(id: "spendTotal", confidence: 0.3)])
        let (g, s1, _) = await unsure.reply(to: Self.words("greenleaf lately"), state: above)
        #expect(Self.guessKinds(g) != nil)
        #expect(s1.above == nil)
        let (_, s2, _) = await unsure.reply(to: .somethingElse, state: s1)
        #expect(s2.above == nil)
        let (turn, _, _) = await unsure.reply(to: Self.words("and last month"), state: s2)
        if case .answer = turn { Issue.record("read as a follow-up") }
        if case .confirmFollowUp = turn { Issue.record("read as a follow-up") }
    }

    @Test func outOfRangePickIsSomethingElse() async throws {
        let chat = try await Self.chat([KindGuess(id: "spendOn", confidence: 0.4)])
        let (_, open, _) = await chat.reply(to: Self.words(Self.spend), state: ChatState())
        let (turn, state, learned) = await chat.reply(to: .pick(7), state: open)
        #expect(turn == .notMatched(again: false))
        #expect(state.missesInARow == 1 && state.open == nil && learned == nil)
    }
}
