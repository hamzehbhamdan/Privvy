import Foundation

extension TypedAsk {
    /// Guard B: the top type ignores something the question names, so the classifier's 2nd and 3rd types (each at
    /// 0.05 or more), in order, are tried. The first that is showable (answers or asks back, and isn't one the
    /// unknowable check stops) and ignores nothing named stands in. With Apple's two checks (layered mode), it is
    /// shown only when the restatement check says "same" and the answer check "yes", whatever its confidence;
    /// otherwise, and in every mode without Apple's checks, its sentence is offered. Nil: none stands in.
    func standIn(for top: QuestionKind, ranking: [KindGuess], _ text: String,
                 normalized nq: String) async -> TypedOutcome? {
        // With Apple picking, the classifier's neighbours aren't the picked type's neighbours.
        guard !mode.asksApple else { return nil }
        let qs = questions
        let named = await qs.named(nq)
        for guess in ranking.dropFirst().prefix(2) where guess.confidence >= 0.05 {
            guard guess.id != top.id, let kind = QuestionKind.named(guess.id) else { continue }
            let reading: Reading, answer: QuestionAnswer, back: AskBack?
            switch await attempt(kind, text, normalized: nq, fill: false) {
            case .declined, .missing: continue
            case .answer(let r, let a): (reading, answer, back) = (r, a, nil)
            case .askBack(let b, let r, let a): (reading, answer, back) = (r, a, b)
            }
            let (graded, gradedAnswer) = back?.choices.first.map { ($0.reading, $0.answer) } ?? (reading, answer)
            if named.ignored(by: kind, reading: graded) { continue }
            guard case .layered = mode else { return .didYouMean(kind, reading) }
            let restated = SentencePart.plain(qs.sentence(kind, graded))
            guard await model.restatementCheck(text, restated: restated) == "same",
                  await model.answerCheck(text, answer: gradedAnswer.text) == "yes" else {
                return .didYouMean(kind, reading)
            }
            if let back { return .askBack(kind, back) }
            return .answered(kind, reading, answer, unsure: true)
        }
        return nil
    }
}
