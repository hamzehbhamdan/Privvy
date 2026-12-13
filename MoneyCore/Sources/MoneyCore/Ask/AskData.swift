import Foundation

/// Decides which merchants a phrase like "coffee" covers (the app's `MerchantMatcher`, which asks a model).
public protocol MerchantMatching: Sendable {
    /// Which of `candidates` `phrase` covers. `capitalized`: the person wrote it as a name; `history`: every merchant
    /// they've bought from; `engine`: the model that judges.
    func merchants(for phrase: String, capitalized: Bool, among candidates: [MerchantCandidate],
                   history: [MerchantCandidate], engine: AIEngine) async -> PhraseMatch
}

/// Snapshot of the numbers behind Ask. Every figure comes from MoneyCore (`SpendingSummary`, `Insights`,
/// `NetWorthSeries`); nothing here does its own arithmetic beyond summing rows the calculators classified.
public struct AskData: Sendable {
    public let insights: Insights
    /// Decides which merchants a phrase like "coffee" covers. Nil means plain matching only.
    public var matcher: (any MerchantMatching)? = nil
    /// Which model judges the places a phrase covers. Questions asked with the person's Ollama model use it too.
    public var engine: AIEngine = .apple
    public var today: DayKey { insights.today }

    public init(insights: Insights, matcher: (any MerchantMatching)? = nil) {
        self.insights = insights
        self.matcher = matcher
    }

    func money(_ c: Cents, signed: Bool = false) -> String { MoneyFormat.string(c, signed: signed) }
    func short(_ d: DayKey) -> String { d.shortLabel(today: today) }
    var categories: [Category] { insights.ledger.categories }

    func range(_ from: String, _ to: String) -> DayRange? {
        guard let a = DayKey(iso: from.trimmingCharacters(in: .whitespaces)),
              let b = DayKey(iso: to.trimmingCharacters(in: .whitespaces)) else { return nil }
        return DayRange(a, b)
    }

    /// The first day anything was spent or received, for "allTime".
    var firstDay: DayKey? { insights.summary.rows.map(\.txn.day).min() }

    /// The question's own dates, else the period the model picked, else this month. Never past today.
    func dates(period: String, _ ctx: AskContext) -> DayRange {
        let named = ctx.range ?? AskChoices.range(period: period, today: today, firstDay: period.isEmpty ? nil : firstDay)
        guard var r = named else { return DayRange(today.monthKey.firstDay, today) }
        if r.end > today { r = DayRange(min(r.start, today), today) }
        return r
    }

    /// What "per month" covers: the full months inside a range, or, when there are none, last month, with a few
    /// words on why ("December isn't over, so this is November.").
    struct PerMonth {
        var range: DayRange
        var months: Int
        /// "June to November 2026".
        var span: String
        /// Empty, or a sentence with its trailing space.
        var lead: String
    }

    func perMonth(_ r: DayRange) -> PerMonth {
        // Months before the first transaction have no data, so they aren't averaged in (as `monthlyTotals` and `cashFlow` do).
        let started = firstDay?.monthKey
        let full = AskChoices.fullMonths(in: r, today: today).filter { m in started.map { m >= $0 } ?? false }
        func name(_ m: MonthKey) -> String { MonthKey.fullNames[m.month - 1] }
        func span(_ a: MonthKey, _ b: MonthKey) -> String {
            if a == b { return a.title }
            return a.year == b.year ? "\(name(a)) to \(b.title)" : "\(a.title) to \(b.title)"
        }
        if let first = full.first, let last = full.last {
            return PerMonth(range: DayRange(first.firstDay, last.lastDay), months: full.count, span: span(first, last), lead: "")
        }
        let last = today.monthKey.previous
        let why = r.end.monthKey == today.monthKey ? "\(name(today.monthKey)) isn't over" : "That's less than a full month"
        return PerMonth(range: DayRange(last.firstDay, last.lastDay), months: 1, span: last.title,
                        lead: "\(why), so this is \(name(last)). ")
    }

    /// "1 month", "6 months".
    func months(_ n: Int) -> String { "\(n) \(n == 1 ? "month" : "months")" }

    func bad(_ tool: String, _ why: String) -> AskResult {
        AskResult(tool: tool, source: nil, detail: "Error: \(why)", sentence: "I couldn't read that request (\(why)).")
    }

    /// The figure the model chose from a tool's list (`AskTool.…Figures`), as the list spells it; "" when it isn't on it.
    func figureChoice(_ figure: String, from options: [(String, String)]) -> String {
        AskChoices.match(figure, in: options.map(\.0)) ?? ""
    }

    /// `spending`'s figures from the totals the result already has; `basis` makes the total the monthly average.
    func spendingHeadline(_ figure: String, cents: Cents, count n: Int, basis: PerMonth?) -> AskHeadline? {
        switch figureChoice(figure, from: AskTool.spendingFigures) {
        case "total":
            basis.map { .money(cents / Cents($0.months), "a month spent", negative: "a month more in refunds than purchases") }
                ?? .money(cents, "spent", negative: "more in refunds than purchases")
        case "count": .count(n, n == 1 ? "purchase" : "purchases")
        case "average": n > 0 ? .money(cents / Cents(n), "average purchase") : nil
        default: nil
        }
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

    /// `per: "month"` states the average of the full months in the period; `figure` leads the answer with one figure.
    public func spending(what: String, period: String = "", per: String = "total", figure: String = "",
                         context ctx: AskContext = .init()) async -> AskResult {
        var r = dates(period: period, ctx)
        let basis = AskChoices.match(per, in: ["total", "month"]) == "month" ? perMonth(r) : nil
        if let basis { r = basis.range }
        let subject = resolveSubject(what: what, question: ctx.question)
        if case .phrase(let p) = subject {
            return await spending(phrase: p, what: what, in: r, per: basis, figure: figure, context: ctx)
        }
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
        var average: [Cents] = []
        if s.cents == 0, s.count == 0 {
            sentence = "You didn't spend anything\(on) \(when)."
        } else if s.cents < 0 {
            sentence = "Refunds\(on) came to \(money(-s.cents)) more than purchases \(when)."
        } else if let basis {
            let avg = s.cents / Cents(basis.months)
            average = [avg]
            sentence = basis.lead + "You spent about \(money(avg)) a month\(on), averaged over \(months(basis.months)) (\(basis.span))."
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
        let headline = spendingHeadline(figure, cents: s.cents, count: s.count, basis: basis)
        return AskResult(
            tool: AskToolName.spending,
            source: AskSource(icon: icon, title: title,
                              detail: "\(r.shortLabel(today: today)) · \(count(s.count, "purchase"))",
                              value: money(s.cents),
                              figures: [s.cents] + average + (s.monthlyAverageCents.map { [$0] } ?? []) + s.merchants.map(\.cents)),
            detail: "Spending\(on) \(when) (\(r.start.iso) to \(r.end.iso)): \(money(s.cents)) across \(count(s.count, "purchase")).\(extra) Answer: \(sentence)",
            sentence: sentence, range: r).leading(with: headline, figure: figure)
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
    private func spending(phrase p: String, what: String, in r: DayRange, per basis: PerMonth?, figure: String,
                          context ctx: AskContext) async -> AskResult {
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
        var average: [Cents] = []
        // A guess that found nothing is no measured "$0": it gets no headline.
        let nothingFound = !m.certain && (places.isEmpty || s.cents <= 0)
        if m.certain {
            if s.cents == 0, s.count == 0 {
                sentence = store ? "I didn't find any purchases at \(name) \(when)." : "You didn't spend anything \(on) \(when)."
            } else if s.cents < 0 {
                sentence = "Refunds \(on) came to \(money(-s.cents)) more than purchases \(when)."
            } else if let basis {
                let avg = s.cents / Cents(basis.months)
                average = [avg]
                sentence = basis.lead + "You spent about \(money(avg)) a month \(on), averaged over \(months(basis.months)) (\(basis.span))."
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
            sentence = "I didn't find any \(name) purchases \(when). I match purchases by what kind of place each merchant is, so I can miss some. " + AskResult.reviewToAddPlaces
        } else {
            let one = places.count == 1
            let lead = "I can't be sure I found every \(name) purchase. Here's what you spent \(when) at the \(one ? "place" : "places") I matched to \(name):"
            let shownPlaces = places.count > 6 ? Array(places.prefix(5)) : places
            var lines = shownPlaces.map { "- \($0.name): \(money($0.cents))" }
            let rest = places.dropFirst(shownPlaces.count)
            if !rest.isEmpty { lines.append("- \(count(rest.count, "more place")): \(money(rest.reduce(0) { $0 + $1.cents }))") }
            var tail = one ? "" : "That's \(total) in all. "
            // Per month, the monthly figure is stated here, inside the hedge.
            if let basis {
                let avg = s.cents / Cents(basis.months)
                average = [avg]
                tail = basis.lead + "That's about \(money(avg)) a month, averaged over \(months(basis.months)) (\(basis.span)), \(total) in all. "
            }
            sentence = lead + "\n" + lines.joined(separator: "\n") + "\n" + tail + AskResult.reviewToMakeExact
        }
        let note: String? = m.reviewed ? "Your \(name) list" : store && Set(places.map(\.name)).count > 1 ? "Merchants named \(name)" : nil
        let review = AskReview(phrase: p, title: title, name: name, range: r, question: ctx.question, reviewed: m.reviewed)
        let list = places.prefix(6).map { "\($0.name) \(money($0.cents))" }
        return AskResult(
            tool: AskToolName.spending,
            source: AskSource(icon: store ? "storefront" : "tag", title: title,
                              detail: "\(r.shortLabel(today: today)) · \(count(s.count, "purchase"))",
                              value: total, note: note,
                              figures: [s.cents] + average + (s.monthlyAverageCents.map { [$0] } ?? []) + places.map(\.cents)
                                  + found.suggested.map(\.cents),
                              review: review),
            detail: "Spending \(on) \(when) (\(r.start.iso) to \(r.end.iso)): \(total) across \(count(s.count, "purchase"))."
                + (list.isEmpty ? "" : " Places: \(list.joined(separator: "; ")).") + " Answer: \(sentence)",
            sentence: sentence, range: r, verbatim: true, guess: m.certain ? nil : name)
            .leading(with: nothingFound ? nil : spendingHeadline(figure, cents: s.cents, count: s.count, basis: basis), figure: figure)
    }

    // MARK: Income

    func income(period: String = "", per: String = "total", figure: String = "", context ctx: AskContext = .init()) -> AskResult {
        var r = dates(period: period, ctx)
        let basis = AskChoices.match(per, in: ["total", "month"]) == "month" ? perMonth(r) : nil
        if let basis { r = basis.range }
        let when = r.phrase(today: today)
        let lines = insights.summary.income(range: r).filter { $0.cents > 0 }
        let flow = insights.summary.cashFlow(range: r)
        let deposits = lines.reduce(0) { $0 + $1.count }
        var sentence: String
        var average: [Cents] = []
        if flow.income <= 0 {
            sentence = "No income came in \(when)."
        } else if let basis {
            let n = Cents(basis.months)
            let (avgIn, avgSpent, avgNet) = (flow.income / n, flow.spending / n, flow.net / n)
            average = [avgIn, avgSpent, avgNet]
            sentence = basis.lead + "You took in about \(money(avgIn)) a month, averaged over \(months(basis.months)) (\(basis.span))"
            sentence += avgNet >= 0 ? ", and about \(money(avgNet)) a month was left after spending \(money(avgSpent)) a month."
                                    : ", and spent about \(money(-avgNet)) a month more than that (\(money(avgSpent)) a month in all)."
        } else {
            sentence = "You took in \(money(flow.income)) \(when)"
            sentence += deposits == 1 ? ", in one deposit" : ", across \(count(deposits, "deposit"))"
            sentence += flow.net >= 0 ? ", and \(money(flow.net)) was left after spending \(money(flow.spending))."
                                      : ", and spent \(money(-flow.net)) more than that (\(money(flow.spending)) in all)."
        }
        let byType = lines.prefix(5).map { "\(insights.category($0.categoryID).name) \(money($0.cents))" }
        let types = byType.isEmpty ? "" : " By type: \(byType.joined(separator: "; "))."
        return AskResult(
            tool: AskToolName.income,
            source: AskSource(icon: "arrow.down.circle", title: "Income",
                              detail: "\(r.shortLabel(today: today)) · \(count(deposits, "deposit"))",
                              value: money(flow.income), figures: [flow.income, flow.spending, flow.net] + average + lines.map(\.cents)),
            detail: "Income \(when) (\(r.start.iso) to \(r.end.iso)): \(money(flow.income)) across \(count(deposits, "deposit")); spending \(money(flow.spending)); left over \(money(flow.net, signed: true)).\(types) Answer: \(sentence)",
            sentence: sentence, range: r).leading(with: incomeHeadline(figure, flow: flow, basis: basis), figure: figure)
    }

    /// `income`'s figures; `basis` makes each the monthly average.
    private func incomeHeadline(_ figure: String, flow: CashFlow, basis: PerMonth?) -> AskHeadline? {
        let n = Cents(basis?.months ?? 1)
        let a = basis == nil ? "" : " a month"
        switch figureChoice(figure, from: AskTool.incomeFigures) {
        case "in": return .money(flow.income / n, basis == nil ? "came in" : "came in a month")
        case "left":
            return .money(flow.net / n, basis == nil ? "left after spending" : "left after spending a month",
                          negative: basis == nil ? "more went out than came in" : "more went out than came in a month")
        case "spent": return .money(flow.spending / n, "spent" + a)
        default: return nil
        }
    }

    // MARK: Transactions

    /// Finds individual transactions (spec 8.4 extension) with the list's search (`TransactionFilter`), so over counted
    /// accounts only; the model only picks filters. `merchants` limits it to the places a phrase covers ("coffee" is
    /// every coffee shop, not only rows with the word).
    /// `within`: the amount an "about" search is around; the sentence says "within 10% of $X" instead of a range.
    func findTransactions(query q: TransactionQuery, merchants: [MerchantCandidate]? = nil, phrase: String? = nil,
                          within: Cents? = nil, figure: String = "") -> AskResult {
        let result = TransactionFilter(query: q, places: merchants.map { Set($0.map(\.key)) }).run(insights, today: today)
        let range = q.period?.range(today: today)
        var what: [String] = []
        if let phrase { what.append(phrase.prefix(1).uppercased() + phrase.dropFirst()) }
        if !q.text.isEmpty { what.append(q.text.prefix(1).uppercased() + q.text.dropFirst()) }
        what += q.categoryIDs.map { insights.category($0).name }
        let title = what.isEmpty ? "Transactions" : what.joined(separator: " · ")
        var filters: [String] = []
        if let within { filters.append("within 10% of \(money(within))") } else {
            if let lo = q.minCents { filters.append("over \(money(lo))") }
            if let hi = q.maxCents { filters.append("under \(money(hi))") }
        }
        let when = range.map { $0.phrase(today: today) } ?? "in all your history"
        let about = ([title.lowercased()] + filters).joined(separator: " ")
        let incomeOnly = result.incomeCents > 0 && result.spendingCents == 0
        let total = incomeOnly ? result.incomeCents : result.spendingCents
        let noun = incomeOnly ? "deposit" : "transaction"
        let headline: AskHeadline? = switch figureChoice(figure, from: AskTool.findFigures) {
        case "total": .money(total, "total", negative: "more in refunds than purchases")
        case "count": .count(result.count, result.count == 1 ? noun : noun + "s")
        default: nil
        }
        let hitKeys = Set(result.rows.map { MerchantNormalizer.normalize($0.txn) })
        let source = AskSource(icon: "magnifyingglass", title: title,
                               detail: ([range.map { $0.shortLabel(today: today) } ?? "All dates"] + filters + [count(result.count, noun)])
                                   .joined(separator: " · "),
                               value: result.count > 0 ? money(total) : nil,
                               note: merchants.flatMap { m in places(m.filter { hitKeys.contains($0.key) }) },
                               figures: [total])
        guard result.count > 0 else {
            let sentence = "I found no \(about) transactions \(when)."
            return AskResult(tool: AskToolName.findTransactions, source: source, detail: "No transactions match \(about) \(when). Answer: \(sentence)",
                             sentence: sentence, range: range).leading(with: headline, figure: figure)
        }
        let list = result.rows.prefix(3).map { "- \(short($0.txn.day)) \($0.txn.displayMerchant) \(MoneyFormat.transaction($0.txn.amountCents))" }
        let sentence = "I found \(count(result.count, noun)) for \(about) \(when), \(money(total)) in all. The most recent:\n" + list.joined(separator: "\n")
        return AskResult(tool: AskToolName.findTransactions, source: source,
                         // Counts and totals only: the model never sees individual transactions. The rows are for the person.
                         detail: "\(count(result.count, noun)) match \(about) \(when) (\(range.map { "\($0.start.iso) to \($0.end.iso)" } ?? "all dates")), \(money(total)) in all. Answer: I found \(count(result.count, noun)) for \(about) \(when), \(money(total)) in all.",
                         sentence: sentence, range: range).leading(with: headline, figure: figure)
    }

    /// The model picks words, a category, an amount and how to read it (`compare`: over, under, about or exactly; an
    /// amount alone means exactly) and a period; code turns them into cents and dates. The question is read too
    /// (`QueryParser`, merged by `QueryMerge`), and what it names wins: its amounts, direction and category, and its
    /// dates (`ctx.range`). Its leftover words are not a purchase, so only the model's words are searched.
    /// `period`: empty (or "allTime") searches all dates.
    func findTransactions(words: String, category: String?, amount: Cents?, compare: String = "",
                          period: String = "", figure: String = "", context ctx: AskContext = .init()) async -> AskResult {
        var q = TransactionQuery(text: words.trimmingCharacters(in: .whitespaces).lowercased())
        if let category, !category.isEmpty {
            switch SpendingSubject.resolve(category, categories: categories) {
            case .category(let id): q.categoryIDs = [id]
            case .phrase(let p) where q.text.isEmpty: q.text = p
            default: break
            }
        }
        if AskChoices.match(period, in: ["allTime"]) == nil, let r = AskChoices.range(period: period, today: today, firstDay: nil) {
            q.period = .between(r)
        }
        let name = AskChoices.match(compare, in: ["over", "under", "about", "exactly"]) ?? "exactly"
        var around: Cents?
        if let a = amount, a >= 0 {
            let r = Self.amountRange(a, name)
            q.minCents = r.min; q.maxCents = r.max; around = r.around
        }
        let modelQuery = q
        if !ctx.question.trimmingCharacters(in: .whitespaces).isEmpty {
            var (parsed, bare) = QueryParser.read(ctx.question, today: today, categories: categories)
            parsed.text = ""
            // A bare "$40" in the question is the amount; the model says how to read it.
            if bare, let c = parsed.minCents {
                let r = Self.amountRange(c, name)
                parsed.minCents = r.min; parsed.maxCents = r.max; around = r.around
            } else if parsed.minCents != nil || parsed.maxCents != nil {
                around = nil
            }
            q = QueryMerge.combine(parsed: parsed, model: modelQuery, request: ctx.question, accounts: insights.ledger.accounts)
            // The words are the model's (it may name "coffee" for "lattes", or carry it over from the last question);
            // the question's reading wins on amounts, direction, dates and category.
            q.text = modelQuery.text
            if parsed.categoryIDs.isEmpty { q.categoryIDs = modelQuery.categoryIDs }
        }
        if let r = ctx.range { q.period = .between(r) }
        return await findTransactions(query: q, within: around, figure: figure)
    }

    /// The cents an amount means: over is a cent more, under a cent less (never below 0), about within 10% (`around`),
    /// exactly the amount. Never past what cents hold.
    static func amountRange(_ a: Cents, _ compare: String) -> (min: Cents?, max: Cents?, around: Cents?) {
        func scaled(_ f: Double) -> Cents {
            let d = (Double(a) * f).rounded()
            return d >= Double(Cents.max) ? Cents.max : Cents(d)
        }
        switch compare {
        case "over": return (a == Cents.max ? a : a + 1, nil, nil)
        case "under": return (nil, max(a - 1, 0), nil)
        case "about": return (scaled(0.9), scaled(1.1), a)
        default: return (a, a, nil)
        }
    }

    /// Runs a query whose words may name a kind of purchase: "coffee" finds every coffee shop's rows. Words that
    /// cover no merchant (a note, part of a name) search the text as typed.
    func findTransactions(query: TransactionQuery, within: Cents? = nil, figure: String = "") async -> AskResult {
        var q = query
        guard !q.text.isEmpty else { return findTransactions(query: q, merchants: nil, within: within, figure: figure) }
        let phrase = q.text
        let found = await merchants(for: phrase, in: q.period?.range(today: today)).merchants
        guard !found.isEmpty else { return findTransactions(query: q, merchants: nil, within: within, figure: figure) }
        q.text = ""
        return findTransactions(query: q, merchants: found, phrase: phrase, within: within, figure: figure)
    }

    func topMerchants(period: String = "", limit: Int, context ctx: AskContext = .init()) -> AskResult {
        let r = dates(period: period, ctx)
        let when = r.phrase(today: today)
        let top = insights.summary.topMerchants(range: r, limit: min(max(limit, 1), 10))
        guard !top.isEmpty else {
            let sentence = "You didn't spend anything \(when)."
            return AskResult(tool: AskToolName.topMerchants, source: nil, detail: "No spending \(when). Answer: \(sentence)",
                             sentence: sentence, range: r)
        }
        let list = top.map { "\($0.merchant) \(money($0.cents)) (\(count($0.count, "purchase")))" }.joined(separator: "; ")
        return AskResult(tool: AskToolName.topMerchants,
                         source: AskSource(icon: "list.number", title: "Top merchants",
                                           detail: "\(r.shortLabel(today: today)) · \(top[0].merchant) first",
                                           value: nil, figures: top.map(\.cents)),
                         detail: "Top merchants \(when) (\(r.start.iso) to \(r.end.iso)): \(list).",
                         sentence: "Where your money went \(when):\n" +
                             top.prefix(5).map { "- \($0.merchant) \(money($0.cents))" }.joined(separator: "\n"),
                         range: r)
    }

    // MARK: Budget, net worth, bills, balances

    /// `month`: thisMonth or lastMonth (empty is this month), or yyyy-mm from code. `figure` leads the answer with one figure,
    /// except when the question names one budgeted category: a total isn't that category's, so there is none (unless
    /// the figure is `overCategories`, which names its own category).
    public func budgetStatus(month: String = "", figure: String = "", context ctx: AskContext = .init()) -> AskResult {
        // A question about one month ("last month", "in October") decides the month.
        let named = ctx.range.flatMap { r in r.start.monthKey == r.end.monthKey ? r.start.monthKey : nil }
        let chosen = AskChoices.match(month, in: ["thisMonth", "lastMonth"])
        let picked: MonthKey? = chosen == "lastMonth" ? today.monthKey.previous
            : chosen == "thisMonth" || month.trimmingCharacters(in: .whitespaces).isEmpty ? today.monthKey
            : MonthKey(string: month.trimmingCharacters(in: .whitespaces))
        guard let m = named ?? picked else {
            return bad(AskToolName.budgetStatus, "month must be thisMonth, lastMonth or yyyy-mm")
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
        // What's free is always said; below zero it says how far past, in words, as the headline does.
        let free = s.freeToSpendCents < 0 ? "\(money(-s.freeToSpendCents)) more than is free to spend" : "\(money(s.freeToSpendCents)) free to spend"
        var sentence = "For \(m.title) you've spent \(money(s.spentCents)) of your \(money(s.planTotalCents)) plan, with \(free), and are \(status(s.status))."
        if !over.isEmpty { sentence += " Over pace: \(over.joined(separator: ", "))." }
        else if figureChoice(figure, from: AskTool.budgetFigures) == "overCategories" { sentence += " No category is over pace." }
        let figures = [s.spentCents, s.planTotalCents, s.projectedTotalCents, s.freeToSpendCents]
            + b.lines.flatMap { [$0.targetCents, $0.spentCents, $0.projectedCents] }
        // Over or under the plan follows the sentence's own verdict: a month in progress by what's projected, a finished
        // month by what was spent.
        let inProgress = m >= today.monthKey
        let gap = (inProgress ? s.projectedTotalCents : s.spentCents) - s.planTotalCents
        let word = inProgress ? "projected " : ""
        // The over-pace category that will pass its plan by the most: what it has spent, named with its plan.
        let worst = b.lines.filter { $0.status == .overPace }
            .max { ($0.projectedCents - $0.targetCents, $1.category.rawValue) < ($1.projectedCents - $1.targetCents, $0.category.rawValue) }
        // A question about one category ("over budget on groceries") is not answered by a total of the whole budget.
        let namedCategories = b.lines.filter { $0.targetCents > 0 || $0.spentCents > 0 }.filter { line in
            let name = insights.category(line.category).name
            return ctx.question.range(of: "(?<![\\p{L}\\p{N}])\(NSRegularExpression.escapedPattern(for: name))(?![\\p{L}\\p{N}])",
                                      options: [.regularExpression, .caseInsensitive]) != nil
        }
        let choice = figureChoice(figure, from: AskTool.budgetFigures)
        let headline: AskHeadline? = if namedCategories.count == 1, choice != "overCategories" {
            nil
        } else {
            switch choice {
            case "overCategories":
                worst.map { .money($0.spentCents, "spent on \(insights.category($0.category).name) (plan \(money($0.targetCents)))") }
            case "free": .money(s.freeToSpendCents, "free to spend", negative: "more than is free to spend")
            case "spent": .money(s.spentCents, "spent so far")
            case "plan": .money(s.planTotalCents, "planned for the month")
            case "overUnder": .money(abs(gap), gap > 0 ? "\(word)over plan" : "\(word)under plan")
            default: nil
            }
        }
        return AskResult(tool: AskToolName.budgetStatus,
                         source: AskSource(icon: "chart.bar", title: "Budget", detail: "\(m.title) · \(status(s.status))",
                                           value: "\(money(s.spentCents)) of \(money(s.planTotalCents))", figures: figures),
                         detail: "Budget for \(m.title). \(head)\n" + lines.joined(separator: "\n"), sentence: sentence)
            .leading(with: headline, figure: figure)
    }

    func netWorth(range name: String, figure: String = "") -> AskResult {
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
            return bad(AskToolName.netWorth, "no net worth history yet")
        }
        let dir = c.deltaCents >= 0 ? "up" : "down"
        let headline: AskHeadline? = switch figureChoice(figure, from: AskTool.netWorthFigures) {
        case "now": .money(c.endCents, "net worth now", negative: "below zero in net worth now")
        case "change":
            c.cashOnly && c.investmentsSince != nil
                ? .money(c.deltaCents, "change in cash and debts", negative: "down in cash and debts")
                : .money(c.deltaCents, "change in net worth", negative: "down in net worth")
        default: nil
        }
        let span = DayRange(c.startDay, c.endDay).shortLabel(today: today)
        let source = AskSource(icon: "chart.line.uptrend.xyaxis", title: "Net worth", detail: span, value: money(c.endCents),
                               figures: [c.startCents, c.endCents, c.deltaCents, c.minCents, c.maxCents])
        if c.cashOnly, let since = c.investmentsSince {
            return AskResult(tool: AskToolName.netWorth, source: source,
                             detail: "Net worth over \(label) (\(c.startDay.iso) to \(c.endDay.iso)): investments have readings only from \(since.iso), so this is not a full net worth change. When answering, say investments are tracked only from \(since.iso) and that the change covers cash and debts only: \(money(c.deltaCents, signed: true)). Net worth today \(money(c.endCents)). Lowest \(money(c.minCents)), highest \(money(c.maxCents)).",
                             sentence: "Investments are tracked only from \(since.shortTitle), so comparing like for like, your cash and debts went \(dir) \(money(abs(c.deltaCents))) over \(label). Net worth today is \(money(c.endCents)).").leading(with: headline, figure: figure)
        }
        return AskResult(tool: AskToolName.netWorth, source: source,
                         detail: "Net worth over \(label) (\(c.startDay.iso) to \(c.endDay.iso)): start \(money(c.startCents)), end \(money(c.endCents)), change \(money(c.deltaCents, signed: true)), lowest \(money(c.minCents)), highest \(money(c.maxCents)).",
                         sentence: "Over \(label) your net worth went from \(money(c.startCents)) to \(money(c.endCents)), \(dir) \(money(abs(c.deltaCents))). The low was \(money(c.minCents)) and the high \(money(c.maxCents)).").leading(with: headline, figure: figure)
    }

    /// `window`: next7Days, next30Days or next60Days (empty is 30). Days the question names win over it.
    func recurring(window: String = "", figure: String = "", context ctx: AskContext = .init()) -> AskResult {
        let chosen = AskChoices.match(window, in: ["next7Days", "next30Days", "next60Days"]).flatMap(AskChoices.windowDays)
        return recurring(days: AskChoices.daysAhead(in: ctx.question) ?? chosen ?? 30, figure: figure)
    }

    func recurring(days wanted: Int, figure: String = "") -> AskResult {
        let days = min(max(wanted, 1), 60)
        let items = insights.upcoming(days: days)
        let end = today.adding(days: days - 1)
        let span = "next \(days) day\(days == 1 ? "" : "s")"
        let out = items.filter { $0.kind != .income }
        guard !items.isEmpty else {
            return AskResult(tool: AskToolName.recurring, source: nil, detail: "Nothing is due or expected in the \(span).",
                             sentence: "Nothing is due in the \(span).")
        }
        func line(_ i: UpcomingItem) -> String {
            "\(short(i.day)) \(i.title) \(money(i.cents)) (\(i.kind == .income ? "expected income" : i.kind == .bill ? "bill" : "card payment"))"
        }
        let totalOut = out.reduce(Cents(0)) { $0 + $1.cents }
        // The next one due is the first payment, not an expected paycheck.
        let headline: AskHeadline? = switch figureChoice(figure, from: AskTool.recurringFigures) {
        case "total": .money(totalOut, "due")
        case "next": out.first.map { .money($0.cents, "due next, \($0.title) on \(short($0.day))") }
        default: nil
        }
        let list = items.prefix(12).map(line).joined(separator: "; ")
        var sentence = "In the \(span) (through \(short(end))), \(out.count) payment\(out.count == 1 ? " is" : "s are") due, totaling \(money(totalOut))"
        sentence += out.isEmpty ? "." : ":\n" + out.prefix(5).map { "- \($0.title) \(money($0.cents)) on \(short($0.day))" }.joined(separator: "\n")
        return AskResult(tool: AskToolName.recurring,
                         source: AskSource(icon: "calendar", title: "Coming up",
                                           detail: "Next \(days) day\(days == 1 ? "" : "s") · \(count(out.count, "payment"))",
                                           value: money(totalOut), figures: [totalOut] + items.map(\.cents)),
                         detail: "Upcoming through \(end.iso): \(list). Payments total \(money(totalOut)).", sentence: sentence)
            .leading(with: headline, figure: figure)
    }

    /// `account`: a few words naming accounts ("checking", "401k", "Granite Card"); without a match the question's own
    /// words are tried. Accounts named decide the headline, whatever `figure` says: a question that names an account
    /// wants that account. That holds only when they sit in one group (bank, investment, or card and loan); across
    /// groups a question's match is ignored (`figure` decides) and an `account` argument's gives no headline. An
    /// `account` that names nothing gets no headline.
    func accounts(account: String = "", figure: String = "", context ctx: AskContext = .init()) -> AskResult {
        // Grouped as Home groups them, so Ask and Home never disagree about what's checking or other assets.
        let parts = NetWorthParts.build(insights)
        let shown = insights.ledger.accounts.filter { !$0.isHidden }
        let accts = shown.prefix(14).map { "\($0.name) (\($0.kind.rawValue)) \(money($0.currentCents ?? 0))" }
        let nw = insights.netWorthCents
        func named(_ g: NetWorthParts.Group) -> String { "\(g.title.lowercased()) \(money(g.cents))" }
        let assets = parts.assets.map(named)
        let owed = parts.debts.enumerated().map { i, g in "\(money(g.cents)) \(i == 0 ? "owed on" : "on") \(g.title.lowercased())" }
        let held = parts.assets.isEmpty ? "No assets." : "Assets \(money(parts.assetsCents)): \(assets.joined(separator: ", "))."
        let debts = parts.debts.isEmpty ? "Nothing owed." : "Owed \(money(parts.debtsCents)): \(parts.debts.map(named).joined(separator: ", "))."
        var sentence = "Your net worth is \(money(nw))"
        if !assets.isEmpty { sentence += ": " + list(assets) }
        if !owed.isEmpty { sentence += ", with " + owed.joined(separator: " and ") }
        let found = namedAccounts(account, question: ctx.question, among: shown)
        let oneGroup = Set(found.accounts.map { Self.group(of: $0.kind) }).count == 1
        let headline: AskHeadline? = if oneGroup {
            accountsHeadline(found.accounts)
        } else if !found.accounts.isEmpty && found.fromArgument {
            nil
        } else if !account.trimmingCharacters(in: .whitespaces).isEmpty {
            nil
        } else {
            switch figureChoice(figure, from: AskTool.accountsFigures) {
            case "netWorth": .money(nw, "net worth", negative: "below zero in net worth")
            case "cash": .money(parts.cents(.cash) + parts.cents(.savings), "in checking and savings")
            case "owed": .money(parts.debtsCents, "owed on cards and loans")
            case "invested": .money(parts.cents(.investments), "invested")
            default: nil
            }
        }
        return AskResult(tool: AskToolName.accounts,
                         source: AskSource(icon: "building.columns", title: "Balances", detail: count(shown.count, "account"),
                                           value: money(nw),
                                           figures: [nw, parts.assetsCents, parts.debtsCents] + (parts.assets + parts.debts).map(\.cents)
                                               + shown.map { $0.currentCents ?? 0 }),
                         detail: "\(held) \(debts) Net worth \(money(nw)). Accounts: \(accts.joined(separator: "; ")).",
                         sentence: sentence + ".").leading(with: headline, figure: figure)
    }

    /// The visible accounts a few words name: the `account` argument's, else the question's (`fromArgument` says
    /// which). A question that names none ("what's my net worth?") gets none.
    func namedAccounts(_ argument: String, question: String, among shown: [Account]) -> (accounts: [Account], fromArgument: Bool) {
        func match(_ words: String) -> [Account] {
            guard !words.trimmingCharacters(in: .whitespaces).isEmpty else { return [] }
            let ids = ExportIntent.accounts(named: words, ledger: insights.ledger)
            let found = shown.filter { ids.contains($0.id) }
            // "401k" or "IRA" names a kind of investment account; when one of the accounts has that word in its name,
            // that account is the one meant (ExportIntent takes every investment account for it).
            let text = ExportIntent.normalized(words)
            for (word, inName) in [(#"\b401 ?k\b"#, #"\b401 ?k\b"#), (#"\broth\b"#, #"\broth\b"#), (#"\bira\b"#, #"\bira\b"#)]
            where text.range(of: word, options: .regularExpression) != nil {
                let narrowed = found.filter { ExportIntent.normalized($0.name).range(of: inName, options: .regularExpression) != nil }
                if !narrowed.isEmpty { return narrowed }
            }
            return found
        }
        let byArgument = match(argument)
        return byArgument.isEmpty ? (match(question), false) : (byArgument, true)
    }

    /// Which kind of account an account is for naming: a total of accounts from different groups (checking and a card)
    /// is a total of nothing the person named.
    static func group(of kind: AccountKind) -> Int {
        switch kind {
        case .depository: 0
        case .investment: 1
        case .credit, .loan: 2
        case .other: 3
        }
    }

    /// The balance of the accounts named: owed when all are cards or loans, else what they hold. Below zero (an overdrawn
    /// account, a card in credit) it reads in words, never with a minus sign.
    func accountsHeadline(_ named: [Account]) -> AskHeadline {
        let names = list(named.map(\.name))
        if named.allSatisfy({ $0.kind.isLiability }) {
            return .money(named.reduce(Cents(0)) { $0 + ($1.currentCents ?? 0) }, "owed on \(names)", negative: "in credit on \(names)")
        }
        let overdrawn = named.allSatisfy { $0.kind == .depository }
        return .money(named.reduce(Cents(0)) { $0 + $1.netWorthCents }, "in \(names)",
                      negative: overdrawn ? "overdrawn in \(names)" : "below zero in \(names)")
    }
}
