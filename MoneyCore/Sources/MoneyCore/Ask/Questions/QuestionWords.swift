import Foundation

/// Reading a question's words: the months, periods, amounts, places, categories, accounts and bills it names, and
/// what no figure can answer. Code only; nothing here asks a model. The Ask's questions and answers read through it.
struct QuestionWords: Sendable {
    let data: AskData
    /// Lists of places the person saved, by the word that names them.
    var savedLists: [(phrase: String, title: String)] = []
    var ins: Insights { data.insights }
    var today: DayKey { ins.today }
    var s: SpendingSummary { ins.summary }

    // MARK: Words

    func money(_ c: Cents) -> String { MoneyFormat.string(c) }
    func lower(_ q: String) -> String {
        " " + q.lowercased().replacingOccurrences(of: "\u{2019}", with: "'")
            .replacingOccurrences(of: #"[?,!;:()]"#, with: " ", options: .regularExpression) + " "
    }
    func has(_ q: String, _ words: String...) -> Bool { let l = lower(q); return words.contains { l.contains($0) } }

    static let monthNames = ["january", "february", "march", "april", "may", "june", "july", "august", "september",
                             "october", "november", "december"]
    static let monthShort = ["jan", "feb", "mar", "apr", "may", "jun", "jul", "aug", "sep", "oct", "nov", "dec"]
    /// A month name is its latest one up to this month.
    func latest(_ month: Int) -> MonthKey {
        let k = MonthKey(year: today.year, month: month)
        return k > today.monthKey ? MonthKey(year: today.year - 1, month: month) : k
    }

    /// The month a month name means, from the words around it: "december last year" and "december of 2025" are that
    /// year's; "last december", said in December, is a year ago (said in another month it's the latest December).
    func monthIn(_ l: String, _ month: Int, before: String.Index, after: String.Index) -> MonthKey {
        let rest = String(l[after...].prefix(24)), head = String(l[..<before].suffix(8))
        if let r = rest.range(of: #"^[\s.,]*(of |in )?(20\d\d)\b"#, options: .regularExpression),
           let y = Int(rest[r].filter(\.isNumber)) {
            return MonthKey(year: y, month: month)
        }
        if rest.range(of: #"^[\s.,]*(of |from )?(last year|a year ago|the year before)"#, options: .regularExpression) != nil {
            return MonthKey(year: today.year - 1, month: month)
        }
        if head.hasSuffix(" last"), latest(month) == today.monthKey { return MonthKey(year: today.year - 1, month: month) }
        return latest(month)
    }

    /// The months the question names, in the order it names them: month names, "this month", "last month".
    func monthsNamed(_ q: String) -> [MonthKey] {
        let l = lower(q)
        var found: [(Int, MonthKey)] = []
        func add(_ word: String, _ k: MonthKey) {
            var from = l.startIndex
            while let r = l.range(of: word, range: from..<l.endIndex) {
                found.append((l.distance(from: l.startIndex, to: r.lowerBound), k))
                from = r.upperBound
            }
        }
        // A month name is its latest one, unless the words around it say which year ("december last year",
        // "last december" said in December, "november 2025").
        func addMonth(_ word: String, _ month: Int) {
            var from = l.startIndex
            while let r = l.range(of: word, range: from..<l.endIndex) {
                found.append((l.distance(from: l.startIndex, to: r.lowerBound), monthIn(l, month, before: r.lowerBound, after: r.upperBound)))
                from = r.upperBound
            }
        }
        for (i, name) in Self.monthNames.enumerated() where name != "may" {
            addMonth(" \(name)", i + 1)
            let short = Self.monthShort[i]
            if short != name { addMonth(" \(short) ", i + 1); addMonth(" \(short).", i + 1) }
        }
        // "sept", as people shorten September too.
        add(" sept ", latest(9))
        add(" sept.", latest(9))
        add("this month", today.monthKey)
        add("last month", today.monthKey.previous)
        var seen = Set<MonthKey>()
        return found.sorted { $0.0 < $1.0 }.map(\.1).filter { seen.insert($0).inserted }
    }

    /// "$600", "$1,200", or a bare "for 120" or "bigger than 500".
    func amount(_ q: String) -> Cents? {
        if let a = AnswerCheck.amounts(in: q).first { return a }
        let l = lower(q)
        guard let re = try? NSRegularExpression(pattern: #"(?:for|on|of|spend|costs?|is|over|above|than|exceeding|least)\s+(\d{2,6}(?:\.\d{1,2})?)\b(?!\s*(?:%|percent|months?|weeks?|days?|years?))"#),
              let m = re.firstMatch(in: l, range: NSRange(l.startIndex..., in: l)),
              let r = Range(m.range(at: 1), in: l), let d = Double(l[r]) else { return nil }
        return Cents((d * 100).rounded())
    }

    /// An amount paid or taken out, said without "$": "pay 2000", "took 2,000 out", "500 dollars", "a 3k payment".
    /// Not a count of time ("pay 3 months"), a share ("50%") or a day ("the 15th").
    func paidAmount(_ q: String) -> Cents? {
        // Thousands keep their commas here ("2,000"); `lower` makes commas spaces.
        let l = " " + q.lowercased().replacingOccurrences(of: "\u{2019}", with: "'")
            .replacingOccurrences(of: #"[?!;:()]|,(?!\d{3}\b)"#, with: " ", options: .regularExpression) + " "
        let n = #"(\d{1,3}(?:,\d{3})+|\d{1,7})(?:\.(\d{1,2}))?\s*(k\b)?"#
        let notTime = #"(?!\s*(?:%|percent|months?|weeks?|days?|years?|st\b|nd\b|rd\b|th\b))"#
        let patterns = [#"\b(?:pay|paying|paid|take|taking|took|withdraw|withdrawing|pull|pulling|move|moving|transfer|transferring|send|sending|spend|spending)\s+(?:out\s+)?"# + n + notTime,
                        #"\b"# + n + #"\s*(?:dollars|bucks|usd)\b"#,
                        #"\ba\s+"# + n + #"\s+(?:payment|bill|charge|withdrawal|transfer)\b"#]
        for p in patterns {
            guard let re = try? NSRegularExpression(pattern: p), let m = re.firstMatch(in: l, range: NSRange(l.startIndex..., in: l)),
                  let whole = Range(m.range(at: 1), in: l), let dollars = Double(l[whole].replacingOccurrences(of: ",", with: "")) else { continue }
            let cents = Range(m.range(at: 2), in: l).flatMap { Double("0." + l[$0]) } ?? 0
            let k = Range(m.range(at: 3), in: l) != nil ? 1000.0 : 1
            let value = (dollars + cents) * k
            // One digit alone is a count ("pay 3 bills"), not dollars; "3k" is.
            guard value >= 10, value <= 10_000_000 else { continue }
            return Cents((value * 100).rounded())
        }
        return nil
    }

    /// Accounts the question names by name ("Granite", "harbor rewards", "401k", "IRA").
    func accountsNamed(_ q: String) -> [Account] {
        let key = " " + MerchantMatch.key(q) + " "
        return visibleAccounts.filter { a in
            let words = MerchantMatch.key(a.name).split(separator: " ").map(String.init)
                .filter { $0.count >= 3 && !["card", "account", "the", "rewards", "checking", "savings"].contains($0) }
            if words.contains(where: { key.contains(" \($0) ") }) { return true }
            let n = a.name.lowercased()
            if n.contains("401") && (key.contains(" 401k ") || key.contains(" 401 k ") || key.contains(" 401 ")) { return true }
            if n.contains("ira") && key.contains(" ira ") { return true }
            return false
        }
    }

    /// Recurring payments the question names: by the merchant's name, or by what kind of bill it is.
    func streamsNamed(_ q: String) -> [RecurringStream] {
        let key = " " + MerchantMatch.key(q) + " "
        func at(_ w: String) -> Int? { key.range(of: w).map { key.distance(from: key.startIndex, to: $0.lowerBound) } }
        var found: [(Int, RecurringStream)] = []
        for b in activeOut {
            let words = MerchantMatch.key(b.merchant).split(separator: " ").map(String.init)
                .filter { $0.count >= 4 && !["apartments", "court", "plus", "the"].contains($0) }
            if let p = words.compactMap({ at(" \($0) ") }).min() { found.append((p, b)) }
        }
        // Kinds of bill, read from the stream's category and its bank wording.
        let kinds: [(words: [String], match: [String])] = [
            ([" rent ", " landlord ", " apartment "], ["rent", "apartment"]),
            ([" phone ", " cell ", " mobile ", " wireless "], ["mobile", "phone", "wireless", "telecom"]),
            ([" internet ", " wifi ", " wi fi ", " broadband "], ["fiber", "internet", "broadband", "cable"]),
            ([" electric ", " electricity ", " power "], ["electric", "power", "energy"]),
            ([" gym ", " fitness "], ["gym", "fitness"]),
            ([" water "], ["water"]),
            ([" insurance "], ["insurance"]),
        ]
        for k in kinds {
            guard let p = k.words.compactMap(at).min() else { continue }
            let hits = activeOut.filter { b in
                // Plaid files utilities under "rent and utilities": that's not rent.
                let text = " " + (b.merchant + " " + (b.categoryID.map { ins.category($0).name } ?? "") + " " + (b.pfcDetailed ?? "")
                                  + " " + (b.detail ?? "")).lowercased().replacingOccurrences(of: "_", with: " ")
                    .replacingOccurrences(of: "rent and utilities", with: " ") + " "
                return k.match.contains { text.contains($0) }
            }
            for h in hits where !found.contains(where: { $0.1.merchant == h.merchant }) { found.append((p, h)) }
        }
        return found.sorted { $0.0 < $1.0 }.map(\.1)
    }

    // MARK: What no figure answers

    /// A sentence saying what Finances can't tell, when the question asks for a judgment, a reason, usage, a sync
    /// time or who paid. Nil when the figures answer it.
    func unknowable(_ q: String, skill: String) -> String? {
        if has(q, " sync", "synced", "last updated", "refreshed", "last refresh") { return "I can't see when your accounts last synced." }
        if has(q, "client", "customer", "invoice") { return "I can't tell who paid you or when a payment was due." }
        // No question here reads a card's terms (the app keeps them; no answer shows them yet).
        if lower(q).range(of: #"\b(aprs?|interest rates?|min(imum)? (payments?|due)|credit limits?|(credit )?utili[sz]ation)\b"#,
                          options: .regularExpression) != nil {
            return "I can't show a card's rate, minimum payment or limit; I can show what you owe and when it's due."
        }
        if let cant = cantKnow(q) { return cant }
        // "Why was my spending so high": where the money went is what the figures can say (the answer says it can't
        // tell why). Any other why can't be answered.
        if has(q, " why ", "reason", "what caused", "a party", "because of", "what happened"), !(skill == "spending" && spendingWhyAsked(q)) {
            return "I can't tell why; I can only show the amounts."
        }
        if ["subscriptions", "bills"].contains(skill) || !streamsNamed(q).isEmpty,
           has(q, " use ", " used ", " using ", "usage", " use it", "worth it", "worth keeping") {
            return "I can't see how much you use it; I can only see what you're charged."
        }
        if skill == "investments", has(q, "market", "performing", "performance", "up or down", "beating") {
            return "I can't separate market moves from money you added or withdrew."
        }
        let l = lower(q)
        // "Enough to", "enough for", "enough in checking to cover": what a figure answers.
        let enough = l.range(of: #"\b(enough|enuf)\b(?!\s+(to|for)\b)(?!\s+(money\s+|cash\s+)?(in|on|left|saved up to)\b)"#,
                             options: .regularExpression) != nil
        // A feeling or a judgment around a figure asked for ("how much did I spend there, is that bad?"): the figure
        // answers what was asked, and the judgment stays the person's.
        let figure = l.range(of: #"\b(how much|how many|how long|what's|whats|what is|what are|what was|what were|when is|when does|when's|total|tell me|show me)\b"#,
                             options: .regularExpression) != nil && !has(q, "how much should", "how many should", "what should")
        if !figure, enough || has(q, "doing ok", "doing okay", "doing alright", "doing well", "doing good", "doing fine", "am i ok", "am i okay",
                         "good shape", "bad shape", "killing me", "worried", "stressed", "freaking out", " get by ", "for a while",
                         "sideways", "is that a lot", "is that bad", "is that good", "is that normal", "too much", "what should",
                         "should i") {
            return "I can't judge that for you; I can only show the figures."
        }
        return nil
    }

    /// What a transaction list can't say, as `unknowable` words it: what was bought, what gifts were or who for,
    /// whether a payment went through, which charges are odd, advice, or every transaction in a list. Nil when the
    /// words ask none of these (spending in a gifts category and a paycheck coming in are figures).
    func cantKnow(_ q: String) -> String? {
        let l = lower(q)
        func matches(_ patterns: String...) -> Bool { patterns.contains { l.range(of: $0, options: .regularExpression) != nil } }
        // The same figure words as the judgment below: "how much should I" is a question with a figure.
        let figure = matches(#"\b(how much|how many|how long|what's|whats|what is|what are|what was|what were|when is|when does|when's|total|tell me|show me)\b"#)
            && !has(q, "how much should", "how many should", "what should")
        if matches(#"\b(what|which)\s+(\w+\s+)?(gifts?|presents?)\b"#, #"\bwho\b.{0,40}\b(gifts?|presents?)\b"#,
                   #"\b(gifts?|presents?)\b.{0,30}\b(for (who|whom)|who for|who to|to whom)\b"#) {
            return "I can't tell what your gifts were or who they were for; I can only show what you spent on them."
        }
        // "What did I get from my side job" is money in; only a place or a day asks what was bought.
        let moneyIn = matches(#"\b(paid|pay|refunds?|interest|cashback|income|salary|reimburs\w*|deposits?|bonus|earn\w*|wages?|side job|paychecks?|payday|paystubs?|payroll|direct deposits?)\b"#)
        if !moneyIn, matches(#"\bwhat\b.{0,12}\b(did|have|do) i\b.{0,3}\b(buy|bought|purchase|purchased|order|ordered|pick up|picked up)\b"#,
                   #"\bwhat\b.{0,12}\b(did|have) i\b.{0,3}\b(get|got)\s+(at|on|there|during)\b"#,
                   #"\b(which|what)\s+(items?|products?|things)\b.{0,25}\b(buy|bought|purchase|purchased|order|ordered|get|got)\b"#,
                   #"\bwhat (was|were) in (my|the|that|this)\b.{0,15}\b(orders?|purchases?|baskets?|carts?|receipts?)\b"#,
                   #"\bwhat i (bought|purchased|ordered)\b"#) {
            return "I can't see what you bought; I only see what you spent and where."
        }
        // A payment the person sent; money that came in, and a figure asked of it, are answered elsewhere.
        let figureAsked = matches(#"\b(how much|how many|what was|what were|what is|what are|what's|whats|total)\b"#)
        if !figureAsked, !matches(#"\b(i received|received from|incoming|came in|come in|coming in|received in|received on|received any)\b"#),
           matches(#"\b(did|does|has|have|was|were|is|are|will|if|whether)\b.{0,40}\b(payments?|transfers?|checks?|cheques?|zelle|venmo|wire)\b.{0,40}\b(go through|went through|going through|clear|cleared|clears|post|posted|posts|arrive|arrived|received|land|landed|bounce|bounced|show up|come through|came through|processed)\b"#,
                   #"\bdid\b.{0,25}\b(receive|get|got)\b.{0,12}\b(my|the)\b.{0,12}\b(payments?|transfers?)\b"#) {
            return "I can't see whether a payment went through or was received; I can only see what left your accounts."
        }
        if matches(#"\b(suspicious|suspect|fraud\w*|unusual|unfamiliar|unrecogni[sz]ed|unauthori[sz]ed|duplicat\w*|scam\w*|fishy|sketchy|strange|odd|weird|bogus)\b.{0,15}\b(charges?|transactions?|purchases?|payments?|activity|spending|withdrawals?|debits?)\b"#,
                   #"\b(fraud\w*|scam\w*|fishy|sketchy)\b"#, #"\b(charged|billed|debited)\b.{0,15}\b(twice(?! (a|per|each|every) (week|month|year))|two times|double)\b"#,
                   #"\bdouble[- ]?(charged|billed|billing|charges?)\b"#,
                   #"\b(don't|dont|do not|didn't|did not)\s+(recogni[sz]e|authori[sz]e|remember (making|authori[sz]ing))\b"#) {
            return "I can't tell which charges are unusual, duplicated or fraudulent; I can only show what was charged."
        }
        // ("should I" is declined below, as a judgment.)
        if !figure, matches(#"\b(is|would|will) (it|that|this)\b.{0,12}\b(smart|wise|sensible|prudent|a good idea|a bad idea|good idea|bad idea|worth it|better to|better if|ok to|okay to|safe to|a good move)\b"#,
                            #"\b(do|would|can|could) you\b.{0,10}\b(recommend|suggest|advise)\b"#, #"\b(advice|advise|recommend\w*|suggestions?)\b"#,
                            #"\bis it better (to|or|if)\b"#) {
            return "I can't give advice on that; I can only show the figures."
        }
        // Every transaction in a list; the biggest, a count, a total or those over an amount are figures.
        if matches(#"\b(list|show|give|display|see|pull up|export|print|dump|read out)\b.{0,25}\b(all|every|each|everything|full|complete|entire)\b.{0,25}\b(transactions?|purchases?|bought|spent)\b"#),
           !matches(#"\b(biggest|largest|top|most expensive|how many|how much|count|number of|total|sum|add up|adds up|combined)\b"#,
                   #"\b(recurring|subscriptions?|bills?|due|upcoming|monthly|autopay|scheduled)\b"#, #"\b(over|above|under|below|more than|less than|at least)\b.{0,6}\$?\d"#) {
            return "I can't list every transaction here; I can show totals, your biggest purchases or how many there were."
        }
        return nil
    }

    /// "Why was my spending so high", "why did I spend so much in October": a why about how much was spent, which
    /// where the money went answers as far as figures can.
    func spendingWhyAsked(_ q: String) -> Bool {
        has(q, " why ", "reason", "what caused", "what happened") && has(q, "spend", "spent", "expenses")
            && !has(q, "a party", "because of")
    }

    // MARK: Things named

    /// Places the person spent at that the question names, in the order it names them: the whole name, or a word of
    /// it that only that place has.
    func storesNamed(_ q: String) -> [String] {
        let key = " " + MerchantMatch.key(q) + " "
        let generic: Set<String> = ["market", "foods", "kitchen", "table", "goods", "apartments", "court", "coffee", "corner",
                                    "tavern", "pharmacy", "fitness", "mobile", "fiber", "electric", "outfitters", "assist",
                                    "store", "stores", "shop", "card", "bank", "house", "place"]
        var hits: [(Int, String)] = []
        for m in s.merchantCandidates(in: nil) where !hits.contains(where: { $0.1 == m.name }) {
            let k = MerchantMatch.key(m.name)
            var at = key.range(of: " \(k) ")
            if at == nil {
                for w in k.split(separator: " ").map(String.init) where w.count >= 5 && !generic.contains(w) {
                    if let r = key.range(of: " \(w) ") { at = r; break }
                }
            }
            // Two words of a longer name in a row ("corner bean" for Corner Bean Coffee).
            if at == nil {
                let ws = k.split(separator: " ").map(String.init)
                if ws.count >= 3 {
                    for j in 0..<(ws.count - 1) where ws[j].count >= 3 && ws[j + 1].count >= 3 && ws[j].count + ws[j + 1].count >= 8 {
                        if let r = key.range(of: " \(ws[j]) \(ws[j + 1]) ") { at = r; break }
                    }
                }
            }
            if let at { hits.append((key.distance(from: key.startIndex, to: at.lowerBound), m.name)) }
        }
        return hits.sorted { $0.0 < $1.0 }.map(\.1)
    }

    /// Everyday words for spending the app's aliases don't have. A loose one is said as a guess.
    static let categoryWords: [(word: String, ids: [String], loose: Bool)] = [
        ("food", ["groceries", "dining"], false), ("foods", ["groceries", "dining"], false),
        ("drugstore", ["health"], true), ("drug store", ["health"], true), ("prescriptions", ["health"], true),
        ("rides", ["transport"], true), ("ubers", ["transport"], true), ("taxis", ["transport"], true),
        ("home stuff", ["household"], true), ("household stuff", ["household"], false),
    ]

    /// Spending categories the question names, in order: by name, by the app's everyday words, and by `categoryWords`.
    func categoriesNamed(_ q: String) -> [(id: CategoryID, loose: Bool)] {
        let l = lower(q)
        let cats = ins.ledger.categories.filter { $0.kind == .spending }
        var hits: [(at: Int, id: CategoryID, loose: Bool)] = []
        func at(_ w: String, singularToo: Bool = false) -> Int? {
            for form in singularToo ? [w, MerchantMatch.singular(w)] : [w] {
                if let r = l.range(of: #"\b"# + NSRegularExpression.escapedPattern(for: form) + #"(s|es)?\b"#, options: .regularExpression) {
                    return l.distance(from: l.startIndex, to: r.lowerBound)
                }
            }
            return nil
        }
        func add(_ id: CategoryID, _ p: Int, loose: Bool) {
            guard cats.contains(where: { $0.id == id }), !hits.contains(where: { $0.id == id }) else { return }
            hits.append((p, id, loose))
        }
        for c in cats where c.id.rawValue != "other" {
            let words = [c.id.rawValue] + c.name.lowercased().split(whereSeparator: { !$0.isLetter }).map(String.init)
                .filter { $0.count >= 4 && !["care", "personal", "other"].contains($0) }
            // A category's own plural word also in the singular, as `thingsNamed` passes `MerchantMatch.key`'s words
            // ("drinks" is "drink" there). Not the aliases: "bills" and "trips" mean something else in the singular.
            for w in words { if let p = at(w, singularToo: true) { add(c.id, p, loose: false); break } }
        }
        for (w, id) in QueryParser.aliases { if let p = at(w) { add(id, p, loose: false) } }
        for e in Self.categoryWords { if let p = at(e.word) { e.ids.forEach { add(CategoryID(rawValue: $0), p, loose: e.loose) } } }
        if hits.count >= 2 {
            let year = s.spendingByCategory(range: DayRange(today.adding(days: -364), today))
            let used = hits.filter { (year[$0.id] ?? 0) > 0 }
            if !used.isEmpty { hits = used }
        }
        return hits.sorted { $0.at < $1.at }.map { ($0.id, $0.loose) }
    }

    func name(_ t: Thing) -> String {
        switch t {
        case .store(let n): return n
        case .category(let id): return ins.category(id).name
        case .list(_, let title): return title
        }
    }

    /// Stores, then categories, as the question names them; and the loose words it took as a guess.
    func thingsNamed(_ q: String) -> (things: [Thing], loose: [CategoryID]) {
        var stores = storesNamed(q)
        // A bill named by what it is ("my electric bill", "the phone bill", "rent"): the place it's paid to, when the
        // person has one such bill.
        if stores.isEmpty, has(q, " bill", " rent ", " landlord") {
            let known = Set(s.merchantCandidates(in: nil).map(\.name))
            let bills = streamsNamed(q).map(\.merchant).filter { known.contains($0) }
            if bills.count == 1 { stores = bills }
        }
        // A store's name isn't read for categories too ("Fieldstone Foods" isn't food).
        var rest = " " + MerchantMatch.key(q) + " "
        for st in stores { rest = rest.replacingOccurrences(of: " " + MerchantMatch.key(st) + " ", with: "  ") }
        // A saved list is named by its title as a whole word, after stores; its words aren't read for categories too.
        var lists: [Thing] = []
        for l in savedLists {
            let t = " " + MerchantMatch.key(l.title) + " "
            guard t.count > 2, rest.contains(t), !lists.contains(.list(phrase: l.phrase, title: l.title)) else { continue }
            lists.append(.list(phrase: l.phrase, title: l.title))
            rest = rest.replacingOccurrences(of: t, with: "  ")
        }
        let cats = categoriesNamed(rest)
        // A store's own category word ("Sakura Table" isn't "table") never counts twice: stores first.
        return (stores.map { .store($0) } + lists + cats.map { .category($0.id) }, cats.filter(\.loose).map(\.id))
    }

    // MARK: Periods

    /// "Last weekend", "this past weekend", "over the weekend" (the latest Saturday and Sunday: this one when it's the
    /// weekend now); "the first half of the year" (January to June), "the second half" (July to December), of
    /// this year unless "last year" or a year is said.
    func weekendOrHalf(_ q: String) -> Period? {
        let l = lower(q)
        if l.range(of: #"\b(last|this past|past|over the|on the|this) weekend\b"#, options: .regularExpression) != nil {
            let sinceSat = (today.weekday + 1) % 7 // Saturday 0, Sunday 1, Monday 2 ...
            var sat = today.adding(days: -sinceSat)
            if sinceSat <= 1, l.range(of: #"\blast weekend\b"#, options: .regularExpression) != nil { sat = sat.adding(days: -7) }
            let sun = min(sat.adding(days: 1), today)
            return Period(range: DayRange(sat, sun), words: "the weekend of \(day(sat))")
        }
        if let m = l.range(of: #"\b(first|1st|second|2nd|last) half of (the |this )?(year|yr|20\d\d)\b"#, options: .regularExpression) {
            let said = String(l[m])
            var y = today.year
            if let n = Int(said.suffix(4)), said.suffix(4).allSatisfy(\.isNumber) { y = n }
            else if has(q, "last year") { y -= 1 }
            let first = said.hasPrefix("first") || said.hasPrefix("1st")
            let from = DayKey(y, first ? 1 : 7, 1), to = min(DayKey(y, first ? 6 : 12, first ? 30 : 31), today)
            guard from <= today else { return nil }
            return Period(range: DayRange(from, to), words: (first ? "in the first half of " : "in the second half of ") + "\(y)")
        }
        return nil
    }

    /// "Since the summer" (from June 1), "this summer", "over the summer", "last summer" (June to August): the latest
    /// summer, this year's once it has begun.
    func summer(_ q: String) -> Period? {
        let l = lower(q)
        guard l.range(of: #"\bsummer\b"#, options: .regularExpression) != nil else { return nil }
        let year = today.month >= 6 ? today.year : today.year - 1
        let june = MonthKey(year: year, month: 6), august = MonthKey(year: year, month: 8)
        if l.range(of: #"\b(since|after|from) (the |this |last )?summer\b"#, options: .regularExpression) != nil {
            return Period(range: DayRange(june.firstDay, today), words: "since June \(year)")
        }
        if l.range(of: #"\b(this|last|over the|during the|in the|the) summer\b"#, options: .regularExpression) != nil {
            return Period(range: DayRange(june.firstDay, min(august.lastDay, today)), words: "over the summer (June to August \(year))")
        }
        return nil
    }

    /// "Since Christmas", "since Thanksgiving": from the last such day that has passed, up to today. A holiday falling
    /// today has passed: the period is that day alone.
    func sinceHoliday(_ q: String) -> Period? {
        let l = lower(q).replacingOccurrences(of: "\u{2019}", with: "'")
        guard l.contains("since") else { return nil }
        for h in NamedDays.holidays {
            guard l.range(of: #"\bsince\s+(?:the\s+)?(?:"# + h.words + #")(?![a-z])"#, options: .regularExpression) != nil else { continue }
            var from = h.day(today.year)
            if from > today { from = h.day(today.year - 1) }
            return Period(range: DayRange(from, today), words: "since \(day(from))")
        }
        return nil
    }

    /// Yearly figures asked for: "over the year", "a year", "per year", "yearly", "annually" ("a year ago" is a date).
    func yearlyAsked(_ q: String) -> Bool {
        let l = lower(q).replacingOccurrences(of: #"\b(a|one) year ago\b"#, with: " ", options: .regularExpression)
        return l.range(of: #"\b(yearly|annually|annual|per year|each year|every year|per annum|a year|over (the|a) year|in a year|for the year)\b"#,
                       options: .regularExpression) != nil
    }

    static let numberWords = ["one": 1, "two": 2, "three": 3, "four": 4, "five": 5, "six": 6, "seven": 7, "eight": 8, "nine": 9,
                              "ten": 10, "eleven": 11, "twelve": 12]
    static let numberPattern = #"(\d{1,2}|one|two|three|four|five|six|seven|eight|nine|ten|eleven|twelve)"#
    /// A month name or its short form, as a group: "jan", "january", "sept", "dec.".
    static let monthPattern = #"(jan(?:uary)?|feb(?:ruary)?|mar(?:ch)?|apr(?:il)?|may|june?|july?|aug(?:ust)?|sep(?:t(?:ember)?)?|oct(?:ober)?|nov(?:ember)?|dec(?:ember)?)\.?"#
    static func monthNumber(_ word: String) -> Int? { monthShort.firstIndex(of: String(word.prefix(3))).map { $0 + 1 } }

    /// A span of months the words name back from today: "the last 3 months", "the past six months", "12mo",
    /// "last 3 mos", and whether they're full months ("the last 3 full months"). Not months ahead ("the next 3
    /// months") or a month ago ("6 months ago"), and not one month ("the past month" is the last 30 days).
    func monthsSpanNamed(_ q: String) -> (n: Int, full: Bool)? {
        let l = lower(q)
        let n = Self.numberPattern
        let patterns = [
            #"\b(?:last|past|previous|prior|over the|in the|for the)\s+"# + n + #"\s*((?:full|complete|whole)\s+)?(?:months?|mos?|mths?|mnths?)\b(?!\s+ago)"#,
            #"(?<![\$\d.,])\b"# + n + #"\s*(?:mos?|mths?|mnths?)\b(?!\s+ago)"#,
        ]
        for p in patterns {
            guard let re = try? NSRegularExpression(pattern: p),
                  let m = re.firstMatch(in: l, range: NSRange(l.startIndex..., in: l)),
                  let num = Range(m.range(at: 1), in: l) else { continue }
            let word = String(l[num])
            guard let count = Int(word) ?? Self.numberWords[word], count >= 2 else { continue }
            let full = m.numberOfRanges > 2 && m.range(at: 2).location != NSNotFound
            return (min(count, 24), full)
        }
        return nil
    }

    /// "6 months ago", "three months ago": that month.
    func monthsAgo(_ q: String) -> MonthKey? {
        let l = lower(q)
        guard let re = try? NSRegularExpression(pattern: #"\b"# + Self.numberPattern + #"\s*(?:months?|mos?)\s+ago\b"#),
              let m = re.firstMatch(in: l, range: NSRange(l.startIndex..., in: l)),
              let num = Range(m.range(at: 1), in: l) else { return nil }
        let word = String(l[num])
        guard let n = Int(word) ?? Self.numberWords[word], n >= 1, n <= 36 else { return nil }
        return today.monthKey.adding(months: -n)
    }

    /// A range of months the words name: "Aug-Oct", "from March through May", "between June and September",
    /// "Feb–Apr 2026", "Nov to Feb". Oldest first. The last month is its latest one up to this month (or of the year
    /// said); the first is the latest one up to the last. Nil for a single month or two months set side by side.
    func monthRangeNamed(_ q: String) -> [MonthKey]? {
        let l = lower(q).replacingOccurrences(of: "\u{2013}", with: "-").replacingOccurrences(of: "\u{2014}", with: "-")
        let name = Self.monthPattern
        let pattern = #"\b(from\s+|between\s+)?"# + name + #"(?:\s+(20\d\d))?(\s*-\s*|\s+(?:to|through|thru|till|until|and)\s+)"#
            + name + #"(?:\s+(20\d\d))?\b"#
        guard let re = try? NSRegularExpression(pattern: pattern) else { return nil }
        for m in re.matches(in: l, range: NSRange(l.startIndex..., in: l)) {
            func group(_ i: Int) -> String? { Range(m.range(at: i), in: l).map { String(l[$0]) } }
            // "June and July" is two months; "between June and July" is the span.
            if group(4)?.trimmingCharacters(in: .whitespaces) == "and", group(1)?.hasPrefix("between") != true { continue }
            guard let a = group(2).flatMap(Self.monthNumber), let b = group(5).flatMap(Self.monthNumber) else { continue }
            let end = group(6).flatMap(Int.init).map { MonthKey(year: $0, month: b) } ?? latest(b)
            var start = group(3).flatMap(Int.init).map { MonthKey(year: $0, month: a) } ?? MonthKey(year: end.year, month: a)
            if group(3) == nil, start > end { start = MonthKey(year: end.year - 1, month: a) }
            guard start < end, start <= today.monthKey else { continue }
            var months: [MonthKey] = []
            var x = start
            while x <= end, months.count < 25 { months.append(x); x = x.next }
            return months
        }
        return nil
    }

    /// "Since August", "since the start of March": the month, its latest one up to this month.
    func sinceMonth(_ q: String) -> MonthKey? {
        let l = lower(q)
        guard let re = try? NSRegularExpression(pattern: #"\bsince\s+(?:the\s+(?:start|beginning)\s+of\s+)?"# + Self.monthPattern + #"(?:\s+(20\d\d))?\b"#),
              let m = re.firstMatch(in: l, range: NSRange(l.startIndex..., in: l)),
              let w = Range(m.range(at: 1), in: l), let month = Self.monthNumber(String(l[w])) else { return nil }
        if let y = Range(m.range(at: 2), in: l).flatMap({ Int(l[$0]) }) { return MonthKey(year: y, month: month) }
        return latest(month)
    }

    /// "Lately", "recently", "these days": no period named, but a recent one meant. The last 30 days.
    func recentPeriod(_ q: String) -> Period? {
        guard lower(q).range(of: #"\b(lately|recently|these days|nowadays|of late)\b"#, options: .regularExpression) != nil else { return nil }
        return Period(range: DayRange(today.adding(days: -29), today), words: "in the last 30 days")
    }

    /// The month ahead the words name for what's due: "next month", or a month's name, which for bills is the next
    /// one to come ("in January" said in December is next January). This month counts. Nil when none is named, and
    /// for "the next month" ("over the next month" is the next 30 days) or a day of a month ("by January 15").
    func monthAhead(_ q: String) -> MonthKey? {
        let l = lower(q)
        if l.range(of: #"(?<!the )\bnext month\b"#, options: .regularExpression) != nil { return today.monthKey.next }
        // "May" only after a word that sets a month ("in may", "for may"): otherwise it's "may I".
        let pattern = #"\b(?:(?:in|for|of|during|through|thru|until|till|by)\s+may|(?!may\b)"# + Self.monthPattern + #")\b(?!\s*\d)"#
        guard let re = try? NSRegularExpression(pattern: pattern),
              let m = re.firstMatch(in: l, range: NSRange(l.startIndex..., in: l)),
              let r = Range(m.range, in: l) else { return nil }
        let word = String(l[r]).split(separator: " ").last.map(String.init) ?? ""
        guard let month = Self.monthNumber(word) else { return nil }
        return month >= today.month ? MonthKey(year: today.year, month: month) : MonthKey(year: today.year + 1, month: month)
    }

    /// The words run up to a month rather than name it: "by the end of January", "until January", "before next
    /// month". Everything from today counts, not only that month's.
    func untilAMonth(_ q: String) -> Bool {
        lower(q).range(of: #"\b(by|until|till|til|thru|through|before|up to|ahead of)\s+(the\s+)?(end\s+of\s+)?(next month|"# + Self.monthPattern + #")"#,
                       options: .regularExpression) != nil
    }

    /// "the last 6 months", "the past half year", "the last quarter": a span of months up to and including this one,
    /// as the app's cash-flow tool counts it. Nil when the question names none.
    func monthsSpan(_ q: String) -> Int? {
        if let s = monthsSpanNamed(q) { return min(s.n, 12) }
        // "6 months ago" is a month, not a span.
        if monthsAgo(q) != nil { return nil }
        if has(q, "half year", "half a year", "half-year", "6 months", "six months") { return 6 }
        if has(q, "last quarter", "past quarter", "3 months", "three months") { return 3 }
        let l = lower(q)
        let words = ["one": 1, "two": 2, "three": 3, "four": 4, "five": 5, "six": 6, "seven": 7, "eight": 8, "nine": 9, "ten": 10,
                     "eleven": 11, "twelve": 12]
        // "the past 3 full months", "the last four complete months".
        guard let m = l.range(of: #"\b(last|past|previous|over the|in the)\s+(\d{1,2}|one|two|three|four|five|six|seven|eight|nine|ten|eleven|twelve)\s+((full|complete|whole|calendar)\s+)?months?\b"#,
                              options: .regularExpression) else { return nil }
        let n = String(l[m]).split(separator: " ").compactMap { Int($0) ?? words[String($0)] }.first
        return n.map { min(max($0, 1), 12) }
    }

    /// A month's name for a period's words, with its year when it isn't this year's.
    func monthLabel(_ m: MonthKey) -> String { monthName(m) + (m.year == today.year ? "" : " \(m.year)") }

    /// The first period the question names: a month, a span of months, or what the app's reader finds. With its words.
    func periodNamed(_ q: String) -> Period? {
        // A range of months ("Aug–Oct", "from March through May"): this month's part so far when it ends here.
        if let ms = monthRangeNamed(q), let first = ms.first, let last = ms.last {
            return Period(range: DayRange(first.firstDay, min(last.lastDay, today)), words: "from \(monthLabel(first)) to \(monthLabel(last))")
        }
        // "The last 3 months": three calendar months, this one included, as the month-by-month lists count them;
        // "the last 3 full months" leaves this one out. Said with the dates, since "3 months" can be read other ways.
        if let s = monthsSpanNamed(q) {
            if s.full {
                let months = fullMonths(s.n)
                return Period(range: DayRange(months[0].firstDay, months[months.count - 1].lastDay),
                              words: "over the last \(s.n) full months (\(monthLabel(months[0])) to \(monthLabel(months[months.count - 1])))")
            }
            let start = today.monthKey.adding(months: -(s.n - 1)).firstDay
            return Period(range: DayRange(start, today), words: "over the last \(s.n) months (since \(day(start)))")
        }
        if let m = monthsAgo(q) { return Period(range: monthRange(m), words: "in \(monthLabel(m))") }
        // A month of another year named by the words around it ("groceries last december", "since november last year").
        if let m = monthsNamed(q).first, m.year != latest(m.month).year {
            let name = monthName(m) + " \(m.year)"
            if has(q, " since ", " from ") { return Period(range: DayRange(m.firstDay, today), words: "since \(name)") }
            return Period(range: monthRange(m), words: "in \(name)")
        }
        if let p = sinceHoliday(q) { return p }
        if let p = summer(q) { return p }
        if let p = weekendOrHalf(q) { return p }
        // "Total expenses for the year", "for the whole year": this year so far.
        if lower(q).range(of: #"\bfor the (whole |entire |full )?year\b"#, options: .regularExpression) != nil,
           !has(q, "last year", "next year", "a year ago") {
            return Period(range: thisYear, words: "this year")
        }
        // "Over the holidays", "at christmas": that December; "last year" says which.
        if lower(q).range(of: #"\b(the holidays|holiday season|christmas|xmas)\b"#, options: .regularExpression) != nil {
            let y = has(q, "last year", "a year ago") || today.month < 12 ? today.year - 1 : today.year
            let dec = MonthKey(year: y, month: 12)
            return Period(range: monthRange(dec), words: "in December \(y)")
        }
        if let p = QueryParser.period(in: q, today: today), let r = p.range(today: today) {
            if case .month(let m) = p, m == today.monthKey.previous, has(q, "last month") { return Period(range: r, words: "last month") }
            return Period(range: r, words: p.phrase(today: today))
        }
        if let n = monthsSpan(q) {
            return Period(range: DayRange(today.monthKey.adding(months: -(n - 1)).firstDay, today), words: "over the last \(n) months")
        }
        if let m = monthsNamed(q).first {
            return Period(range: monthRange(m),
                          words: m == today.monthKey ? "this month" : m == today.monthKey.previous && has(q, "last month") ? "last month" : "in \(monthName(m))")
        }
        return recentPeriod(q)
    }
}
