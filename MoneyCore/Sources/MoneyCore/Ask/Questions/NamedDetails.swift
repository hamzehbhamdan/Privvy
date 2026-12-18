import Foundation

/// What a question names that the type shown for it might leave out (guard B). Read by code alone, from the words.
public struct NamedDetails: Sendable, Equatable {
    /// A store or category (what the gate reads with spendOn).
    public var things = false
    /// An account named by name ("my Granite card").
    public var accounts = false
    /// A recurring bill or subscription named.
    public var bills = false
    /// "Than usual", "typical", "normal" or "average": the question sets a figure against the person's usual.
    public var usual = false
    /// "Higher than … ago": a figure set against a past date.
    public var past = false
    /// "Each month" / "month by month" over a span, on a store or category: a row per month.
    public var perMonth = false

    public init() {}

    public var isEmpty: Bool { self == NamedDetails() }

    // The cue table: the types that answer each cue. Written from `QuestionKind.all`.
    /// "Than usual" and the like: average spending or income, cash flow (income against spending, on average), and
    /// runway (savings over average spending).
    static let usualKinds: Set<String> = ["spendAverage", "incomeAverage", "cashFlow", "runway"]
    /// Against a past date ("higher than a month ago"): net worth (now, and over a span), and one month against another
    /// (two places side by side stay as they are). Plain net worth stays: dev6 had right answers there.
    static let pastKinds: Set<String> = ["netWorth", "netWorthChange", "netWorthHigh", "monthCompare", "spendCompare"]
    /// Types that show every account (or every bill), so a named one is among what they show.
    /// A row (or a figure) per month: the monthly average (it lists the months), income's, cash flow, and the months
    /// ranked or set side by side.
    static let perMonthKinds: Set<String> = ["spendAverage", "incomeAverage", "cashFlow", "monthRank", "monthCompare"]
    static let allAccounts: Set<String> = ["allBalances", "netWorth", "cardDebt", "investments", "runway", "cardPayment"]
    static let allBills: Set<String> = ["subscriptions", "billsTotal", "upcoming", "cardPayment"]

    /// Whether `kind`, read as `reading`, leaves out something named. The things check is the gate's: the shown type
    /// reads no store, stream or account (spendOn reads the store it names, so it is never ignoring one).
    public func ignored(by kind: QuestionKind, reading r: Reading) -> Bool {
        let readsAny = !r.things.isEmpty || !r.streams.isEmpty || !r.accounts.isEmpty
        if things, kind.id != "spendOn", !readsAny { return true }
        if accounts, !readsAny, !Self.allAccounts.contains(kind.id) { return true }
        if bills, !readsAny, !Self.allBills.contains(kind.id) { return true }
        if usual, !Self.usualKinds.contains(kind.id) { return true }
        if perMonth, !Self.perMonthKinds.contains(kind.id) { return true }
        if past, !Self.pastKinds.contains(kind.id) { return true }
        return false
    }
}

extension Questions {
    /// What the question names, from code's own readers (as the shown type would not see it).
    public func named(_ nq: String) async -> NamedDetails {
        var n = NamedDetails()
        let spendOn = TypedAsk.spendOn
        if stopsUnknowable(nq, spendOn) == nil { n.things = !(await read(nq, for: spendOn, fill: nil).things.isEmpty) }
        // By name, with every word of the name said: one word of "Rainy Day Savings" ("day") is not the account.
        let said = " " + MerchantMatch.key(nq) + " "
        n.accounts = k.accountsNamed(nq).contains { a in
            let tokens = MerchantMatch.key(a.name).split(separator: " ").map(String.init)
            // A retirement account is named by its token ("401k", "IRA"), not by letters inside another word ("Mirage").
            if tokens.contains(where: { ["401", "401k", "ira"].contains($0) }) { return true }
            let words = tokens
                .filter { $0.count >= 3 && !["card", "account", "the", "rewards", "checking", "savings"].contains($0) }
            return words.allSatisfy { said.contains(" \($0) ") }
        }
        n.bills = !k.streamsNamed(nq).isEmpty
        let l = " " + k.lower(nq) + " "
        // On word boundaries ("abnormal" and "atypical" are not cues). A bill or subscription named with no span is
        // answered by its usual monthly figure, so a bare usual-word is not a detail there; "than usual" and the like
        // (the comparison) stay.
        let comparison = l.range(of: #"\bthan (usual|normal|typical|average)\b"#, options: .regularExpression) != nil
        let bare = l.range(of: #"\b(typical|typically|normal|normally|average)\b"#, options: .regularExpression) != nil
        let spanNamed = k.periodNamed(nq) != nil || k.monthsSpan(nq) != nil
        n.usual = comparison || (bare && !(n.bills && !spanNamed))
        // A comparison word, then "than", then a time ago ("higher than it was three months ago").
        n.past = l.range(of: #"\b(higher|lower|more|less|bigger|smaller|greater|up|down|better|worse)\b.*\bthan\b.*\bago\b"#,
                         options: .regularExpression) != nil
        // "Each month" over a span, on a store or category.
        let eachMonth = l.range(of: #"\b(each|every|per) month\b|\bmonth[ -]by[ -]month\b"#, options: .regularExpression) != nil
        // A bill named ("what do I pay Spotify each month") is its own monthly figure: the bill types answer it, so it is
        // not a row per month asked for.
        if eachMonth, n.things, !n.bills {
            let several = k.periodNamed(nq).map { $0.range.start.monthKey != $0.range.end.monthKey } ?? false
            n.perMonth = several || k.monthsSpan(nq) != nil
        }
        return n
    }
}
