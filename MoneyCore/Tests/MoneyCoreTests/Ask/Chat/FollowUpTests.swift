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

    @Test func ownQuestionOfTheSameKindIsNewWithoutAnOpener() async throws {
        let (f, _) = try await Self.run("last month", kind: "spendOn", above: Self.spend, best: KindGuess(id: "spendOn", confidence: 0.9))
        #expect(f == .newQuestion)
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
        let (b, _) = try await Self.run("and last month", kind: "spendOn", above: Self.spend, best: KindGuess(id: "spendTotal", confidence: 0.85))
        #expect(b == .newQuestion)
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
        #expect(r.period?.words == "over the last 3 months", "\(String(describing: r.period))")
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
}
