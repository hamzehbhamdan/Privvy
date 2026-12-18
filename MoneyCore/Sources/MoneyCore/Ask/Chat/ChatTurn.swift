import Foundation

/// What the chat says back to one message: an answer, a question back, guesses to tap, a check before a follow-up's
/// figure, a decline with questions to try, a fixed reply, or "I couldn't match that". Code decides which.
public enum ChatTurn: Sendable, Equatable {
    /// The question that was answered (as a kind and how it was read), and its answer. `asksHowDidIDo` is true for an
    /// answer shown at once while the reader was unsure (typed Ask's unsure band, or a stand-in type): the chat shows a
    /// small "How did I do?" row, Yes or No, answered with `ChatInput.feedback`.
    case answer(QuestionKind, Reading, QuestionAnswer, asksHowDidIDo: Bool)
    /// Answered, but the words left one thing open: the question back, with a tap for each answer.
    case askBack(QuestionKind, AskBack)
    /// Typed Ask isn't sure what was asked: up to three questions that answer the words, to tap.
    case guesses([ChatGuess])
    /// A message that changes the question above without saying so ("last month"): the answer is held until the person
    /// says yes. `question` is "Same question for last month?".
    case confirmFollowUp(QuestionKind, Reading, QuestionAnswer, question: String)
    /// Can't answer, for the reason in `lead`; `suggested` are questions that can be asked.
    case cantAnswer(lead: String, suggested: [QuestionKind])
    /// Small talk or out of scope: the fixed reply. `topics` is true when it offers suggestions ("Try one of these:"),
    /// so the topic list is shown under it.
    case reply(String, topics: Bool)
    /// Nothing matched. `again` is true when the one before didn't match either.
    case notMatched(again: Bool)

    /// Whether this turn is an answer with the "How did I do?" row under it.
    public var asksHowDidIDo: Bool {
        if case .answer(_, _, _, let asks) = self { return asks }
        return false
    }

    /// The button labels for a follow-up check; typed, they mean the same.
    public static let confirmYes = "Yes"
    public static let confirmNo = "No, a new question"

    /// Code's words for this turn.
    public var message: String {
        switch self {
        case .answer(_, _, let answer, _): return answer.text
        case .askBack(_, let back): return back.question
        case .guesses: return "Did you mean one of these?"
        case .confirmFollowUp(_, _, _, let question): return question
        case .cantAnswer(let lead, _): return lead
        case .reply(let text, _): return text
        case .notMatched(let again):
            return again ? "I still couldn't match that. You can pick a question from the topics below."
                : "I couldn't match that one. Could you put it another way?"
        }
    }
}

/// The question above in the chat: its kind and how it was read, for a follow-up to change.
public struct ChatAbove: Sendable, Equatable {
    public var kind: QuestionKind
    public var reading: Reading
    public init(kind: QuestionKind, reading: Reading) {
        self.kind = kind
        self.reading = reading
    }
}

/// A message as typed and as normalized (by the app's typo fixer).
public struct ChatWords: Sendable, Equatable {
    public var text: String
    public var normalized: String
    public init(text: String, normalized: String) {
        self.text = text
        self.normalized = normalized
    }
}

/// What "How did I do?" is about: the words that were answered, and the kind they were answered as.
public struct ChatFeedback: Sendable, Equatable {
    public var words: ChatWords
    public var kind: QuestionKind
    public init(words: ChatWords, kind: QuestionKind) {
        self.words = words
        self.kind = kind
    }
}

/// Where a conversation stands between messages.
public struct ChatState: Sendable, Equatable {
    /// The last answered question, which a follow-up changes. Cleared by a can't-answer.
    public var above: ChatAbove?
    /// The turn waiting for a reply (guesses, a question back or a follow-up check), nil when none is.
    public var open: ChatTurn?
    /// The words behind `open` (what the guesses or the check were for).
    public var pending: ChatWords?
    /// Messages in a row that matched nothing.
    public var missesInARow: Int
    /// The unsure answer just shown, while its "How did I do?" row is still unanswered; nil once anything else happens.
    public var feedback: ChatFeedback?

    public init(above: ChatAbove? = nil, open: ChatTurn? = nil, pending: ChatWords? = nil, missesInARow: Int = 0,
                feedback: ChatFeedback? = nil) {
        self.above = above
        self.open = open
        self.pending = pending
        self.missesInARow = missesInARow
        self.feedback = feedback
    }
}

/// What the person did: typed words, tapped one of the open turn's choices, tapped "something else", or said yes or no.
public enum ChatInput: Sendable {
    /// `normalized` comes from the caller (the app's typo fixer); the engine never normalizes.
    case words(String, normalized: String)
    /// The choice at this position (counting from 0) of the open guesses or question back.
    case pick(Int)
    case somethingElse
    case yes
    case no
    /// Yes (true) or No (false) to the "How did I do?" row under an unsure answer. Yes learns the words for the shown
    /// type; No offers the other guesses and remembers the words are not that type.
    case feedback(Bool)
}
