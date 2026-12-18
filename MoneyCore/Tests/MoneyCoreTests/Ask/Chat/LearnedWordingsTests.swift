import Testing
import Foundation
@testable import MoneyCore

@Suite struct LearnedWordingsTests {
    let t0 = Date(timeIntervalSince1970: 1_000)
    let t1 = Date(timeIntervalSince1970: 2_000)

    @Test func keyIgnoresCaseSpacesAndEndPunctuation() {
        #expect(LearnedWordings.key("  How MUCH did I spend,   on coffee?! ") == "how much did i spend on coffee")
        #expect(LearnedWordings.key("Over $5.50 at Joe's.") == "over $5.50 at joe's")
    }

    /// iPhone smart punctuation and a Mac's typing are the same wording.
    @Test func curlyAndStraightApostrophesAreOneKey() {
        #expect(LearnedWordings.key("what\u{2019}s my balance") == LearnedWordings.key("what's my balance"))
        #expect(LearnedWordings.key("joe\u{2018}s coffee") == LearnedWordings.key("joe's coffee"))
    }

    @Test func learnThenFind() throws {
        var w = LearnedWordings()
        let kind = try #require(QuestionKind.named("spendOn"))
        w.learn("How much on coffee?", kind: kind, at: t0)
        #expect(w.kind(for: "how much on coffee")?.id == "spendOn")
        #expect(w.kind(for: "something else") == nil)
        #expect(w.entries.values.first?.uses == 1)
        w.learn("how much on coffee", kind: kind, at: t1)
        let e = try #require(w.entries.values.first)
        #expect(e.uses == 2 && e.learned == t1)
    }

    @Test func laterLearningWins() {
        var a = LearnedWordings(entries: ["x": .init(kindID: "spendOn", learned: t0, uses: 1)])
        let b = LearnedWordings(entries: ["x": .init(kindID: "other", learned: t1, uses: 3), "y": .init(kindID: "spendOn", learned: t0, uses: 1)])
        a.merge(b)
        #expect(a.entries["x"]?.kindID == "other")
        #expect(a.entries["y"] != nil)
        // Tie on learned: larger uses wins, then larger kindID.
        var c = LearnedWordings(entries: ["x": .init(kindID: "a", learned: t0, uses: 1)])
        c.merge(LearnedWordings(entries: ["x": .init(kindID: "b", learned: t0, uses: 2)]))
        #expect(c.entries["x"]?.kindID == "b")
        var d = LearnedWordings(entries: ["x": .init(kindID: "a", learned: t0, uses: 1)])
        d.merge(LearnedWordings(entries: ["x": .init(kindID: "b", learned: t0, uses: 1)]))
        #expect(d.entries["x"]?.kindID == "b")
    }

    @Test func mergeIsTheSameEitherWay() {
        func e(_ k: String, _ t: Date, _ u: Int) -> LearnedWordings {
            LearnedWordings(entries: ["x": .init(kindID: k, learned: t, uses: u)])
        }
        let pairs: [(LearnedWordings, LearnedWordings)] = [
            (e("a", t0, 1), e("b", t0, 1)),
            (e("a", t0, 1), e("a", t0, 3)),
            (e("a", t0, 5), e("b", t1, 1)),
        ]
        for (a, b) in pairs {
            var ab = a; ab.merge(b)
            var ba = b; ba.merge(a)
            #expect(ab == ba)
        }
    }

    @Test func unknownKindIDIsIgnored() {
        let w = LearnedWordings(entries: ["gone": .init(kindID: "noSuchKind", learned: t0, uses: 1)])
        #expect(w.kind(for: "gone") == nil)
    }

    @Test func roundTripsAsJSON() throws {
        var w = LearnedWordings()
        w.learn("a b", kind: try #require(QuestionKind.named("spendOn")), at: t0)
        let back = try JSONDecoder().decode(LearnedWordings.self, from: JSONEncoder().encode(w))
        #expect(back == w)
    }

    /// A file written before a field was added still reads: the field takes its default.
    @Test func decodesWithMissingFields() throws {
        let none = try JSONDecoder().decode(LearnedWordings.self, from: Data("{}".utf8))
        #expect(none == LearnedWordings())
        let json = #"{"entries":{"how much":{"kindID":"spendOn","learned":1000}}}"#
        let some = try JSONDecoder().decode(LearnedWordings.self, from: Data(json.utf8))
        #expect(some.entries["how much"]?.kindID == "spendOn" && some.entries["how much"]?.uses == 1)
        // The encoded shape is unchanged.
        let back = try JSONDecoder().decode(LearnedWordings.self, from: try JSONEncoder().encode(some))
        #expect(back == some)
        let keys = try #require(try JSONSerialization.jsonObject(with: JSONEncoder().encode(some)) as? [String: Any])
        #expect(Set(keys.keys) == ["entries"])
    }
}
