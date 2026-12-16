import Foundation

/// A short question typed Ask asks back when the words leave open one thing that changes the figures, with two or
/// three answers to tap. Each answer is a reading whose answer is already worked out, so a tap shows it at once. The
/// first is what the app would show if nobody picked, and what Siri and `finances ask` show (they can't ask back).
public struct AskBack: Sendable, Equatable {
    /// One answer to tap: its words, the reading it stands for, and that reading's answer.
    public struct Choice: Sendable, Equatable {
        public var label: String
        public var reading: Reading
        public var answer: QuestionAnswer

        public init(label: String, reading: Reading, answer: QuestionAnswer) {
            self.label = label
            self.reading = reading
            self.answer = answer
        }
    }

    /// "December has only 10 days so far. Rank it with the full months?"
    public var question: String
    public var choices: [Choice]

    public init(question: String, choices: [Choice]) {
        self.question = question
        self.choices = choices
    }
}

extension Questions {
    /// What to ask back before answering, or nil when the words settle it. Asked only where the two readings give
    /// different figures, so a tap always changes the answer.
    ///
    /// - monthRank: the question names this month ("was December my most expensive month?") without saying whether
    ///   to rank it with the full months. It has only some of its days, so it's left out unless the person says.
    public func askBack(_ kind: QuestionKind, _ r: Reading, _ words: String) async -> AskBack? {
        switch kind.id {
        case "monthRank":
            guard rankedMonths(r).current, includesThisMonth(words) == nil, namesThisMonth(words) else { return nil }
            var out = r, with = r
            out.withThisMonth = false
            with.withThisMonth = true
            guard let a = await answer(kind, out), let b = await answer(kind, with) else { return nil }
            let month = k.monthName(today.monthKey)
            let days = today.day == 1 ? "1 day" : "\(today.day) days"
            return AskBack(question: "\(month) has only \(days) of spending so far. Rank it with the full months?",
                           choices: [AskBack.Choice(label: "Leave \(month) out", reading: out, answer: a),
                                     AskBack.Choice(label: "Include \(month) so far", reading: with, answer: b)])
        default:
            return nil
        }
    }

    /// The words name this month: by name ("december"), or as "this month" or "the current month".
    func namesThisMonth(_ words: String) -> Bool {
        k.monthsNamed(words).contains(today.monthKey) || k.has(words, "this month", "current month")
    }
}
