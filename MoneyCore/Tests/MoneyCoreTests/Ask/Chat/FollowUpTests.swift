import Testing
import Foundation
@testable import MoneyCore

/// `Questions.followUp`: whether a message builds on the answer above, and how. The test world's stores, bills and
/// accounts: Greenleaf Market, Corner Bean Coffee, DashDine, Fieldstone Foods; Streamflix, TuneBox; Everyday Checking,
/// Rainy Day Savings, Granite Card, Harbor Rewards.
@Suite struct FollowUpTests {
    static let floor = 0.5

    /// The reading of `above` for `kind`, then what `words` is after it.
    static func run(_ words: String, kind id: String, above: String, best: KindGuess? = nil) async throws -> (FollowUp, Reading) {
        let q = try await QuestionReadingTests.questions()
        let kind = try #require(QuestionKind.named(id))
        let r = await q.read(above, for: kind, fill: nil)
        return (await q.followUp(words, after: kind, r, best: best, floor: floor), r)
    }

    static let spend = "how much at greenleaf this month"

    static func reading(_ f: FollowUp) -> Reading? {
        switch f {
        case .followUp(let r), .confirm(let r): return r
        case .newQuestion: return nil
        }
    }

    static func isFollowUp(_ f: FollowUp) -> Bool { if case .followUp = f { return true } else { return false } }
    static func isConfirm(_ f: FollowUp) -> Bool { if case .confirm = f { return true } else { return false } }

    // MARK: Spending

    @Test func andLastMonth() async throws {
        let (f, above) = try await Self.run("and last month", kind: "spendOn", above: Self.spend)
        let r = try #require(Self.reading(f))
        #expect(Self.isFollowUp(f))
        #expect(r.period?.words == "in November" && r.period != above.period)
        #expect(r.things == above.things)
    }

    @Test func whatAboutCornerBean() async throws {
        let (f, above) = try await Self.run("what about Corner Bean?", kind: "spendOn", above: Self.spend)
        let r = try #require(Self.reading(f))
        #expect(Self.isFollowUp(f))
        #expect(r.things == [.store("Corner Bean Coffee")])
        #expect(r.period == above.period)
    }

    @Test func justGroceries() async throws {
        let (f, above) = try await Self.run("just groceries", kind: "spendOn", above: Self.spend)
        let r = try #require(Self.reading(f))
        #expect(Self.isFollowUp(f))
        #expect(r.things == [.category(CategoryID(rawValue: "groceries"))])
        #expect(r.period == above.period)
    }

    @Test func bareLastMonthAsksFirst() async throws {
        let (f, _) = try await Self.run("last month", kind: "spendOn", above: Self.spend)
        #expect(Self.isConfirm(f))
        #expect(Self.reading(f)?.period?.words == "in November")
    }

    @Test func inMarchAndForGroceriesOpeners() async throws {
        let (a, _) = try await Self.run("in march", kind: "spendTotal", above: "how much did I spend last month")
        #expect(Self.isFollowUp(a))
        #expect(Self.reading(a)?.period?.words.contains("March") == true)
        let (b, _) = try await Self.run("for groceries", kind: "spendOn", above: Self.spend)
        #expect(Self.isFollowUp(b))
        let (c, _) = try await Self.run("what if it's last month", kind: "spendOn", above: Self.spend)
        #expect(Self.isFollowUp(c))
        let (d, _) = try await Self.run("ok what about last month", kind: "spendOn", above: Self.spend)
        #expect(Self.isFollowUp(d))
    }

    @Test func harborCardOnSpendingIsNew() async throws {
        let (f, _) = try await Self.run("what about my harbor card", kind: "spendOn", above: Self.spend)
        #expect(f == .newQuestion)
    }

    @Test func ownQuestionIsNew() async throws {
        let (f, _) = try await Self.run("what's my net worth", kind: "spendOn", above: Self.spend,
                                        best: KindGuess(id: "netWorth", confidence: 0.9))
        #expect(f == .newQuestion)
    }

    /// A message of details only ("last month") has no question in it for the classifier to be sure of: it's asked
    /// first, never shown at once. A whole question of the same kind, said without an opener, is its own.
    @Test func sureClassifierDoesNotMakeBareDetailsANewQuestion() async throws {
        let (a, _) = try await Self.run("last month", kind: "spendOn", above: Self.spend, best: KindGuess(id: "spendOn", confidence: 0.9))
        #expect(Self.isConfirm(a))
        let (b, _) = try await Self.run("corner bean", kind: "spendOn", above: Self.spend, best: KindGuess(id: "spendCompare", confidence: 0.95))
        #expect(Self.isConfirm(b))
        let (c, _) = try await Self.run("how much did i spend at corner bean last month", kind: "spendOn", above: Self.spend,
                                        best: KindGuess(id: "spendOn", confidence: 0.9))
        #expect(c == .newQuestion)
    }

    @Test func belowFloorOrNoneStillFollowsUp() async throws {
        let (a, _) = try await Self.run("last month", kind: "spendOn", above: Self.spend, best: KindGuess(id: "spendTotal", confidence: 0.2))
        #expect(Self.isConfirm(a))
        let (b, _) = try await Self.run("last month", kind: "spendOn", above: Self.spend, best: KindGuess(id: "none", confidence: 0.99))
        #expect(Self.isConfirm(b))
    }

    @Test func openerBeatsAMildlyDifferentGuessButNotASureOne() async throws {
        let (a, _) = try await Self.run("and last month", kind: "spendOn", above: Self.spend, best: KindGuess(id: "spendTotal", confidence: 0.6))
        #expect(Self.isFollowUp(a))
        // A sure guess of another question on bare details is asked first, not shown at once.
        let (b, _) = try await Self.run("and last month", kind: "spendOn", above: Self.spend, best: KindGuess(id: "spendTotal", confidence: 0.85))
        #expect(Self.isConfirm(b))
        let (b2, _) = try await Self.run("and what did i spend at corner bean last month", kind: "spendOn", above: Self.spend,
                                         best: KindGuess(id: "spendTotal", confidence: 0.85))
        #expect(b2 == .newQuestion)
        let (c, _) = try await Self.run("and last month", kind: "spendOn", above: Self.spend, best: KindGuess(id: "spendOn", confidence: 0.95))
        #expect(Self.isFollowUp(c))
    }

    @Test func noDetailIsNew() async throws {
        for words in ["and?", "and", "andrew", "what about it", "hello", "and what about the thing"] {
            let (f, _) = try await Self.run(words, kind: "spendOn", above: Self.spend)
            #expect(f == .newQuestion, "\(words)")
        }
    }

    /// A question frame is filler: a whole spending question after an opener is the same change (changed from the
    /// first version, which sent it to a new question).
    @Test func aWholeQuestionAfterAnOpenerIsTheSameChange() async throws {
        let (f, above) = try await Self.run("and how much did I spend at dashdine in march", kind: "spendOn", above: Self.spend)
        let r = try #require(Self.reading(f))
        #expect(Self.isFollowUp(f))
        #expect(r.things == [.store("DashDine")] && r.period?.words.contains("March") == true && r.period != above.period)
    }

    // MARK: Words the question can't use

    @Test func wordsThatChangeTheQuestionAreNew() async throws {
        let phrases = ["and in total last month", "what about everywhere last month", "and overall last month",
                       "and the average last month", "and my budget last month", "and the biggest purchase last month",
                       "and income last month", "and compared to last month", "and excluding groceries last month",
                       "and without groceries", "and not at greenleaf", "in total last month"]
        for words in phrases {
            let (f, _) = try await Self.run(words, kind: "spendOn", above: Self.spend)
            #expect(f == .newQuestion, "\(words)")
        }
        let (g, _) = try await Self.run("and the average last month", kind: "spendOn", above: Self.spend,
                                        best: KindGuess(id: "spendAverage", confidence: 0.79))
        #expect(g == .newQuestion)
    }

    @Test func questionFramesAreFiller() async throws {
        let (a, above) = try await Self.run("and how much last month?", kind: "spendOn", above: Self.spend,
                                            best: KindGuess(id: "spendOn", confidence: 0.9))
        let r = try #require(Self.reading(a))
        #expect(Self.isFollowUp(a) && r.period?.words == "in November" && r.things == above.things)
        let (b, _) = try await Self.run("and how much at corner bean", kind: "spendOn", above: Self.spend)
        #expect(Self.isFollowUp(b) && Self.reading(b)?.things == [.store("Corner Bean Coffee")])
        let (c, _) = try await Self.run("and how much did i spend there last month", kind: "spendOn", above: Self.spend)
        let rc = try #require(Self.reading(c))
        #expect(Self.isFollowUp(c) && rc.period?.words == "in November" && rc.things == above.things)
        let (d, _) = try await Self.run("and last month too?", kind: "spendOn", above: Self.spend)
        #expect(Self.isFollowUp(d) && Self.reading(d)?.period?.words == "in November")
    }

    @Test func chainedOpenersAreAllStripped() async throws {
        let (a, _) = try await Self.run("and what about corner bean over the last three months", kind: "spendOn", above: Self.spend)
        let r = try #require(Self.reading(a))
        #expect(Self.isFollowUp(a) && r.things == [.store("Corner Bean Coffee")])
        #expect(r.period?.words == "over the last 3 months (since Oct 1)", "\(String(describing: r.period))")
    }

    @Test func detailTheQuestionHasNoBlankForIsNew() async throws {
        // A period for a balance, an amount for a spend, a bill for a balance.
        let (a, _) = try await Self.run("and last month", kind: "balance", above: "how much is in checking")
        #expect(a == .newQuestion)
        let (b, _) = try await Self.run("and $500", kind: "spendOn", above: Self.spend)
        #expect(b == .newQuestion)
        let (c, _) = try await Self.run("what about streamflix", kind: "balance", above: "how much is in checking")
        #expect(c == .newQuestion)
        let (d, _) = try await Self.run("and last month", kind: "recurringOne", above: "how much is streamflix a year")
        #expect(d == .newQuestion)
    }

    @Test func twoDetailsOneOfThemMissingIsNew() async throws {
        let (f, _) = try await Self.run("and last month at my harbor card", kind: "spendOn", above: Self.spend)
        #expect(f == .newQuestion)
    }

    @Test func twoDetailsBothFit() async throws {
        let (f, above) = try await Self.run("and corner bean last month", kind: "spendOn", above: Self.spend)
        let r = try #require(Self.reading(f))
        #expect(r.things == [.store("Corner Bean Coffee")] && r.period?.words == "in November" && r.period != above.period)
    }

    @Test func twoStoresOnAOneStoreKindIsNew() async throws {
        let (f, _) = try await Self.run("and corner bean and dashdine", kind: "spendOn", above: Self.spend)
        #expect(f == .newQuestion)
    }

    // MARK: Pairs

    @Test func oneStoreReplacesTheFirstOfAPair() async throws {
        let above = "did I spend more at greenleaf or corner bean this month"
        let (f, a) = try await Self.run("and dashdine", kind: "spendCompare", above: above)
        #expect(a.things.count == 2)
        let r = try #require(Self.reading(f))
        #expect(Self.isFollowUp(f))
        #expect(r.things == [.store("DashDine"), a.things[1]])
        #expect(r.period == a.period)
    }

    @Test func twoStoresSetBothOfAPair() async throws {
        let above = "did I spend more at greenleaf or corner bean this month"
        let (f, _) = try await Self.run("what about dashdine or fieldstone", kind: "spendCompare", above: above)
        #expect(Self.reading(f)?.things == [.store("DashDine"), .store("Fieldstone Foods")])
    }

    @Test func aPeriodOnAMonthPairIsNew() async throws {
        let (f, _) = try await Self.run("and november", kind: "monthCompare", above: "did I spend more at greenleaf in october than in september")
        #expect(f == .newQuestion)
    }

    // MARK: Months

    @Test func monthsToAverage() async throws {
        let above = "what do I spend on groceries in a typical month over the last 6 months"
        let (f, a) = try await Self.run("and over the last 3 months", kind: "spendAverage", above: above)
        let r = try #require(Self.reading(f))
        #expect(r.overMonths == 3 && a.overMonths == 6 && r.things == a.things)
        // A single named month isn't a number of months to average.
        let (g, _) = try await Self.run("and last month", kind: "spendAverage", above: above)
        #expect(g == .newQuestion)
    }

    // MARK: Accounts, bills, amounts

    @Test func andSavings() async throws {
        let (f, _) = try await Self.run("and savings", kind: "balance", above: "how much is in checking")
        let r = try #require(Self.reading(f))
        #expect(Self.isFollowUp(f))
        #expect(r.accounts.map(\.label) == ["Rainy Day Savings"], "\(r.accounts)")
    }

    @Test func whatAboutMyHarborCardOnABalance() async throws {
        let (f, _) = try await Self.run("what about my harbor card", kind: "balance", above: "how much is in checking")
        #expect(Self.reading(f)?.accounts.map(\.label) == ["Harbor Rewards"])
    }

    @Test func aCardOnACardPayment() async throws {
        let (f, _) = try await Self.run("what about harbor", kind: "cardPayment", above: "when is my granite card payment due")
        #expect(Self.reading(f)?.cards == ["Harbor Rewards"])
    }

    @Test func whatAboutTuneBox() async throws {
        let (f, _) = try await Self.run("what about tunebox", kind: "recurringOne", above: "how much is streamflix a year")
        let r = try #require(Self.reading(f))
        #expect(Self.isFollowUp(f))
        #expect(r.streams.map(\.merchant) == ["TuneBox"])
    }

    @Test func aBillNamedOnSpendingIsTheStore() async throws {
        // Streamflix is a place the person pays and a bill: spending has a blank for the place only.
        let (f, _) = try await Self.run("what about streamflix", kind: "spendOn", above: Self.spend)
        #expect(Self.reading(f)?.things == [.store("Streamflix")])
    }

    @Test func anAmountOnBigPurchases() async throws {
        let (f, a) = try await Self.run("and over $500", kind: "bigPurchases", above: "any purchases over $200 this month")
        let r = try #require(Self.reading(f))
        #expect(a.amount == 20_000 && r.amount == 50_000 && r.period == a.period)
    }

    // MARK: The way people shorten it

    /// "The month before" is read against the question above, not against today.
    @Test func theMonthBeforeStepsBackFromTheQuestionAbove() async throws {
        let (a, _) = try await Self.run("and the month before", kind: "spendOn", above: "how much at greenleaf last month")
        #expect(Self.isFollowUp(a) && Self.reading(a)?.period?.words == "in October", "\(String(describing: Self.reading(a)?.period))")
        let (b, _) = try await Self.run("the month before that", kind: "spendOn", above: "how much at greenleaf in october")
        #expect(Self.isConfirm(b) && Self.reading(b)?.period?.words == "in September", "\(String(describing: Self.reading(b)?.period))")
        // With no period above, a kind that starts from this month steps back from it; one that starts from this month
        // and this year (spending on a place) has no month to step back from.
        let (c, _) = try await Self.run("the one before", kind: "spendTotal", above: "how much did I spend")
        #expect(Self.reading(c)?.period?.words == "in November", "\(String(describing: Self.reading(c)?.period))")
        let (c2, _) = try await Self.run("and the one before", kind: "spendOn", above: "how much at greenleaf")
        #expect(c2 == .newQuestion)
        // A blank the question doesn't have.
        let (d, _) = try await Self.run("and the month before", kind: "balance", above: "how much is in checking")
        #expect(d == .newQuestion)
    }

    @Test func nowIsThisMonthAndTheWholeYearIsThisYear() async throws {
        let (a, _) = try await Self.run("and now?", kind: "spendOn", above: "how much at greenleaf last month")
        #expect(Self.isFollowUp(a) && Self.reading(a)?.period?.words == "this month", "\(String(describing: Self.reading(a)?.period))")
        let (b, _) = try await Self.run("how about the whole year so far", kind: "spendOn", above: Self.spend)
        #expect(Self.isFollowUp(b) && Self.reading(b)?.period?.words == "this year", "\(String(describing: Self.reading(b)?.period))")
        let (c, _) = try await Self.run("what about all of last month", kind: "spendOn", above: Self.spend)
        #expect(Self.isFollowUp(c) && Self.reading(c)?.period?.words == "in November")
    }

    @Test func aBareNumberIsDaysMonthsOrMoney() async throws {
        let (a, _) = try await Self.run("and the next 30", kind: "upcoming", above: "what's due in the next 7 days")
        #expect(Self.isFollowUp(a) && Self.reading(a)?.days == 30)
        let (b, _) = try await Self.run("14?", kind: "upcoming", above: "what's due in the next 7 days")
        #expect(Self.isConfirm(b) && Self.reading(b)?.days == 14)
        let above = "what do I spend on groceries in a typical month over the last 6 months"
        let (c, _) = try await Self.run("and 3?", kind: "spendAverage", above: above)
        #expect(Self.isFollowUp(c) && Self.reading(c)?.overMonths == 3)
        let (d, _) = try await Self.run("and a year", kind: "spendAverage", above: above)
        #expect(Self.reading(d)?.overMonths == 12)
        let (e, _) = try await Self.run("over 300", kind: "bigPurchases", above: "any purchases over $200 this month")
        #expect(Self.isConfirm(e) && Self.reading(e)?.amount == 30_000)
        // A number the question has no blank for.
        let (f, _) = try await Self.run("and 3", kind: "balance", above: "how much is in checking")
        #expect(f == .newQuestion)
    }

    /// "30 days" in "groceries for the last 30 days" is a period, not a sum of money.
    @Test func daysAreNotAnAmount() async throws {
        let (f, above) = try await Self.run("groceries for the last 30 days", kind: "spendOn", above: Self.spend)
        let r = try #require(Self.reading(f))
        #expect(Self.isConfirm(f) && r.period != above.period && r.things == [.category(CategoryID(rawValue: "groceries"))])
    }

    @Test func versusAndThanChooseWhichOfAPair() async throws {
        let above = "did I spend more at greenleaf or corner bean this month"
        let (a, _) = try await Self.run("what about dashdine vs fieldstone", kind: "spendCompare", above: above)
        #expect(Self.reading(a)?.things == [.store("DashDine"), .store("Fieldstone Foods")])
        let (b, _) = try await Self.run("and than fieldstone", kind: "spendCompare", above: above)
        #expect(Self.reading(b)?.things == [.store("Greenleaf Market"), .store("Fieldstone Foods")], "\(String(describing: Self.reading(b)?.things))")
        let (c, _) = try await Self.run("and versus savings", kind: "balanceCompare", above: "how much more is in checking than my harbor card")
        #expect(Self.reading(c)?.accounts.map(\.label) == ["Checking", "Rainy Day Savings"], "\(String(describing: Self.reading(c)?.accounts))")
    }

    @Test func twoMonthsReplaceAMonthPair() async throws {
        let above = "did I spend more at greenleaf in october than in september"
        let (f, a) = try await Self.run("and august versus july", kind: "monthCompare", above: above)
        let r = try #require(Self.reading(f))
        #expect(Self.isFollowUp(f) && r.months.count == 2 && r.months != a.months && r.things == a.things, "\(r.months)")
    }

    @Test func theOneWordAndTheKindOfThing() async throws {
        let (a, _) = try await Self.run("the savings one", kind: "balance", above: "how much is in checking")
        #expect(Self.isConfirm(a) && Self.reading(a)?.accounts.map(\.label) == ["Rainy Day Savings"])
        let (b, _) = try await Self.run("and the harbor one", kind: "cardPayment", above: "when is my granite card payment due")
        #expect(Self.reading(b)?.cards == ["Harbor Rewards"])
        let (c, _) = try await Self.run("what about the groceries category", kind: "spendOn", above: "how much at greenleaf last month")
        #expect(Self.reading(c)?.things == [.category(CategoryID(rawValue: "groceries"))])
        let (d, _) = try await Self.run("the tunebox one", kind: "recurringOne", above: "how much is streamflix a year")
        #expect(Self.reading(d)?.streams.map(\.merchant) == ["TuneBox"])
    }

    @Test func aCardOnAPaymentReplacesWhatIsPaid() async throws {
        let above = "what would be left in checking after paying the granite card"
        let (f, a) = try await Self.run("what about harbor rewards", kind: "payFrom", above: above)
        let r = try #require(Self.reading(f))
        #expect(Self.isFollowUp(f) && r.cards == ["Harbor Rewards"] && a.cards == ["Granite Card"], "\(r.cards)")
        let (g, _) = try await Self.run("and from savings", kind: "payFrom", above: above)
        #expect(Self.reading(g)?.accounts.contains { $0.label == "Rainy Day Savings" } == true)
    }

    @Test func totalAfterAnAccountIsFiller() async throws {
        let (f, _) = try await Self.run("what about my savings in total", kind: "balance", above: "how much is in checking")
        #expect(Self.reading(f)?.accounts.map(\.label) == ["Rainy Day Savings"])
        // Without an account named, "in total" still changes the question.
        let (g, _) = try await Self.run("and in total last month", kind: "spendOn", above: Self.spend)
        #expect(g == .newQuestion)
    }

    // MARK: Fix round 1

    /// A week, a day or several months above are not a month: "the one before" is not read as the month before.
    @Test func theOneBeforeIsOnlyAWholeMonthBack() async throws {
        for above in ["how much did I spend last week", "how much did I spend yesterday", "how much did I spend over the last 3 months",
                      "how much did I spend this week"] {
            for words in ["and the one before", "and the month before", "the one before"] {
                let (f, _) = try await Self.run(words, kind: "spendTotal", above: above)
                #expect(!Self.isFollowUp(f), "\(above) | \(words)")
                #expect(Self.reading(f)?.period?.words.contains("October") != true && Self.reading(f)?.period?.words.contains("November") != true,
                        "\(above) | \(words)")
            }
        }
    }

    @Test func aBareBeforeOrEarlierIsAskedFirst() async throws {
        let (a, _) = try await Self.run("and earlier", kind: "spendTotal", above: "how much did I spend last month")
        #expect(Self.isConfirm(a) && Self.reading(a)?.period?.words == "in October")
        let (b, _) = try await Self.run("and before", kind: "spendTotal", above: "how much did I spend last month")
        #expect(Self.isConfirm(b))
    }

    @Test func theOneAndYearsAreNotNumbers() async throws {
        let (a, _) = try await Self.run("and the one", kind: "upcoming", above: "what's due in the next 7 days")
        #expect(a == .newQuestion)
        // A year is a period (the amount stays), never money.
        let (b, above) = try await Self.run("and 2024", kind: "bigPurchases", above: "any purchases over $200 this month")
        #expect(Self.reading(b)?.amount == above.amount && Self.reading(b)?.period?.words == "in 2024")
        let (c, _) = try await Self.run("and 2024", kind: "upcoming", above: "what's due in the next 7 days")
        #expect(c == .newQuestion)
        let (d, _) = try await Self.run("and 400", kind: "upcoming", above: "what's due in the next 7 days")
        #expect(d == .newQuestion)
        let (e, _) = try await Self.run("and 21", kind: "upcoming", above: "what's due in the next 7 days")
        #expect(Self.reading(e)?.days == 21)
    }

    @Test func thisWholeYearIsThisYear() async throws {
        let (a, _) = try await Self.run("and this whole year", kind: "spendOn", above: Self.spend)
        #expect(Self.reading(a)?.period?.words == "this year", "\(String(describing: Self.reading(a)?.period))")
    }

    // MARK: Final review

    /// In January "this year so far" is the same days as "this month": the month before is not December.
    @Test func inJanuaryAYearToDateIsNotAMonth() async throws {
        let base = try await AskWorld.insights()
        let jan = Insights(ledger: base.ledger, netWorthDays: base.netWorthDays, today: DayKey(2027, 1, 15))
        let q = Questions(data: AskData(insights: jan))
        let kind = try #require(QuestionKind.named("spendTotal"))
        for above in ["how much did I spend this year", "how much did I spend year to date", "how much did I spend ytd"] {
            let r = await q.read(above, for: kind, fill: nil)
            let f = await q.followUp("and the one before", after: kind, r, best: nil, floor: Self.floor)
            #expect(f == .newQuestion, "\(above): \(f)")
        }
        // A month still steps back.
        let month = await q.read("how much did I spend this month", for: kind, fill: nil)
        let back = await q.followUp("and the month before", after: kind, month, best: nil, floor: Self.floor)
        #expect(Self.reading(back)?.period?.words.contains("December") == true, "\(back)")
    }

    /// A number the words carry that the question can't use ("over 500") is not a follow-up with the number dropped.
    @Test func aLeftOverNumberIsANewQuestion() async throws {
        let (a, _) = try await Self.run("and over 500 last month", kind: "spendOn", above: Self.spend)
        #expect(a == .newQuestion, "\(a)")
        let (b, _) = try await Self.run("and 25 last month", kind: "spendOn", above: Self.spend)
        #expect(b == .newQuestion, "\(b)")
        // A year, a day beside a month name and a count before a time unit still pass.
        let (c, _) = try await Self.run("and in march 2025", kind: "spendOn", above: Self.spend)
        #expect(Self.reading(c) != nil, "\(c)")
        let (d, _) = try await Self.run("and the last 30 days", kind: "spendOn", above: Self.spend)
        #expect(Self.reading(d) != nil, "\(d)")
        // Where the question has a blank for money, a number after "over" is that money, and the follow-up carries it.
        let (e, _) = try await Self.run("what about over 300 in October?", kind: "bigPurchases", above: "any purchases over $100 in november")
        let r = try #require(Self.reading(e), "\(e)")
        #expect(Self.isFollowUp(e) && r.amount == 30_000 && r.period?.words == "in October")
    }
}
