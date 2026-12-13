import Foundation
import Testing
@testable import MoneyCore

@Suite struct SpendingSubjectTests {
    let today = DayKey(2026, 12, 7)
    let cats = Category.seed

    func summary(_ txns: [Transaction]) -> SpendingSummary {
        SpendingSummary(ledger: Ledger(accounts: Fx.accounts, transactions: txns))
    }

    @Test func wordsResolveToCategoryOrPhrase() {
        #expect(SpendingSubject.resolve("Groceries", categories: cats) == .category(.groceries))
        #expect(SpendingSubject.resolve("grocery", categories: cats) == .category(.groceries))
        #expect(SpendingSubject.resolve("dining", categories: cats) == .category(.dining))
        #expect(SpendingSubject.resolve("coffee", categories: cats) == .phrase("coffee"))
        #expect(SpendingSubject.resolve("Starbucks", categories: cats) == .phrase("starbucks"))
        #expect(SpendingSubject.resolve(nil, categories: cats) == .all)
        #expect(SpendingSubject.resolve("everything", categories: cats) == .all)
    }

    @Test func aWholeQuestionNamesItsSubject() {
        func named(_ q: String) -> SpendingSubject { SpendingSubject.named(in: q, today: today, categories: cats) }
        #expect(named("How much did I spend on coffee last month?") == .phrase("coffee"))
        #expect(named("Hey Siri, ask Money how much money I spent on coffee this past month") == .phrase("coffee"))
        #expect(named("What about Starbucks?") == .phrase("starbucks"))
        #expect(named("How much did I spend this month?") == .all)
        #expect(named("how much have I spent so far in total") == .all)
        #expect(named("How much did I spend on groceries in October") == .category(.groceries))
        #expect(named("and on gas?") == .phrase("gas"))
        // A chart request names how to show spending, not a thing it was spent on.
        #expect(named("Chart my spending by month") == .all)
        #expect(named("Graph my coffee spending over time") == .phrase("coffee"))
        #expect(named("Plot my grocery spending per week") == .category(.groceries))
    }

    /// The words left over once a question's dates and filler are gone aren't a thing bought unless the question
    /// says so ("on coffee", "at Starbucks", "coffee spending", or a short follow-up like "coffee?"). Asked eval:
    /// "come more compared" was judged against every merchant, then answered "I didn't find any come more compared
    /// purchases".
    @Test func leftoverQuestionWordsAreNotAPurchase() {
        func named(_ q: String) -> SpendingSubject { SpendingSubject.named(in: q, today: today, categories: cats) }
        #expect(named("how come i spent so much more in november compared to october") == .all)
        #expect(named("average monthly income over the last 6 months?") == .all)
        #expect(named("Find my purchases over $100 last month") == .all)
        #expect(named("Why did I spend more last month?") == .all)
        #expect(named("What changed in my spending this month vs last month?") == .all)
        #expect(named("Why was November so expensive?") == .all)
        #expect(named("what's different about my spending this month") == .all)
        #expect(named("what % of my take home goes to food") == .all)
        #expect(named("why so expensive?") == .all)
        // Still a thing bought, a store, or a short follow-up.
        #expect(named("can i afford to spend $250 on concert tickets?") == .phrase("concert tickets"))
        #expect(named("How many times did I order from DashDine in November?") == .phrase("dashdine"))
        #expect(named("what did I pay for gas last week") == .phrase("gas"))
        #expect(named("coffee last month?") == .phrase("coffee"))
        #expect(named("Starbucks?") == .phrase("starbucks"))
        #expect(named("how much did I spend at Whole Foods") == .phrase("whole foods"))
    }


    @Test func aPhraseCountsTheMerchantsItCovers() {
        let nov = DayKey(2026, 11, 3)
        let s = summary([
            Fx.txn("", nov, 650, account: "card", name: "STARBUCKS", category: .dining),
            Fx.txn("", nov, 520, account: "card", name: "CORNER BEAN COFFEE", category: .dining),
            Fx.txn("", nov, 4_000, account: "card", name: "OLIVE GARDEN", category: .dining),
            Fx.txn("", DayKey(2026, 12, 1), 700, account: "card", name: "STARBUCKS", category: .dining),
        ])
        let keys = Set(["STARBUCKS", "CORNER BEAN COFFEE"].map { MerchantNormalizer.normalize($0) })
        let r = s.spending(on: .phrase("coffee"), in: QueryPeriod.lastMonth.range(today: today)!, merchants: keys)
        #expect(r.cents == 1_170 && r.count == 2)
        #expect(r.merchants.map(\.name) == ["STARBUCKS", "CORNER BEAN COFFEE"])
        #expect(r.fullMonths == nil)
        // Without merchants, a phrase matches nothing rather than guessing.
        #expect(s.spending(on: .phrase("coffee"), in: QueryPeriod.lastMonth.range(today: today)!).cents == 0)
    }

    @Test func longRangesGiveAMonthlyAverage() {
        let s = summary([Fx.txn("", DayKey(2026, 9, 3), 3_000, account: "card", name: "STARBUCKS", category: .dining),
                         Fx.txn("", DayKey(2026, 10, 3), 3_000, account: "card", name: "STARBUCKS", category: .dining)])
        let r = s.spending(on: .phrase("starbucks"), in: DayRange(DayKey(2026, 9, 1), DayKey(2026, 11, 30)),
                           merchants: [MerchantNormalizer.normalize("STARBUCKS")])
        #expect(r.fullMonths == 3 && r.monthlyAverageCents == 2_000)
    }
}

@Suite struct MerchantMatchTests {
    func candidate(_ name: String, _ plaid: String? = nil) -> MerchantCandidate {
        MerchantCandidate(key: MerchantNormalizer.normalize(name), name: name, plaidCategory: plaid)
    }

    @Test func plainMatchingUsesWholeWordsAndPlaidCategories() {
        let list = [candidate("Corner Bean Coffee"), candidate("Sightglass", "FOOD_AND_DRINK_COFFEE"),
                    candidate("Shell", "TRANSPORTATION_GAS"), candidate("Shellfish Shack"),
                    candidate("Lakeview Electric", "RENT_AND_UTILITIES_GAS_AND_ELECTRICITY"), candidate("Starbucks")]
        #expect(MerchantMatch.plain("coffee", in: list) == Set([list[0].key, list[1].key]))
        #expect(MerchantMatch.plain("gas", in: list) == [list[2].key])
        #expect(MerchantMatch.plain("Starbucks", in: list) == [list[5].key])
    }

    @Test func phrasesShareACacheKey() {
        #expect(MerchantMatch.key("Coffee shops") == MerchantMatch.key("coffee shop"))
        #expect(MerchantMatch.key("Peet's") == "peet")
        #expect(MerchantCandidate(key: "x", name: "x", plaidCategory: "FOOD_AND_DRINK_COFFEE").categoryWords == "food and drink: coffee")
    }

    @Test func theCacheAsksAboutEachMerchantOnce() throws {
        let list = [candidate("Starbucks"), candidate("Olive Garden"), candidate("Blue Bottle")]
        var cache = MerchantMatchCache()
        #expect(cache.unjudged("coffee", list).count == 3)
        cache.record("coffee", [list[0].key: true, list[1].key: false])
        #expect(cache.unjudged("Coffee", list) == [list[2]])
        #expect(cache.matches("coffee", list) == [list[0].key])
        #expect(cache.unjudged("gas", list).count == 3)

        // Descriptions are per merchant, whatever the question.
        #expect(cache.undescribed(list).count == 3)
        cache.describe(list[0].key, as: " Coffee shop. ")
        cache.describe(list[1].key, as: "  ")
        #expect(cache.kinds[list[0].key] == "coffee shop")
        #expect(cache.undescribed(list) == [list[1], list[2]])

        // Saved and read back; a file from before descriptions existed still reads.
        let back = try JSONDecoder().decode(MerchantMatchCache.self, from: JSONEncoder().encode(cache))
        #expect(back == cache)
        let old = try JSONDecoder().decode(MerchantMatchCache.self, from: Data(#"{"verdicts":{"coffee":{"x":true}}}"#.utf8))
        #expect(old.kinds.isEmpty && old.verdicts["coffee"]?["x"] == true)

        cache.removeAll()
        #expect(cache == MerchantMatchCache())
    }

    /// A merchant the model couldn't give a verdict for (the call failed, or the answer left it out) isn't asked about
    /// again for a week: until then it counts by plain matching, every time. Ask eval: "subscriptions" spent about
    /// 3 minutes judging on each of three runs, because nothing was kept from batches that failed.
    @Test func aMerchantTheModelCouldntJudgeWaitsAWeek() throws {
        let list = [candidate("Starbucks"), candidate("Corner Bean Coffee"), candidate("Olive Garden")]
        let day = DayKey(2026, 12, 10)
        var cache = MerchantMatchCache()
        cache.noVerdict("coffee", [list[1].key, list[2].key], on: day)
        // Not asked again the same week...
        #expect(cache.unjudged("coffee", list, today: day) == [list[0]])
        #expect(cache.unjudged("coffee", list, today: day.adding(days: 6)) == [list[0]])
        // ...but asked again after it, and other phrases aren't affected.
        #expect(cache.unjudged("coffee", list, today: day.adding(days: 7)).count == 3)
        #expect(cache.unjudged("gas", list, today: day).count == 3)
        // Meanwhile plain matching decides for them: "Corner Bean Coffee" counts, the same each time.
        let plain = MerchantMatch.plain("coffee", in: cache.unjudged("coffee", list))
        #expect(cache.match("coffee", list, fallback: plain).counted == [list[1].key])
        // A verdict replaces it; asking again from scratch (a recheck, another model) forgets it.
        cache.record("coffee", [list[1].key: true])
        #expect(cache.unjudged("coffee", list, today: day) == [list[0]])
        cache.clearVerdicts("coffee")
        #expect(cache.unjudged("coffee", list, today: day).count == 3)
        // Kept in the file.
        cache.noVerdict("gas", [list[0].key], on: day)
        let back = try JSONDecoder().decode(MerchantMatchCache.self, from: JSONEncoder().encode(cache))
        #expect(back == cache && back.unjudged("gas", list, today: day).count == 2)
    }

    @Test func aReviewedListIsExactlyWhatCounts() throws {
        let list = [candidate("Corner Bean Coffee"), candidate("Starbucks"), candidate("Coffee Bean Market"),
                    candidate("Blue Bottle"), candidate("Olive Garden")]
        let k = list.map(\.key)
        var cache = MerchantMatchCache()
        cache.record("coffee", [k[0]: true, k[1]: true, k[2]: true, k[4]: false])

        // Before a review: the model's picks, plus the fallback for merchants it hasn't judged.
        let guess = cache.match("coffee", list, fallback: [k[3]])
        #expect(!guess.reviewed && guess.suggested.isEmpty)
        #expect(guess.counted == [k[0], k[1], k[2], k[3]])

        // The person keeps two, drops the market. Their list is what counts; a place they never saw is only suggested.
        cache.review("Coffee", title: "Coffee", [k[0]: true, k[1]: true, k[2]: false])
        let mine = cache.match("coffee", list, fallback: [k[3]])
        #expect(mine.reviewed)
        #expect(mine.counted == [k[0], k[1]])
        #expect(mine.suggested == [k[3]])
        #expect(cache.unjudged("coffee", list).map(\.key) == [k[3]])

        // Adding to the list later keeps earlier decisions.
        cache.review("coffee", title: "Coffee", [k[3]: true])
        #expect(cache.match("coffee", list).counted == [k[0], k[1], k[3]])
        #expect(cache.reviewedPhrases.map(\.title) == ["Coffee"])

        let back = try JSONDecoder().decode(MerchantMatchCache.self, from: JSONEncoder().encode(cache))
        #expect(back == cache)

        cache.removeList("Coffee")
        #expect(cache.list("coffee") == nil && !cache.match("coffee", list).reviewed)
    }

    @Test func storeNamesAreToldFromKindsOfPurchase() {
        let corner = candidate("Corner Bean Coffee"), sbux = candidate("STARBUCKS STORE 08812"),
            peets = candidate("PEETS #10432"), shell = candidate("Shell", "TRANSPORTATION_GAS"),
            shack = candidate("Shellfish Shack"), market = candidate("Coffee Bean Market")
        let all = [corner, sbux, peets, shell, shack, market]
        let kinds = [corner.key: "coffee shop", sbux.key: "coffee shop", peets.key: "coffee shop",
                     shack.key: "seafood restaurant", market.key: "grocery store"]
        func business(_ p: String, capitalized: Bool = false, kinds k: [String: String] = kinds) -> Bool {
            MerchantMatch.namesBusiness(p, capitalized: capitalized, merchants: all, kinds: k)
        }
        // Names of places they buy from.
        #expect(business("starbucks") && business("Peet's") && business("shell"))
        // What places are: coffee is a coffee shop's kind, gas is Shell's category.
        #expect(!business("coffee") && !business("gas") && !business("groceries"))
        // Never bought there: a name only when written as one.
        #expect(business("Dunkin", capitalized: true) && !business("eating out"))
        // Without descriptions, "coffee" in "Corner Bean Coffee" isn't taken for a name.
        #expect(!business("coffee", kinds: [:]))
        #expect(MerchantMatch.inName("peets", peets) && MerchantMatch.inName("Shell", shell) && !MerchantMatch.inName("shell", shack))
        #expect(PhraseMatch(byName: true).certain && PhraseMatch(reviewed: true).certain && !PhraseMatch().certain)
    }

    @Test func modelAnswersMapBackToTheMerchantsAsked() {
        let batch = [candidate("Starbucks", "FOOD_AND_DRINK_COFFEE"), candidate("Peet's Coffee"), candidate("Shell")]
        #expect(MerchantMatch.numberedList(batch) == "1. Starbucks - food and drink: coffee\n2. Peet's Coffee\n3. Shell")
        #expect(MerchantMatch.numberedList(batch, kinds: [batch[0].key: "coffee shop"])
                == "1. Starbucks (coffee shop) - food and drink: coffee\n2. Peet's Coffee\n3. Shell")
        #expect(MerchantMatch.pick(named: "Starbucks (coffee shop)", in: batch) == batch[0])
        #expect(MerchantMatch.pick(named: "Starbucks", in: batch) == batch[0])
        #expect(MerchantMatch.pick(named: "2. Peet's Coffee", in: batch) == batch[1])
        #expect(MerchantMatch.pick(named: "starbucks - food and drink: coffee", in: batch) == batch[0])
        #expect(MerchantMatch.pick(named: "Dunkin", in: batch) == nil)
        #expect(MerchantMatch.pick(number: 1, in: batch) == batch[0] && MerchantMatch.pick(number: 3, in: batch) == batch[2])
        for n in [0, 4, -1, Int.min, Int.max] { #expect(MerchantMatch.pick(number: n, in: batch) == nil) }
        #expect(MerchantMatch.pick(number: 1, in: [MerchantCandidate]()) == nil)
    }

    @Test func storeNamesReadAsAt() {
        #expect(MerchantMatch.namesStore("starbucks", [candidate("Starbucks"), candidate("STARBUCKS STORE 0881")]))
        #expect(!MerchantMatch.namesStore("coffee", [candidate("Starbucks")]))
    }
}

@Suite struct PeriodWordsTests {
    let today = DayKey(2026, 12, 7)

    @Test func periodsComeFromTheQuestion() {
        #expect(QueryParser.period(in: "How much did I spend on coffee last month?", today: today) == .lastMonth)
        #expect(QueryParser.period(in: "coffee this past month", today: today) == .lastDays(30))
        #expect(QueryParser.period(in: "What about Starbucks?", today: today) == nil)
        #expect(QueryParser.period(in: "dining in October", today: today) == .month(MonthKey(year: 2026, month: 10)))
        #expect(QueryParser.period(in: "coffee in October vs November", today: today) == nil)
    }

    @Test func lastMonthIsTheWholePreviousMonth() {
        let r = QueryPeriod.lastMonth.range(today: today)!
        #expect(r.start == DayKey(2026, 11, 1) && r.end == DayKey(2026, 11, 30))
        #expect(QueryPeriod.lastMonth.phrase(today: today) == "in November")
        #expect(r.shortLabel(today: today) == "Nov 1–30")
    }

    @Test func periodWords() {
        #expect(QueryPeriod.lastDays(30).phrase(today: today) == "in the last 30 days")
        #expect(QueryPeriod.lastDays(30).range(today: today)!.shortLabel(today: today) == "Nov 8 – Dec 7")
        #expect(QueryPeriod.month(MonthKey(year: 2025, month: 3)).phrase(today: today) == "in March 2025")
        #expect(DayRange(DayKey(2025, 12, 20), DayKey(2026, 1, 4)).shortLabel(today: today) == "Dec 20, 2025 – Jan 4")
        #expect(DayRange(today, today).shortLabel(today: today) == "Dec 7")
    }

    @Test func rangesReadAsPlainWords() {
        #expect(DayRange(DayKey(2026, 12, 1), today).phrase(today: today) == "this month")
        #expect(DayRange(DayKey(2026, 11, 1), DayKey(2026, 11, 30)).phrase(today: today) == "in November")
        #expect(DayRange(DayKey(2025, 3, 1), DayKey(2025, 3, 31)).phrase(today: today) == "in March 2025")
        #expect(DayRange(DayKey(2026, 1, 1), today).phrase(today: today) == "this year")
        #expect(DayRange(DayKey(2025, 1, 1), DayKey(2025, 12, 31)).phrase(today: today) == "in 2025")
        #expect(DayRange(DayKey(2026, 11, 8), today).phrase(today: today) == "in the last 30 days")
        #expect(DayRange(DayKey(2026, 11, 3), DayKey(2026, 11, 20)).phrase(today: today) == "from Nov 3 to Nov 20")
        #expect(DayRange(today, today).phrase(today: today) == "today")
    }
}

@Suite struct AnswerCheckTests {
    @Test func exactArithmeticOfKnownFiguresIsSupportedWhenAsked() {
        let question = AnswerCheck.amounts(in: "Can I afford a $600 couch?")
        #expect(AnswerCheck.unsupported(in: "That leaves $187.72.", pairs: [78_772] + question).isEmpty)
        #expect(AnswerCheck.unsupported(in: "Together $26.48.", pairs: [1_549, 1_099]).isEmpty)
        // An invented round sum, and one a cent off.
        #expect(AnswerCheck.unsupported(in: "That is $26.", pairs: [1_549, 1_099]) == [2_600])
        #expect(AnswerCheck.unsupported(in: "That is $26.00.", pairs: [1_549, 1_099]) == [2_600])
        #expect(AnswerCheck.unsupported(in: "That leaves $187.73.", pairs: [78_772] + question) == [18_773])
        // A pair needs two different entries: twice one figure is not supported by one entry.
        #expect(AnswerCheck.unsupported(in: "Double is $31.00.", pairs: [1_550]) == [3_100])
        #expect(AnswerCheck.unsupported(in: "Double is $31.00.", pairs: [1_550, 1_550]).isEmpty)
        // Signs are dropped, as for a single figure.
        #expect(AnswerCheck.unsupported(in: "That is $26.48.", pairs: [-1_549, 1_099]).isEmpty)
        // The question's own amount, written to the cent.
        #expect(AnswerCheck.unsupported(in: "Your $90.00 budget.", pairs: AnswerCheck.amounts(in: "Am I under my $90 budget?")).isEmpty)
        // Earlier figures count for direct matches only; arithmetic draws on this question's figures.
        #expect(AnswerCheck.unsupported(in: "Together $26.48.", known: [1_549, 1_099], pairs: []) == [2_648])
        #expect(AnswerCheck.unsupported(in: "Together $26.48.", known: [1_549], pairs: [1_099]) == [2_648])
        #expect(AnswerCheck.unsupported(in: "Together $26.48.", known: [1_549], pairs: [1_099, 1_549]).isEmpty)
        #expect(AnswerCheck.unsupported(in: "That is $15.49.", known: [1_549], pairs: [1_099]).isEmpty)
        // Without arithmetic, today's rule holds.
        #expect(AnswerCheck.unsupported(in: "That leaves $187.72.", known: [78_772, 60_000]) == [18_772])
    }

    @Test func readsDollarAmountsAsWritten() {
        #expect(AnswerCheck.amounts(in: "You spent $1,472.38 on dining, $34.80 on coffee and $5 on tea.") == [147_238, 3_480, 500])
        #expect(AnswerCheck.amounts(in: "Net worth is $111K, up from $1.2M?") == [11_100_000, 120_000_000])
        #expect(AnswerCheck.amounts(in: "No money here, 30 purchases.") == [])
    }

    @Test func roundedFiguresCountAsTheSameNumber() {
        let known: [Cents] = [27_280, 11_123_456]
        #expect(AnswerCheck.unsupported(in: "You spent $272.80 on coffee.", known: known).isEmpty)
        #expect(AnswerCheck.unsupported(in: "About $273 on coffee.", known: known).isEmpty)
        #expect(AnswerCheck.unsupported(in: "Net worth is $111K.", known: known).isEmpty)
        #expect(AnswerCheck.unsupported(in: "You spent $34.80 on coffee.", known: known) == [3_480])
        #expect(AnswerCheck.unsupported(in: "You spent $300 on coffee.", known: known) == [30_000])
        #expect(AnswerCheck.mentions("You spent $272.80.", 27_280))
        #expect(!AnswerCheck.mentions("You spent $272.80.", 3_480))
    }
}
