import Foundation

/// One answer from the Ask engine: what to show, and what answered it.
public struct AskAnswer: Sendable, Equatable {
    /// What answered the question.
    public enum Provenance: Sendable, Equatable {
        /// Read straight from the question without a model: a chart, or a file it asks for.
        case computed
        /// Apple Intelligence wrote it, checked against the tools' figures.
        case appleModel
        /// The person's own model wrote it ("gemma4:26b"), checked against the tools' figures.
        case localModel(String)
        /// No model answered; the keyword reading of the question did, from the same tools.
        case fallback
        /// A greeting, thanks or similar, answered with fixed words.
        case smallTalk
        /// Nothing could answer. `help`: the answer is Finances' help text, because there's no model to ask.
        case unanswered(help: Bool)
    }

    public var text: String
    public var provenance: Provenance
    /// What a model may be told about this answer in a later question (`AskEngine.recap`).
    public var recap: String = ""
    public var sources: [AskSource] = []
    public var charts: [AskChart] = []
    /// Files offered under the answer.
    public var exports: [AskExport] = []
    /// Questions to tap next (after a greeting or "what can you do").
    public var followUps: [String] = []
    /// Why the person's own model didn't answer, when it was meant to.
    public var note: String? = nil
}

// MARK: - Siri and `finances ask`

extension AskAnswer {
    /// What a guess about which places count ends with where its list isn't shown to review.
    static let choosePlaces = "You can choose the places that count in Finances."

    /// The answer's words where nothing is shown under them (Siri, `finances ask`). Help says what Finances can answer
    /// without pointing at questions to tap, and a guess about which places count says where they're chosen instead
    /// of pointing at the list to review (`AskResult.pointers`).
    public var textAlone: String {
        if provenance == .unanswered(help: true) { return AskFallback.topics }
        if text == SmallTalk.help.reply { return SmallTalk.topics }
        return AskResult.pointers.reduce(text) { $0.replacingOccurrences(of: $1, with: Self.choosePlaces) }
    }

    /// What Siri says for an answer (nil: there was none): its words alone (`textAlone`), as sentences. Siri can't
    /// hand over a file ("download it below" would point at nothing), so an answer that made one says to ask in Finances.
    public static func spoken(_ answer: AskAnswer?) -> String {
        if answer?.exports.isEmpty == false {
            return "I can't give you a file through Siri. Ask for it in Finances, and it'll be there to save or share."
        }
        let text = speech(answer?.textAlone ?? "")
        return text.isEmpty ? "I couldn't answer that. Try asking in a different way." : text
    }

    /// Answer text for speech: each run of bullet lines becomes one sentence where it stands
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

extension AskResult {
    /// What Siri says for this result, as it says an Ask answer made of it (`AskAnswer.spoken`).
    public var spoken: String { AskAnswer.spoken(AskAnswer(text: sentence, provenance: .computed)) }
}

// MARK: - Transcript

/// One question and its answer in the transcript.
/// Saved as it is in the chat history (`AskHistory`), on this device only.
public struct AskMessage: Identifiable, Equatable, Codable, Sendable {
    public var id = UUID()
    public var question: String
    public var answer: String = ""
    /// What a model may be told about this answer in a later question (`AskEngine.recap`).
    public var recap: String = ""
    public var sources: [AskSource] = []
    public var charts: [AskChart] = []
    /// Files offered under the answer. Optional so chats saved before exports still open.
    public var exports: [AskExport]? = nil
    /// True when the answer was worked out directly from the numbers instead of by a model.
    public var computedDirectly = false
    /// A greeting, thanks or similar, answered without the model. Left out of the recap a new session gets.
    public var smallTalk = false
    /// Questions to tap next (after a greeting or "what can you do").
    public var followUps: [String] = []
    /// The person's own model that answered ("gemma4:26b"); nil for Apple Intelligence or a worked-out answer.
    public var answeredBy: String? = nil
    /// Why their own model didn't answer, when it was meant to.
    public var note: String? = nil
    /// True when Apple Intelligence wrote this answer. Optional so chats saved before it was recorded still open.
    public var answeredByApple: Bool? = nil
    /// True when nothing could answer: the answer is "couldn't answer" or Finances' help text. Optional so chats saved
    /// before it was recorded still open.
    public var unanswered: Bool? = nil
    public var pending = true
    /// True when the question was stopped before it was answered (Esc in `finances`): it stays in the chat with no
    /// answer, and it's never saved.
    public var stopped: Bool {
        get { stoppedFlag == true }
        set { stoppedFlag = newValue ? true : nil }
    }
    /// `stopped` as it's kept: optional, so chats saved before it existed still open.
    var stoppedFlag: Bool? = nil

    /// The saved fields for an answer. The flags above are how saved chats record its provenance.
    mutating func apply(_ a: AskAnswer) {
        answer = a.text
        recap = a.recap
        sources = a.sources
        charts = a.charts
        exports = a.exports.isEmpty ? nil : a.exports
        followUps = a.followUps
        note = a.note
        switch a.provenance {
        case .smallTalk: smallTalk = true; computedDirectly = true
        case .computed, .fallback: computedDirectly = true
        case .appleModel: answeredByApple = true
        case .localModel(let model): answeredBy = model
        case .unanswered: unanswered = true
        }
    }
}
