import Foundation

/// The answers for spending and income: what each question kind shows (what Apple checks, and the answer's title)
/// and the answer itself, worked out by code from the reading alone. Nil when the reading doesn't make an answer
/// (no store named, nothing to pay).
extension Questions {
    /// What the answer says, before its lead lines: its description, its text and the figures in it.
    struct Draft {
        var description: String
        var text: String
        var figures: [Cents]
        /// Set when the answer names several things (see `AnswerList`); its figures are the text's.
        var list: AnswerList?
    }

    /// Each kind's answer. The lines to say first (a guess, or what the data can't separate) come from the reading.
    /// A list of places counts the places the AI picked until the person saves the list; then exactly theirs.
    public func answer(_ kind: QuestionKind, _ r: Reading) async -> QuestionAnswer? {
        guard hasWhatItNeeds(kind, r) else { return nil }
        // Each list's places are found first (the figures below are worked out from them, without waiting).
        var me = self
        var lists: [PlaceList] = []
        for case .list(let phrase, let title) in r.things where !lists.contains(where: { $0.phrase == phrase }) {
            let match = await data.merchants(for: phrase, in: nil).match
            me.counted[phrase] = match.counted
            lists.append(PlaceList(phrase: phrase, title: title, reviewed: match.reviewed, byModel: match.byModel))
        }
        guard let draft = Self.spendingAndIncome.contains(kind.id) ? me.spendingAnswer(kind, r) : me.otherAnswer(kind, r) else { return nil }
        var lead = ""
        if !r.loose.isEmpty { lead = k.guessLine(r.loose) + " " }
        for note in r.notes { lead += note + " " }
        var answer = QuestionAnswer(description: draft.description, text: lead + draft.text, figures: draft.figures,
                                    list: draft.list.map { var l = $0; l.lead = lead + l.lead; return l })
        let said = answer.text
        if !lists.isEmpty { me.addPlaces(to: &answer, lists, kind, r) }
        // What the places added to the sentence follows the rows too.
        if var list = answer.list, answer.text.count > said.count {
            let added = String(answer.text.dropFirst(said.count)).trimmingCharacters(in: .whitespaces)
            list.after = [list.after, added].filter { !$0.isEmpty }.joined(separator: " ")
            answer.list = list
        }
        answer.chart = me.chart(kind, r)
        return answer
    }

    /// Where a list's places are counted: the period the answer is about (the widest one, where it says two). This
    /// is the range the place list screen opens on.
    func placesRange(_ kind: QuestionKind, _ r: Reading) -> DayRange {
        switch kind.id {
        case "spendAverage":
            let months = k.averagedMonths(r.overMonths ?? 6)
            if let first = months.first, let last = months.last { return DayRange(first.firstDay, k.monthRange(last).end) }
            return thisMonth.range
        case "monthCompare":
            let ranges = placeRanges(kind, r)
            return DayRange(ranges.map(\.start).min()!, ranges.map(\.end).max()!)
        case "spendOn": return r.period?.range ?? k.thisYear
        default: return (r.period ?? thisMonth).range
        }
    }

    /// The days each place is summed over: the answer's own days. Two months compared are two ranges, so the months
    /// between them are not counted.
    func placeRanges(_ kind: QuestionKind, _ r: Reading) -> [DayRange] {
        guard kind.id == "monthCompare" else { return [placesRange(kind, r)] }
        let pair = r.months.count == 2 ? r.months : [today.monthKey, today.monthKey.previous]
        return pair.map { k.monthRange($0) }
    }

    /// A list of places an answer is by, and how its places were found.
    struct PlaceList {
        var phrase: String
        var title: String
        var reviewed: Bool
        /// A model said yes or no for some of its places.
        var byModel: Bool
    }

    /// What an answer's text says to point at the list of places. The CLI and Siri have no such button, and say
    /// where places are chosen instead (`TypedOutcome.printed`).
    static let checkPlacesPointer = "Check places to change them."

    /// Says which places each list counted (the top 5, then how many more), and, until the person saves the list,
    /// how they were picked. Each list's places go in `places`, in the sentence's order, for the screen to open.
    private func addPlaces(to answer: inout QuestionAnswer, _ lists: [PlaceList], _ kind: QuestionKind, _ r: Reading) {
        let range = placesRange(kind, r)
        let ranges = placeRanges(kind, r)
        let asked = sentence(kind, r).map { part -> String in
            switch part { case .words(let w): return w; case .blank(let b): return b.text }
        }.joined()
        for list in lists {
            let counted = self.counted[list.phrase] ?? []
            // Each place's spending over the answer's own days (a place seen in two ranges is added up).
            var byKey: [String: MerchantCandidate] = [:]
            for days in ranges {
                for c in s.merchantCandidates(in: days) where counted.contains(c.key) {
                    if var have = byKey[c.key] { have.cents += c.cents; have.count += c.count; byKey[c.key] = have } else { byKey[c.key] = c }
                }
            }
            let places = byKey.values.filter { $0.cents > 0 }.sorted { ($1.cents, $0.name) < ($0.cents, $1.name) }
            let top = places.prefix(5), more = places.count - top.count
            if top.isEmpty {
                answer.text += " No places on \(list.reviewed ? "your" : "the") \(list.phrase) list had spending in that time."
            } else {
                let rows = top.map { "\($0.name) \(money($0.cents))" }
                let tail = more > 0 ? ", and \(more) more \(more == 1 ? "place" : "places")" : ""
                answer.text += " Places counted for \(list.phrase): " + rows.joined(separator: ", ") + tail + "."
                answer.figures += top.map(\.cents)
            }
            if !list.reviewed {
                answer.text += " These places were picked \(list.byModel ? "by AI" : "automatically"). \(Self.checkPlacesPointer)"
            }
            let review = AskReview(phrase: list.phrase, title: list.title, name: list.phrase, range: range,
                                   question: asked, reviewed: list.reviewed)
            answer.places.append(PlacesUsed(title: list.title, places: places, checked: list.reviewed, review: review))
        }
    }

    /// A reading too short for its kind (no bill, one account where two are compared, ...) has no answer.
    func hasWhatItNeeds(_ kind: QuestionKind, _ r: Reading) -> Bool {
        switch kind.id {
        case "spendOn", "purchaseCount": return r.things.count >= 1
        case "spendCompare": return r.things.count >= 2
        case "balance": return r.accounts.count >= 1
        case "balanceCompare": return r.accounts.count >= 2
        case "recurringOne": return r.streams.count >= 1
        case "recurringCompare": return r.streams.count >= 2
        default: return true
        }
    }

    static let spendingAndIncome: Set<String> = [
        "spendTotal", "spendOn", "spendCompare", "spendByCategory", "topStores", "purchaseCount", "spendAverage",
        "monthCompare", "monthRank", "bigPurchases", "incomeIn", "incomeAverage", "nextPaycheck", "cashFlow",
    ]

    func done(_ what: String, _ text: String, _ figs: [Cents], list: AnswerList? = nil) -> Draft {
        Draft(description: what, text: text, figures: figs, list: list)
    }

    /// A list for an answer that names two or more things; nil for one (or none), which is a sentence.
    func listed(_ lead: String, _ rows: [AnswerRow], after: String = "") -> AnswerList? {
        rows.count >= 2 ? AnswerList(lead: lead, rows: rows, after: after) : nil
    }

    func spent(_ t: Thing, _ r: DayRange) -> SubjectSpending {
        switch t {
        case .category(let id): return s.spending(on: .category(id), in: r)
        case .store(let n): return spentAtStore(n, r)
        // The merchants a list counts were found before the answer (see `answer`).
        case .list(let phrase, _): return s.spending(on: .phrase(phrase), in: r, merchants: counted[phrase] ?? [])
        }
    }

    private func spentAtStore(_ n: String, _ r: DayRange) -> SubjectSpending {
        s.spending(on: .phrase(MerchantMatch.key(n)), in: r, merchants: storeMerchants(n))
    }

    /// The merchants a store covers: every one whose name keys to the store's.
    func storeMerchants(_ n: String) -> Set<String> {
        let key = MerchantMatch.key(n)
        return Set(s.merchantCandidates(in: nil).filter { MerchantMatch.key($0.name) == key }.map(\.key))
    }

    /// How the things' purchases overlap. A store inside the category, or a list that counts the store, is counted in both.
    /// Two things that only share a merchant, like Costco gas and Costco groceries, share no purchase.
    enum Overlap { case none, inside, some, several

        /// What to say in place of the total, or nil when the things add up.
        var sentence: String? {
            switch self {
            case .none: return nil
            case .inside: return "One is part of the other, so they aren't added together."
            case .some: return "Some purchases are in both, so they aren't added together."
            case .several: return "Some purchases are in more than one of them, so they aren't added together."
            }
        }
    }

    /// The purchases a thing counts in a range, by transaction id: the rows `spent` adds up.
    func purchaseIDs(_ t: Thing, _ r: DayRange) -> Set<String> {
        let subject: SpendingSubject, merchants: Set<String>
        switch t {
        case .category(let id): (subject, merchants) = (.category(id), [])
        case .store(let n): (subject, merchants) = (.phrase(MerchantMatch.key(n)), storeMerchants(n))
        case .list(let phrase, _): (subject, merchants) = (.phrase(phrase), counted[phrase] ?? [])
        }
        return Set(s.spendingRows(on: subject, in: r, merchants: merchants).map(\.txn.id))
    }

    /// Whether the things share a purchase in any of the ranges (together, when there are two months).
    func overlap(_ things: [Thing], in ranges: [DayRange]) -> Overlap {
        let sets = things.map { t in ranges.reduce(into: Set<String>()) { $0.formUnion(purchaseIDs(t, $1)) } }
        var shared = false
        for i in sets.indices { for j in sets.indices where j > i && !sets[i].isDisjoint(with: sets[j]) { shared = true } }
        guard shared else { return .none }
        if sets.count > 2 { return .several }
        return sets[0].isSubset(of: sets[1]) || sets[1].isSubset(of: sets[0]) ? .inside : .some
    }

    func purchases(_ n: Int) -> String { n == 1 ? "1 purchase" : "\(n) purchases" }

    /// What was spent, for an amount that refunds can take below zero: "spent $12.00", or "got back $5.00 more than you spent".
    func spentOrBack(_ c: Cents) -> String { c < 0 ? "got back \(money(-c)) more than you spent" : "spent \(money(c))" }

    /// The same, short, beside another amount: "$12.00", or "$5.00 more back than spent".
    func amountOrBack(_ c: Cents) -> String { c < 0 ? "\(money(-c)) more back than spent" : money(c) }

    /// Spending that refunds took below zero, said as what came back rather than "You spent -$…". `on` is " on Groceries",
    /// " at Corner Bean" or "" for all spending; `n` counts the purchases, not the refunds.
    func cameBack(_ back: Cents, _ on: String, _ words: String, purchases n: Int) -> String {
        n == 0 ? "You didn't spend anything\(on) \(words), and got \(money(back)) back in refunds."
            : "You got back \(money(back)) more than you spent\(on) \(words): refunds were more than your \(purchases(n))."
    }
    func monthLabel(_ m: MonthKey) -> String { m == today.monthKey ? "\(k.monthName(m)) so far" : k.monthName(m) }
    var thisMonth: Period { Period(range: k.monthRange(today.monthKey), words: "this month") }

    func spendingAnswer(_ type: QuestionKind, _ d: Reading) -> Draft? {
        let k = self.k
        switch type.id {
        case "spendTotal":
            let p = d.period ?? thisMonth
            let total = s.totalSpending(range: p.range), n = s.spending(on: .all, in: p.range).count
            // No purchases (n counts charges, not refunds): nothing was spent, so no "$0.00, across 0 purchases".
            if n == 0, total == 0 { return done("Total spending \(p.words)", "You didn't spend anything \(p.words).", []) }
            // Refunds more than the purchases: say what came back, not "You spent -$…" or where a total below zero went.
            if total < 0 { return done("Total spending \(p.words)", cameBack(-total, "", p.words, purchases: n), [-total]) }
            let top = s.spendingByCategory(range: p.range).filter { $0.value > 0 }.sorted { $0.value > $1.value }.prefix(3)
            var t = "You spent \(money(total)) \(p.words), across \(purchases(n))."
            if !top.isEmpty { t += " Most went to " + top.map { "\(ins.category($0.key).name) (\(money($0.value)))" }.joined(separator: ", ") + "." }
            let rows = top.map { AnswerRow(label: ins.category($0.key).name, cents: $0.value, detail: k.pct($0.value, of: total)) }
            return done("Total spending \(p.words)", t, [total] + top.map(\.value),
                        list: listed("You spent \(money(total)) \(p.words), across \(purchases(n)). Most went to:", rows))

        case "spendOn":
            let t0 = d.things[0]
            if let p = d.period {
                let x = spent(t0, p.range)
                if x.cents < 0 { return done("Spending \(k.onThing(t0)) \(p.words)", cameBack(-x.cents, " " + k.onThing(t0), p.words, purchases: x.count), [-x.cents]) }
                return done("Spending \(k.onThing(t0)) \(p.words)", "You spent \(money(x.cents)) \(k.onThing(t0)) \(p.words), across \(purchases(x.count)).", [x.cents])
            }
            let m = spent(t0, thisMonth.range), y = spent(t0, k.thisYear)
            if m.cents < 0 || y.cents < 0 {
                return done("Spending \(k.onThing(t0)) this month and this year",
                            "You \(spentOrBack(m.cents)) \(k.onThing(t0)) this month and \(spentOrBack(y.cents)) this year (\(purchases(y.count))).",
                            [abs(m.cents), abs(y.cents)])
            }
            return done("Spending \(k.onThing(t0)) this month and this year",
                        "You spent \(money(m.cents)) \(k.onThing(t0)) this month and \(money(y.cents)) this year (\(purchases(y.count))).", [m.cents, y.cents])

        case "spendCompare":
            var p = d.period ?? thisMonth
            var rows = d.things.map { ($0, spent($0, p.range).cents) }
            // No period named and nothing spent at any of them this month: this year, where there is something to compare.
            if d.period == nil, rows.allSatisfy({ $0.1 == 0 }) {
                p = Period(range: k.thisYear, words: "this year")
                rows = d.things.map { ($0, spent($0, p.range).cents) }
            }
            let sum = rows.reduce(Cents(0)) { $0 + $1.1 }
            // Purchases counted in both things are counted twice: no sum then.
            let shared = overlap(d.things, in: [p.range]).sentence
            let title = "Spending " + rows.map { k.onThing($0.0) }.joined(separator: " and ") + " \(p.words), side by side"
            // A thing that refunds took below zero: each is said as what was spent or came back, with no total and no gap,
            // which would count its refunds as spending on the others ("-$105.47 together", "by $363.55").
            if rows.contains(where: { $0.1 < 0 }) {
                let top = rows.max { $0.1 < $1.1 }!
                let most = top.1 > 0 ? "\(k.capitalized(k.name(top.0))) is where you spent more." : ""
                let end = [shared ?? "", most].filter { !$0.isEmpty }.joined(separator: " ")
                let said = "You " + k.andList(rows.map { "\(spentOrBack($0.1)) \(k.onThing($0.0))" }) + " \(p.words)."
                let list = rows.count >= 3 ? listed(k.capitalized(p.words) + ":", rows.map {
                    AnswerRow(label: k.capitalized(k.name($0.0)), cents: abs($0.1), detail: $0.1 < 0 ? "more back than spent" : "")
                }, after: end) : nil
                return done(title, end.isEmpty ? said : said + " " + end, rows.map { abs($0.1) }, list: list)
            }
            var t = "You spent " + rows.map { "\(money($0.1)) \(k.onThing($0.0))" }.joined(separator: " and ") + " \(p.words)"
                + (shared.map { ". " + $0 } ?? ", \(money(sum)) together.")
            t += k.biggest(rows.map { (k.name($0.0), $0.1) }, "is where you spent more")
            let sorted = rows.map(\.1).sorted(by: >)
            // Two things read as one sentence; three or more are a list.
            var list: AnswerList?
            if rows.count >= 3 {
                let end = (shared ?? "\(money(sum)) together.") + k.biggest(rows.map { (k.name($0.0), $0.1) }, "is where you spent more")
                list = listed("You spent \(p.words):", rows.map { AnswerRow(label: k.capitalized(k.name($0.0)), cents: $0.1) }, after: end)
            }
            return done(title, t, rows.map(\.1) + (shared != nil ? [] : [sum]) + [sorted[0] - sorted[1]], list: list)

        case "spendByCategory":
            // No period: where the money goes, so this year rather than ten days of this month; "a month" is this month.
            let p = d.period ?? Period(range: k.thisYear, words: "this year")
            let total = s.totalSpending(range: p.range)
            let all = s.spendingByCategory(range: p.range)
            let cats = all.filter { $0.value > 0 }.sorted { $0.value > $1.value }
            // A category that refunds took below zero isn't listed, but its refunds are in the total.
            let negative = all.filter { $0.value < 0 }.sorted { $0.value < $1.value }
            let what = "Spending by category \(p.words)"
            let refunded = k.andList(negative.map { ins.category($0.key).name })
            // No purchases (n counts charges, not refunds): nothing was spent, and any refunds are said with where they came back.
            let n = s.spending(on: .all, in: p.range).count
            if n == 0 {
                guard total < 0 else { return done(what, "You didn't spend anything \(p.words).", []) }
                return done(what, "You didn't spend anything \(p.words), and got \(money(-total)) back in refunds in \(refunded).", [-total])
            }
            // No category left above zero to list: refunds took every one to zero or below. Said instead of "By category: ."
            if cats.isEmpty {
                guard total < 0 else { return done(what, "You spent \(money(0)) \(p.words): refunds cancelled out your \(purchases(n)).", [0]) }
                return done(what, "Refunds were more than spending \(p.words): you got back \(money(-total)) more than you spent, in \(refunded).", [-total])
            }
            // Below zero, what came back leads, not "You spent -$…"; and a category is a share only of a total above zero.
            let lead = total < 0 ? "You got back \(money(-total)) more than you spent \(p.words)." : "You spent \(money(total)) \(p.words)."
            func share(_ c: Cents) -> String { total > 0 ? k.pct(c, of: total) : "" }
            var t = lead + " By category: "
                + cats.map { "\(ins.category($0.key).name) \(money($0.value))" + (total > 0 ? " (\(share($0.value)))" : "") }.joined(separator: ", ") + "."
            var figs = [abs(total)] + cats.map(\.value)
            var refunds = ""
            if !negative.isEmpty {
                let back = negative.reduce(Cents(0)) { $0 - $1.value }
                refunds = "Less \(money(back)) in refunds in \(negative.map { ins.category($0.key).name }.joined(separator: " and ")), where refunds were more than spending."
                t += " " + refunds
                figs.append(back)
            }
            let rows = cats.map { AnswerRow(label: ins.category($0.key).name, cents: $0.value, detail: share($0.value)) }
            return done(what, t, figs, list: listed(lead + " By category:", rows, after: refunds))

        case "topStores":
            let p = d.period ?? Period(range: k.thisYear, words: "this year")
            // How many places (5 unless the question says), and only a category's places when it names one.
            let n = d.count ?? 5
            let cats = topStoresCategories(d)
            let on = cats.isEmpty ? "" : " on " + k.andList(cats.map { ins.category($0).name })
            let top = topPlaces(in: p.range, categories: cats).prefix(n)
            let what = n == 5 ? "The places you spent the most\(on) \(p.words)" : n == 1 ? "The place you spent the most\(on) \(p.words)"
                : "Your top \(n) places\(on) \(p.words)"
            guard !top.isEmpty else { return done(what, "You didn't spend anything\(on) \(p.words).", []) }
            let list = top.map { "\($0.name) \(money($0.cents)) (\(purchases($0.count)))" }.joined(separator: ", ")
            let leadIn = n == 5 || n == 1 ? "Where you spent the most\(on) \(p.words):" : "Your top \(n) places\(on) \(p.words):"
            var t = leadIn + " " + list + "."
            var only = ""
            if top.count < n { only = "Only \(top.count) \(top.count == 1 ? "place" : "places") had spending."; t += " " + only }
            let rows = top.map { AnswerRow(label: $0.name, cents: $0.cents, detail: purchases($0.count)) }
            return done(what, t, top.map(\.cents), list: listed(leadIn, rows, after: only))

        case "purchaseCount":
            let p = d.period ?? thisMonth
            let x = spent(d.things[0], p.range)
            // Refunds more than the purchases: what came back, not "-$… in all".
            if x.cents < 0 {
                let on = k.onThing(d.things[0])
                return done("How many purchases \(on) \(p.words)",
                            x.count == 0 ? "You made no purchases \(on) \(p.words), and got \(money(-x.cents)) back in refunds."
                                : "You made \(purchases(x.count)) \(on) \(p.words), but refunds were \(money(-x.cents)) more than you spent.", [-x.cents])
            }
            return done("How many purchases \(k.onThing(d.things[0])) \(p.words)",
                        "You made \(purchases(x.count)) \(k.onThing(d.things[0])) \(p.words), \(money(x.cents)) in all.", [x.cents])

        case "spendAverage":
            // Only the months the data covers in full: a month before the data started is not a month of zero spending.
            let months = k.averagedMonths(d.overMonths ?? 6)
            guard !months.isEmpty else { return nil }
            let t0 = d.things.first
            let per = months.map { m in (m, t0.map { spent($0, k.monthRange(m)).cents } ?? s.totalSpending(range: k.monthRange(m))) }
            let avg = per.reduce(Cents(0)) { $0 + $1.1 } / Cents(per.count)
            let lo = per.min { $0.1 < $1.1 }!, hi = per.max { $0.1 < $1.1 }!
            let on = t0.map { " " + k.onThing($0) } ?? ""
            var t = "You spend about \(money(avg)) a month\(on), averaged over the last \(months.count) full months (\(k.monthName(months[0])) to \(k.monthName(months.last!)))."
                + " The lowest was \(k.monthName(lo.0)) at \(money(lo.1)) and the highest \(k.monthName(hi.0)) at \(money(hi.1))."
            // "If I stopped going to …, how much would I save": the average, a month and a year, said as a guide.
            if d.asksSaving, t0 != nil {
                t = "Going by your average, stopping would save about \(money(avg)) a month, \(money(avg * 12)) a year. " + t
                return done("What stopping spending\(on) would save, from its monthly average", t, [avg, avg * 12] + per.map(\.1))
            }
            return done("Average monthly spending\(on) over the last \(months.count) full months", t, [avg] + per.map(\.1))

        case "monthCompare":
            let (a, b) = d.months.count == 2 ? (d.months[0], d.months[1]) : (today.monthKey, today.monthKey.previous)
            let ra = k.monthRange(a), rb = k.monthRange(b)
            let things = d.things
            func tot(_ r: DayRange) -> Cents { things.isEmpty ? s.totalSpending(range: r) : things.reduce(Cents(0)) { $0 + spent($1, r).cents } }
            let on = things.isEmpty ? "" : " " + (things.count == 1 ? k.onThing(things[0]) : "on " + things.map(k.name).joined(separator: " and "))
            // A month that refunds took below zero is said as what came back ("$5.00 more back than spent"), not "-$5.00".
            func against(_ name: String, _ x: Cents, _ y: Cents) -> AnswerRow {
                AnswerRow(label: name, cents: abs(x), detail: (x < 0 ? "more back than spent, " : "") + "against \(amountOrBack(y)) in \(monthLabel(b))")
            }
            func pair(_ name: String, _ x: Cents, _ y: Cents) -> String { "\(name) \(amountOrBack(x)) against \(amountOrBack(y))" }
            // Things that share a purchase are counted in both, so no total for them.
            if things.count >= 2, let shared = overlap(things, in: [ra, rb]).sentence {
                let t = "In \(monthLabel(a)) against \(monthLabel(b)): "
                    + things.map { x in pair(k.name(x), spent(x, ra).cents, spent(x, rb).cents) }.joined(separator: "; ")
                    + ". " + shared
                let rows = things.map { x in against(k.capitalized(k.name(x)), spent(x, ra).cents, spent(x, rb).cents) }
                return done("Spending\(on) in \(monthLabel(a)) against \(monthLabel(b))", t,
                            things.flatMap { [abs(spent($0, ra).cents), abs(spent($0, rb).cents)] },
                            list: listed("In \(monthLabel(a)) against \(monthLabel(b)):", rows, after: shared))
            }
            let ta = tot(ra), tb = tot(rb), diff = ta - tb
            // Either month below zero: each said as what was spent or came back, with no "more" or "less", which would
            // count the refunds as a drop in spending.
            let below = ta < 0 || tb < 0
            let head = below ? "You \(spentOrBack(ta))\(on) in \(monthLabel(a)) and \(spentOrBack(tb)) in \(monthLabel(b))."
                : "You spent \(money(ta))\(on) in \(monthLabel(a)) and \(money(tb)) in \(monthLabel(b)): \(money(abs(diff))) \(diff >= 0 ? "more" : "less")."
            var t = head
            var figs = below ? [abs(ta), abs(tb)] : [ta, tb, abs(diff)]
            var list: AnswerList?
            if things.count >= 2 {
                t += " " + things.map { x in pair(k.name(x), spent(x, ra).cents, spent(x, rb).cents) }.joined(separator: "; ") + "."
                figs += things.flatMap { [abs(spent($0, ra).cents), abs(spent($0, rb).cents)] }
                list = listed(head + " By thing:", things.map { against(k.capitalized(k.name($0)), spent($0, ra).cents, spent($0, rb).cents) })
            } else if things.isEmpty {
                let ca = s.spendingByCategory(range: ra), cb = s.spendingByCategory(range: rb)
                let changes = Set(ca.keys).union(cb.keys).map { ($0, (ca[$0] ?? 0) - (cb[$0] ?? 0)) }.sorted { abs($0.1) > abs($1.1) }.prefix(3)
                if !changes.isEmpty {
                    t += " The biggest changes: " + changes.map { id, _ in pair(ins.category(id).name, ca[id] ?? 0, cb[id] ?? 0) }.joined(separator: "; ") + "."
                    figs += changes.flatMap { [abs(ca[$0.0] ?? 0), abs(cb[$0.0] ?? 0), abs($0.1)] }
                    list = listed(head + " The biggest changes:", changes.map { id, _ in against(ins.category(id).name, ca[id] ?? 0, cb[id] ?? 0) })
                }
            }
            return done("Spending\(on) in \(monthLabel(a)) against \(monthLabel(b))", t, figs, list: list)

        case "monthRank":
            // Every full month in the span, ranked, highest first. Only months the data has in full: a month before
            // the data started, or the one it started partway through, is not a month of zero spending. This month so
            // far is said apart (it has only some of its days) unless the question ranks it too.
            let scope = rankedMonths(d)
            guard !scope.months.isEmpty else { return nil }
            // This month so far is ranked too only when the months run up to it.
            let withNow = d.withThisMonth && scope.current
            let multiYear = Set(scope.months.map(\.year)).count > 1
            func name(_ m: MonthKey) -> String {
                let n = multiYear ? "\(k.monthName(m)) \(m.year)" : k.monthName(m)
                return m == today.monthKey ? n + " so far" : n
            }
            var per = scope.months.map { ($0, s.totalSpending(range: k.monthRange($0))) }
            let now = s.totalSpending(range: thisMonth.range)
            if withNow { per.append((today.monthKey, now)) }
            let ranked = per.sorted { $0.1 != $1.1 ? $0.1 > $1.1 : $0.0 < $1.0 }
            let hi = ranked.first!, lo = ranked.last!
            let these = withNow ? "\(scope.words) and \(k.monthName(today.monthKey)) so far" : scope.words
            var t: String
            let rankedLead = "Of \(these), you spent the most in \(name(hi.0)) (\(money(hi.1))) and the least in \(name(lo.0)) (\(money(lo.1))). Ranked, highest first:"
            // The rows carry those figures, so the card's lead leaves them out.
            let cardLead = "Of \(these), you spent the most in \(name(hi.0)) and the least in \(name(lo.0)). Ranked, highest first:"
            if ranked.count == 1 {
                t = "The only full month \(scope.span) is \(name(hi.0)), when you spent \(money(hi.1))."
            } else {
                t = rankedLead + "\n" + ranked.map { "- \(name($0.0)) \(money($0.1))" }.joined(separator: "\n")
            }
            var notRanked = ""
            var figs = per.map(\.1)
            if scope.current, !withNow {
                // Said apart: it has only some of its days.
                let days = today.day == 1 ? "1 day" : "\(today.day) days"
                notRanked = "\(k.monthName(today.monthKey)) so far (\(days)): \(money(now)), not ranked."
                t += (ranked.count == 1 ? " " : "\n") + notRanked
                figs.append(now)
            }
            return done("\(k.capitalized(these)) ranked by spending, highest first", t, figs,
                        list: listed(cardLead, ranked.map { AnswerRow(label: name($0.0), cents: $0.1) }, after: notRanked))

        case "bigPurchases":
            if d.amount == nil, d.biggest {
                let p = d.period ?? thisMonth
                var tq = TransactionQuery()
                tq.period = .between(p.range)
                let rows = TransactionFilter(query: tq).run(ins, today: today).rows
                    .filter { $0.flow == .spending && $0.txn.amountCents > 0 }
                    .sorted { $0.txn.amountCents > $1.txn.amountCents }
                let when = p.range.phrase(today: today)
                guard let top = rows.first else { return done("Your biggest purchases \(p.words)", "I found no purchases \(when).", []) }
                let list = rows.prefix(3).map { "- \(k.data.short($0.txn.day)) \($0.txn.displayMerchant) \(MoneyFormat.transaction($0.txn.amountCents))" }
                let said = "Your biggest purchase \(when) was \(MoneyFormat.transaction(top.txn.amountCents)) at \(top.txn.displayMerchant). The biggest:"
                let t = said + "\n" + list.joined(separator: "\n")
                // The first row carries that figure, so the card's lead leaves it out.
                let cardLead = "Your biggest purchase \(when) was at \(top.txn.displayMerchant). The biggest:"
                return done("Your biggest purchases \(p.words)", t, rows.prefix(3).map(\.txn.amountCents),
                            list: listed(cardLead, purchaseRows(rows.prefix(3))))
            }
            guard let amt = d.amount else { return nil }
            let p = d.period ?? thisMonth
            // Purchases only: payroll, card payments, transfers and refunds are not purchases, so the count, the list
            // and the total are all worked out from the same rows.
            var tq = TransactionQuery()
            tq.minCents = amt
            tq.period = .between(p.range)
            let rows = TransactionFilter(query: tq).run(ins, today: today).rows
                .filter { $0.flow == .spending && $0.txn.amountCents > 0 }
            let when = p.range.phrase(today: today)
            guard !rows.isEmpty else {
                return done("Single purchases over \(money(amt)) \(p.words)", "I found no purchases over \(money(amt)) \(when).", [amt])
            }
            let total = rows.reduce(Cents(0)) { $0 + $1.txn.amountCents }
            let list = rows.prefix(3).map { "- \(k.data.short($0.txn.day)) \($0.txn.displayMerchant) \(MoneyFormat.transaction($0.txn.amountCents))" }
            let said = "I found \(purchases(rows.count)) over \(money(amt)) \(when), \(money(total)) in all. The most recent:"
            let t = said + "\n" + list.joined(separator: "\n")
            return done("Single purchases over \(money(amt)) \(p.words)", t, [total, amt] + rows.prefix(3).map(\.txn.amountCents),
                        list: listed(said, purchaseRows(rows.prefix(3))))

        case "incomeIn":
            let p = d.period ?? Period(range: k.monthRange(today.monthKey.previous), words: "last month")
            // Interest asked about: the interest, and the share paid into the accounts named when it can be told apart.
            if d.interestOnly {
                var tq = TransactionQuery(categoryIDs: [.interest], period: .between(p.range), direction: .income)
                let all = TransactionFilter(query: tq).run(ins, today: today).incomeCents
                var t = "\(money(all)) of interest came in \(p.words)"
                var figs = [all]
                let ids = k.visibleAccounts.filter { d.interestAccounts.contains($0.name) }.map(\.id)
                if !ids.isEmpty, all > 0 {
                    tq.accountIDs = ids
                    let into = TransactionFilter(query: tq).run(ins, today: today).incomeCents
                    if into == all { t += ", all of it into " + k.andList(d.interestAccounts) }
                    else { t += ": \(money(into)) into " + k.andList(d.interestAccounts) + " and \(money(all - into)) into your other accounts" }
                    figs.append(into)
                } else if all > 0 {
                    t += ", across your accounts"
                }
                return done("Interest that came in \(p.words)", t + ".", figs)
            }
            let f = s.cashFlow(range: p.range)
            let types = s.income(range: p.range).filter { $0.cents > 0 }
            var t = "\(money(f.income)) came in \(p.words)"
            if types.count > 1 { t += ": " + types.map { "\(ins.category($0.categoryID).name) \(money($0.cents))" }.joined(separator: ", ") }
            return done("Income \(p.words)", t + ".", [f.income] + types.map(\.cents),
                        list: listed("\(money(f.income)) came in \(p.words):", types.map { AnswerRow(label: ins.category($0.categoryID).name, cents: $0.cents) }))

        case "incomeAverage":
            let months = k.averagedMonths(d.overMonths ?? 6)
            guard !months.isEmpty else { return nil }
            let per = months.map { ($0, s.cashFlow(range: k.monthRange($0)).income) }
            let avg = k.averageIncome(over: months) ?? 0
            let lo = per.min { $0.1 < $1.1 }!, hi = per.max { $0.1 < $1.1 }!
            var t = "Your income averaged \(money(avg)) a month over the last \(months.count) full months (\(k.monthName(months[0])) to \(k.monthName(months.last!))),"
                + " from \(money(lo.1)) in \(k.monthName(lo.0)) to \(money(hi.1)) in \(k.monthName(hi.0))."
            // More than one kind (pay and interest): each kind's own average, so interest isn't taken for pay.
            let kinds = incomeKinds(months)
            var list: AnswerList?
            if kinds.count > 1 {
                let includes = " That includes " + k.andList(kinds.dropFirst().map { $0.name.lowercased() }) + ":"
                list = listed(t + includes, kinds.map { AnswerRow(label: $0.name, cents: $0.cents, detail: "a month") })
                t += includes + " " + k.andList(kinds.map { "\($0.name) \(money($0.cents)) a month" }) + "."
            }
            return done("Average monthly income over the last \(months.count) full months", t, [avg] + per.map(\.1) + (kinds.count > 1 ? kinds.map(\.cents) : []), list: list)

        case "nextPaycheck":
            let pays = ins.upcoming(days: 45).filter { $0.kind == .income }
            guard let pay = pays.first else { return nil }
            let n = pay.day.days(since: today)
            let when = n == 0 ? "today" : n == 1 ? "tomorrow" : "in \(n) days"
            var t = "Your next paycheck, about \(money(pay.cents)), is expected \(k.day(pay.day)), \(when)."
            if pays.count > 1 { t += " The one after, about \(money(pays[1].cents)), \(k.day(pays[1].day))." }
            return done("Your next expected paycheck", t, pays.map(\.cents))

        case "cashFlow":
            if let n = d.overMonths {
                let a = k.cashFlow(months: n)
                return done("Income against spending over the last \(n) months, with the monthly average", a.text, a.figures)
            }
            if let p = d.period, d.eachMonth, let keys = k.wholeMonths(p.range), keys.count >= 2 {
                let a = k.cashFlow(keys: keys, span: p.words)
                return done("Income against spending \(p.words), month by month, with the monthly average left over", a.text, a.figures)
            }
            if let p = d.period {
                let f = s.cashFlow(range: p.range)
                let t = "\(p.words.prefix(1).uppercased() + p.words.dropFirst()) \(money(f.income)) came in and you spent \(money(f.spending)), "
                    + (f.net >= 0 ? "leaving \(money(f.net))." : "\(money(-f.net)) more than came in.")
                return done("Income against spending \(p.words)", t, [f.income, f.spending, abs(f.net)])
            }
            let n = min(6, max(1, fullMonthsOfData()))
            let a = k.cashFlow(months: n)
            return done("Income against spending over the last \(n) months, with the monthly average left over", a.text, a.figures)

        default:
            return nil
        }
    }

    /// The rows of a list of purchases: the store, what it cost and the day.
    func purchaseRows(_ rows: some Sequence<ClassifiedTransaction>) -> [AnswerRow] {
        rows.map { AnswerRow(label: $0.txn.displayMerchant, cents: $0.txn.amountCents, detail: k.data.short($0.txn.day)) }
    }

    /// topStores: the categories whose places are ranked (none: every place).
    func topStoresCategories(_ d: Reading) -> [CategoryID] {
        d.things.compactMap { if case .category(let id) = $0 { return id } else { return nil } }
    }

    /// The places with spending in the range, biggest first: every one, or only their purchases in these categories
    /// (a store that sells groceries and gas counts only its grocery purchases for groceries).
    func topPlaces(in range: DayRange, categories: [CategoryID]) -> [MerchantCandidate] {
        guard !categories.isEmpty else { return s.merchantCandidates(in: range).filter { $0.cents > 0 } }
        var byKey: [String: (names: [String: Int], count: Int, cents: Cents)] = [:]
        for id in categories {
            for r in s.spendingRows(on: .category(id), in: range) {
                let key = MerchantNormalizer.normalize(r.txn)
                guard !key.isEmpty else { continue }
                var a = byKey[key] ?? ([:], 0, 0)
                a.names[r.txn.displayMerchant, default: 0] += 1
                if r.txn.amountCents > 0 { a.count += 1 }
                a.cents += r.txn.amountCents
                byKey[key] = a
            }
        }
        return byKey.map { key, a in
            MerchantCandidate(key: key, name: a.names.max { ($0.value, $1.key) < ($1.value, $0.key) }?.key ?? key, count: a.count, cents: a.cents)
        }.filter { $0.cents > 0 }.sorted { ($0.cents, $1.key) > ($1.cents, $0.key) }
    }

    /// The full months a ranking covers, oldest first, and the words for them: the last `overMonths` full months,
    /// another year's months, or this year's full months (the last 12 when this year has none yet). Only months the
    /// data has in full. `current`: the months run up to this one, so this month so far is said (or ranked) too.
    func rankedMonths(_ d: Reading) -> (months: [MonthKey], words: String, span: String, current: Bool) {
        func held(_ ms: [MonthKey]) -> [MonthKey] {
            guard let first = k.firstFullMonth else { return [] }
            return ms.filter { $0 >= first && $0 < today.monthKey }
        }
        if let n = d.overMonths {
            return (held(k.fullMonths(n)), n == 1 ? "the last full month" : "the last \(n) full months", "in the last \(n) months", true)
        }
        if let p = d.period, p.range.start != DayKey(today.year, 1, 1) || p.range.end < today {
            // The full months inside the period.
            var months: [MonthKey] = []
            var m = p.range.start.day == 1 ? p.range.start.monthKey : p.range.start.monthKey.next
            while m.lastDay <= p.range.end, m < today.monthKey { months.append(m); m = m.next }
            let y = p.range.start.year
            if y < today.year, p.range.start == DayKey(y, 1, 1), p.range.end == DayKey(y, 12, 31) {
                return (held(months), "\(y)'s months", "in \(y)", false)
            }
            return (held(months), "the full months \(p.words)", p.words, p.range.end >= today)
        }
        let year = held((1..<max(1, today.month)).map { MonthKey(year: today.year, month: $0) })
        if !year.isEmpty { return (year, "this year's full months", "this year", true) }
        return (held(k.fullMonths(12)), "the last 12 full months", "in the last 12 months", true)
    }

    /// Each kind of income over the months, as a monthly average, biggest first ("Salary", "Interest").
    func incomeKinds(_ months: [MonthKey]) -> [(name: String, cents: Cents)] {
        guard !months.isEmpty else { return [] }
        var sums: [CategoryID: Cents] = [:]
        for m in months { for line in s.income(range: k.monthRange(m)) { sums[line.categoryID, default: 0] += line.cents } }
        return sums.filter { $0.value > 0 }.sorted { ($1.value, $0.key) < ($0.value, $1.key) }
            .map { (ins.category($0.key).name, $0.value / Cents(months.count)) }
    }

    /// What to say when a kind has no answer for a reason the person can fix: no paycheck found yet. Nil otherwise.
    public func unansweredLine(_ kind: QuestionKind) -> String? {
        switch kind.id {
        case "nextPaycheck":
            guard k.nextPaycheck == nil else { return nil }
            return "I don't know when your next paycheck is: I haven't found a regular paycheck in your accounts yet."
        default: return nil
        }
    }
}
