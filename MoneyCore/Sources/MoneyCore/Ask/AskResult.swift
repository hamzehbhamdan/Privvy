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
