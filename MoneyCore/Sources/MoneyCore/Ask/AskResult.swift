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

    public init(icon: String, title: String, detail: String, value: String?, note: String? = nil, figures: [Cents] = [],
                review: AskReview? = nil) {
        self.icon = icon; self.title = title; self.detail = detail; self.value = value; self.note = note
        self.figures = figures; self.review = review
    }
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

    public init(phrase: String, title: String, name: String, range: DayRange, question: String, reviewed: Bool) {
        self.phrase = phrase; self.title = title; self.name = name; self.range = range; self.question = question
        self.reviewed = reviewed
    }
}

/// A file Ask offers under an answer. Only the request is kept, in the chat and its history: the file itself is
/// made when the person saves or shares it, from the numbers as they are then.
public struct AskExport: Sendable, Hashable, Codable, Identifiable {
    public var id = UUID()
    public var request: ExportRequest
    /// "Starbucks transactions".
    public var title: String

    public init(request: ExportRequest, title: String) {
        self.request = request
        self.title = title
    }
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
    /// For Siri: the same answer without a bulleted list. Nil means `sentence`.
    public var spoken: String? = nil
    /// A file to offer under the answer (exportData only).
    public var export: AskExport? = nil

    public init(tool: String, source: AskSource?, detail: String, sentence: String, chart: AskChart? = nil,
                range: DayRange? = nil, verbatim: Bool = false, guess: String? = nil, spoken: String? = nil,
                export: AskExport? = nil) {
        self.tool = tool; self.source = source; self.detail = detail; self.sentence = sentence; self.chart = chart
        self.range = range; self.verbatim = verbatim; self.guess = guess; self.spoken = spoken; self.export = export
    }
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

/// Thread-safe collector for the tool calls made while answering one question.
public final class AskToolLog: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [AskResult] = []
    private var current = AskContext()

    public init() {}

    /// The question being answered and the dates it names.
    public var context: AskContext {
        get { lock.lock(); defer { lock.unlock() }; return current }
        set { lock.lock(); current = newValue; lock.unlock() }
    }

    public var question: String { context.question }

    public func record(_ r: AskResult) { lock.lock(); items.append(r); lock.unlock() }

    public func drain() -> [AskResult] {
        lock.lock(); defer { lock.unlock() }
        let out = items
        items = []
        return out
    }
}
