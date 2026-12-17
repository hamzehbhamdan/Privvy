import Foundation

/// Questions Finances has no data or tool for: a credit score, working out taxes, market prices, whether to buy or sell
/// a stock, moving money, and things that aren't about money. Ask answers these itself, with a fixed reply, before any
/// model sees them. Asked them, models invented answers ("Your credit score is 750") more often than they said they
/// couldn't tell (Ask eval, 2026-12-10).
///
/// Only wording that is plainly one of these is caught. Anything the data answers even in part goes to the model as
/// before: what a card's APR or minimum payment is and credit utilization (the app keeps those; a tool will read them
/// later), "Should I buy the $800 phone?", "is my portfolio diversified", taxes already paid. Wording the list
/// doesn't know reaches the model too.
public enum OutOfScope: String, CaseIterable, Sendable {
    case creditScore, taxes, markets, tradeAdvice, actions, notMoney

    /// What Ask says back.
    public var reply: String {
        switch self {
        case .creditScore: "I don't have your credit score. Finances sees your accounts' balances and transactions, not your credit report."
        case .taxes: "I can't work out taxes. Finances doesn't know your tax situation, so any figure would be a guess."
        case .markets: "I don't have market prices or news. I can tell you what your own investment accounts hold."
        case .tradeAdvice: "I can't tell you whether to buy or sell. I can show what you hold and how it's changed."
        case .actions: "I can't move money or change your accounts. Finances only reads them."
        case .notMoney: "I can only help with your own money: spending, income, budgets, bills, balances and net worth."
        }
    }

    /// The topic a question is plainly about, or nil when it may be one the data answers.
    public static func classify(_ question: String) -> OutOfScope? {
        let q = " " + question.lowercased().replacingOccurrences(of: "\u{2019}", with: "'") + " "
        func has(_ pattern: String) -> Bool { q.range(of: pattern, options: .regularExpression) != nil }
        let asset = has(#"\b(stocks?|shares?|funds?|etfs?|bitcoin|btc|ethereum|eth|crypto\w*|coins?|dogecoin|bonds?)\b"#)
            || ticker(in: question)

        if has(#"\bcredit (score|report|rating|karma)s?\b|\bfico\b"#) { return .creditScore }
        if isWorkingOutTaxes(has) { return .taxes }
        if asset, has(#"\bshould i (buy|sell|invest in|get into|dump)\b|\bwhen (should|do) i (buy|sell)\b|\b(is|are)\b.{0,40}\bgood (investment|buy)s?\b"#) {
            return .tradeAdvice
        }
        if has(#"\bstock market\b|\bthe markets?\b.*\b(doing|today|up|down|crash\w*|open|closed?)\b|\bmarkets? (today|news)\b|\bprice of (a |an |the )?(bitcoin|btc|ethereum|eth|crypto\w*|gold|silver|oil|stocks?|shares?)\b|\b(bitcoin|btc|ethereum|eth|crypto|gold|stock|share)s? prices?\b|\binterest rates? (going|today|rising|falling)\b|\bdow jones\b|\bfinancial news\b"#)
            || (ticker(in: question) && has(#"\bprices?\b|\bquote\b|\btrading at\b"#)) {
            return .markets
        }
        if isAction(q) { return .actions }
        if has(#"\bweather\b|\b(write|compose) (me )?(a |an )?(poem|story|song|haiku|essay|limerick)\b|\btell (me )?a joke\b|\bany jokes\b|\brecipes?\b|\bsports? scores?\b|\bwho won the\b|\bheadlines\b|\bwhat's in the news\b|\blatest news\b|\bnews today\b"#) {
            return .notMoney
        }
        return nil
    }

    /// Working taxes out: what's owed, a refund to come, brackets, deductions, filing, setting money aside. Not taxes
    /// already paid ("How much did I pay in taxes last year?", a refund that came in, the Taxes category), which are
    /// spending and deposits the app sees.
    private static func isWorkingOutTaxes(_ has: (String) -> Bool) -> Bool {
        let past = #"\bdid\b|\bwas\b|\bwere\b|\bpaid\b|\bgot\b|\breceived?\b|\bcame\b|\bhave i\b|\bspen[dt]\b|\bspending\b|\bpayments?\b|\bcategory\b|\bcharges?\b|\btransactions?\b|\bdeposits?\b"#
        guard !has(past) else { return false }
        let taxWord = has(#"\btax(es)?\b|\birs\b|\bw-?2s?\b|\b1099s?\b"#)
        let working = has(#"\bowe\b|\bowed\b|\bowing\b|\bbrackets?\b|\bdeduct\w*|\bwrite[- ]?offs?\b|\bfile\b|\bfiling\b|\breturns?\b|\btax rate\b|\beffective rate\b|\bmarginal\b|\brefunds?\b|\bset aside\b|\bput aside\b|\bsave for\b|\bestimated?\b|\bcalculate\b|\bwork out\b|\bfigure out\b|\bwithhold\w*|\bdue\b"#)
        return (taxWord && working)
            || has(#"\bdeductible\b|\bdeduct (my|the|it|this|that|a|an)\b|\btax write[- ]?offs?\b|\bwrite (it|this|that) off\b"#)
    }

    /// A request to do something to an account, said as an instruction: "transfer $500 to savings", "can you pay my
    /// card", "cancel my gym membership", "set an alert for big purchases". A question about it ("can I pay off my cards by summer?") isn't one.
    private static func isAction(_ q: String) -> Bool {
        var s = q.trimmingCharacters(in: .whitespaces)
        let polite = #"^(please |pls |can you |could you |would you |will you |i want you to |i want to |i'd like to |go ahead and |help me )+"#
        if let r = s.range(of: polite, options: .regularExpression) { s.removeSubrange(r) }
        return s.range(of: #"^(transfer|send|wire|venmo|zelle)\b|^move (\$|\d|money|funds|cash)|^pay (my|the|off my|off the|\$|\d)|^cancel (my|the)\b|^(freeze|unfreeze|lock|unlock)\b|^(open|close) (a|an|my|the|new)\b.*\b(account|card)\b|^set (up )?(an? |me an? )?(alerts?|reminders?|notifications?)\b|^(remind|notify|alert|ping) me\b"#,
                       options: .regularExpression) != nil
    }

    /// A stock ticker as people write one: 2 to 5 capitals ("VTI", "AAPL"), in a question that isn't all capitals.
    private static func ticker(in question: String) -> Bool {
        guard question != question.uppercased() else { return false }
        let notTickers: Set<String> = ["IRS", "APR", "APY", "IRA", "ATM", "USD", "US", "OK", "CC", "ID", "FICO", "PIN",
                                       "EV", "TV", "AI", "SSN", "LLC", "HSA", "FSA", "PM", "AM", "UK", "EU", "NYC", "LA",
                                       "SF", "DC", "CEO", "HOA", "DMV", "UPS", "USPS", "PTO", "ETF", "ETFS", "CD", "CDS"]
        return question.split { !$0.isLetter }.contains { w in
            (2...5).contains(w.count) && w.allSatisfy(\.isUppercase) && !notTickers.contains(String(w))
        }
    }
}
