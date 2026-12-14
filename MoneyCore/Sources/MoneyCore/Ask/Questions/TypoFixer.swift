import Foundation

/// Reads typos and slang as the words code knows ("chekcing balnce" is "checking balance"), so the readers in
/// `QuestionWords` can find them. Apple reads the question as typed; code reads this version.
public enum TypoFixer {
    /// Words people shorten or misspell, read as the words the readers know.
    static let slang: [String: String] = [
        "enuf": "enough", "ytd": "this year", "tmrw": "tomorrow", "tmr": "tomorrow", "rn": "right now", "cc": "credit card",
        "thx": "thanks", "u": "you", "ur": "your", "pls": "", "plz": "", "nite": "night", "tonite": "tonight", "wat": "what",
        "whyd": "why did", "whats": "what's", "hows": "how's", "im": "i'm", "dont": "don't", "cant": "can't",
    ]

    /// The question with typos and slang read as words code knows. Numbers, amounts and words it can't place stay as
    /// written. `isWord`: whether the system's spelling dictionary knows a word. `names`: the person's own category and
    /// place words; a long word one letter off one of them is corrected even when the dictionary knows it ("hosehold").
    public static func normalized(_ question: String, vocabulary: Set<String>, names: Set<String> = [],
                                  isWord: (String) -> Bool) -> String {
        var out: [String] = []
        for raw in question.split(separator: " ", omittingEmptySubsequences: true).map(String.init) {
            let trail = raw.reversed().prefix { !$0.isLetter && !$0.isNumber }
            let core = String(raw.dropLast(trail.count))
            let lower = core.lowercased()
            if let s = slang[lower] { if !s.isEmpty { out.append(s + String(trail.reversed())) }; continue }
            let nearName = lower.count >= 7 && names.contains { abs($0.count - lower.count) <= 1 && distance(lower, $0) == 1 }
            guard lower.count >= 4, lower.allSatisfy(\.isLetter), !vocabulary.contains(lower), nearName || !isWord(lower) else { out.append(raw); continue }
            let limit = lower.count >= 7 ? 2 : 1
            let close = vocabulary.filter { abs($0.count - lower.count) <= limit }.map { ($0, distance(lower, $0)) }.filter { $0.1 <= limit }
            let best = close.map(\.1).min()
            let picks = close.filter { $0.1 == best }.map(\.0)
            out.append(picks.count == 1 ? picks[0] + String(trail.reversed()) : raw)
        }
        return out.joined(separator: " ")
    }

    /// Optimal string alignment distance (a swap of two neighbours counts as one edit).
    static func distance(_ a: String, _ b: String) -> Int {
        let a = Array(a), b = Array(b)
        var d = Array(repeating: Array(repeating: 0, count: b.count + 1), count: a.count + 1)
        for i in 0...a.count { d[i][0] = i }
        for j in 0...b.count { d[0][j] = j }
        for i in stride(from: 1, through: a.count, by: 1) {
            for j in stride(from: 1, through: b.count, by: 1) {
                let cost = a[i - 1] == b[j - 1] ? 0 : 1
                d[i][j] = min(d[i - 1][j] + 1, d[i][j - 1] + 1, d[i - 1][j - 1] + cost)
                if i > 1, j > 1, a[i - 1] == b[j - 2], a[i - 2] == b[j - 1] { d[i][j] = min(d[i][j], d[i - 2][j - 2] + 1) }
            }
        }
        return d[a.count][b.count]
    }

    /// The person's own category and place words (6 letters or more).
    public static func names(_ q: Questions) -> Set<String> {
        var words = Set<String>()
        func add(_ text: String) {
            for w in text.lowercased().split(whereSeparator: { !$0.isLetter }) where w.count >= 6 { words.insert(String(w)) }
        }
        q.ins.ledger.categories.forEach { add($0.name); add($0.id.rawValue) }
        q.s.merchantCandidates(in: nil).forEach { add($0.name) }
        return words
    }

    /// Words a typo can be read as: the known phrases, a fixed word list, and the person's own names.
    public static func vocabulary(_ q: Questions) -> Set<String> {
        var words = Set<String>()
        func add(_ text: String) {
            for w in text.lowercased().split(whereSeparator: { !$0.isLetter }) where w.count >= 3 { words.insert(String(w)) }
        }
        phrases.forEach(add)
        q.ins.ledger.categories.forEach { add($0.name); add($0.id.rawValue) }
        q.k.visibleAccounts.forEach { add($0.name) }
        q.k.activeOut.forEach { add($0.merchant) }
        q.s.merchantCandidates(in: nil).forEach { add($0.name) }
        fixedWords.forEach { words.insert($0) }
        return words
    }

    static let fixedWords = ["checking", "balance", "balances", "income", "emergency", "enough", "budget", "savings", "subscriptions", "spending",
         "afford", "account", "accounts", "investments", "portfolio", "paycheck", "transactions", "purchases", "groceries",
         "restaurants", "month", "months", "week", "weeks", "year", "years", "today", "tomorrow", "yesterday", "money",
         "much", "what", "where", "when", "which", "much", "have", "spent", "spend", "worth", "credit", "debt", "card", "cards",
         "rent", "bills", "bill", "save", "saved", "saving", "earn", "earned", "owe", "this", "last", "next", "status",
         "check", "cash", "fund", "price", "cost", "total", "average", "show", "list", "find", "help", "with", "about",
         "that", "from", "your", "mine", "they", "them", "there", "their", "would", "could", "should", "will", "does",
         "doing", "going", "much", "many", "more", "less", "most", "least", "over", "under", "into", "lately", "recent",
         "recently", "every", "each", "trip", "vacation", "laptop", "phone", "dinner", "lunch", "coffee", "gift", "shoes",
         "november", "october", "december", "september", "january", "february", "march", "april", "june", "july", "august"]

    /// Every phrase of the prototype's keyword router (its rules, the tuned ones and the extra ones), in that order.
    /// Only the words matter here, as the words a typo can be read as.
    static let phrases: [String] = [
        "afford", "can i buy", "should i buy", "enough money for", "enough for a", "free to spend",
        "how much can i spend", "before payday", "before my paycheck", "broke", "fit in my budget", "put me over",
        "over budget if", "subscription", " subs ", " subs?", "cancel", "membership", "recurring", "streaming",
        "charging me", "go up in price", "price increase", "pay off", "payoff", "paid off", " apr", "interest",
        "credit card debt", "card debt", "minimum payment", "avalanche", "snowball", "balance transfer",
        "utilization", "debt free", "debt-free", "get out of debt", "emergency", "rainy day", "cushion",
        "safety net", "lost my job", "lose my job", "live off", "money last", "savings last", "months of expenses",
        "surprise", "why did i spend", "why was", "what changed", "different", "compared to", " vs ", " vs. ",
        "versus", "more than usual", "spike", "go up", "went up", "spending up", "biggest change", "new places",
        "one-off", "how come", "50/30/20", "50 30 20", "needs vs wants", "needs and wants", "take home", "take-home",
        "savings rate", "percent of my income", "% of my", "portion of my income", "fixed costs",
        "split my paycheck", "paycheck go", "paycheck split", "income varies", "irregular", "pay myself",
        "side income", "freelance", "client", "estimated tax", "quarterly tax", "set aside for tax", "slow month",
        "income steady", "lowest income", "worst month for income", "invest", "portfolio", "401k", "401(k)", " ira",
        "holding", "stocks", "bonds", " vti", "fees", "rate of return", "gains", "diversified", "retirement",
        "spend", "spent", "spending", "blown", "blew", "cost me", "budget", "on track", "budgt", "due", "bills",
        "bill ", "upcoming", "coming up", "coming out", "next paycheck", "net worth", "networth", "richer", "poorer",
        "balance", "checking", "account", "how much money do i have", "overdrawn", "owe ", "find ", "transaction",
        "purchases", "search", "list my", "how many times", "charge from", "refund", "charged twice",
        "biggest purchase", "earn", "income", "made in", "make in", "paycheck amounts", "weather", "poem",
        "credit score", "bitcoin", "stock market", "get rich", "stressed", "transfer $", "who are you",
        "what can you do", "if i buy", "ok if i buy", "aford", "lowest balance", "before my next paycheck",
        "money go", "needs vs wants", "needs and wants", "of my paycheck", "of my income", "tax will i owe",
        "how much tax", "lowest balance", "swing", "doable", "realistic", "a day on", "can i get away", "did i save",
        "do i save", "i saved", "am i saving", "save each", "saving each", "left after", "left over each",
        "income vs", "vs my income", "income and spending", "income versus", "for my income", "of my pay", "on hand",
        "of spending do", "savings cover", "more in savings", "enough in savings", "changed", "most expensive month",
        "cheapest month", "interest did i earn", "interest earned", "interest i earned", "earn in interest",
        "income this", "bills due", "due before", "coming out of", "cover my bills", "cover bills", "due soon",
        "net worth", "networth", "what did i buy", "trips", "times did i", "purchases at", "charges at",
        "carrying a balance", "month to month", "owe on my card", "owe on my credit",
    ]
}
