import Foundation
import FoundationModels
import MoneyCore

/// Where an answer's figures came from, shown under the answer: an icon, what it is, when, and the figure.
struct AskSource: Sendable, Hashable, Codable {
    /// SF Symbol.
    var icon: String
    /// "Coffee", "Starbucks", "Budget".
    var title: String
    /// "Nov 1–30 · 30 purchases".
    var detail: String
    /// "$272.80".
    var value: String?
    /// Which places it counted, for a phrase like "coffee": "Corner Bean Coffee, Starbucks and 2 more".
    var note: String? = nil
    /// The figures this source stands behind. The answer shows the source when it mentions one of them.
    var figures: [Cents] = []
    /// For a phrase like "coffee": the list the person can review, so answers use exactly the places they choose.
    var review: AskReview? = nil
}

/// A phrase's list of places, as an answer offers it for review.
struct AskReview: Sendable, Hashable, Identifiable, Codable {
    /// The phrase's words ("coffee").
    var phrase: String
    /// As a title ("Coffee") and in a sentence ("coffee", "Starbucks").
    var title: String
    var name: String
    /// The answer's dates and question, so the answer can be worked out again after the review.
    var range: DayRange
    var question: String
    /// True when the person already has a list for this phrase.
    var reviewed: Bool
    var id: String { phrase }
}

/// One tool result: `detail` goes to the model, `source` is shown under the answer, `sentence` is the answer
/// written straight from the numbers (used offline, and whenever the model's wording can't be trusted).
struct AskResult: Sendable, Identifiable, Equatable {
    var id = UUID()
    var tool: String
    var source: AskSource?
    var detail: String
    var sentence: String
    /// A chart to show under the answer (showChart only).
    var chart: AskChart? = nil
    /// The dates the result covers, so a follow-up ("what about Starbucks?") can keep them.
    var range: DayRange? = nil
    /// Shown as written, never reworded by the model: what it says about how sure it is matters.
    var verbatim = false
    /// When which places count is the app's guess (no reviewed list): the phrase as it reads in a sentence ("coffee").
    var guess: String? = nil
    /// For Siri: the same answer without a bulleted list. Nil means `sentence`.
    var spoken: String? = nil
    /// A file to offer under the answer (exportData only).
    var export: AskExport? = nil
}

/// What the tools know about the question beyond the model's arguments.
struct AskContext: Sendable {
    /// The question in the user's own words.
    var question = ""
    /// The dates the question names, or a follow-up carries over. They win over the model's dates.
    var range: DayRange?
    /// The question before it in the chat, for "export those".
    var previous: String? = nil
}

/// Thread-safe collector for the tool calls made while answering one question.
final class AskToolLog: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [AskResult] = []
    private var current = AskContext()

    /// The question being answered and the dates it names.
    var context: AskContext {
        get { lock.lock(); defer { lock.unlock() }; return current }
        set { lock.lock(); current = newValue; lock.unlock() }
    }

    var question: String { context.question }

    func record(_ r: AskResult) { lock.lock(); items.append(r); lock.unlock() }

    func drain() -> [AskResult] {
        lock.lock(); defer { lock.unlock() }
        let out = items
        items = []
        return out
    }
}

/// Snapshot of the numbers behind Ask. Every figure comes from MoneyCore (`SpendingSummary`, `Insights`,
/// `NetWorthSeries`); nothing here does its own arithmetic beyond summing rows the calculators classified.
struct AskData: Sendable {
    let insights: Insights
    /// Decides which merchants a phrase like "coffee" covers. Nil means plain matching only.
    var matcher: MerchantMatcher? = nil
    /// Which model judges the places a phrase covers. Questions asked with the person's Ollama model use it too.
    var engine: AIEngine = .apple
    var today: DayKey { insights.today }

    func money(_ c: Cents, signed: Bool = false) -> String { MoneyFormat.string(c, signed: signed) }
    func short(_ d: DayKey) -> String { d.shortLabel(today: today) }
    var categories: [Category] { insights.ledger.categories }

    func range(_ from: String, _ to: String) -> DayRange? {
        guard let a = DayKey(iso: from.trimmingCharacters(in: .whitespaces)),
              let b = DayKey(iso: to.trimmingCharacters(in: .whitespaces)) else { return nil }
        return DayRange(a, b)
    }

    /// The question's own dates, else the model's, else this month. Never past today. A month the model wrote
    /// as the 1st to the 1st of the next month ("last month" as Nov 1 to Dec 1) is that month.
    func dates(_ from: String, _ to: String, _ ctx: AskContext) -> DayRange {
        if let r = ctx.range { return r }
        guard var r = range(from, to) else { return DayRange(today.monthKey.firstDay, today) }
        if r.start.day == 1, r.end.day == 1, r.end.monthKey == r.start.monthKey.adding(months: 1) {
            r = DayRange(r.start, r.start.monthKey.lastDay)
        }
        if r.end > today { r = DayRange(min(r.start, today), today) }
        return r
    }

    func bad(_ tool: String, _ why: String) -> AskResult {
        AskResult(tool: tool, source: nil, detail: "Error: \(why)", sentence: "I couldn't read that request (\(why)).")
    }

    /// Exact id or name, then a unique partial match.
    func resolveCategory(_ s: String) -> CategoryID? {
        let q = s.lowercased().trimmingCharacters(in: .whitespaces)
        let cats = categories.filter { $0.kind == .spending }
        if let c = cats.first(where: { $0.id.rawValue.lowercased() == q || $0.name.lowercased() == q }) { return c.id }
        let partial = cats.filter { $0.name.lowercased().contains(q) || $0.id.rawValue.lowercased().contains(q) }
        return partial.count == 1 ? partial[0].id : nil
    }

    /// "1 purchase", "30 purchases".
    func count(_ n: Int, _ one: String) -> String { "\(n.formatted()) \(n == 1 ? one : one + "s")" }

    /// Built-in category names read lowercase in a sentence ("on groceries"); names the user typed stay as typed.
    func inSentence(_ id: CategoryID) -> String {
        let name = insights.category(id).name
        guard Category.seed.contains(where: { $0.id == id }) else { return name }
        return name.prefix(1).lowercased() + name.dropFirst()
    }

    // MARK: Spending

    /// What the spending was on: the model's words, unless the question itself plainly names something else (the
    /// model sometimes widens "coffee" to a whole category, or keeps the last subject for "what about Starbucks?").
    func resolveSubject(what: String, question: String) -> SpendingSubject {
        let given = SpendingSubject.resolve(what, categories: categories)
        guard !question.isEmpty else { return given }
        let asked = SpendingSubject.named(in: question, today: today, categories: categories)
        if case .all = asked { return given }
        if given == asked { return given }
        // The model may narrow the user's words ("lattes" from "lattes at work"); that's still their words.
        if case .phrase(let p) = given, MerchantMatch.key(question).contains(MerchantMatch.key(p)) { return given }
        if case .category(let id) = given, mentions(question, category: id) { return given }
        return asked
    }

    private func mentions(_ question: String, category id: CategoryID) -> Bool {
        let q = " " + MerchantMatch.key(question) + " "
        let name = MerchantMatch.key(insights.category(id).name)
        let pieces = insights.category(id).name.components(separatedBy: CharacterSet(charactersIn: "&,/"))
            .map { MerchantMatch.key($0) }.filter { $0.count >= 5 }
        return ([name, id.rawValue.lowercased()] + pieces).contains { q.contains(" \($0) ") }
    }

    /// What a phrase covers among the merchants with spending in `range` (all history when nil).
    struct PhraseFinding: Sendable {
        var match: PhraseMatch
        /// Counted merchants, biggest first, with their spending in the range.
        var merchants: [MerchantCandidate]
        /// After a review: places that look like a match but aren't on the person's list.
        var suggested: [MerchantCandidate]
    }

    /// `written` is the phrase as the person wrote it ("Starbucks"), which tells a store's name from a kind of purchase.
    func merchants(for phrase: String, written: String? = nil, in range: DayRange?) async -> PhraseFinding {
        let candidates = insights.summary.merchantCandidates(in: range)
        let capitalized = written.map { $0 != phrase && $0.first?.isUppercase == true } ?? false
        let m: PhraseMatch
        if let matcher {
            let history = range == nil ? candidates : insights.summary.merchantCandidates(in: nil)
            m = await matcher.merchants(for: phrase, capitalized: capitalized, among: candidates, history: history, engine: engine)
        } else {
            m = PhraseMatch(counted: MerchantMatch.plain(phrase, in: candidates))
        }
        return PhraseFinding(match: m, merchants: candidates.filter { m.counted.contains($0.key) },
                             suggested: candidates.filter { m.suggested.contains($0.key) && $0.cents > 0 })
    }

    /// "Corner Bean Coffee, Starbucks and 2 more".
    func places(_ list: [MerchantCandidate]) -> String? {
        let names = list.map(\.name)
        switch names.count {
        case 0: return nil
        case 1: return "At \(names[0])"
        case 2: return "At \(names[0]) and \(names[1])"
        case 3: return "At \(names[0]), \(names[1]) and \(names[2])"
        default: return "At \(names[0]), \(names[1]) and \(names.count - 2) more"
        }
    }

    func spending(what: String, from: String, to: String, context ctx: AskContext = .init()) async -> AskResult {
        let r = dates(from, to, ctx)
        let subject = resolveSubject(what: what, question: ctx.question)
        if case .phrase(let p) = subject { return await spending(phrase: p, what: what, in: r, context: ctx) }
        let s = insights.summary.spending(on: subject, in: r)
        let when = r.phrase(today: today)
        let on: String, title: String, icon: String
        switch subject {
        case .all:
            (on, title, icon) = ("", "All spending", "creditcard")
        case .category(let id):
            (on, title, icon) = (" on \(inSentence(id))", insights.category(id).name, "tag")
        case .phrase:   // handled above
            (on, title, icon) = ("", "", "tag")
        }
        var sentence: String
        if s.cents == 0, s.count == 0 {
            sentence = "You didn't spend anything\(on) \(when)."
        } else if s.cents < 0 {
            sentence = "Refunds\(on) came to \(money(-s.cents)) more than purchases \(when)."
        } else {
            sentence = "You spent \(money(s.cents))\(on) \(when)"
            sentence += s.count == 1 ? ", in one purchase." : ", across \(count(s.count, "purchase"))."
            if let avg = s.monthlyAverageCents, let months = s.fullMonths, avg > 0 {
                sentence += " That's about \(money(avg)) a month over \(months) months."
            }
        }
        var extra = ""
        switch subject {
        case .all:
            let top = insights.summary.spendingByCategory(range: r).filter { $0.value > 0 }
                .sorted { $0.value > $1.value }.prefix(6)
                .map { "\(insights.category($0.key).name) \(money($0.value))" }
            if !top.isEmpty { extra = " By category: \(top.joined(separator: "; "))." }
        case .category, .phrase: break
        }
        return AskResult(
            tool: "spending",
            source: AskSource(icon: icon, title: title,
                              detail: "\(r.shortLabel(today: today)) · \(count(s.count, "purchase"))",
                              value: money(s.cents),
                              figures: [s.cents] + (s.monthlyAverageCents.map { [$0] } ?? []) + s.merchants.map(\.cents)),
            detail: "Spending\(on) \(when) (\(r.start.iso) to \(r.end.iso)): \(money(s.cents)) across \(count(s.count, "purchase")).\(extra) Answer: \(sentence)",
            sentence: sentence, range: r)
    }

    /// The phrase as the person wrote it ("Starbucks", not "starbucks"). A capital that only starts the question
    /// doesn't count. Without a question (Siri), the words as said.
    func written(_ p: String, what: String, question: String) -> String {
        if !question.isEmpty {
            let q = question
            guard let r = q.range(of: p, options: .caseInsensitive), r.lowerBound != q.startIndex else { return p }
            return String(q[r])
        }
        let said = what.trimmingCharacters(in: .whitespacesAndNewlines)
        return MerchantMatch.words(said).joined(separator: " ") == p ? said : p
    }

    /// Spending on a phrase ("coffee", "Starbucks"). How sure the answer sounds depends on how the places were found:
    /// - the person's own list, or a store by its name: the total, plainly;
    /// - the model's guess: says it can't be sure it found everything, lists each place with its amount, and offers
    ///   the list for review. It never states a guess as a fact.
    private func spending(phrase p: String, what: String, in r: DayRange, context ctx: AskContext) async -> AskResult {
        let shown = written(p, what: what, question: ctx.question)
        let found = await merchants(for: p, written: shown, in: r)
        let m = found.match
        let s = insights.summary.spending(on: .phrase(p), in: r, merchants: m.counted)
        let when = r.phrase(today: today)
        let places = s.merchants
        let store = m.byName && !m.reviewed
        // A store reads as written ("Starbucks"), else as its merchant's name; anything else as the person's words.
        let name = store && shown == p ? (places.first?.name ?? shown) : shown
        let title = name.prefix(1).uppercased() + name.dropFirst()
        let on = store ? "at \(name)" : "on \(name)"
        let total = money(s.cents)
        let purchases = s.count == 1 ? "in one purchase" : "across \(count(s.count, "purchase"))"
        var sentence: String
        var spoken: String? = nil
        if m.certain {
            if s.cents == 0, s.count == 0 {
                sentence = store ? "I didn't find any purchases at \(name) \(when)." : "You didn't spend anything \(on) \(when)."
            } else if s.cents < 0 {
                sentence = "Refunds \(on) came to \(money(-s.cents)) more than purchases \(when)."
            } else {
                sentence = "You spent \(total) \(on) \(when), \(purchases)."
                if let avg = s.monthlyAverageCents, let months = s.fullMonths, avg > 0 {
                    sentence += " That's about \(money(avg)) a month over \(months) months."
                }
            }
            // Places that look like a match but aren't on their list are mentioned, never added.
            let extra = found.suggested
            switch extra.count {
            case 0: break
            case 1: sentence += " \(extra[0].name) (\(money(extra[0].cents))) isn't on your \(name) list but looks like a match."
            case 2: sentence += " \(extra[0].name) (\(money(extra[0].cents))) and \(extra[1].name) (\(money(extra[1].cents))) aren't on your \(name) list but look like a match."
            default: sentence += " \(extra.count) places that look like a match aren't on your \(name) list (\(money(extra.reduce(0) { $0 + $1.cents })))."
            }
        } else if places.isEmpty || s.cents <= 0 {
            sentence = "I didn't find any \(name) purchases \(when). I match purchases by what kind of place each merchant is, so I can miss some. Review the list to add places."
        } else {
            let one = places.count == 1
            let lead = "I can't be sure I found every \(name) purchase. Here's what you spent \(when) at the \(one ? "place" : "places") I matched to \(name):"
            let shownPlaces = places.count > 6 ? Array(places.prefix(5)) : places
            var lines = shownPlaces.map { "- \($0.name): \(money($0.cents))" }
            let rest = places.dropFirst(shownPlaces.count)
            if !rest.isEmpty { lines.append("- \(count(rest.count, "more place")): \(money(rest.reduce(0) { $0 + $1.cents }))") }
            sentence = lead + "\n" + lines.joined(separator: "\n") + "\n"
                + (one ? "" : "That's \(total) in all. ") + "Review the list to make it exact."
            spoken = "I can't be sure I found every \(name) purchase. At the \(one ? "place" : "places") I matched to \(name) \(when): "
                + shownPlaces.map { "\($0.name), \(money($0.cents))" }.joined(separator: "; ")
                + (rest.isEmpty ? "" : "; and \(count(rest.count, "more place")), \(money(rest.reduce(0) { $0 + $1.cents }))")
                + (one ? "." : ". That's \(total) in all.") + " You can choose the places that count in Finances."
        }
        let note: String? = m.reviewed ? "Your \(name) list" : store && Set(places.map(\.name)).count > 1 ? "Merchants named \(name)" : nil
        let review = AskReview(phrase: p, title: title, name: name, range: r, question: ctx.question, reviewed: m.reviewed)
        let list = places.prefix(6).map { "\($0.name) \(money($0.cents))" }
        return AskResult(
            tool: "spending",
            source: AskSource(icon: store ? "storefront" : "tag", title: title,
                              detail: "\(r.shortLabel(today: today)) · \(count(s.count, "purchase"))",
                              value: total, note: note,
                              figures: [s.cents] + (s.monthlyAverageCents.map { [$0] } ?? []) + places.map(\.cents)
                                  + found.suggested.map(\.cents),
                              review: review),
            detail: "Spending \(on) \(when) (\(r.start.iso) to \(r.end.iso)): \(total) across \(count(s.count, "purchase"))."
                + (list.isEmpty ? "" : " Places: \(list.joined(separator: "; ")).") + " Answer: \(sentence)",
            sentence: sentence, range: r, verbatim: true, guess: m.certain ? nil : name, spoken: spoken)
    }

    // MARK: Income

    func income(from: String, to: String, context ctx: AskContext = .init()) -> AskResult {
        let r = dates(from, to, ctx)
        let when = r.phrase(today: today)
        let lines = insights.summary.income(range: r).filter { $0.cents > 0 }
        let flow = insights.summary.cashFlow(range: r)
        let deposits = lines.reduce(0) { $0 + $1.count }
        var sentence: String
        if flow.income <= 0 {
            sentence = "No income came in \(when)."
        } else {
            sentence = "You took in \(money(flow.income)) \(when)"
            sentence += deposits == 1 ? ", in one deposit" : ", across \(count(deposits, "deposit"))"
            sentence += flow.net >= 0 ? ", and \(money(flow.net)) was left after spending \(money(flow.spending))."
                                      : ", and spent \(money(-flow.net)) more than that (\(money(flow.spending)) in all)."
        }
        let byType = lines.prefix(5).map { "\(insights.category($0.categoryID).name) \(money($0.cents))" }
        let types = byType.isEmpty ? "" : " By type: \(byType.joined(separator: "; "))."
        return AskResult(
            tool: "income",
            source: AskSource(icon: "arrow.down.circle", title: "Income",
                              detail: "\(r.shortLabel(today: today)) · \(count(deposits, "deposit"))",
                              value: money(flow.income), figures: [flow.income, flow.spending, flow.net] + lines.map(\.cents)),
            detail: "Income \(when) (\(r.start.iso) to \(r.end.iso)): \(money(flow.income)) across \(count(deposits, "deposit")); spending \(money(flow.spending)); left over \(money(flow.net, signed: true)).\(types) Answer: \(sentence)",
            sentence: sentence, range: r)
    }

    // MARK: Transactions

    /// Finds individual transactions (spec 8.4 extension). Runs `TransactionSearch`; the model only picks filters.
    /// `merchants` limits it to the places a phrase covers ("coffee" is every coffee shop, not only rows with the word).
    func findTransactions(query q: TransactionQuery, merchants: [MerchantCandidate]? = nil, phrase: String? = nil) -> AskResult {
        let keys = merchants.map { Set($0.map(\.key)) }
        let rows = keys.map { k in insights.summary.rows.filter { k.contains(MerchantNormalizer.normalize($0.txn)) } }
            ?? insights.summary.rows
        let result = TransactionSearch.run(q, rows: rows, today: today) { insights.category($0).name }
        let range = q.period?.range(today: today)
        var what: [String] = []
        if let phrase { what.append(phrase.prefix(1).uppercased() + phrase.dropFirst()) }
        if !q.text.isEmpty { what.append(q.text.prefix(1).uppercased() + q.text.dropFirst()) }
        what += q.categoryIDs.map { insights.category($0).name }
        let title = what.isEmpty ? "Transactions" : what.joined(separator: " · ")
        var filters: [String] = []
        if let lo = q.minCents { filters.append("over \(money(lo))") }
        if let hi = q.maxCents { filters.append("under \(money(hi))") }
        let when = range.map { $0.phrase(today: today) } ?? "in all your history"
        let about = ([title.lowercased()] + filters).joined(separator: " ")
        let incomeOnly = result.incomeCents > 0 && result.spendingCents == 0
        let total = incomeOnly ? result.incomeCents : result.spendingCents
        let noun = incomeOnly ? "deposit" : "transaction"
        let hitKeys = Set(result.rows.map { MerchantNormalizer.normalize($0.txn) })
        let source = AskSource(icon: "magnifyingglass", title: title,
                               detail: ([range.map { $0.shortLabel(today: today) } ?? "All dates"] + filters + [count(result.count, noun)])
                                   .joined(separator: " · "),
                               value: result.count > 0 ? money(total) : nil,
                               note: merchants.flatMap { m in places(m.filter { hitKeys.contains($0.key) }) },
                               figures: [total])
        guard result.count > 0 else {
            let sentence = "I found no \(about) transactions \(when)."
            return AskResult(tool: "findTransactions", source: source, detail: "No transactions match \(about) \(when). Answer: \(sentence)",
                             sentence: sentence, range: range)
        }
        let list = result.rows.prefix(3).map { "- \(short($0.txn.day)) \($0.txn.displayMerchant) \(money($0.txn.amountCents))" }
        let sentence = "I found \(count(result.count, noun)) for \(about) \(when), \(money(total)) in all. The most recent:\n" + list.joined(separator: "\n")
        return AskResult(tool: "findTransactions", source: source,
                         // Counts and totals only: the model never sees individual transactions. The rows are for the person.
                         detail: "\(count(result.count, noun)) match \(about) \(when) (\(range.map { "\($0.start.iso) to \($0.end.iso)" } ?? "all dates")), \(money(total)) in all. Answer: I found \(count(result.count, noun)) for \(about) \(when), \(money(total)) in all.",
                         sentence: sentence, range: range)
    }

    func findTransactions(words: String, category: String?, minDollars: Double?, maxDollars: Double?,
                          from: String, to: String, context ctx: AskContext = .init()) async -> AskResult {
        var q = TransactionQuery(text: words.trimmingCharacters(in: .whitespaces).lowercased())
        if let category, !category.isEmpty {
            switch SpendingSubject.resolve(category, categories: categories) {
            case .category(let id): q.categoryIDs = [id]
            case .phrase(let p) where q.text.isEmpty: q.text = p
            default: break
            }
        }
        if let r = ctx.range {
            q.period = .between(r)
        } else if !from.isEmpty || !to.isEmpty {
            guard range(from.isEmpty ? "2000-01-01" : from, to.isEmpty ? today.iso : to) != nil else {
                return bad("findTransactions", "dates must be yyyy-mm-dd")
            }
            q.period = .between(dates(from.isEmpty ? "2000-01-01" : from, to.isEmpty ? today.iso : to, ctx))
        }
        if let m = minDollars, m >= 0 { q.minCents = Cents((m * 100).rounded()) }
        if let m = maxDollars, m >= 0 { q.maxCents = Cents((m * 100).rounded()) }
        return await findTransactions(query: q)
    }

    /// Runs a query whose words may name a kind of purchase: "coffee" finds every coffee shop's rows. Words that
    /// cover no merchant (a note, part of a name) search the text as typed.
    func findTransactions(query: TransactionQuery) async -> AskResult {
        var q = query
        guard !q.text.isEmpty else { return findTransactions(query: q, merchants: nil) }
        let phrase = q.text
        let found = await merchants(for: phrase, in: q.period?.range(today: today)).merchants
        guard !found.isEmpty else { return findTransactions(query: q, merchants: nil) }
        q.text = ""
        return findTransactions(query: q, merchants: found, phrase: phrase)
    }

    func topMerchants(from: String, to: String, limit: Int, context ctx: AskContext = .init()) -> AskResult {
        let r = dates(from, to, ctx)
        let when = r.phrase(today: today)
        let top = insights.summary.topMerchants(range: r, limit: min(max(limit, 1), 10))
        guard !top.isEmpty else {
            let sentence = "You didn't spend anything \(when)."
            return AskResult(tool: "topMerchants", source: nil, detail: "No spending \(when). Answer: \(sentence)",
                             sentence: sentence, range: r)
        }
        let list = top.map { "\($0.merchant) \(money($0.cents)) (\(count($0.count, "purchase")))" }.joined(separator: "; ")
        return AskResult(tool: "topMerchants",
                         source: AskSource(icon: "list.number", title: "Top merchants",
                                           detail: "\(r.shortLabel(today: today)) · \(top[0].merchant) first",
                                           value: nil, figures: top.map(\.cents)),
                         detail: "Top merchants \(when) (\(r.start.iso) to \(r.end.iso)): \(list).",
                         sentence: "Where your money went \(when):\n" +
                             top.prefix(5).map { "- \($0.merchant) \(money($0.cents))" }.joined(separator: "\n"),
                         range: r)
    }

    // MARK: Budget, net worth, bills, balances

    func budgetStatus(month: String, context ctx: AskContext = .init()) -> AskResult {
        // A question about one month ("last month", "in October") decides the month.
        let named = ctx.range.flatMap { r in r.start.monthKey == r.end.monthKey ? r.start.monthKey : nil }
        guard let m = named ?? MonthKey(string: month.trimmingCharacters(in: .whitespaces)) else {
            return bad("budgetStatus", "month must be yyyy-mm")
        }
        let b = insights.budget(month: m)
        func status(_ s: BudgetStatus) -> String {
            switch s { case .onTrack: "on track"; case .close: "close to target"; case .overPace: "over pace" }
        }
        let lines = b.lines.filter { $0.targetCents > 0 || $0.spentCents > 0 }.map {
            "\(insights.category($0.category).name): target \(money($0.targetCents)), spent \(money($0.spentCents)), projected \(money($0.projectedCents)), \(status($0.status))"
        }
        let s = b.summary
        let head = "Plan \(money(s.planTotalCents)), spent \(money(s.spentCents)), projected \(money(s.projectedTotalCents)), \(status(s.status)), free to spend \(money(s.freeToSpendCents))."
        let over = b.lines.filter { $0.status == .overPace }.map { insights.category($0.category).name }
        var sentence = "For \(Fmt.month(m)) you've spent \(money(s.spentCents)) of your \(money(s.planTotalCents)) plan and are \(status(s.status))."
        if !over.isEmpty { sentence += " Over pace: \(over.joined(separator: ", "))." }
        let figures = [s.spentCents, s.planTotalCents, s.projectedTotalCents, s.freeToSpendCents]
            + b.lines.flatMap { [$0.targetCents, $0.spentCents, $0.projectedCents] }
        return AskResult(tool: "budgetStatus",
                         source: AskSource(icon: "chart.bar", title: "Budget", detail: "\(Fmt.month(m)) · \(status(s.status))",
                                           value: "\(money(s.spentCents)) of \(money(s.planTotalCents))", figures: figures),
                         detail: "Budget for \(Fmt.month(m)). \(head)\n" + lines.joined(separator: "\n"), sentence: sentence)
    }

    func netWorth(range name: String) -> AskResult {
        let key = name.lowercased().trimmingCharacters(in: .whitespaces)
        let (range, label): (NetWorthRange, String) = switch key {
        case "1w": (.oneWeek, "the past week")
        case "1m": (.oneMonth, "the past month")
        case "3m": (.threeMonths, "the past 3 months")
        case "6m": (.sixMonths, "the past 6 months")
        case "all": (.all, "all recorded history")
        default: (.oneYear, "the past year")
        }
        guard let c = NetWorthSeries.change(insights.netWorthDays, over: range, today: today) else {
            return bad("netWorth", "no net worth history yet")
        }
        let dir = c.deltaCents >= 0 ? "up" : "down"
        let span = DayRange(c.startDay, c.endDay).shortLabel(today: today)
        let source = AskSource(icon: "chart.line.uptrend.xyaxis", title: "Net worth", detail: span, value: money(c.endCents),
                               figures: [c.startCents, c.endCents, c.deltaCents, c.minCents, c.maxCents])
        if c.cashOnly, let since = c.investmentsSince {
            return AskResult(tool: "netWorth", source: source,
                             detail: "Net worth over \(label) (\(c.startDay.iso) to \(c.endDay.iso)): investments have readings only from \(since.iso), so this is not a full net worth change. When answering, say investments are tracked only from \(since.iso) and that the change covers cash and debts only: \(money(c.deltaCents, signed: true)). Net worth today \(money(c.endCents)). Lowest \(money(c.minCents)), highest \(money(c.maxCents)).",
                             sentence: "Investments are tracked only from \(Fmt.short(since)), so comparing like for like, your cash and debts went \(dir) \(money(abs(c.deltaCents))) over \(label). Net worth today is \(money(c.endCents)).")
        }
        return AskResult(tool: "netWorth", source: source,
                         detail: "Net worth over \(label) (\(c.startDay.iso) to \(c.endDay.iso)): start \(money(c.startCents)), end \(money(c.endCents)), change \(money(c.deltaCents, signed: true)), lowest \(money(c.minCents)), highest \(money(c.maxCents)).",
                         sentence: "Over \(label) your net worth went from \(money(c.startCents)) to \(money(c.endCents)), \(dir) \(money(abs(c.deltaCents))). The low was \(money(c.minCents)) and the high \(money(c.maxCents)).")
    }

    func recurring(upcomingDays: Int) -> AskResult {
        let days = min(max(upcomingDays, 1), 60)
        let items = insights.upcoming(days: days)
        let end = today.adding(days: days - 1)
        let span = "next \(days) day\(days == 1 ? "" : "s")"
        let out = items.filter { $0.kind != .income }
        guard !items.isEmpty else {
            return AskResult(tool: "recurring", source: nil, detail: "Nothing is due or expected in the \(span).",
                             sentence: "Nothing is due in the \(span).")
        }
        func line(_ i: UpcomingItem) -> String {
            "\(short(i.day)) \(i.title) \(money(i.cents)) (\(i.kind == .income ? "expected income" : i.kind == .bill ? "bill" : "card payment"))"
        }
        let totalOut = out.reduce(Cents(0)) { $0 + $1.cents }
        let list = items.prefix(12).map(line).joined(separator: "; ")
        var sentence = "In the \(span) (through \(short(end))), \(out.count) payment\(out.count == 1 ? " is" : "s are") due, totaling \(money(totalOut))"
        sentence += out.isEmpty ? "." : ":\n" + out.prefix(5).map { "- \($0.title) \(money($0.cents)) on \(short($0.day))" }.joined(separator: "\n")
        return AskResult(tool: "recurring",
                         source: AskSource(icon: "calendar", title: "Coming up",
                                           detail: "Next \(days) day\(days == 1 ? "" : "s") · \(count(out.count, "payment"))",
                                           value: money(totalOut), figures: [totalOut] + items.map(\.cents)),
                         detail: "Upcoming through \(end.iso): \(list). Payments total \(money(totalOut)).", sentence: sentence)
    }

    func accounts() -> AskResult {
        let b = insights.netWorthBreakdown()
        let shown = insights.ledger.accounts.filter { !$0.isHidden }
        let accts = shown.prefix(14).map { "\($0.name) (\($0.kind.rawValue)) \(money($0.currentCents ?? 0))" }
        let nw = insights.netWorthCents
        return AskResult(tool: "accounts",
                         source: AskSource(icon: "building.columns", title: "Balances", detail: count(shown.count, "account"),
                                           value: money(nw),
                                           figures: [nw, b.checking, b.savings, b.cash, b.investments, b.owed] + shown.map { $0.currentCents ?? 0 }),
                         detail: "Checking \(money(b.checking)), savings \(money(b.savings)), cash \(money(b.cash)), investments \(money(b.investments)), owed on cards and loans \(money(b.owed)), net worth \(money(nw)). Accounts: \(accts.joined(separator: "; ")).",
                         sentence: "Your net worth is \(money(nw)): checking \(money(b.checking)), savings \(money(b.savings)), investments \(money(b.investments)), cash \(money(b.cash)), with \(money(b.owed)) owed on cards and loans.")
    }
}

// MARK: - Tools

struct SpendingTool: Tool {
    let data: AskData
    let log: AskToolLog
    let name = "spending"
    let description = "How much the user spent over a date range, in total or on one thing: a category, a kind of purchase like coffee or gas, or a store."

    @Generable
    struct Arguments {
        @Guide(description: "What it was spent on, in the user's own words: groceries, coffee, gas, Starbucks. Empty for all spending.")
        var what: String
        @Guide(description: "First day, yyyy-mm-dd")
        var from: String
        @Guide(description: "Last day, yyyy-mm-dd")
        var to: String
    }

    func call(arguments a: Arguments) async throws -> String {
        let r = await data.spending(what: a.what, from: a.from, to: a.to, context: log.context)
        log.record(r)
        return r.detail
    }
}

struct IncomeTool: Tool {
    let data: AskData
    let log: AskToolLog
    let name = "income"
    let description = "Money that came in over a date range (pay, interest, other deposits), with spending and what was left over."

    @Generable
    struct Arguments {
        @Guide(description: "First day, yyyy-mm-dd")
        var from: String
        @Guide(description: "Last day, yyyy-mm-dd")
        var to: String
    }

    func call(arguments a: Arguments) async throws -> String {
        let r = data.income(from: a.from, to: a.to, context: log.context)
        log.record(r)
        return r.detail
    }
}

struct FindTransactionsTool: Tool {
    let data: AskData
    let log: AskToolLog
    let name = "findTransactions"
    let description = "Finds and counts individual transactions by store or purchase words, category, amount and dates."

    @Generable
    struct Arguments {
        @Guide(description: "Store or purchase words, lowercase; empty for none")
        var words: String
        @Guide(description: "Category name; empty for any")
        var category: String
        @Guide(description: "Smallest amount in dollars, or null")
        var minDollars: Double?
        @Guide(description: "Largest amount in dollars, or null")
        var maxDollars: Double?
        @Guide(description: "First day, yyyy-mm-dd; empty for no limit")
        var from: String
        @Guide(description: "Last day, yyyy-mm-dd; empty for today")
        var to: String
    }

    func call(arguments a: Arguments) async throws -> String {
        let r = await data.findTransactions(words: a.words, category: a.category, minDollars: a.minDollars,
                                      maxDollars: a.maxDollars, from: a.from, to: a.to, context: log.context)
        log.record(r)
        return r.detail
    }
}

struct TopMerchantsTool: Tool {
    let data: AskData
    let log: AskToolLog
    let name = "topMerchants"
    let description = "The stores and merchants the user spent the most at over a date range."

    @Generable
    struct Arguments {
        @Guide(description: "First day, yyyy-mm-dd")
        var from: String
        @Guide(description: "Last day, yyyy-mm-dd")
        var to: String
        @Guide(description: "How many merchants, 1 to 10", .range(1...10))
        var limit: Int
    }

    func call(arguments a: Arguments) async throws -> String {
        let r = data.topMerchants(from: a.from, to: a.to, limit: a.limit, context: log.context)
        log.record(r)
        return r.detail
    }
}

struct BudgetStatusTool: Tool {
    let data: AskData
    let log: AskToolLog
    let name = "budgetStatus"
    let description = "The user's budget for a month: plan, spent, projected, free to spend and each category's status."

    @Generable
    struct Arguments {
        @Guide(description: "Month as yyyy-mm")
        var month: String
    }

    func call(arguments a: Arguments) async throws -> String {
        let r = data.budgetStatus(month: a.month, context: log.context)
        log.record(r)
        return r.detail
    }
}

struct NetWorthTool: Tool {
    let data: AskData
    let log: AskToolLog
    let name = "netWorth"
    let description = "Net worth at the start and end of a range, the change, and the lowest and highest values."

    @Generable
    struct Arguments {
        @Guide(description: "Range", .anyOf(["1W", "1M", "3M", "6M", "1Y", "all"]))
        var range: String
    }

    func call(arguments a: Arguments) async throws -> String {
        let r = data.netWorth(range: a.range)
        log.record(r)
        return r.detail
    }
}

struct RecurringTool: Tool {
    let data: AskData
    let log: AskToolLog
    let name = "recurring"
    let description = "Bills, subscriptions, card payments and expected paychecks coming up in the next N days."

    @Generable
    struct Arguments {
        @Guide(description: "Number of days ahead, 1 to 60", .range(1...60))
        var upcomingDays: Int
    }

    func call(arguments a: Arguments) async throws -> String {
        let r = data.recurring(upcomingDays: a.upcomingDays)
        log.record(r)
        return r.detail
    }
}

struct AccountsTool: Tool {
    let data: AskData
    let log: AskToolLog
    let name = "accounts"
    let description = "Current balances by account type and total net worth."

    @Generable
    struct Arguments {}

    func call(arguments: Arguments) async throws -> String {
        let r = data.accounts()
        log.record(r)
        return r.detail
    }
}

// MARK: - Offline fallback

/// Deterministic answers from the same functions the tools call, used when the on-device model is unavailable
/// (and when the model's wording can't be trusted).
enum AskFallback {
    static let help = "I can answer questions about spending, income, upcoming bills, your budget, net worth and balances. Try one of the questions below."

    static func answer(_ question: String, data: AskData, range: DayRange? = nil) async -> (text: String, results: [AskResult])? {
        let q = question.lowercased()
        func has(_ words: String...) -> Bool { words.contains { q.contains($0) } }
        let ctx = AskContext(question: question, range: range ?? QueryParser.period(in: question, today: data.today)?.range(today: data.today))

        if let r = await chart(question, data: data) { return (r.sentence, [r]) }
        if has("net worth", "worth") {
            let range = has("week", "7 days", "seven days") ? "1W"
                : has("month") && !has("3 month", "6 month") ? "1M" : has("3 month", "quarter") ? "3M" : has("6 month") ? "6M"
                : has("all time", "ever") ? "all" : "1Y"
            let r = data.netWorth(range: range)
            return (r.sentence, [r])
        }
        if has("due", "upcoming", "coming up", "bill", "next week", "subscription") {
            let days = has("month") ? 30 : has("2 week", "two week") ? 14 : 7
            let r = data.recurring(upcomingDays: days)
            return (r.sentence, [r])
        }
        if has("budget", "on track", "pace") {
            let r = data.budgetStatus(month: data.today.monthKey.string, context: ctx)
            return (r.sentence, [r])
        }
        if has("show", "find", "list", "search", "transactions", "purchases from", "charges from") {
            var query = QueryParser.parse(question, today: data.today, categories: data.insights.ledger.categories)
            if let r = ctx.range { query.period = .between(r) }
            if !query.isEmpty {
                let r = await data.findTransactions(query: query)
                return (r.sentence, [r])
            }
        }
        if has("top merchant", "biggest", "most at", "where do i spend", "where did", "where does") {
            let r = data.topMerchants(from: "", to: "", limit: 5, context: ctx)
            return (r.sentence, [r])
        }
        if has("balance", "account", "how much do i have") {
            let r = data.accounts()
            return (r.sentence, [r])
        }
        if has("earn", "income", "made", "paycheck", "got paid", "salary", "save", "saved", "left over") {
            let r = data.income(from: "", to: "", context: ctx)
            return (r.sentence, [r])
        }
        if has("spend", "spent", "cost", "paid", "pay on", "pay for", "what about", "how about") {
            let r = await data.spending(what: "", from: "", to: "", context: ctx)
            return (r.sentence, [r])
        }
        return nil
    }

    /// True when the question plainly asks for a chart or a breakdown.
    static func wantsChart(_ question: String) -> Bool {
        let q = question.lowercased()
        return ["chart", "graph", "plot", "visual", "trend", "over time", "by month", "per month", "each month",
                "by category", "by merchant", "breakdown", "break down"].contains { q.contains($0) }
    }

    /// The chart a plain reading of the question asks for, or nil when it doesn't ask for one.
    static func chart(_ question: String, data: AskData) async -> AskResult? {
        guard wantsChart(question) else { return nil }
        let q = question.lowercased()
        func has(_ words: String...) -> Bool { words.contains { q.contains($0) } }
        let subject = has("net worth", "worth") ? "net worth" : has("invest", "portfolio", "brokerage") ? "investments"
            : has("income", "earn", "paycheck", "salary") ? "income" : "spending"
        let by = has("by category", "categories", "per category", "break down", "breakdown") ? "category"
            : has("merchant", "store", "where") ? "merchant" : has("week") ? "week"
            : has("daily", "each day", "per day") ? "day" : "month"
        let period = AskData.periodHint(question) ?? (by == "category" || by == "merchant" ? "this month" : "6 months")
        // "Chart my coffee spending": every coffee shop, not the whole dining category.
        var cat: String?, phrase: String?
        if subject == "spending", by != "category" {
            switch SpendingSubject.named(in: question, today: data.today, categories: data.insights.ledger.categories) {
            case .category(let id): cat = id.rawValue
            case .phrase(let p): phrase = p
            case .all: cat = detectCategory(in: q, data: data)
            }
        }
        return await data.chart(subject: subject, by: by, period: period, category: cat, merchant: phrase, title: "")
    }

    private static let aliases: [(String, String)] = [
        ("eating out", "dining"), ("restaurant", "dining"), ("takeout", "dining"), ("grocer", "groceries"),
    ]

    static func detectCategory(in q: String, data: AskData) -> String? {
        for (key, id) in aliases where q.contains(key) { return id }
        for c in data.insights.ledger.categories where c.kind == .spending {
            if q.contains(c.id.rawValue.lowercased()) || q.contains(c.name.lowercased()) { return c.id.rawValue }
        }
        return nil
    }
}
