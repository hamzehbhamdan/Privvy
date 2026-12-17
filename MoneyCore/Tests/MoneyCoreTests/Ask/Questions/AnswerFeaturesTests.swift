import Testing
import Foundation
@testable import MoneyCore

/// What the owner asked for in the guided3 label review (Dec 16): fuller lists, figures worked out from what's due,
/// named days and "since" read as dates, and asking back when the words leave something open. In the demo world:
/// today is Thursday Dec 10, 2026.
@Suite struct AnswerFeaturesTests {
    static let today = AskWorld.today

    static func questions() async throws -> Questions { try await QuestionReadingTests.questions() }

    /// The words read for `id` by code alone, and the answer to that reading.
    static func ask(_ qs: Questions, _ id: String, _ words: String) async throws -> (reading: Reading, answer: QuestionAnswer) {
        let kind = try #require(QuestionKind.named(id), "no kind \(id)")
        let r = await qs.read(words, for: kind, fill: nil)
        let a = try #require(await qs.answer(kind, r), "\(id): no answer to \(words)")
        return (r, a)
    }

    /// The answer the question's sentence gives when only its blanks are set, as a tap would set them.
    static func fromBlanks(_ qs: Questions, _ id: String, _ r: Reading) async throws -> QuestionAnswer? {
        let kind = try #require(QuestionKind.named(id))
        var rebuilt = try #require(await qs.defaultReading(kind))
        for case .blank(let b) in qs.sentence(kind, r) { rebuilt = qs.setting(rebuilt, b.slot, to: b.value, in: kind) }
        return await qs.answer(kind, rebuilt)
    }

    static func plain(_ qs: Questions, _ id: String, _ r: Reading) -> String {
        SentencePart.plain(qs.sentence(QuestionKind.named(id)!, r))
    }

    // MARK: Days and periods

    @Test func namedDaysAreFoundAheadAndBack() {
        let t = Self.today
        #expect(NamedDays.day("christmas", today: t, ahead: true) == DayKey(2026, 12, 25))
        #expect(NamedDays.day("xmas", today: t, ahead: false) == DayKey(2025, 12, 25))
        #expect(NamedDays.day("christmas eve", today: t, ahead: true) == DayKey(2026, 12, 24))
        #expect(NamedDays.day("thanksgiving", today: t, ahead: false) == DayKey(2026, 11, 26))
        #expect(NamedDays.day("thanksgiving", today: t, ahead: true) == DayKey(2027, 11, 25))
        #expect(NamedDays.day("new year's eve", today: t, ahead: true) == DayKey(2026, 12, 31))
        #expect(NamedDays.day("the 4th of july", today: t, ahead: false) == DayKey(2026, 7, 4))
        #expect(NamedDays.day("friday", today: t, ahead: true) == DayKey(2026, 12, 11))
        #expect(NamedDays.day("thursday", today: t, ahead: true) == t)
        #expect(NamedDays.day("next thursday", today: t, ahead: true) == DayKey(2026, 12, 17))
        #expect(NamedDays.day("thursday", today: t, ahead: false) == DayKey(2026, 12, 3))
        #expect(NamedDays.day("the 20th", today: t, ahead: true) == DayKey(2026, 12, 20))
        #expect(NamedDays.day("the 5th", today: t, ahead: true) == DayKey(2027, 1, 5))
        #expect(NamedDays.day("dec 20", today: t, ahead: true) == DayKey(2026, 12, 20))
        #expect(NamedDays.day("12/20", today: t, ahead: true) == DayKey(2026, 12, 20))
        #expect(NamedDays.day("the end of the month", today: t, ahead: true) == DayKey(2026, 12, 31))
        #expect(NamedDays.day("someday", today: t, ahead: true) == nil)
        #expect(NamedDays.holiday(on: DayKey(2026, 12, 25)) == "Christmas")
        #expect(NamedDays.holiday(on: DayKey(2026, 11, 26)) == "Thanksgiving")
        #expect(NamedDays.holiday(on: DayKey(2026, 12, 9)) == nil)
    }

    @Test func sinceStartsAPeriodThatRunsToToday() {
        let t = Self.today
        func p(_ s: String) -> QueryPeriod? { QueryParser.period(in: s, today: t) }
        #expect(p("how much have i spent since june") == .between(DayRange(DayKey(2026, 6, 1), t)))
        #expect(p("spending since sept") == .between(DayRange(DayKey(2026, 9, 1), t)))
        #expect(p("since early november") == .between(DayRange(DayKey(2026, 11, 1), t)))
        #expect(p("since the start of the year") == .thisYear)
        #expect(p("since the beginning of the month") == .thisMonth)
        #expect(p("since january") == .thisYear)
        #expect(p("since last month") == .between(DayRange(DayKey(2026, 11, 1), t)))
        #expect(p("since last december") == .between(DayRange(DayKey(2025, 12, 1), t)))
        #expect(p("what did i spend since thanksgiving") == .between(DayRange(DayKey(2026, 11, 26), t)))
        #expect(p("since nov 20") == .between(DayRange(DayKey(2026, 11, 20), t)))
        #expect(p("since 2025") == .between(DayRange(DayKey(2025, 1, 1), t)))
        // Said back as it was asked.
        #expect(QueryPeriod.between(DayRange(DayKey(2026, 11, 26), t)).phrase(today: t) == "since Nov 26")
    }

    @Test func sinceReadsTheStartOfTheAnswersPeriod() async throws {
        let qs = try await Self.questions()
        let (r, a) = try await Self.ask(qs, "spendTotal", "how much have i spent since thanksgiving?")
        #expect(r.period?.range == DayRange(DayKey(2026, 11, 26), Self.today))
        #expect(a.text.hasPrefix("You spent \(MoneyFormat.string(qs.s.totalSpending(range: DayRange(DayKey(2026, 11, 26), Self.today)))) since Nov 26"), "\(a.text)")
    }

    @Test func monthAbbreviationsAreMonths() async throws {
        let qs = try await Self.questions()
        let sep = MonthKey(year: 2026, month: 9), dec = MonthKey(year: 2026, month: 12)
        #expect(qs.k.monthsNamed("budget for sept?") == [sep])
        #expect(qs.k.monthsNamed("how did i do in sept. on dining") == [sep])
        #expect(qs.k.monthsNamed("sep vs dec spending") == [sep, dec])
        let (r, _) = try await Self.ask(qs, "spendTotal", "total spent in sept")
        #expect(r.period?.range == DayRange(DayKey(2026, 9, 1), DayKey(2026, 9, 30)))
    }

    @Test func aNamedDayEndsWhatsDue() async throws {
        let qs = try await Self.questions()
        // "Before Christmas" runs through Dec 24; "by" a day takes it in.
        let (before, a) = try await Self.ask(qs, "upcoming", "what bills are due before christmas?")
        #expect(before.days == 15)
        #expect(a.text.contains("is due before Christmas (through Dec 24)") || a.text.hasPrefix("Nothing is due before Christmas (through Dec 24)"), "\(a.text)")
        #expect(Self.plain(qs, "upcoming", before) == "What's due before Christmas?")
        let (by, _) = try await Self.ask(qs, "upcoming", "what's due by the 20th")
        #expect(by.days == 11)
        let (friday, _) = try await Self.ask(qs, "upcoming", "anything due until friday?")
        #expect(friday.days == 2)
        // The usual windows keep their names, and say their last day: today is the first of the days.
        let (month, m) = try await Self.ask(qs, "upcoming", "what's due in the next 30 days")
        #expect(month.days == 30)
        #expect(m.text.contains("in the next 30 days (through Jan 8)"), "\(m.text)")
        #expect(try await Self.fromBlanks(qs, "upcoming", before)?.text == a.text)
        // The rest of the month takes in its last day, however it's said.
        for words in ["what's due for the rest of the month", "upcoming payments through the end of the month",
                      "bills before the end of the month"] {
            let (rest, ar) = try await Self.ask(qs, "upcoming", words)
            #expect(rest.days == 22, "\(words)")
            #expect(ar.text.contains("for the rest of the month (through Dec 31)"), "\(words): \(ar.text)")
            #expect(Self.plain(qs, "upcoming", rest) == "What's due for the rest of the month?")
        }
        let (year, _) = try await Self.ask(qs, "upcoming", "what's due before the end of the year")
        #expect(year.days == 22)
    }

    // MARK: Lists

    @Test func topPlacesTakeACountAndACategory() async throws {
        let qs = try await Self.questions()
        let year = qs.k.thisYear
        let all = qs.topPlaces(in: year, categories: [])
        // Five unless the words say.
        let (five, a5) = try await Self.ask(qs, "topStores", "where do i spend the most?")
        #expect(five.count == nil && five.things.isEmpty)
        #expect(a5.figures == Array(all.prefix(5).map(\.cents)))
        let (three, a3) = try await Self.ask(qs, "topStores", "my top 3 merchants this year")
        #expect(three.count == 3)
        #expect(a3.figures == Array(all.prefix(3).map(\.cents)))
        #expect(a3.text.hasPrefix("Your top 3 places this year: "), "\(a3.text)")
        #expect(Self.plain(qs, "topStores", three) == "What are my top 3 places overall this year?")
        let (ten, a10) = try await Self.ask(qs, "topStores", "show me my ten biggest stores")
        #expect(ten.count == 10 && a10.figures.count == min(10, all.count))
        // A category: only its purchases count, at each place.
        let groceries = CategoryID(rawValue: "groceries")
        let (cat, ac) = try await Self.ask(qs, "topStores", "where do i spend the most on groceries this year")
        #expect(cat.things == [.category(groceries)])
        let rows = qs.s.spendingRows(on: .category(groceries), in: year)
        let inGroceries = Set(rows.map { MerchantNormalizer.normalize($0.txn) })
        let places = qs.topPlaces(in: year, categories: [groceries])
        #expect(!places.isEmpty && places.allSatisfy { inGroceries.contains($0.key) })
        #expect(places.reduce(Cents(0)) { $0 + $1.cents } == rows.reduce(Cents(0)) { $0 + $1.txn.amountCents })
        #expect(ac.text.hasPrefix("Where you spent the most on Groceries this year: "), "\(ac.text)")
        #expect(Self.plain(qs, "topStores", cat) == "What are my top 5 places for Groceries this year?")
        // Restaurants said beside shops of every kind: all places.
        let (every, _) = try await Self.ask(qs, "topStores", "of all the shops and restaurants I go to, who got the most this year?")
        #expect(every.things.isEmpty)
        let (dining, _) = try await Self.ask(qs, "topStores", "my top restaurants this year")
        #expect(dining.things == [.category(.dining)])
        // The sentence alone gives the same answer.
        for r in [three, ten, cat] { #expect(try await Self.fromBlanks(qs, "topStores", r)?.text == (try #require(await qs.answer(QuestionKind.named("topStores")!, r))).text) }
    }

    @Test func monthsAreRankedAllOfThem() async throws {
        let qs = try await Self.questions()
        let (r, a) = try await Self.ask(qs, "monthRank", "rank my months by spending")
        #expect(!r.withThisMonth && r.overMonths == nil && r.period == nil)
        let lines = a.text.split(separator: "\n").filter { $0.hasPrefix("- ") }
        #expect(lines.count == 11, "\(a.text)")
        #expect(lines.first == "- September $4,387.41" && lines.last == "- February $3,273.95", "\(a.text)")
        let amounts = lines.map { AnswerCheck.amounts(in: String($0))[0] }
        #expect(amounts == amounts.sorted(by: >))
        #expect(a.text.hasSuffix("December so far (10 days): $2,671.29, not ranked."), "\(a.text)")
        // The last six full months.
        let (six, a6) = try await Self.ask(qs, "monthRank", "rank the last 6 months by spending")
        #expect(six.overMonths == 6)
        #expect(a6.text.split(separator: "\n").filter { $0.hasPrefix("- ") }.count == 6)
        #expect(a6.text.hasPrefix("Of the last 6 full months, "), "\(a6.text)")
        #expect(!a6.text.contains("May "), "\(a6.text)")
        // Since a month, and between two.
        let (since, as1) = try await Self.ask(qs, "monthRank", "costliest month since june")
        #expect(since.period?.words == "since June")
        #expect(as1.text.split(separator: "\n").filter { $0.hasPrefix("- ") }.count == 6)
        let (between, ab) = try await Self.ask(qs, "monthRank", "which month between january and june cost me the most")
        #expect(between.period?.words == "from January to June")
        #expect(ab.text.split(separator: "\n").filter { $0.hasPrefix("- ") }.count == 6)
        #expect(!ab.text.contains("December"), "\(ab.text)")
        // This month ranked too, when the words say so.
        let (with, aw) = try await Self.ask(qs, "monthRank", "rank my months including december so far")
        #expect(with.withThisMonth)
        #expect(aw.text.contains("- December so far $2,671.29"), "\(aw.text)")
        #expect(!aw.text.contains("not ranked"))
        #expect(Self.plain(qs, "monthRank", with) == "Rank my months by spending this year, with December so far")
        let (without, _) = try await Self.ask(qs, "monthRank", "rank my full months, leave december out")
        #expect(!without.withThisMonth)
        for x in [six, since, between, with] {
            #expect(try await Self.fromBlanks(qs, "monthRank", x)?.text == (try #require(await qs.answer(QuestionKind.named("monthRank")!, x))).text)
        }
    }

    @Test func subscriptionsAndBillsListEveryItem() async throws {
        let qs = try await Self.questions()
        let (_, subs) = try await Self.ask(qs, "subscriptions", "what subscriptions do i have")
        for b in qs.k.activeOut.filter(\.isSubscription) { #expect(subs.text.contains(b.merchant), "\(b.merchant)") }
        let (_, bills) = try await Self.ask(qs, "billsTotal", "monthly bills total")
        // Bills take the subscriptions too, by name.
        for b in qs.k.activeOut { #expect(bills.text.contains(b.merchant), "\(b.merchant): \(bills.text)") }
        #expect(bills.text.hasSuffix(": \(MoneyFormat.string(qs.k.billsMonthly + qs.k.subsMonthly)) a month in all."), "\(bills.text)")
    }

    // MARK: Worked out

    @Test func payingACardFromAnAccountPaysWhatsDue() async throws {
        let qs = try await Self.questions()
        let checking = qs.k.checking
        let harbor = try #require(qs.ins.upcoming(days: 45).first { $0.kind == .cardPayment && $0.title.hasPrefix("Harbor") })
        let (r, a) = try await Self.ask(qs, "payFrom", "if i pay my harbor card from checking what's left")
        #expect(r.cardPaymentsOnly)
        #expect(a.text.contains("(\(MoneyFormat.string(harbor.cents)))"), "\(a.text)")
        #expect(a.text.hasSuffix("would leave \(MoneyFormat.string(checking - harbor.cents))."), "\(a.text)")
        // Paying it off is its whole balance.
        let card = try #require(qs.k.cards.first { $0.name.hasPrefix("Harbor") })
        let (off, b) = try await Self.ask(qs, "payFrom", "if i pay off my harbor card in full from checking what's left")
        #expect(!off.cardPaymentsOnly)
        #expect(b.text.hasSuffix("would leave \(MoneyFormat.string(checking - (card.currentCents ?? 0)))."), "\(b.text)")
        // Every card: what's due on each.
        let due = qs.ins.upcoming(days: 45).filter { $0.kind == .cardPayment }
        let (_, all) = try await Self.ask(qs, "payFrom", "what's left in checking after my credit card payments")
        #expect(all.text.hasSuffix("would leave \(MoneyFormat.string(checking - due.reduce(0) { $0 + $1.cents }))."), "\(all.text)")
    }

    @Test func anAmountPaidFromAnAccountNeedsNoDollarSign() async throws {
        let qs = try await Self.questions()
        let savings = try #require(qs.ins.ledger.accounts.first { $0.name == "Rainy Day Savings" }?.currentCents)
        for (words, cents) in [("what's left in savings if I pay 2000 from it", Cents(200_000)),
                               ("If I took 2,000 out of savings, what would it drop to?", 200_000),
                               ("how much left in savings after paying 500", 50_000),
                               ("If I pay 500 dollars from savings, what is the balance then", 50_000),
                               ("savings after a 3k payment", 300_000)] {
            let (r, a) = try await Self.ask(qs, "payFrom", words)
            #expect(r.amount == cents, "\(words)")
            #expect(a.text.hasSuffix("would leave \(MoneyFormat.string(savings - cents)).") , "\(words): \(a.text)")
        }
        #expect(qs.k.paidAmount("if i pay 3 months of rent from checking") == nil)
        #expect(qs.k.paidAmount("checking after paying on the 15th") == nil)
    }

    @Test func budgetLeftTakesOffAPlannedPurchase() async throws {
        let qs = try await Self.questions()
        let free = qs.ins.budget(month: Self.today.monthKey).summary.freeToSpendCents
        let (r, a) = try await Self.ask(qs, "budgetLeft", "how much budget do i have left if i spend $85 on a gift basket")
        #expect(r.amount == 8_500)
        let after = free - 8_500
        #expect(a.text.hasSuffix(after >= 0 ? " Spending $85.00 would leave \(MoneyFormat.string(after))." : " Spending $85.00 would be \(MoneyFormat.string(-after)) more than that."), "\(a.text)")
        #expect(Self.plain(qs, "budgetLeft", r) == "How much is left in my budget this month after spending $85?")
        #expect(try await Self.fromBlanks(qs, "budgetLeft", r)?.text == a.text)
        // No purchase named: as before.
        let (plain, _) = try await Self.ask(qs, "budgetLeft", "how much budget is left this month")
        #expect(plain.amount == nil)
    }

    @Test func aPastMonthsBudgetSaysEachCategoryOver() async throws {
        let qs = try await Self.questions()
        let (_, a) = try await Self.ask(qs, "budgetPastMonth", "how did i do against my budget in november")
        #expect(a.text.contains("Over budget: Drinks & dining ($613.86 spent of $475.00), Groceries ($919.68 spent of $575.00), Shopping ($338.53 spent of $200.00)"), "\(a.text)")
    }

    @Test func incomeSaysWhatIsInterest() async throws {
        let qs = try await Self.questions()
        let (_, a) = try await Self.ask(qs, "incomeAverage", "avg monthly pay over the last 3 months")
        #expect(a.text.contains(" That includes interest: Salary $"), "\(a.text)")
        let parts = AnswerCheck.amounts(in: a.text.components(separatedBy: "That includes interest:")[1])
        let avg = AnswerCheck.amounts(in: a.text)[0]
        // Each kind's average, together within a cent a kind of the whole.
        #expect(abs(parts.reduce(0, +) - avg) <= Cents(parts.count), "\(a.text)")
    }

    @Test func nextPaycheckSaysHowManyDays() async throws {
        let qs = try await Self.questions()
        let (_, a) = try await Self.ask(qs, "nextPaycheck", "when do i get paid next")
        #expect(a.text.hasPrefix("Your next paycheck, about $3,125.40, is expected Dec 15, in 5 days."), "\(a.text)")
    }

    @Test func noPaycheckFoundSaysItDoesntKnow() async throws {
        let base = try await AskWorld.insights()
        var ledger = base.ledger
        ledger.transactions = ledger.transactions.filter { $0.effectiveCategoryID != .salary }
        let qs = Questions(data: AskData(insights: Insights(ledger: ledger, netWorthDays: base.netWorthDays, today: Self.today)))
        let kind = try #require(QuestionKind.named("nextPaycheck"))
        #expect(await qs.answer(kind, Reading()) == nil)
        let outcome = await TypedAsk(questions: qs, model: FakeModel(kind: "nextPaycheck")).ask("when's my next paycheck?", normalized: "when's my next paycheck?")
        guard case .cantAnswer(_, let lead, _) = outcome else { Issue.record("\(outcome)"); return }
        #expect(lead == "I don't know when your next paycheck is: I haven't found a regular paycheck in your accounts yet.")
        // With pay, nothing to say.
        #expect(try await Self.questions().unansweredLine(kind) == nil)
    }

    @Test func cardTermsAreSaidToBeUnknown() async throws {
        let qs = try await Self.questions()
        for q in ["What APR am I paying on my cards?", "What is the minimum payment due on each credit card?",
                  "whats my credit limit on granite", "what's my credit utilization", "min payment on harbor rewards"] {
            #expect(qs.k.unknowable(q, skill: "debt") != nil, "\(q)")
        }
        for q in ["How much do I owe on my cards?", "When is my card payment due?", "spending in april",
                  "how much interest did i earn this year"] {
            #expect(qs.k.unknowable(q, skill: "debt") == nil, "\(q)")
        }
    }

    @Test func whyWasSpendingHighShowsWhereItWent() async throws {
        let qs = try await Self.questions()
        let words = "Why was my spending so high in September?"
        #expect(qs.k.unknowable(words, skill: "spending") == nil)
        #expect(qs.k.unknowable("why did my rent go up", skill: "bills") != nil)
        let (r, a) = try await Self.ask(qs, "spendByCategory", words)
        #expect(r.notes == ["I can't tell why; here's where the money went."])
        #expect(a.text.hasPrefix("I can't tell why; here's where the money went. You spent $4,387.41 in September. By category: "), "\(a.text)")
    }

    // MARK: Asking back

    @Test func aRankingThatNamesThisMonthAsksBack() async throws {
        let qs = try await Self.questions()
        let kind = try #require(QuestionKind.named("monthRank"))
        let words = "was december my most expensive month?"
        let r = await qs.read(words, for: kind, fill: nil)
        let back = try #require(await qs.askBack(kind, r, words))
        #expect(back.question == "December has only 10 days of spending so far. Rank it with the full months?")
        #expect(back.choices.map(\.label) == ["Leave December out", "Include December so far"])
        #expect(back.choices.map(\.reading.withThisMonth) == [false, true])
        #expect(back.choices[0].answer != back.choices[1].answer)
        #expect(back.choices[1].answer.text.contains("- December so far $2,671.29"))
        // The words settle it: no question back.
        #expect(await qs.askBack(kind, await qs.read("rank my months including december", for: kind, fill: nil), "rank my months including december") == nil)
        #expect(await qs.askBack(kind, await qs.read("most expensive month this year", for: kind, fill: nil), "most expensive month this year") == nil)
        // Typed Ask asks it, whatever picks the kind.
        let ask = TypedAsk(questions: qs, model: FakeModel(kind: "monthRank"))
        guard case .askBack(let k, let asked) = await ask.ask(words, normalized: words) else { Issue.record("no ask back"); return }
        #expect(k.id == "monthRank" && asked == back)
        // Where nothing can be tapped, the first answer stands and the other is a question to ask.
        let printed = TypedOutcome.askBack(kind, back).printed(qs)
        #expect(printed.hasPrefix("Answering: What was my most expensive month this year?\n" + back.choices[0].answer.text), "\(printed)")
        #expect(printed.hasSuffix("\nOr ask: \u{201C}Rank my months by spending this year, with December so far.\u{201D}"), "\(printed)")
    }

    @Test func newBlanksListTheirChoices() async throws {
        let qs = try await Self.questions()
        let top = try #require(QuestionKind.named("topStores")), rank = try #require(QuestionKind.named("monthRank"))
        var r = Reading()
        r.count = 3
        #expect(qs.options(for: .count, in: top, r) == [.count(1), .count(3), .count(5), .count(10)])
        #expect(qs.setting(r, .count, to: .count(5), in: top).count == nil)
        let things = qs.options(for: .thing, in: top, r)
        #expect(things.first == .thing(nil))
        #expect(things.dropFirst().allSatisfy { if case .thing(.some(.category)) = $0 { true } else { false } })
        #expect(qs.options(for: .soFar, in: rank, Reading()) == [.soFar(false), .soFar(true)])
        #expect(qs.setting(Reading(), .soFar, to: .soFar(true), in: rank).withThisMonth)
        // The default sentences don't change.
        #expect(Self.plain(qs, "topStores", Reading()) == "Where do I spend the most this year?")
        #expect(Self.plain(qs, "monthRank", Reading()) == "What was my most expensive month this year?")
    }
}
