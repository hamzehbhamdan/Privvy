import Testing
import Foundation
@testable import MoneyCore

@Suite struct AskConversationTests {
    static func t(_ s: Double) -> Date { Date(timeIntervalSince1970: 1_700_000_000 + s) }
    static let idA = UUID(uuidString: "00000000-0000-0000-0000-00000000000A")!
    static let idB = UUID(uuidString: "00000000-0000-0000-0000-00000000000B")!

    static func msg(_ n: Int, at: Double, text: String = "hi", from: AskChatMessage.From = .person) -> AskChatMessage {
        AskChatMessage(id: UUID(uuidString: "10000000-0000-0000-0000-\(String(format: "%012d", n))")!,
                       from: from, at: t(at), text: text, turn: from == .person ? "person" : "reply")
    }

    static func convo(_ id: UUID = idA, updated: Double, title: String = "T", messages: [AskChatMessage] = [],
                      deleted: Bool = false) -> AskConversation {
        AskConversation(id: id, created: t(0), updated: t(updated), title: title, messages: messages, deleted: deleted)
    }

    static func sorted(_ c: AskConversations) -> [AskConversation] { c.all.sorted { $0.id.uuidString < $1.id.uuidString } }

    @Test func roundTripsAsJSON() throws {
        var learned = LearnedWordings()
        learned.learn("what did i spend", kind: try #require(QuestionKind.named("spendOn")), at: Self.t(5))
        var m = Self.msg(1, at: 1, text: "Here you go", from: .app)
        m.line = "Sure."; m.kindID = "spendOn"; m.sentence = "How much at Greenleaf?"; m.choices = ["A", "B"]
        let c = AskConversations(all: [Self.convo(updated: 2.123456, messages: [Self.msg(0, at: 0.654321), m])], learned: learned)
        let back = try JSONDecoder().decode(AskConversations.self, from: try JSONEncoder().encode(c))
        #expect(back == c)
    }

    @Test func laterUpdateWins() {
        var a = AskConversations(all: [Self.convo(updated: 1, title: "Old")])
        let b = AskConversations(all: [Self.convo(updated: 5, title: "New")])
        a.merge(b)
        #expect(a.all.count == 1)
        #expect(a.all[0].title == "New")
        #expect(a.all[0].updated == Self.t(5))
    }

    @Test func bothDevicesMessagesKept() {
        var a = AskConversations(all: [Self.convo(updated: 2, messages: [Self.msg(1, at: 1), Self.msg(3, at: 3)])])
        let b = AskConversations(all: [Self.convo(updated: 4, messages: [Self.msg(1, at: 1), Self.msg(2, at: 2)])])
        a.merge(b)
        #expect(a.all[0].messages.map(\.at) == [Self.t(1), Self.t(2), Self.t(3)])
    }

    @Test func deleteSurvivesMerge() {
        let tomb = Self.convo(updated: 5, title: "T", messages: [], deleted: true)
        let live = Self.convo(updated: 3, messages: [Self.msg(1, at: 1)])
        var a = AskConversations(all: [live]); a.merge(AskConversations(all: [tomb]))
        var b = AskConversations(all: [tomb]); b.merge(AskConversations(all: [live]))
        #expect(a.all[0].deleted && a.all[0].messages.isEmpty)
        #expect(a == b)
        // Updated after the deletion: still deleted.
        let later = Self.convo(updated: 9, messages: [Self.msg(2, at: 8)])
        var c = AskConversations(all: [tomb]); c.merge(AskConversations(all: [later]))
        #expect(c.all[0].deleted && c.all[0].messages.isEmpty)
    }

    /// A merged tombstone keeps nothing the person wrote: no messages and no title, even from an older copy that
    /// still had one.
    @Test func mergedTombstoneHasNoTitle() {
        let oldTomb = Self.convo(updated: 5, title: "How much did I spend at Greenleaf", deleted: true)
        let live = Self.convo(updated: 3, title: "How much did I spend at Greenleaf", messages: [Self.msg(1, at: 1)])
        var a = AskConversations(all: [live]); a.merge(AskConversations(all: [oldTomb]))
        var b = AskConversations(all: [oldTomb]); b.merge(AskConversations(all: [live]))
        #expect(a.all[0].deleted && a.all[0].title.isEmpty && a.all[0].messages.isEmpty)
        #expect(a == b)
    }

    @Test func mergeIsTheSameEitherWay() {
        let same = Self.msg(1, at: 1, text: "a")
        var same2 = same; same2.text = "b"
        let a = AskConversations(all: [
            Self.convo(Self.idA, updated: 3, title: "Alpha", messages: [same]),
            Self.convo(Self.idB, updated: 2, title: "X", messages: [Self.msg(5, at: 5)])])
        let b = AskConversations(all: [
            Self.convo(Self.idA, updated: 3, title: "Beta", messages: [same2, Self.msg(2, at: 2)]),
            Self.convo(Self.idB, updated: 2, title: "X", messages: [], deleted: true)])
        var ab = a; ab.merge(b)
        var ba = b; ba.merge(a)
        #expect(Self.sorted(ab) == Self.sorted(ba))
        #expect(ab.learned == ba.learned)
        let ca = ab.all.first { $0.id == Self.idA }
        #expect(ca?.title == "Beta")
        #expect(ca?.messages.first { $0.id == same.id }?.text == "b")
        #expect(ab.all.first { $0.id == Self.idB }?.deleted == true)
    }

    @Test func threeWayMergeAnyOrder() {
        let d1 = Self.convo(updated: 5, title: "A", deleted: true)
        let d2 = Self.convo(updated: 6, title: "B", deleted: true)
        let l = Self.convo(updated: 9, messages: [Self.msg(1, at: 1)])
        let copies = [d1, d2, l]
        let orders = [[0, 1, 2], [0, 2, 1], [1, 0, 2], [1, 2, 0], [2, 0, 1], [2, 1, 0]]
        var results: [AskConversations] = []
        for o in orders {
            var acc = AskConversations(all: [copies[o[0]]])
            acc.merge(AskConversations(all: [copies[o[1]]]))
            acc.merge(AskConversations(all: [copies[o[2]]]))
            results.append(acc)
        }
        for r in results { #expect(r == results[0]) }
        #expect(results[0].all[0].title.isEmpty && results[0].all[0].updated == Self.t(6) && results[0].all[0].deleted
                && results[0].all[0].messages.isEmpty)
    }

    @Test func sameMessageDifferentLineMergesEitherWay() {
        let plain = Self.msg(1, at: 1, text: "a", from: .app)
        var lined = plain; lined.line = "Sure."
        var ab = AskConversations(all: [Self.convo(updated: 2, messages: [plain])])
        ab.merge(AskConversations(all: [Self.convo(updated: 2, messages: [lined])]))
        var ba = AskConversations(all: [Self.convo(updated: 2, messages: [lined])])
        ba.merge(AskConversations(all: [Self.convo(updated: 2, messages: [plain])]))
        #expect(ab == ba)
        #expect(ab.all[0].messages[0].line == "Sure.")
    }

    @Test func mergeKeepsNewestFirst() {
        var a = AskConversations(all: [Self.convo(Self.idA, updated: 1)])
        a.merge(AskConversations(all: [Self.convo(Self.idB, updated: 9)]))
        #expect(a.all.map(\.id) == [Self.idB, Self.idA])
    }

    @Test func mergesLearnedWordings() throws {
        var l = LearnedWordings()
        l.learn("hello there", kind: try #require(QuestionKind.named("spendOn")), at: Self.t(1))
        var a = AskConversations()
        a.merge(AskConversations(learned: l))
        #expect(a.learned == l)
    }

    @Test func titleCutsAtAWord() {
        #expect(AskConversation.titled("  How much did I spend?  ") == "How much did I spend?")
        let long = "How much did I spend at the grocery store and the coffee shop and the bakery last month"
        let t = AskConversation.titled(long)
        #expect(t.hasSuffix("…"))
        #expect(t.count <= 60)
        #expect(long.hasPrefix(String(t.dropLast())))
        #expect(!t.dropLast().hasSuffix(" "))
        let edge = String(repeating: "a", count: 60) + " b"
        #expect(AskConversation.titled(edge) == String(repeating: "a", count: 59) + "…")
        let sixty = String(repeating: "a", count: 30) + " " + String(repeating: "b", count: 29)
        #expect(sixty.count == 60 && AskConversation.titled(sixty) == sixty)
        let one = AskConversation.titled(String(repeating: "x", count: 80))
        #expect(one == String(repeating: "x", count: 59) + "…")
    }

    @Test func aboveRebuildsFromTheSentence() async throws {
        let q = try await QuestionReadingTests.questions()
        let cases: [(String, String)] = [
            ("spendOn", "How much did I spend at Greenleaf this month?"),
            ("balance", "What is my balance in Everyday Checking?"),
            ("recurringOne", "How much is Streamflix?"),
        ]
        for (id, words) in cases {
            let kind = try #require(QuestionKind.named(id))
            let r = await q.read(words, for: kind, fill: nil)
            let original = try #require(await q.answer(kind, r))
            let m = AskChatMessage(from: .app, at: Self.t(0), text: original.text, turn: "answer",
                                   kindID: id, sentence: SentencePart.plain(q.sentence(kind, r)))
            let above = try #require(await q.above(from: m), "\(id)")
            #expect(above.kind == kind)
            let again = try #require(await q.answer(above.kind, above.reading))
            #expect(again.text == original.text, "\(id)")
        }
        let none = AskChatMessage(from: .app, at: Self.t(0), text: "x", turn: "answer", kindID: "nope", sentence: "s")
        #expect(await q.above(from: none) == nil)
        let noSentence = AskChatMessage(from: .app, at: Self.t(0), text: "x", turn: "answer", kindID: "spendOn")
        #expect(await q.above(from: noSentence) == nil)
    }
}
