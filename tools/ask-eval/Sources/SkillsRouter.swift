import AppKit
import Foundation
@testable import MoneyCore

/// The code router for the skills prototype: the Dec 10 tuned router (`Router`), plus what it can read from the
/// person's own data (their accounts', bills' and stores' names), common typos and slang, and a few phrases one
/// pass over the first question set's misses taught. heldout.json is its check.
enum SkillsRouter {
    static let extraRules: [Router.Rule] = [
        ("afford", 5, ["lowest balance", "swing", "doable", "realistic", "a day on", "can i get away"]),
        ("paycheckSplit", 4, ["did i save", "do i save", "i saved", "am i saving", "save each", "saving each", "left after",
                              "left over each", "income vs", "vs my income", "income and spending", "income versus",
                              "for my income", "of my pay"]),
        ("emergencyFund", 4, ["on hand", "of spending do", "savings cover", "more in savings", "enough in savings"]),
        ("monthDiff", 4, ["changed", "most expensive month", "cheapest month"]),
        ("irregularIncome", 5, ["interest did i earn", "interest earned", "interest i earned", "earn in interest", "income this"]),
        ("bills", 5, ["bills due", "due before", "coming out of", "cover my bills", "cover bills", "due soon"]),
        ("netWorth", 5, ["net worth", "networth"]),
        ("transactions", 4, ["what did i buy", "trips", "times did i", "purchases at", "charges at"]),
        ("cardPayoff", 5, ["carrying a balance", "month to month", "owe on my card", "owe on my credit"]),
    ]

    /// Words people shorten or misspell, read as the words the rules know.
    static let slang: [String: String] = [
        "enuf": "enough", "ytd": "this year", "tmrw": "tomorrow", "tmr": "tomorrow", "rn": "right now", "cc": "credit card",
        "thx": "thanks", "u": "you", "ur": "your", "pls": "", "plz": "", "nite": "night", "tonite": "tonight", "wat": "what",
        "whyd": "why did", "whats": "what's", "hows": "how's", "im": "i'm", "dont": "don't", "cant": "can't",
    ]

    /// The question with typos and slang read as the words the router and the skills know ("chekcing balnce" →
    /// "checking balance"). Numbers, amounts and words it can't place stay as written.
    /// `names`: the person's own category and place words. A long word one letter off one of them is corrected even
    /// when the system dictionary knows it ("hosehold").
    static func normalized(_ question: String, vocabulary: Set<String>, names: Set<String> = []) -> String {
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

    /// A word the system's spelling dictionary knows (the app would use UITextChecker on iPhone).
    static func isWord(_ w: String) -> Bool {
        MainActor.assumeIsolated { NSSpellChecker.shared.checkSpelling(of: w, startingAt: 0).location == NSNotFound }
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

    static func names(_ skills: Skills) -> Set<String> {
        var words = Set<String>()
        func add(_ text: String) {
            for w in text.lowercased().split(whereSeparator: { !$0.isLetter }) where w.count >= 6 { words.insert(String(w)) }
        }
        skills.ins.ledger.categories.forEach { add($0.name); add($0.id.rawValue) }
        skills.s.merchantCandidates(in: nil).forEach { add($0.name) }
        return words
    }

    static func vocabulary(_ skills: Skills) -> Set<String> {
        var words = Set<String>()
        func add(_ text: String) {
            for w in text.lowercased().split(whereSeparator: { !$0.isLetter }) where w.count >= 3 { words.insert(String(w)) }
        }
        for r in Router.rules + Router.tunedRules + extraRules { r.phrases.forEach(add) }
        skills.ins.ledger.categories.forEach { add($0.name); add($0.id.rawValue) }
        skills.visibleAccounts.forEach { add($0.name) }
        skills.activeOut.forEach { add($0.merchant) }
        skills.s.merchantCandidates(in: nil).forEach { add($0.name) }
        ["checking", "balance", "balances", "income", "emergency", "enough", "budget", "savings", "subscriptions", "spending",
         "afford", "account", "accounts", "investments", "portfolio", "paycheck", "transactions", "purchases", "groceries",
         "restaurants", "month", "months", "week", "weeks", "year", "years", "today", "tomorrow", "yesterday", "money",
         "much", "what", "where", "when", "which", "much", "have", "spent", "spend", "worth", "credit", "debt", "card", "cards",
         "rent", "bills", "bill", "save", "saved", "saving", "earn", "earned", "owe", "this", "last", "next", "status",
         "check", "cash", "fund", "price", "cost", "total", "average", "show", "list", "find", "help", "with", "about",
         "that", "from", "your", "mine", "they", "them", "there", "their", "would", "could", "should", "will", "does",
         "doing", "going", "much", "many", "more", "less", "most", "least", "over", "under", "into", "lately", "recent",
         "recently", "every", "each", "trip", "vacation", "laptop", "phone", "dinner", "lunch", "coffee", "gift", "shoes",
         "november", "october", "december", "september", "january", "february", "march", "april", "june", "july", "august"]
            .forEach { words.insert($0) }
        return words
    }

    static func route(_ question: String, skills: Skills) -> Router.Decision {
        let base = Router.route(question, today: skills.today, categories: skills.ins.ledger.categories, tuned: true)
        if base.scores["other"] == 5 || base.scores["other"] == 10, base.sure { return base }   // small talk
        var scores = base.scores
        let q = " " + question.lowercased().replacingOccurrences(of: "\u{2019}", with: "'") + " "
        for rule in extraRules where rule.phrases.contains(where: q.contains) {
            scores[rule.skill, default: 0] += rule.weight
        }
        // The person's own names.
        for a in skills.accountsNamed(question) {
            switch a.kind {
            case .credit: scores["cardPayoff", default: 0] += 3; scores["accounts", default: 0] += 3
            case .investment: scores["investments", default: 0] += 3; scores["accounts", default: 0] += 2
            default: scores["accounts", default: 0] += 3
            }
        }
        if !skills.streamsNamed(question).isEmpty {
            scores["subscriptions", default: 0] += 3
            scores["bills", default: 0] += q.contains(" due") || q.contains("when") ? 5 : 2
        }
        let best = scores.values.max() ?? 0
        guard best > 0 else { return Router.Decision(skill: "other", sure: false, scores: scores) }
        let top = scores.filter { $0.value == best }.map(\.key).sorted()
        return Router.Decision(skill: top[0], sure: top.count == 1 && best >= 3, scores: scores)
    }
}
