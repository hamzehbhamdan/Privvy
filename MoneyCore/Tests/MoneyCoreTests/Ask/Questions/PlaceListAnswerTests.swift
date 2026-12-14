import Testing
import Foundation
@testable import MoneyCore

@Suite struct PlaceListAnswerTests {
    /// A matcher that counts the keys it is given, as the person's list (`reviewed`) or the model's picks.
    struct Fixed: MerchantMatching {
        var counted: Set<String>
        var reviewed: Bool
        var byModel = false
        func merchants(for phrase: String, capitalized: Bool, among candidates: [MerchantCandidate],
                       history: [MerchantCandidate], engine: AIEngine) async -> PhraseMatch {
            PhraseMatch(counted: counted, reviewed: reviewed, byModel: byModel)
        }
    }

    static let november = DayRange(DayKey(2026, 11, 1), DayKey(2026, 11, 30))
    static let coffee = Thing.list(phrase: "coffee", title: "Coffee")

    /// Two merchants with spending in November, biggest first.
    static func twoPlaces(_ insights: Insights) -> [MerchantCandidate] {
        Array(insights.summary.merchantCandidates(in: november).filter { $0.cents > 0 }.sorted { $0.cents > $1.cents }.prefix(2))
    }

    static func questions(counting keys: Set<String>, reviewed: Bool, byModel: Bool = true,
                          saved: [(phrase: String, title: String)] = []) async throws -> Questions {
        let ins = try await AskWorld.insights()
        return Questions(data: AskData(insights: ins, matcher: Fixed(counted: keys, reviewed: reviewed, byModel: byModel)), savedLists: saved)
    }

    @Test func answerNamesEveryPlaceAndUnticksExactly() async throws {
        let ins = try await AskWorld.insights()
        let two = Self.twoPlaces(ins)
        try #require(two.count == 2)
        let kind = try #require(QuestionKind.named("spendOn"))
        var r = Reading()
        r.things = [Self.coffee]
        r.period = Period(range: Self.november, words: "in November")

        let both = try await Self.questions(counting: Set(two.map(\.key)), reviewed: false)
        let a = try #require(await both.answer(kind, r))
        let total = ins.summary.spending(on: .phrase("coffee"), in: Self.november, merchants: Set(two.map(\.key))).cents
        #expect(a.figures.first == total)
        #expect(a.text.contains(MoneyFormat.string(total)))
        #expect(a.places.count == 1)
        let places = try #require(a.places.first)
        #expect(places.places.count == 2)
        #expect(places.title == "Coffee")
        #expect(!places.checked)
        #expect(!places.review.reviewed)
        #expect(places.review.phrase == "coffee")
        for p in two { #expect(a.text.contains(p.name), "names \(p.name)") }
        #expect(a.text.contains("These places were picked by AI. Check places to change them."))
        for p in two { #expect(a.figures.contains(p.cents)) }

        // One fewer place: the figure falls by exactly that place's November spending.
        let one = try await Self.questions(counting: [two[0].key], reviewed: false)
        let b = try #require(await one.answer(kind, r))
        #expect(b.figures.first == total - two[1].cents)
        #expect(b.places.first?.places.count == 1)
        #expect(!b.text.contains(two[1].name))
    }

    @Test func aSavedListIsExactlyTheirsAndDropsTheAILine() async throws {
        let ins = try await AskWorld.insights()
        let two = Self.twoPlaces(ins)
        let kind = try #require(QuestionKind.named("spendOn"))
        var r = Reading()
        r.things = [Self.coffee]
        r.period = Period(range: Self.november, words: "in November")
        let qs = try await Self.questions(counting: Set(two.map(\.key)), reviewed: true)
        let a = try #require(await qs.answer(kind, r))
        #expect(a.places.first?.checked == true)
        #expect(a.places.first?.review.reviewed == true)
        #expect(!a.text.contains("picked by AI"))
        #expect(a.text.contains(two[0].name))
    }

    @Test func moreThanFivePlacesNameFiveThenCountTheRest() async throws {
        let ins = try await AskWorld.insights()
        let many = ins.summary.merchantCandidates(in: nil).filter { $0.cents > 0 }
        try #require(many.count >= 7)
        let kind = try #require(QuestionKind.named("spendOn"))
        var r = Reading()
        r.things = [Self.coffee]
        r.period = Period(range: DayRange(DayKey(2020, 1, 1), AskWorld.today), words: "over all time")
        let qs = try await Self.questions(counting: Set(many.map(\.key)), reviewed: false)
        let a = try #require(await qs.answer(kind, r))
        let n = try #require(a.places.first).places.count
        #expect(n >= 7)
        #expect(a.text.contains("\(n - 5) more places"))
    }

    /// spendCompare by two lists: one entry for each, in the sentence's order, so each can be checked.
    @Test func twoListsGiveTwoPlacesInSentenceOrder() async throws {
        let ins = try await AskWorld.insights()
        let two = Self.twoPlaces(ins)
        try #require(two.count == 2)
        let kind = try #require(QuestionKind.named("spendCompare"))
        let tea = Thing.list(phrase: "tea", title: "Tea")
        var r = Reading()
        r.things = [tea, Self.coffee]
        r.period = Period(range: Self.november, words: "in November")
        let qs = try await Self.questions(counting: Set(two.map(\.key)), reviewed: false)
        let a = try #require(await qs.answer(kind, r))
        #expect(a.places.map(\.title) == ["Tea", "Coffee"])
        #expect(a.places.map(\.review.phrase) == ["tea", "coffee"])
        #expect(a.places.allSatisfy { $0.places.count == 2 && !$0.checked })

        // The other way round, the other order.
        r.things = [Self.coffee, tea]
        let b = try #require(await qs.answer(kind, r))
        #expect(b.places.map(\.title) == ["Coffee", "Tea"])
        // One list: one entry; none: none.
        let spendOn = try #require(QuestionKind.named("spendOn"))
        r.things = [Self.coffee]
        #expect(try #require(await qs.answer(spendOn, r)).places.count == 1)
        r.things = [.store(two[0].name)]
        #expect(try #require(await qs.answer(spendOn, r)).places.isEmpty)
    }

    @Test func savedListsAreReadFromWords() async throws {
        let ins = try await AskWorld.insights()
        let kind = try #require(QuestionKind.named("spendOn"))
        let words = "how much did I spend on coffee in November"
        let withList = Questions(data: AskData(insights: ins), savedLists: [("coffee", "Coffee")])
        let r = await withList.read(words, for: kind, fill: nil)
        #expect(r.things == [.list(phrase: "coffee", title: "Coffee")])
        let without = Questions(data: AskData(insights: ins))
        let r2 = await without.read(words, for: kind, fill: nil)
        #expect(!r2.things.contains { if case .list = $0 { return true } else { return false } })
    }

    @Test func theThingListEndsWithYourListsThenNewList() async throws {
        let ins = try await AskWorld.insights()
        let qs = Questions(data: AskData(insights: ins), savedLists: [("tea", "Tea"), ("coffee", "Coffee")])
        let spendOn = try #require(QuestionKind.named("spendOn"))
        let opts = qs.options(for: .thing, in: spendOn, Reading())
        #expect(opts.last == .newList)
        let tail = Array(opts.suffix(3))
        #expect(tail == [.thing(.list(phrase: "coffee", title: "Coffee")), .thing(.list(phrase: "tea", title: "Tea")), .newList])
        let budget = try #require(QuestionKind.named("budgetCategory"))
        let b = qs.options(for: .thing, in: budget, Reading())
        #expect(!b.contains(.newList))
        // New list… never changes a reading by itself.
        var r = Reading()
        r.things = [.category(CategoryID(rawValue: "dining"))]
        #expect(qs.setting(r, .thing, to: .newList, in: spendOn) == r)
    }

    @Test func theAILineShowsOnlyUntilTheListIsSaved() async throws {
        let ins = try await AskWorld.insights()
        let two = Self.twoPlaces(ins)
        let kind = try #require(QuestionKind.named("purchaseCount"))
        var r = Reading()
        r.things = [Self.coffee]
        r.period = Period(range: Self.november, words: "in November")
        let unsaved = try await Self.questions(counting: Set(two.map(\.key)), reviewed: false)
        let saved = try await Self.questions(counting: Set(two.map(\.key)), reviewed: true)
        #expect(try #require(await unsaved.answer(kind, r)).text.contains("picked by AI"))
        #expect(!(try #require(await saved.answer(kind, r)).text.contains("picked by AI")))
    }
}
