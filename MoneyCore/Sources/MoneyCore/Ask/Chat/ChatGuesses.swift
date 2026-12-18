import Foundation

/// One guess the chat offers as a button when typed Ask isn't sure what was asked: a kind that answers the words,
/// how it read them, the answer, and the question restated as a sentence.
public struct ChatGuess: Sendable, Equatable {
    public var kind: QuestionKind
    public var reading: Reading
    public var answer: QuestionAnswer
    public var sentence: String
    public var confidence: Double

    public init(kind: QuestionKind, reading: Reading, answer: QuestionAnswer, sentence: String, confidence: Double) {
        self.kind = kind
        self.reading = reading
        self.answer = answer
        self.sentence = sentence
        self.confidence = confidence
    }
}

extension TypedAsk {
    /// Up to `limit` kinds that answer these words, most likely first. The classifier's ranked list is walked in order;
    /// "none", kinds not known, repeats, and kinds that can't answer (a detail missing, declined) are skipped. Empty
    /// unless the first kept guess is at least `floor` sure; the ones after it may be below. Without a classifier the
    /// `offered` kind (what `ask` offered as did-you-mean) is tried, at confidence 0 and with `floor` ignored.
    /// Kinds in `excluding` (ids) are never offered, and are skipped before the floor is read.
    public func guesses(_ text: String, normalized nq: String, floor: Double, offered: QuestionKind? = nil,
                        limit: Int = 3, excluding: Set<String> = []) async -> [ChatGuess] {
        guard limit > 0 else { return [] }
        let list = await ranked(text)
        var candidates: [(QuestionKind, Double)] = []
        if list.isEmpty {
            if let offered { candidates = [(offered, 0)] }
        } else {
            for guess in list {
                guard guess.id != "none", let kind = QuestionKind.named(guess.id) else { continue }
                candidates.append((kind, guess.confidence))
            }
        }
        var found: [ChatGuess] = []
        var seen = Set<String>()
        for (kind, confidence) in candidates {
            if found.count >= limit { break }
            guard !excluding.contains(kind.id), seen.insert(kind.id).inserted else { continue }
            let reading: Reading, answer: QuestionAnswer
            switch await attempt(kind, text, normalized: nq, fill: false) {
            case .answer(let r, let a), .askBack(_, let r, let a): (reading, answer) = (r, a)
            case .missing, .declined: continue
            }
            if found.isEmpty, !list.isEmpty, confidence < floor { return [] }
            found.append(ChatGuess(kind: kind, reading: reading, answer: answer,
                                   sentence: SentencePart.plain(questions.sentence(kind, reading)), confidence: confidence))
        }
        return found
    }
}
