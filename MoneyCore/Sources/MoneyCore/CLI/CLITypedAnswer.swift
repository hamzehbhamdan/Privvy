// What Siri says and `finances ask` prints for a typed question, and the response `finances ask` gets for it. The
// words come from the outcome alone; nothing here asks Apple or works out a figure.
import Foundation

extension TypedOutcome {
    /// Typing is off (the person chose Pick a question): where to turn it on. The Mac's choice is under Intelligence,
    /// named as Finances' own so it isn't taken for System Settings.
    public static func typingOff(onMac: Bool) -> TypedOutcome {
        .reply("Typed questions are off. Turn on Type a question in Finances' Settings\(onMac ? " › Intelligence" : "").")
    }

    /// Typing is on, but Apple Intelligence can't read the question: why, with the reason the system gives.
    public static func needsAppleIntelligence(_ reason: String?) -> TypedOutcome {
        .reply("Typed questions need Apple Intelligence." + (reason.map { " " + $0 } ?? ""))
    }

    /// The words of a reply or a can't-answer: they name no question, so they need no questions to say (Siri and the
    /// CLI give a reply for a question they don't ask before any are built). Nil for an answer or a closest question,
    /// whose sentence comes from the questions (`printed`).
    public var words: String? {
        switch self {
        case .reply(let text), .cantAnswer(let text, _, _): text
        case .answered, .didYouMean: nil
        }
    }

    /// What `finances ask` prints. An answer says first which question it answered, so a misread shows; a check that
    /// said no offers that question with no figure. `qs`: the questions it was asked over, for that sentence.
    public func printed(_ qs: Questions) -> String {
        switch self {
        case .reply(let text), .cantAnswer(let text, _, _):
            return text
        case .answered(let kind, let r, let answer):
            return "Answering: " + Self.ended(SentencePart.plain(qs.sentence(kind, r))) + "\n" + answer.text
        case .didYouMean(let kind, let r):
            return "I can't answer that yet. The closest question is: " + Self.ended(SentencePart.plain(qs.sentence(kind, r)))
        }
    }

    /// What Siri says: the printed words, with each run of bullet lines said as one sentence.
    public func spoken(_ qs: Questions) -> String { Self.speech(printed(qs)) }

    /// A sentence that ends as one: "Show all my account balances" gets its full stop; a question keeps its mark.
    private static func ended(_ sentence: String) -> String {
        guard let last = sentence.last, !".?!".contains(last) else { return sentence }
        return sentence + "."
    }

    /// Text for speech: each run of bullet lines becomes one sentence where it stands
    /// ("Rent $1,850 on Dec 10; Netflix $15.49 on Dec 12."), so a line after the list stays after it.
    static func speech(_ text: String) -> String {
        var parts: [String] = [], items: [String] = []
        func flush() {
            guard !items.isEmpty else { return }
            parts.append(items.joined(separator: "; ") + ".")
            items = []
        }
        for raw in text.components(separatedBy: .newlines) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty else { continue }
            if let marker = ["- ", "• ", "* "].first(where: { line.hasPrefix($0) }) {
                items.append(String(line.dropFirst(marker.count)))
            } else {
                flush()
                parts.append(line)
            }
        }
        flush()
        return parts.joined(separator: " ").replacingOccurrences(of: "**", with: "")
    }
}

extension SentencePart {
    /// A question's sentence as plain words, its blanks' text in place ("How much did I spend last month?").
    public static func plain(_ parts: [SentencePart]) -> String {
        parts.map { part in
            switch part {
            case .words(let w): w
            case .blank(let b): b.text
            }
        }.joined()
    }
}

extension CLIResponse {
    /// `finances ask`'s response to a typed question, in the shape every `finances` tool reads: the printed words are
    /// the answer, with no sources, follow-ups, files or note. Who answered is said as those tools already print it:
    /// code worked out an answer ("computed"; Apple Intelligence only picked the question, which the answer names), and
    /// a reply or a closest question answers nothing ("help"). A can't-answer is a failure with its whole text, as
    /// "couldn't answer" was, so nothing reads it as worked out.
    public static func typed(_ outcome: TypedOutcome, question: String, in qs: Questions, demo: Bool) -> CLIResponse {
        let text = outcome.printed(qs)
        switch outcome {
        case .cantAnswer:
            return CLIResponse(v: CLICodec.version, op: .ask, data: nil, error: CLIError(kind: .other, message: text))
        case .answered:
            return answer(text, by: "computed", question: question, demo: demo)
        case .didYouMean, .reply:
            return answer(text, by: "help", question: question, demo: demo)
        }
    }

    /// `finances ask`'s response to a question it didn't ask (typing off, or Apple Intelligence unavailable): the
    /// reply, as `typed` gives any reply.
    public static func notAsked(_ reply: String, question: String, demo: Bool) -> CLIResponse {
        answer(reply, by: "help", question: question, demo: demo)
    }

    private static func answer(_ text: String, by: String, question: String, demo: Bool) -> CLIResponse {
        let answer = CLIAnswer(demo: demo, question: question, answer: text, answeredBy: by, sources: [], followUps: [],
                               exports: [], files: [], note: nil)
        return CLIResponse(v: CLICodec.version, op: .ask, data: .answer(answer), error: nil)
    }
}
