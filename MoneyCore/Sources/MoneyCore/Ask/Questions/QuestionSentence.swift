import Foundation

/// A blank in a question's sentence: the part of the question the person can change.
public enum BlankSlot: String, Sendable, Hashable {
    case period, thing, thing2, account, account2, stream, stream2, paying, amount, month, month2, span, span2,
         window, overMonths, card, count, soFar
}

/// What a blank holds.
public enum BlankValue: Sendable, Hashable {
    /// nil: the kind's own default (spendOn: "this month and this year").
    case period(Period?)
    /// nil: all spending.
    case thing(Thing?)
    case account(AccountPick), stream(RecurringStream), amount(Cents), month(MonthKey)
    /// A span of net worth, a number of days, a number of months to average, or a card (nil: every card).
    case span(NetWorthRange?), window(Int), overMonths(Int), card(String?)
    /// What payFrom pays, as read: bills by name, "my credit cards" or a named card, and whether it's the card's
    /// payments rather than its whole balance.
    case paying([String], cardPaymentsOnly: Bool)
    /// A combination read from words ("Checking and Savings together").
    case accounts([AccountPick])
    /// "New list…": the view asks for a word, then sets `.thing(.list(phrase:title:))`. Never a reading's own value.
    case newList
    /// How many places a list of the top places holds.
    case count(Int)
    /// Whether a ranking of months takes this month so far too.
    case soFar(Bool)
}

public struct Blank: Sendable, Hashable {
    public var slot: BlankSlot
    public var value: BlankValue
    public var text: String
    public init(slot: BlankSlot, value: BlankValue, text: String) {
        self.slot = slot
        self.value = value
        self.text = text
    }
}

public enum SentencePart: Sendable, Hashable { case words(String), blank(Blank) }

extension Questions {
    // MARK: The sentences

    static let templates: [String: String] = [
        "spendTotal": "How much did I spend {period}?",
        "spendOn": "How much did I spend {thing} {period}?",
        "spendCompare": "Did I spend more {thing} or {thing2} {period}?",
        "spendByCategory": "Where did my money go {period}?",
        "topStores": "Where do I spend the most {period}?",
        "purchaseCount": "How many purchases did I make {thing} {period}?",
        "spendAverage": "What do I spend {thing} in a typical month, {overMonths}?",
        "monthCompare": "Did I spend more {thing} in {month} than in {month2}?",
        "monthRank": "What was my most expensive month this year?",
        "bigPurchases": "Any purchases over {amount} {period}?",
        "incomeIn": "How much money came in {period}?",
        "incomeAverage": "What's my average monthly income {overMonths}?",
        "nextPaycheck": "When's my next paycheck?",
        "cashFlow": "How much did I have left after spending {period}?",
        "balance": "How much is in my {account}?",
        "allBalances": "Show all my account balances",
        "cardDebt": "How much do I owe on my cards?",
        "balanceCompare": "How much more is in my {account} than my {account2}?",
        "netWorth": "What's my net worth?",
        "netWorthChange": "How has my net worth changed {span}?",
        "netWorthHigh": "What's the highest my net worth has been {span}?",
        "investments": "What are my investments worth?",
        "budgetLeft": "How much is left in my budget this month?",
        "budgetCategory": "How's my {thing} budget {month}?",
        "budgetOver": "Which categories am I over budget on {month}?",
        "budgetProjection": "Where will my spending end up this month?",
        "budgetPastMonth": "How did I do against my budget in {month}?",
        "subscriptions": "What subscriptions do I pay for?",
        "recurringOne": "How much is my {stream} a year?",
        "recurringCompare": "Which costs more, my {stream} or my {stream2}?",
        "billsTotal": "How much are my bills each month?",
        "upcoming": "What's due {window}?",
        "cardPayment": "When is my {card} payment due?",
        "afford": "Could I afford a {amount} purchase this month?",
        "runway": "How long would my savings last?",
        "payFrom": "What would be left in {account} after paying {paying}?",
    ]

    private enum Piece { case words(String), slot(BlankSlot) }

    private static func pieces(_ template: String) -> [Piece] {
        var out: [Piece] = []
        var rest = Substring(template)
        while let open = rest.firstIndex(of: "{"), let close = rest.firstIndex(of: "}") {
            if open > rest.startIndex { out.append(.words(String(rest[rest.startIndex..<open]))) }
            if let slot = BlankSlot(rawValue: String(rest[rest.index(after: open)..<close])) { out.append(.slot(slot)) }
            rest = rest[rest.index(after: close)...]
        }
        if !rest.isEmpty { out.append(.words(String(rest))) }
        return out
    }

    /// The blanks of a kind's sentence, in order (netWorthChange's second span only when the reading names two).
    static func slots(of kind: QuestionKind) -> [BlankSlot] {
        pieces(templates[kind.id] ?? "").compactMap { if case .slot(let s) = $0 { return s } else { return nil } }
    }

    /// The kind's sentence for this reading: its own, or the longer one a reading needs for what it holds beyond
    /// the kind's usual blanks (two spans, a number of places, months to rank, a purchase to take off).
    func template(_ kind: QuestionKind, _ r: Reading) -> String {
        switch kind.id {
        case "netWorthChange" where r.spans.count >= 2: return "How has my net worth changed {span} and {span2}?"
        case "topStores" where r.count != nil || !r.things.isEmpty: return "What are my {count} {thing} {period}?"
        case "monthRank" where r.overMonths != nil || r.period != nil || r.withThisMonth:
            // Months that don't run up to this one: this month so far isn't a choice.
            return rankedMonths(r).current ? "Rank my months by spending {period}, {soFar}" : "Rank my months by spending {period}"
        case "budgetLeft" where r.amount != nil: return "How much is left in my budget this month after spending {amount}?"
        case "bigPurchases" where r.amount == nil && r.biggest: return "What were my biggest purchases {period}?"
        // What dropping something would save, or what two come to together: the sentence says so, as the answer does.
        case "recurringOne" where Set(r.streams.map(\.merchant)).count >= 2:
            return r.asksSaving ? "What would dropping my {stream} and my {stream2} save a year?" : "What do my {stream} and my {stream2} cost a year?"
        case "recurringOne" where r.asksSaving: return "What would dropping my {stream} save a year?"
        case "recurringCompare" where r.together && r.asksSaving: return "What would dropping my {stream} and my {stream2} save a year?"
        case "recurringCompare" where r.together: return "What do my {stream} and my {stream2} come to together?"
        case "subscriptions" where r.asksSaving: return "What would cancelling all my subscriptions save a year?"
        case "spendAverage" where r.asksSaving && !r.things.isEmpty: return "What would I save by no longer spending {thing}, {overMonths}?"
        case "incomeIn" where r.interestOnly:
            return r.interestAccounts.isEmpty ? "How much interest came in {period}?"
                : "How much interest came into " + r.interestAccounts.joined(separator: " and ") + " {period}?"
        default: return Self.templates[kind.id] ?? kind.suggestion
        }
    }

    /// The question as a sentence whose blanks are the reading's values. The answer worked out from the blanks
    /// alone is the answer to the reading (only typed lead lines, `notes` and `loose`, are left out).
    public func sentence(_ kind: QuestionKind, _ r: Reading) -> [SentencePart] {
        return Self.pieces(template(kind, r)).map { piece in
            switch piece {
            case .words(let w): return .words(w)
            case .slot(let slot):
                guard let v = value(of: slot, kind, r) ?? listed(slot, in: kind).first else { return .words("…") }
                return .blank(Blank(slot: slot, value: v, text: text(of: v, in: kind, slot: slot)))
            }
        }
    }

    /// The words a value shows in its blank: "last month", "on Groceries", "at Corner Bean Coffee", "$200".
    public func text(of value: BlankValue, in kind: QuestionKind) -> String { text(of: value, in: kind, slot: nil) }

    func text(of value: BlankValue, in kind: QuestionKind, slot: BlankSlot?) -> String {
        switch value {
        case .period(let p): return p?.words ?? "this month and this year"
        case .thing(let t):
            guard let t else { return "overall" }
            if kind.id == "budgetCategory" || slot == .thing2 { return k.name(t) }
            if kind.id == "topStores" { return "for \(k.name(t))" }
            return k.onThing(t)
        case .newList: return "New list…"
        case .account(let a): return accountText(a)
        case .accounts(let list): return list.map(accountText).joined(separator: " and ") + " together"
        case .stream(let s): return s.merchant
        case .amount(let c): return MoneyFormat.string(c, showCents: c % 100 != 0)
        case .month(let m):
            if slot == .window { return "in " + k.monthName(m) }  // a month ahead, the next one
            let name = k.monthName(m) + (m.year == today.year ? "" : " \(m.year)")
            if ["budgetCategory", "budgetOver"].contains(kind.id) { return m == today.monthKey ? "this month" : "in " + name }
            return name
        case .span(let x): return x.map(spanText) ?? "over the last month"
        case .window(let n): return windowText(n)
        case .overMonths(let n):
            let months = n == 1 ? "the last month" : "the last \(n) months"
            if kind.id == "cashFlow" { return "each month over " + months }
            if n >= 2, n == today.month - 1, ![3, 6, 12].contains(n) { return "over this year's full months" }
            return "over " + months
        case .card(let name): return name ?? "credit card"
        case .count(let n): return n == 1 ? "top place" : "top \(n) places"
        case .soFar(let with):
            let month = k.monthName(today.monthKey)
            return with ? "with \(month) so far" : "leaving \(month) out"
        case .paying(let names, let only):
            return names.map { n in
                if n == Self.allCards { return only ? "my card payments" : "my credit cards" }
                return only && k.cards.contains { $0.name == n } ? "\(n) payment" : n
            }.joined(separator: " and ")
        }
    }

    private func accountText(_ a: AccountPick) -> String { a.kind == "cards" ? "credit cards" : a.label }

    private func spanText(_ r: NetWorthRange) -> String {
        switch r {
        case .oneWeek: return "over the last week"
        case .oneMonth: return "over the last month"
        case .threeMonths: return "over the last 3 months"
        case .sixMonths: return "over the last 6 months"
        case .oneYear: return "over the last year"
        case .all: return "over all time"
        }
    }

    private func windowText(_ n: Int) -> String {
        switch n {
        case 1: return "tomorrow"
        case 7: return "in the next week"
        case 14: return "in the next two weeks"
        case 30: return "in the next 30 days"
        case restOfMonth(): return "for the rest of the month"
        default: return namedEnd(n) ?? "in the next \(n) days"
        }
    }

    // MARK: The reading's values

    func named(_ words: String) -> Period { k.periodNamed(words) ?? Period(range: k.monthRange(today.monthKey), words: words) }

    static func isBank(_ a: AccountPick) -> Bool { ["checking", "savings", "cash", "account"].contains(a.kind) }

    /// What a blank holds for this reading. A period, month, span or window the reading doesn't name takes the
    /// value its answer falls back on, so the sentence shows what the answer used.
    /// `fallbacks: false` leaves out what the answer falls back on, so a default reading can tell what was named.
    func value(of slot: BlankSlot, _ kind: QuestionKind, _ r: Reading, fallbacks: Bool = true) -> BlankValue? {
        let pair = kind.id == "monthCompare" && r.months.count == 2
        func fb(_ v: BlankValue) -> BlankValue? { fallbacks ? v : nil }
        switch slot {
        case .period:
            switch kind.id {
            case "cashFlow": return r.overMonths.map { .overMonths($0) } ?? r.period.map { .period($0) } ?? fb(.overMonths(min(6, max(1, fullMonthsOfData()))))
            case "spendOn": return .period(r.period)
            case "spendByCategory", "topStores": return r.period.map { .period($0) } ?? fb(.period(named("this year")))
            case "monthRank": return r.overMonths.map { .overMonths($0) } ?? r.period.map { .period($0) } ?? fb(.period(named("this year")))
            case "incomeIn": return r.period.map { .period($0) } ?? fb(.period(named("last month")))
            default: return r.period.map { .period($0) } ?? fb(.period(named("this month")))
            }
        case .thing: return ["spendAverage", "monthCompare", "topStores"].contains(kind.id) ? .thing(r.things.first) : r.things.first.map { .thing($0) }
        case .thing2: return r.things.count >= 2 ? .thing(r.things[1]) : nil
        case .account:
            if kind.id == "payFrom" {
                let banks = r.accounts.filter(Self.isBank)
                return banks.count >= 2 && r.together ? .accounts(banks) : banks.first.map { .account($0) }
            }
            if kind.id == "balance", r.accounts.count >= 2 { return .accounts(r.accounts) }
            return r.accounts.first.map { .account($0) }
        case .account2:
            return r.accounts.count == 2 ? .account(r.accounts[1]) : r.accounts.count > 2 ? .accounts(Array(r.accounts.dropFirst())) : nil
        case .stream: return r.streams.first.map { .stream($0) }
        case .stream2: return r.streams.count >= 2 ? .stream(r.streams[1]) : nil
        case .paying:
            let names = r.streams.map(\.merchant) + r.accounts.compactMap { $0.kind == "cards" ? Self.allCards : $0.kind == "card" ? $0.label : nil }
            if !names.isEmpty { return .paying(names, cardPaymentsOnly: r.cardPaymentsOnly) }
            return r.amount.map { .amount($0) }
        case .amount: return r.amount.map { .amount($0) }
        case .month:
            if kind.id == "monthCompare" { return pair ? .month(r.months[0]) : fb(.month(today.monthKey)) }
            return r.month.map { .month($0) } ?? (kind.id == "budgetPastMonth" ? nil : fb(.month(today.monthKey)))
        case .month2: return pair ? .month(r.months[1]) : fb(.month(today.monthKey.previous))
        case .span:
            if r.spans.count >= 2 { return .span(r.spans[0]) }
            return r.span.map { .span($0) } ?? fb(.span(kind.id == "netWorthHigh" ? .oneYear : .oneMonth))
        case .span2: return r.spans.count >= 2 ? .span(r.spans[1]) : nil
        case .window:
            if kind.id == "upcoming", let m = monthAhead(r) { return .month(m) }
            return r.days.map { .window($0) } ?? fb(.window(30))
        case .overMonths:
            // The months the average really covers: 6 when none is named, and never more than the data has in full.
            let have = fullMonthsOfData()
            return have >= 1 ? (r.overMonths == nil ? fb(.overMonths(min(6, have))) : .overMonths(min(r.overMonths!, have))) : nil
        case .card: return .card(r.cards.first)
        case .count: return .count(r.count ?? 5)
        case .soFar: return .soFar(r.withThisMonth)
        }
    }

    static func sameAccount(_ a: AccountPick, _ b: AccountPick) -> Bool { a.label == b.label && a.kind == b.kind }

    /// Two choices that stand for the same thing (an account by name, a bill by id).
    func same(_ a: BlankValue, _ b: BlankValue) -> Bool {
        switch (a, b) {
        case (.account(let x), .account(let y)): return Self.sameAccount(x, y)
        case (.accounts(let x), .accounts(let y)): return x.map(\.label) == y.map(\.label)
        case (.stream(let x), .stream(let y)): return x.id == y.id
        default: return a == b
        }
    }

    // MARK: Changing a blank

    /// The reading with one blank changed. Choosing for a second blank (`thing2`, `account2`, `stream2`, `month2`,
    /// `span2`) what the first holds swaps the two.
    public func setting(_ r: Reading, _ slot: BlankSlot, to value: BlankValue, in kind: QuestionKind) -> Reading {
        let cards = k.cards
        let lookup = Reading.Lookup(
            stream: { name in k.activeOut.first { $0.merchant == name } },
            card: { [self] name in
                if name == Self.allCards { return AccountPick(label: "Owed on your cards", cents: k.parts.cents(.cards), kind: "cards") }
                return cards.first { $0.name == name }.map { AccountPick(label: $0.name, cents: $0.currentCents ?? 0, kind: "card") }
            },
            lastMonths: { [self] n in lastMonths(n) },
            today: today)
        return r.set(slot, value, kind: kind, lookup)
    }

    // MARK: Defaults and what's shown

    /// The suggestion read as it is, with each blank on a value its list holds. Nil when the kind has nothing to
    /// ask about: the person has no cards, no investments, no bill or budget line to pick, no data for a month.
    public func defaultReading(_ kind: QuestionKind) async -> Reading? {
        switch kind.id {
        case "cardDebt", "cardPayment": if k.cards.isEmpty { return nil }
        case "investments": if !k.visibleAccounts.contains(where: { $0.kind == .investment }) { return nil }
        default: break
        }
        // "200 dollars" is how a suggestion says an amount; the reader reads "$200".
        let words = kind.suggestion.replacingOccurrences(of: #"(\d+) dollars?"#, with: #"\$$1"#, options: .regularExpression)
        var r = await read(words, for: kind, fill: nil)
        let partner: [BlankSlot: BlankSlot] = [.thing2: .thing, .account2: .account, .stream2: .stream, .month2: .month]
        for slot in Self.slots(of: kind) {
            let list = listed(slot, in: kind)
            let current = value(of: slot, kind, r)
            let other = partner[slot].flatMap { value(of: $0, kind, r) }
            let fits = current.map { c in list.contains { same($0, c) } && !(other.map { clash($0, c) } ?? false) } ?? false
            guard let chosen = fits ? current : list.first(where: { v in !(other.map { clash($0, v) } ?? false) }) else {
                if isRequired(slot, kind) { return nil }
                continue
            }
            r = setting(r, slot, to: chosen, in: kind)
        }
        return r
    }

    /// Two choices a pair can't both hold: the same thing, or two accounts that cover the same money.
    private func clash(_ a: BlankValue, _ b: BlankValue) -> Bool {
        if case .account(let x) = a, case .account(let y) = b { return covers(x) == covers(y) }
        return same(a, b)
    }

    private func covers(_ a: AccountPick) -> Set<String> {
        let p = k.parts
        func names(_ kinds: [NetWorthParts.Group.Kind]) -> Set<String> {
            Set((p.assets + p.debts).filter { kinds.contains($0.kind) }.flatMap { $0.lines.map(\.name) })
        }
        switch a.kind {
        case "checking": return names([.cash])
        case "savings": return names([.savings])
        case "cash": return names([.cash, .savings, .otherAssets])
        case "cards": return names([.cards])
        case "investments": return names([.investments])
        default: return [a.label]
        }
    }

    private func isRequired(_ slot: BlankSlot, _ kind: QuestionKind) -> Bool {
        switch slot {
        case .thing: return kind.slots.contains(.things2) || (kind.slots.contains(.thing) && !kind.optional.contains(.thing))
        case .thing2, .account, .account2, .stream, .stream2, .paying, .amount: return true
        case .month, .month2: return ["budgetPastMonth", "monthCompare"].contains(kind.id)
        case .overMonths: return ["spendAverage", "incomeAverage"].contains(kind.id)
        default: return false
        }
    }

    /// The topic's questions that can be asked of this person's data: each has a default reading that answers.
    public func shownKinds(in topic: QuestionTopic) async -> [QuestionKind] {
        var out: [QuestionKind] = []
        for kind in QuestionKind.all where kind.topic == topic {
            if let r = await defaultReading(kind), await answer(kind, r) != nil { out.append(kind) }
        }
        return out
    }
}

extension Reading {
    /// What `set` needs from the person's data to turn a blank's names into bills and cards.
    struct Lookup {
        var stream: (String) -> RecurringStream? = { _ in nil }
        var card: (String) -> AccountPick? = { _ in nil }
        var lastMonths: (Int) -> Period? = { _ in nil }
        /// For a month ahead set as a window: the days through its end.
        var today: DayKey?
    }

    /// The reading with one blank changed, with no kind and no data (tests). The screens use
    /// `Questions.setting(_:_:to:in:)`, which knows the kind's accounts and the person's bills and cards.
    func setting(_ slot: BlankSlot, to value: BlankValue) -> Reading { set(slot, value, kind: nil, Lookup()) }

    func set(_ slot: BlankSlot, _ value: BlankValue, kind: QuestionKind?, _ lookup: Lookup) -> Reading {
        var r = self
        let same = Questions.sameAccount
        switch (slot, value) {
        case (.period, .period(let p)):
            r.period = p
            r.overMonths = nil
        case (.period, .overMonths(let n)):
            r.overMonths = n
            r.period = lookup.lastMonths(n) ?? r.period
        case (.overMonths, .overMonths(let n)): r.overMonths = n
        case (.thing, .thing(let t)):
            r.loose = []
            guard let t else { r.things = []; break }
            if r.things.count >= 2, r.things[1] == t { r.things = [t, r.things[0]] + r.things.dropFirst(2) }
            else if r.things.isEmpty { r.things = [t] } else { r.things[0] = t }
        case (.thing2, .thing(let t?)):
            r.loose = []
            if r.things.isEmpty { break }
            if r.things[0] == t, r.things.count >= 2 { r.things = [r.things[1], t] + r.things.dropFirst(2) }
            else if r.things[0] != t { if r.things.count >= 2 { r.things[1] = t } else { r.things.append(t) } }
        case (.account, .account(let a)):
            switch kind?.id {
            case "payFrom": r.accounts = [a] + r.accounts.filter { !Questions.isBank($0) }; r.together = false
            case "balanceCompare":
                let rest = Array(r.accounts.dropFirst())
                r.accounts = rest.count == 1 && same(rest[0], a) ? [a, r.accounts[0]] : [a] + rest
            default: r.accounts = [a]
            }
        case (.account, .accounts(let list)):
            if kind?.id == "payFrom" { r.accounts = list + r.accounts.filter { !Questions.isBank($0) }; r.together = true }
            else { r.accounts = list }
        case (.account2, .account(let a)):
            guard let first = r.accounts.first else { break }
            r.accounts = same(first, a) && r.accounts.count >= 2 ? [r.accounts[1], first] : [first, a]
        case (.account2, .accounts(let list)): if let first = r.accounts.first { r.accounts = [first] + list }
        case (.stream, .stream(let s)):
            if r.streams.count >= 2, r.streams[1].id == s.id { r.streams = [s, r.streams[0]] + r.streams.dropFirst(2) }
            else if r.streams.isEmpty { r.streams = [s] } else { r.streams[0] = s }
        case (.stream2, .stream(let s)):
            guard let first = r.streams.first else { break }
            if first.id == s.id { if r.streams.count >= 2 { r.streams = [r.streams[1], first] + r.streams.dropFirst(2) } }
            else if r.streams.count >= 2 { r.streams[1] = s } else { r.streams.append(s) }
        case (.paying, .paying(let names, let only)):
            r.streams = names.compactMap(lookup.stream)
            r.accounts = r.accounts.filter(Questions.isBank) + names.compactMap(lookup.card)
            r.cards = names.filter { $0 != Questions.allCards && lookup.card($0) != nil }
            r.cardPaymentsOnly = only
            r.amount = nil
        case (.paying, .amount(let c)):
            r.streams = []
            r.accounts = r.accounts.filter(Questions.isBank)
            r.cards = []
            r.cardPaymentsOnly = false
            r.amount = c
        case (.amount, .amount(let c)): r.amount = c
        case (.month, .month(let m)):
            r.month = m
            if r.months.count == 2 { r.months = r.months[1] == m && r.months[0] != m ? [m, r.months[0]] : [m, r.months[1]] }
            else { r.months = [m, m.previous] }
        case (.month2, .month(let m)):
            if r.months.count == 2 { r.months = r.months[0] == m && r.months[1] != m ? [r.months[1], m] : [r.months[0], m] }
            else { r.months = [m.next, m] }
        case (.span, .span(let x)):
            guard let x else { r.span = nil; r.spans = []; break }
            if r.spans.count >= 2 { r.spans = r.spans[1] == x ? [x, r.spans[0]] : [x, r.spans[1]] } else { r.spans = [x] }
            r.span = x
        case (.span2, .span(let x?)):
            guard r.spans.count >= 2 else { if let first = r.spans.first ?? r.span, first != x { r.spans = [first, x] }; break }
            r.spans = r.spans[0] == x ? [r.spans[1], x] : [r.spans[0], x]
            r.span = r.spans[0]
        case (.window, .window(let n)): r.days = n; r.month = nil
        case (.window, .month(let m)):
            r.month = m
            if let t = lookup.today { r.days = m.lastDay.days(since: t) + 1 }
        case (.card, .card(let name)): r.cards = name.map { [$0] } ?? []
        case (.count, .count(let n)): r.count = n == 5 ? nil : n
        case (.soFar, .soFar(let with)): r.withThisMonth = with
        default: break
        }
        return r
    }
}
