import AppKit
import Foundation
@testable import MoneyCore

/// Placeholders for the things a question names, so a model learns how a question is put rather than which store or
/// account it names. Built from the synthetic world and the app's own word lists, the same things the app can read
/// at run time; never from a dev set. `names`: stores, bills, accounts, months and amounts. `all`: also categories,
/// the kinds of bill ("rent", "phone") and account words ("checking", "savings").
struct Delex {
    enum Level: String { case names, all }

    private var rules: [(NSRegularExpression, String)] = []

    init(_ ins: Insights, level: Level) {
        var pairs: [(String, String)] = []
        let year = DayRange(ins.today.adding(days: -364), ins.today)
        let bills = ins.bills.filter { $0.isActive && $0.direction == .outflow }.map(\.merchant)
        for b in bills { pairs.append((b, "xbill")) }
        for s in ins.summary.merchantCandidates(in: year).map(\.name) where !bills.contains(s) { pairs.append((s, "xstore")) }
        for a in ins.ledger.accounts {
            let tag = a.kind == .credit ? "xcard" : a.kind == .investment ? "xinvest" : "xaccount"
            pairs.append((a.name, tag))
            // Distinctive first words ("Granite", "Summit"); everyday ones ("Everyday", "Rainy") stay words.
            if let first = a.name.split(separator: " ").first.map(String.init), first.count >= 4,
               a.kind == .credit || a.kind == .investment {
                pairs.append((first + " card", tag))
                pairs.append((first, tag))
            }
        }
        if level == .all {
            for w in ["rent", "phone bill", "phone", "cell phone", "internet", "wifi", "wi fi", "electric bill", "electric",
                      "electricity", "power bill", "gym membership", "gym", "water bill", "insurance"] {
                pairs.append((w, "xbill"))
            }
            // Words that say which type it is ("bills", "subscriptions") stay words.
            let keep: Set<String> = ["subscriptions", "bills", "bill", "rent", "utilities", "salary", "interest", "other",
                                     "income", "gym"]
            var cats: [String] = []
            for c in ins.ledger.categories where c.kind == .spending { cats += [c.name, c.id.rawValue] }
            cats += QueryParser.aliases.keys + QuestionWords.categoryWords.map(\.word)
            for w in cats where !keep.contains(w.lowercased()) { pairs.append((w, "xcategory")) }
            for w in ["checking account", "savings account", "checking", "savings", "credit card", "ira", "401k", "401(k)"] {
                pairs.append((w, w.contains("card") ? "xcard" : w.contains("401") || w == "ira" ? "xinvest" : "xaccount"))
            }
        }
        for m in QuestionWords.monthNames where m != "may" { pairs.append((m, "xmonth")) }
        for m in QuestionWords.monthShort + ["sept"] where m != "may" && m != "mar" { pairs.append((m, "xmonth")) }
        // Longest first, so "Harbor Rewards" wins over "Harbor".
        var seen = Set<String>()
        for (w, tag) in pairs.sorted(by: { $0.0.count > $1.0.count }) where seen.insert(w.lowercased()).inserted {
            let pattern = #"(?<![\w])"# + NSRegularExpression.escapedPattern(for: w) + #"(?![\w])"#
            if let re = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) { rules.append((re, tag)) }
        }
        // Amounts, then any other number.
        let amounts = [#"\$\s?\d[\d,]*(\.\d+)?(?:\s?k)?\b"#, #"\b\d[\d,]*(\.\d+)?\s?k?\s?(bucks|dollars?|grand)\b"#]
        for a in amounts { rules.append((try! NSRegularExpression(pattern: a, options: [.caseInsensitive]), "xamount")) }
        rules.append((try! NSRegularExpression(pattern: #"(?<![\w])\d[\d,]*(\.\d+)?(?![\w])"#), "xnum"))
    }

    func apply(_ text: String) -> String {
        var t = text
        for (re, tag) in rules {
            t = re.stringByReplacingMatches(in: t, range: NSRange(t.startIndex..., in: t), withTemplate: tag)
        }
        return t
    }
}

/// The app's typo reading (`TypoFixer`, what code reads) in front of the classifier (`--typofix`), for trying the
/// classifier on the normalized question instead of the one as typed.
enum Typofix {
    @MainActor static func make(_ ins: Insights) async -> (String) -> String {
        // The word lists need no merchant matcher.
        let qs = Questions(data: AskData(insights: ins))
        let vocabulary = TypoFixer.vocabulary(qs), names = TypoFixer.names(qs)
        var memo: [String: Bool] = [:]
        return { q in
            MainActor.assumeIsolated {
                TypoFixer.normalized(q, vocabulary: vocabulary, names: names) { w in
                    if let hit = memo[w] { return hit }
                    let ok = NSSpellChecker.shared.checkSpelling(of: w, startingAt: 0).location == NSNotFound
                    memo[w] = ok
                    return ok
                }
            }
        }
    }
}
