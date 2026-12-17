import Foundation

/// Reads typos and slang as the words code knows ("chekcing balnce" is "checking balance"), so the readers in
/// `QuestionWords` can find them. Apple reads the question as typed; code reads this version.
public enum TypoFixer {
    /// Words people shorten or misspell, read as the words the readers know.
    static let slang: [String: String] = [
        "enuf": "enough", "ytd": "this year", "tmrw": "tomorrow", "tmr": "tomorrow", "rn": "right now", "cc": "credit card",
        "thx": "thanks", "u": "you", "ur": "your", "pls": "", "plz": "", "nite": "night", "tonite": "tonight", "wat": "what",
        "whyd": "why did", "whats": "what's", "checkin": "checking", "chking": "checking", "chkg": "checking", "hows": "how's", "im": "i'm", "dont": "don't", "cant": "can't",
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

    // MARK: Readable

    /// The question with numbers, amounts, names and shorthand written the way the readers know them, before
    /// `normalized`. For code only: the classifier reads the question as typed.
    /// - Numbers in words: "a four hundred dollar purchase" is "a $400 purchase", "two hundred and fifty bucks" is
    ///   "$250", "over two hundred" is "over 200", "twenty twenty five" is "2025".
    /// - Amounts in digits: "500 dollars" is "$500", "5k" and "5 grand" are "$5000" ("401k" stays).
    /// - Names typed apart or run together: "dash dine" is "DashDine", "fieldstonefoods" is "Fieldstone Foods".
    /// - Shorthand: "MTD" is "this month", "acct" is "account", "txns" is "transactions", "last-month" is "last month".
    public static func readable(_ question: String, fullNames: [String]) -> String {
        var t = shorthand(question)
        t = spelledNumbers(t)
        t = digitAmounts(t)
        return joinedNames(t, fullNames)
    }

    /// Names a question may type apart or run together: the places, bills and accounts.
    public static func fullNames(_ q: Questions) -> [String] {
        var out: [String] = []
        for n in q.s.merchantCandidates(in: nil).map(\.name) + q.k.activeOut.map(\.merchant) + q.k.visibleAccounts.map(\.name)
            where !out.contains(n) { out.append(n) }
        return out
    }

    static let shorthandWords: [String: String] = [
        "mtd": "this month", "acct": "account", "accts": "accounts", "pmt": "payment", "pmts": "payments",
        "txn": "transaction", "txns": "transactions", "trx": "transactions", "bal": "balance", "bals": "balances",
        "avg": "average", "yr": "year", "yrs": "years", "mo": "month", "mos": "months", "mnth": "month",
        "mnths": "months", "w/o": "without", "approx": "about", "1y": "12 months", "1yr": "12 months",
        "12m": "12 months", "6m": "6 months", "3m": "3 months",
    ]

    /// Shorthand words and hyphenated periods as plain words.
    static func shorthand(_ q: String) -> String {
        var t = q.replacingOccurrences(of: #"(?i)\b(month|year)[- ]to[- ]date\b"#, with: "this $1", options: .regularExpression)
        // "four oh one k", said to a voice assistant, is the 401(k).
        t = t.replacingOccurrences(of: #"(?i)\bfour[- ](oh|o|zero)[- ]one[- ]?k\b"#, with: "401k", options: .regularExpression)
        t = t.replacingOccurrences(of: #"(?i)\b(last|this|next|past)-(week|month|year|quarter)\b"#, with: "$1 $2",
                                   options: .regularExpression)
        t = ordinalDays(t)
        return t.split(separator: " ", omittingEmptySubsequences: false).map { raw -> String in
            let w = String(raw)
            let lead = w.prefix { !$0.isLetter && !$0.isNumber }
            let trail = w.reversed().prefix { !$0.isLetter && !$0.isNumber && $0 != "/" }
            guard lead.count + trail.count < w.count else { return w }
            let core = String(w.dropFirst(lead.count).dropLast(trail.count))
            guard let s = shorthandWords[core.lowercased()] else { return w }
            return String(lead) + s + String(trail.reversed())
        }.joined(separator: " ")
    }

    /// A day said in words after a month name or "the": "december twenty fifth" is "december 25th", "the first" "the 1st".
    static func ordinalDays(_ q: String) -> String {
        let ones = ["first": 1, "second": 2, "third": 3, "fourth": 4, "fifth": 5, "sixth": 6, "seventh": 7, "eighth": 8,
                    "ninth": 9, "tenth": 10, "eleventh": 11, "twelfth": 12, "thirteenth": 13, "fourteenth": 14,
                    "fifteenth": 15, "sixteenth": 16, "seventeenth": 17, "eighteenth": 18, "nineteenth": 19, "twentieth": 20,
                    "thirtieth": 30]
        let months = "january|february|march|april|may|june|july|august|september|october|november|december|jan|feb|mar|apr|jun|jul|aug|sep|sept|oct|nov|dec|the"
        let words = ones.keys.sorted { $0.count > $1.count }.joined(separator: "|")
        guard let re = try? NSRegularExpression(pattern: #"(?i)\b("# + months + #")\s+(?:(twenty|thirty)[- ])?("# + words + #")\b"#) else { return q }
        var t = q
        for m in re.matches(in: q, range: NSRange(q.startIndex..., in: q)).reversed() {
            guard let all = Range(m.range, in: t), let lead = Range(m.range(at: 1), in: t), let one = Range(m.range(at: 3), in: t),
                  var n = ones[t[one].lowercased()] else { continue }
            if let r = Range(m.range(at: 2), in: t) {
                guard n < 10 else { continue }
                n += t[r].lowercased() == "twenty" ? 20 : 30
            }
            // "the first" alone is often "the first time", "the first of": only a day after a month name, or 2+ words.
            if t[lead].lowercased() == "the", m.range(at: 2).location == NSNotFound, n < 10 { continue }
            guard n <= 31 else { continue }
            let suffix = (11...13).contains(n % 100) ? "th" : n % 10 == 1 ? "st" : n % 10 == 2 ? "nd" : n % 10 == 3 ? "rd" : "th"
            t.replaceSubrange(all, with: "\(t[lead]) \(n)\(suffix)")
        }
        return t
    }

    static let units: [String: Int] = [
        "zero": 0, "one": 1, "two": 2, "three": 3, "four": 4, "five": 5, "six": 6, "seven": 7, "eight": 8, "nine": 9,
        "ten": 10, "eleven": 11, "twelve": 12, "thirteen": 13, "fourteen": 14, "fifteen": 15, "sixteen": 16,
        "seventeen": 17, "eighteen": 18, "nineteen": 19,
    ]
    static let tens: [String: Int] = ["twenty": 20, "thirty": 30, "forty": 40, "fifty": 50, "sixty": 60, "seventy": 70,
                                      "eighty": 80, "ninety": 90]
    static let currency: Set<String> = ["dollar", "dollars", "bucks", "buck", "usd"]
    static let amountLead: Set<String> = ["over", "above", "than", "under", "below", "least", "exceeding", "spend", "cost",
                                          "costs", "for", "of"]

    /// Numbers said in words, as digits, where they are an amount or a year (not "which one", "the two cards").
    static func spelledNumbers(_ q: String) -> String {
        // Words with their trailing punctuation apart; "twenty-five" is two words.
        var words: [(core: String, trail: String)] = []
        for raw in q.split(separator: " ", omittingEmptySubsequences: true).map(String.init) {
            let trail = String(raw.reversed().prefix { !$0.isLetter && !$0.isNumber }.reversed())
            let core = String(raw.dropLast(trail.count))
            let parts = core.split(separator: "-").map(String.init)
            if parts.count == 2, parts.allSatisfy({ units[$0.lowercased()] != nil || tens[$0.lowercased()] != nil }) {
                words.append((parts[0], "")); words.append((parts[1], trail))
            } else {
                words.append((core, trail))
            }
        }
        func low(_ i: Int) -> String { i < words.count ? words[i].core.lowercased() : "" }
        func isNumber(_ w: String) -> Bool { units[w] != nil || tens[w] != nil || w == "hundred" || w == "thousand" }
        var out: [String] = []
        var i = 0
        while i < words.count {
            // A year said in two parts: "twenty twenty five", "nineteen ninety".
            if ["twenty", "nineteen"].contains(low(i)), let t = tens[low(i + 1)], words[i].trail.isEmpty {
                var year = (low(i) == "twenty" ? 2000 : 1900) + t
                var end = i + 2
                if let u = units[low(end)], u < 10, words[end - 1].trail.isEmpty { year += u; end += 1 }
                out.append("\(year)" + words[end - 1].trail)
                i = end
                continue
            }
            guard isNumber(low(i)) || (low(i) == "a" && ["hundred", "thousand"].contains(low(i + 1))) else {
                out.append(words[i].core + words[i].trail); i += 1; continue
            }
            var total = 0, current = 0, j = i, scaled = false
            while j < words.count {
                let w = low(j)
                if let u = units[w] { current += u }
                else if let t = tens[w] { current += t }
                else if w == "hundred" { current = max(current, 1) * 100; scaled = true }
                else if w == "thousand" { total += max(current, 1) * 1000; current = 0; scaled = true }
                else if w == "a", ["hundred", "thousand"].contains(low(j + 1)) { current = 1 }
                else if w == "and", scaled, j > i, isNumber(low(j + 1)) { }
                else { break }
                // Punctuation ends a number ("five, and ten").
                if !words[j].trail.isEmpty { j += 1; break }
                j += 1
            }
            let value = total + current
            let next = low(j), prev = i > 0 ? low(i - 1) : ""
            if currency.contains(next) || next == "grand" {
                out.append("$\(next == "grand" ? value * 1000 : value)" + words[j].trail)
                i = j + 1
            } else if scaled || amountLead.contains(prev) {
                out.append("\(value)" + words[j - 1].trail)
                i = j
            } else {
                for k in i..<j { out.append(words[k].core + words[k].trail) }
                i = j
            }
        }
        return out.joined(separator: " ")
    }

    /// "500 dollars", "250 bucks" as "$500", "$250"; "5k", "$5k", "5 grand" as "$5000" ("401k" is an account).
    static func digitAmounts(_ q: String) -> String {
        var t = q.replacingOccurrences(of: #"(?i)(?<![\d$.,])(\d{1,3}(?:,\d{3})+|\d+)(\.\d{1,2})?\s*(?:dollars?|bucks?|usd)\b"#,
                                       with: #"\$$1$2"#, options: .regularExpression)
        guard let re = try? NSRegularExpression(pattern: #"(?i)(?<![\d.])\$?(\d{1,3}(?:\.\d)?)\s*(k|grand)\b"#) else { return t }
        for m in re.matches(in: t, range: NSRange(t.startIndex..., in: t)).reversed() {
            guard let whole = Range(m.range, in: t), let num = Range(m.range(at: 1), in: t), let v = Double(t[num]),
                  v != 401 else { continue }
            t.replaceSubrange(whole, with: "$\(Int((v * 1000).rounded()))")
        }
        return t
    }

    /// A name typed as separate words or run together, as the name: "dash dine" is "DashDine". Also, for code to find
    /// them: a long name one letter off once its words are joined ("sky line fibre" is "Skyline Fiber", "dash diner" is
    /// "DashDine"), one long word of a name typed apart ("north point" is "Northpoint"), and a name's short word spelled
    /// out letter by letter ("i r a" is "IRA").
    static func joinedNames(_ q: String, _ names: [String]) -> String {
        var words = q.split(separator: " ", omittingEmptySubsequences: true).map(String.init)
        func key(_ s: String) -> String { String(s.lowercased().filter { $0.isLetter || $0.isNumber }) }
        // Whole names first (longest first), then the words of names.
        var targets: [(text: String, key: String, parts: Int, fuzzy: Bool, letters: Bool)] = []
        for name in names.sorted(by: { $0.count > $1.count }) {
            let k = key(name)
            guard k.count >= 6 else { continue }
            targets.append((name, k, name.split(separator: " ").count, k.count >= 8, false))
        }
        for name in names {
            let parts = name.split(separator: " ").map(String.init)
            guard parts.count >= 2 else { continue }
            for w in parts {
                let k = key(w)
                if k.count >= 6, !targets.contains(where: { $0.key == k }) { targets.append((w, k, 1, false, false)) }
                else if k.count >= 2, k.count <= 4, k.allSatisfy(\.isLetter), !targets.contains(where: { $0.key == k }) {
                    targets.append((w, k, 1, false, true))
                }
            }
        }
        for t in targets {
            var i = 0
            while i < words.count {
                for n in [5, 4, 3, 2, 1] where i + n <= words.count {
                    let window = Array(words[i..<(i + n)])
                    // Trailing punctuation stays on the last word only.
                    guard window.dropLast().allSatisfy({ $0.last?.isLetter ?? false || $0.last?.isNumber ?? false }) else { continue }
                    let joined = window.map(key).joined()
                    if t.letters {
                        // Spelled out: every word a single letter ("i r a").
                        guard n >= 2, window.allSatisfy({ key($0).count == 1 }), joined == t.key else { continue }
                    } else if joined == t.key {
                        // Typed as the name already: nothing to do (a word of a name typed whole stays as typed).
                        guard n != t.parts, !(t.parts == 1 && n == 1) else { continue }
                    } else {
                        // One letter off, the whole name only, and only over words that aren't the name already.
                        guard t.fuzzy, n >= 1, abs(joined.count - t.key.count) <= 1, distance(joined, t.key) == 1,
                              !(n == 1 && joined.count < 8) else { continue }
                    }
                    let last = window.last ?? ""
                    let trail = String(last.reversed().prefix { !$0.isLetter && !$0.isNumber }.reversed())
                    words.replaceSubrange(i..<(i + n), with: [t.text + trail])
                    break
                }
                i += 1
            }
        }
        return words.joined(separator: " ")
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
