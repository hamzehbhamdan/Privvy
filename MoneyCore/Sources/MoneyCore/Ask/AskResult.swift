import Foundation

/// Where an answer's figures came from, shown under the answer: an icon, what it is, when, and the figure.
public struct AskSource: Sendable, Hashable, Codable {
    /// SF Symbol.
    public var icon: String
    /// "Coffee", "Starbucks", "Budget".
    public var title: String
    /// "Nov 1–30 · 30 purchases".
    public var detail: String
    /// "$272.80".
    public var value: String?
    /// Which places it counted, for a phrase like "coffee": "Corner Bean Coffee, Starbucks and 2 more".
    public var note: String? = nil
    /// The figures this source stands behind. The answer shows the source when it mentions one of them.
    public var figures: [Cents] = []
    /// For a phrase like "coffee": the list the person can review, so answers use exactly the places they choose.
    public var review: AskReview? = nil
}

/// A phrase's list of places, as an answer offers it for review.
public struct AskReview: Sendable, Hashable, Identifiable, Codable {
    /// The phrase's words ("coffee").
    public var phrase: String
    /// As a title ("Coffee") and in a sentence ("coffee", "Starbucks").
    public var title: String
    public var name: String
    /// The answer's dates and question, so the answer can be worked out again after the review.
    public var range: DayRange
    public var question: String
    /// True when the person already has a list for this phrase.
    public var reviewed: Bool
    public var id: String { phrase }
}

/// A file Ask offers under an answer. Only the request is kept, in the chat and its history: the file itself is
/// made when the person saves or shares it, from the numbers as they are then.
public struct AskExport: Sendable, Hashable, Codable, Identifiable {
    public var id = UUID()
    public var request: ExportRequest
    /// "Starbucks transactions".
    public var title: String
}

/// The one figure a tool's result answers with, chosen by the model's `figure` argument.
public struct AskHeadline: Sendable, Equatable {
    /// Two headlines are the same figure when their value and label match; the words for below zero follow from the label.
    public static func == (a: AskHeadline, b: AskHeadline) -> Bool { a.value == b.value && a.label == b.label }

    public enum Value: Sendable, Equatable { case money(Cents), count(Int) }
    public var value: Value
    /// As it reads in a sentence: "free to spend", "spent so far".
    public var label: String
    /// For an amount that can fall below zero: how it reads then, with its direction in words ("more than is free to
    /// spend"), so the answer never starts with a minus sign. The value itself keeps its sign.
    public var negative: String?

    public init(_ value: Value, _ label: String, negative: String? = nil) {
        self.value = value; self.label = label; self.negative = negative
    }
    static func money(_ cents: Cents, _ label: String, negative: String? = nil) -> AskHeadline {
        AskHeadline(.money(cents), label, negative: negative)
    }
    static func count(_ n: Int, _ label: String) -> AskHeadline { AskHeadline(.count(n), label) }

    /// True when the value is below zero and has its own words for that.
    var isBelowZero: Bool {
        if case .money(let c) = value, c < 0, negative != nil { return true }
        return false
    }

    /// The value as the app writes it: money as money, a count as a plain number. Below zero (with words for it) the
    /// amount alone: "$395.99", not "-$395.99".
    var text: String {
        switch value {
        case .money(let c): MoneyFormat.string(isBelowZero ? -c : c)
        case .count(let n): n.formatted()
        }
    }

    /// The label that goes with `text`.
    var shownLabel: String { isBelowZero ? negative ?? label : label }

    /// "$787.72 free to spend": how a sentence starts.
    var phrase: String { "\(text) \(shownLabel)" }
}

/// One tool result: `detail` goes to the model, `source` is shown under the answer, `sentence` is the answer
/// written straight from the numbers (used offline, and whenever the model's wording can't be trusted).
public struct AskResult: Sendable, Identifiable, Equatable {
    public var id = UUID()
    public var tool: String
    public var source: AskSource?
    public var detail: String
    public var sentence: String
    /// A chart to show under the answer (showChart only).
    public var chart: AskChart? = nil
    /// The dates the result covers, so a follow-up ("what about Starbucks?") can keep them.
    public var range: DayRange? = nil
    /// Shown as written, never reworded by the model: what it says about how sure it is matters.
    public var verbatim = false
    /// When which places count is the app's guess (no reviewed list): the phrase as it reads in a sentence ("coffee").
    public var guess: String? = nil
    /// A file to offer under the answer (exportData only).
    public var export: AskExport? = nil
    /// The figure the model chose to answer with; nil when it chose none, or the tool can't give it.
    public var headline: AskHeadline? = nil
    /// The sentence without its headline lead; nil when no lead was put on (then `sentence` is the body).
    public var body: String? = nil
    /// The `figure` the model asked this tool for, as it wrote it (empty when it wrote none); nil when no headline was put
    /// on. When a named account or service set the headline, this is still the model's own word, not the item.
    public var figure: String? = nil

    /// The result with its headline first: in the sentence ("$787.72 free to spend."), and as the detail's first line.
    /// The headline's amount joins the source's figures, so an answer that states it passes the made-up-figure check.
    ///
    /// A guess about which places count keeps its headline (the eval reads it) but is never put in front of the
    /// caveat: its sentence and detail still open with how unsure it is. (A guess that found nothing is given none.)
    func leading(with h: AskHeadline?, figure: String? = nil) -> AskResult {
        guard let h, !isError else { return self }
        var r = self
        r.headline = h
        r.body = sentence
        r.figure = figure
        if guess == nil {
            r.sentence = "\(h.phrase). " + sentence
            r.detail = (h.isBelowZero ? "Headline: \(h.phrase).\n" : "Headline: \(h.label) \(h.text).\n") + detail
        }
        if case .money(let c) = h.value, r.source != nil, !(r.source?.figures.contains(c) ?? false) {
            r.source?.figures.append(c)
        }
        return r
    }

    /// The tool refused the call (a bad argument): the model hears why, the person never does.
    var isError: Bool { detail.hasPrefix("Error:") }

    /// How a guess about which places count (`guess`) points at its list, which the app shows under the answer. Only
    /// these sentences point there, so `AskAnswer.textAlone` can say where places are chosen instead.
    static let reviewToMakeExact = "Review the list to make it exact."
    static let reviewToAddPlaces = "Review the list to add places."
    static let reviewBelow = "Review the list below to make it exact."
    static let pointers = [reviewToMakeExact, reviewToAddPlaces, reviewBelow]
}

/// What the tools know about the question beyond the model's arguments.
public struct AskContext: Sendable {
    /// The question in the user's own words.
    public var question = ""
    /// The dates the question names, or a follow-up carries over. They win over the model's dates.
    public var range: DayRange?
    /// The question before it in the chat, for "export those".
    public var previous: String? = nil

    public init(question: String = "", range: DayRange? = nil, previous: String? = nil) {
        self.question = question
        self.range = range
        self.previous = previous
    }
}

/// Thread-safe collector for the tool calls Apple Intelligence makes while answering one question.
final class AskToolLog: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [AskResult] = []
    private var current = AskContext()

    /// The question being answered and the dates it names.
    var context: AskContext {
        get { lock.lock(); defer { lock.unlock() }; return current }
        set { lock.lock(); current = newValue; lock.unlock() }
    }

    func record(_ r: AskResult) { lock.lock(); items.append(r); lock.unlock() }

    func drain() -> [AskResult] {
        lock.lock(); defer { lock.unlock() }
        let out = items
        items = []
        return out
    }
}
