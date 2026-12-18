import Foundation

/// A period the question names, with the words that say it ("last month", "this year", "in March").
public struct Period: Sendable, Hashable {
    public var range: DayRange
    public var words: String
    public init(range: DayRange, words: String) {
        self.range = range
        self.words = words
    }
}

/// One thing a question is about: a category, a store, or a list of places a word names ("coffee").
public enum Thing: Sendable, Hashable {
    case category(CategoryID)
    case store(String)
    case list(phrase: String, title: String)
}

/// An account as the question names it: a kind ("checking", "cards") or one by name.
public struct AccountPick: Sendable, Hashable {
    public var label: String
    public var cents: Cents
    public var kind: String
    public init(label: String, cents: Cents, kind: String) {
        self.label = label
        self.cents = cents
        self.kind = kind
    }
}

/// Everything code read from a question's words. The answers read only this, never the words.
public struct Reading: Sendable, Hashable {
    public var period: Period?
    public var things: [Thing] = []
    public var loose: [CategoryID] = []
    public var accounts: [AccountPick] = []
    public var streams: [RecurringStream] = []
    public var amount: Cents?
    /// monthPair: 0 or 2.
    public var months: [MonthKey] = []
    /// The one span the question names (what the prototype read as `span`).
    public var span: NetWorthRange?
    /// netWorthChange may name 2, in the order named; with one or none named it holds `span` alone.
    public var spans: [NetWorthRange] = []
    public var days: Int?
    public var month: MonthKey?
    // What the prototype's answers read from the words, now part of the reading:
    /// spendAverage, incomeAverage: the months to average over. cashFlow: the span of months it names.
    public var overMonths: Int?
    /// cashFlow: each month asked for over a period of whole months ("each month since July", "per month Aug–Oct").
    public var eachMonth = false
    /// cardPayment, payFrom: credit cards named, by account name.
    public var cards: [String] = []
    /// payFrom: "together", "combined", "both", "total"; recurringCompare: also "save", "cancel", "cut".
    public var together = false
    /// payFrom: a card's payment due rather than its whole balance. A card named is paid by its payment due unless the
    /// words say its balance ("pay off", "in full", "the whole balance").
    public var cardPaymentsOnly = false
    /// incomeIn: the interest that came in is asked about ("how much interest did my savings earn"), and the accounts
    /// named for it, by name (none: across accounts).
    public var interestOnly = false
    public var interestAccounts: [String] = []
    /// recurringOne, recurringCompare, subscriptions, spendAverage: what dropping it would save is asked ("if I cancel …").
    public var asksSaving = false
    /// recurringOne, recurringCompare, subscriptions, billsTotal: yearly figures are asked for ("over the year", "per year",
    /// "annually"). Only the figures the answer shows change; the type stays.
    public var yearly = false
    /// bigPurchases: the biggest purchases asked for, with no amount ("my biggest purchase this month").
    public var biggest = false
    /// topStores: how many places to list (nil: 5).
    public var count: Int?
    /// monthRank: this month so far is ranked with the full months (it's left out unless the question says otherwise).
    public var withThisMonth = false
    /// Typed only: lines to say before the answer (freelance and essentials).
    public var notes: [String] = []
    public var appleFilled: [String] = []

    public init() {}
}

/// The places an answer by a list counted, so the screen can show them and open the list to change it.
public struct PlacesUsed: Sendable, Equatable {
    /// "Coffee".
    public var title: String
    /// Counted, biggest first, with their spending in the answer's period.
    public var places: [MerchantCandidate]
    /// True when the person saved this list. Until then the places are the AI's picks.
    public var checked: Bool
    /// What the place list screen opens.
    public var review: AskReview

    public init(title: String, places: [MerchantCandidate], checked: Bool, review: AskReview) {
        self.title = title
        self.places = places
        self.checked = checked
        self.review = review
    }
}

/// What an answer says: the title Apple checks (`description`), the text, and every figure in it.
public struct QuestionAnswer: Sendable, Equatable {
    public var description: String
    public var text: String
    public var figures: [Cents]
    /// One for each list of places the answer is by, in the sentence's order. Empty when it's by none.
    public var places: [PlacesUsed]
    /// Set when the answer reads better with a chart (see `Questions.chart`).
    public var chart: AskChart?
    /// Set when the answer names several things: the card shows it as a lead and rows. Its figures are `text`'s.
    public var list: AnswerList?

    public init(description: String, text: String, figures: [Cents], places: [PlacesUsed] = [], chart: AskChart? = nil,
                list: AnswerList? = nil) {
        self.description = description
        self.text = text
        self.figures = figures
        self.places = places
        self.chart = chart
        self.list = list
    }
}

/// An answer that names several things, as the card shows it: a lead, one row per thing, and what follows.
public struct AnswerList: Sendable, Equatable {
    /// The sentence before the rows, ending in a colon when the rows continue it ("Your net worth is $108,582.01:").
    public var lead: String
    public var rows: [AnswerRow]
    /// What follows the rows (a total, a note), or "".
    public var after: String

    public init(lead: String, rows: [AnswerRow], after: String = "") {
        self.lead = lead
        self.rows = rows
        self.after = after
    }

    /// Whether `chart` only repeats these rows: a ranked chart whose points are the rows in order, with the same labels
    /// and amounts, where the last point may instead be "Other" adding up the rows from there on (a ranked chart keeps
    /// its top 7). The card leaves such a chart out and draws share bars on the rows instead.
    public func repeats(_ chart: AskChart?) -> Bool {
        guard let chart, chart.style == .ranked, let last = chart.points.last, chart.points.count <= rows.count else { return false }
        let same = zip(rows, chart.points.dropLast()).allSatisfy { row, point in row.label == point.label && row.cents == point.cents }
        guard same else { return false }
        let rest = rows[(chart.points.count - 1)...]
        // One row left: the chart names it, or calls it "Other" (a ranked chart's 8th point always is).
        if rest.count == 1, let row = rest.first, row.label == last.label, row.cents == last.cents { return true }
        let cents = rest.map(\.cents)
        return last.label == "Other" && !cents.contains(nil) && cents.reduce(Cents(0)) { $0 + ($1 ?? 0) } == last.cents
    }
}

/// One thing in an answer's list.
public struct AnswerRow: Sendable, Equatable {
    /// What the row is: an account, a category, a store, a bill, a month ("Checking", "Greenleaf Market").
    public var label: String
    /// The row's figure, shown on the right; nil when it has none. Written as in the text: a minus row holds its amount.
    public var cents: Cents?
    /// Small text under the label: a share, a date, a count, "spent of $250" ("" when none).
    public var detail: String
    /// Shown with a minus: what's owed or taken away in a breakdown that adds up ("Owed on cards").
    public var minus: Bool

    public init(label: String, cents: Cents?, detail: String = "", minus: Bool = false) {
        self.label = label
        self.cents = cents
        self.detail = detail
        self.minus = minus
    }
}
