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

    // MARK: Rejections

    @Test func rejectThenFind() throws {
        var w = LearnedWordings()
        let kind = try #require(QuestionKind.named("spendOn"))
        let other = try #require(QuestionKind.named("spendTotal"))
        #expect(!w.isRejected("How much on coffee?", kind: kind))
        w.reject("How much on coffee?", kind: kind, at: t0)
        #expect(w.isRejected("how much on coffee", kind: kind))
        #expect(!w.isRejected("how much on coffee", kind: other))
        #expect(!w.isRejected("something else", kind: kind))
        // Rejecting is not learning.
        #expect(w.entries.isEmpty)
    }

    @Test func rejectionsMergeAsAUnionAndRoundTrip() throws {
        let kind = try #require(QuestionKind.named("spendOn"))
        let other = try #require(QuestionKind.named("spendTotal"))
        var a = LearnedWordings(), b = LearnedWordings()
        a.reject("x y", kind: kind, at: t0)
        b.reject("x y", kind: other, at: t1)
        b.reject("z", kind: kind, at: t0)
        var ab = a, ba = b
        ab.merge(b)
        ba.merge(a)
        #expect(ab == ba)
        #expect(ab.isRejected("x y", kind: kind) && ab.isRejected("x y", kind: other) && ab.isRejected("z", kind: kind))
        #expect(try JSONDecoder().decode(LearnedWordings.self, from: JSONEncoder().encode(ab)) == ab)
    }

    /// Data saved before rejections existed still reads, and a file without any still encodes as it did.
    @Test func oldDataWithoutRejectionsDecodes() throws {
        let kind = try #require(QuestionKind.named("spendOn"))
        let json = #"{"entries":{"how much":{"kindID":"spendOn","learned":1000,"uses":2}}}"#
        let old = try JSONDecoder().decode(LearnedWordings.self, from: Data(json.utf8))
        #expect(old.entries.count == 1 && !old.isRejected("how much", kind: kind))
        let conversations = try JSONDecoder().decode(AskConversations.self, from: Data(#"{"all":[],"learned":\#(json)}"#.utf8))
        #expect(conversations.learned == old)
    }

    /// "Forget learned wordings" is offered, and the store re-saves, while anything is held: rejections alone count.
    /// (`AskChatStore.forgetWordings()` and `wipe()` are app-only; they set `LearnedWordings()` and are not reachable here.)
    @Test func rejectionsAloneAreSomethingToForget() throws {
        let kind = try #require(QuestionKind.named("spendOn"))
        var learned = LearnedWordings()
        #expect(learned.isEmpty)
        learned.reject("x", kind: kind, at: t0)
        #expect(!learned.isEmpty && learned.entries.isEmpty)
        #expect(learned.rejectedKinds("X!") == ["spendOn"])
        var other = LearnedWordings()
        other.learn("y", kind: kind, at: t0)
        #expect(!other.isEmpty)
        #expect(LearnedWordings().isEmpty)
    }

    @Test func theStoreRejectsOnlyWhileTheConversationIsThere() throws {
        let kind = try #require(QuestionKind.named("spendOn"))
        let id = UUID()
        var data = AskConversations()
        data.append(AskChatMessage(from: .person, at: t0, text: "hi", turn: "person"), to: id)
        data.reject("x", kind: kind, in: id, at: t1)
        #expect(data.learned.isRejected("x", kind: kind))
        data.delete(id, at: t1)
        data.reject("y", kind: kind, in: id, at: t1)
        #expect(!data.learned.isRejected("y", kind: kind))
    }
}
