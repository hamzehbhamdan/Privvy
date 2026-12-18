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

    @Test func theNextMessageEndsEveryEarlierRow() {
        var data = AskConversations()
        data.append(Self.msg(0, at: 0), to: Self.idA)
        var first = Self.msg(1, at: 1, from: .app)
        first.asksHowDidIDo = true
        first.askedWords = "x"
        data.append(first, to: Self.idA)
        #expect(data.live(Self.idA)?.messages[1].asksHowDidIDo == true)
        // A new reply that asks too: only the latest keeps its row.
        data.append(Self.msg(2, at: 2), to: Self.idA)
        #expect(data.live(Self.idA)?.messages[1].asksHowDidIDo == false)
        var second = Self.msg(3, at: 3, from: .app)
        second.asksHowDidIDo = true
        data.append(second, to: Self.idA)
        let flags = data.live(Self.idA)?.messages.map(\.asksHowDidIDo)
        #expect(flags == [false, false, false, true])
    }

    // MARK: Missing fields

    @Test func decodesFilesMissingFields() throws {
        let id = "00000000-0000-0000-0000-00000000000A"
        let msg = #"{"id":"10000000-0000-0000-0000-000000000001","from":"app","at":1000,"text":"Hello","turn":"reply"}"#
        let m = try JSONDecoder().decode(AskChatMessage.self, from: Data(msg.utf8))
        #expect(m.choices.isEmpty && m.line == nil && m.kindID == nil && m.sentence == nil && !m.asksHowDidIDo)
        // A tapped row stays gone: the flag round-trips.
        var asking = m
        asking.asksHowDidIDo = true
        #expect(try JSONDecoder().decode(AskChatMessage.self, from: JSONEncoder().encode(asking)).asksHowDidIDo)
        // The asked words ride with the row, and an older file without them reads as none.
        #expect(m.askedWords == nil)
        asking.askedWords = "what did i spend"
        #expect(try JSONDecoder().decode(AskChatMessage.self, from: JSONEncoder().encode(asking)).askedWords == "what did i spend")
        let convo = #"{"id":"\#(id)","created":1,"updated":2,"title":"T"}"#
        let c = try JSONDecoder().decode(AskConversation.self, from: Data(convo.utf8))
        #expect(c.messages.isEmpty && !c.deleted && c.title == "T")
        let all = try JSONDecoder().decode(AskConversations.self, from: Data(#"{"all":[\#(convo)]}"#.utf8))
        #expect(all.all.count == 1 && all.learned == LearnedWordings())
        #expect(try JSONDecoder().decode(AskConversations.self, from: Data("{}".utf8)) == AskConversations())
        // The encoded shape is the same as before: every field present.
        let keys = try #require(try JSONSerialization.jsonObject(with: JSONEncoder().encode(AskConversation(
            id: UUID(), created: Self.t(0), updated: Self.t(0), title: "T"))) as? [String: Any])
        #expect(Set(keys.keys) == ["id", "created", "updated", "title", "messages", "deleted"])
    }

    // MARK: The store's rules

    @Test func onlyAPersonStartsAConversation() {
        var all = AskConversations()
        let appFirst = all.append(Self.msg(1, at: 1, from: .app), to: Self.idA)
        #expect(!appFirst && all.all.isEmpty)
        let personFirst = all.append(Self.msg(2, at: 2, text: "How much did I spend?"), to: Self.idA)
        #expect(personFirst)
        #expect(all.all.count == 1 && all.all[0].title == "How much did I spend?" && all.all[0].created == Self.t(2))
        all.append(Self.msg(3, at: 3, text: "Here", from: .app), to: Self.idA)
        #expect(all.live(Self.idA)?.messages.count == 2 && all.live(Self.idA)?.updated == Self.t(3))
        // An older message doesn't move `updated` back.
        all.append(Self.msg(4, at: 1, text: "late", from: .app), to: Self.idA)
        #expect(all.live(Self.idA)?.updated == Self.t(3))
    }

    @Test func aDeletedConversationTakesNothing() {
        var all = AskConversations()
        all.append(Self.msg(1, at: 1), to: Self.idA)
        all.delete(Self.idA, at: Self.t(5))
        let appAfter = all.append(Self.msg(2, at: 6, from: .app), to: Self.idA)
        // Not even a person's: the id is a tombstone, not a free id.
        let personAfter = all.append(Self.msg(3, at: 7), to: Self.idA)
        #expect(!appAfter && !personAfter)
        #expect(all.live(Self.idA) == nil && all.all.count == 1 && all.all[0].messages.isEmpty)
        let changed = all.update(Self.msg(1, at: 1).id, in: Self.idA) { $0.text = "x" }
        #expect(!changed)
    }

    @Test func updateChangesOneStoredMessage() {
        var all = AskConversations()
        let first = Self.msg(1, at: 1)
        all.append(first, to: Self.idA)
        let done = all.update(first.id, in: Self.idA) { $0.line = "Sure." }
        #expect(done && all.live(Self.idA)?.messages[0].line == "Sure.")
        let noMessage = all.update(Self.msg(9, at: 9).id, in: Self.idA) { $0.line = "no" }
        let noConversation = all.update(first.id, in: Self.idB) { $0.line = "no" }
        #expect(!noMessage && !noConversation)
    }

    @Test func learningNeedsALiveConversation() throws {
        let kind = try #require(QuestionKind.named("spendOn"))
        var all = AskConversations()
        all.learn("how much", kind: kind, in: Self.idA, at: Self.t(1))
        #expect(all.learned == LearnedWordings())
        all.append(Self.msg(1, at: 1), to: Self.idA)
        all.learn("how much", kind: kind, in: Self.idA, at: Self.t(2))
        #expect(all.learned.kind(for: "how much")?.id == "spendOn")
        all.delete(Self.idA, at: Self.t(3))
        all.learn("another one", kind: kind, in: Self.idA, at: Self.t(4))
        #expect(all.learned.kind(for: "another one") == nil)
    }

    @Test func aDeleteLeavesATombstone() {
        var all = AskConversations()
        all.append(Self.msg(1, at: 1, text: "private words"), to: Self.idA)
        all.append(Self.msg(2, at: 2, text: "more private words"), to: Self.idB)
        all.delete(Self.idA, at: Self.t(10))
        let a = all.all.first { $0.id == Self.idA }!
        #expect(a.deleted && a.messages.isEmpty && a.title == "" && a.updated == Self.t(10))
        // A delete stamped before the last message still moves nothing back.
        all.delete(Self.idB, at: Self.t(0))
        let b = all.all.first { $0.id == Self.idB }!
        #expect(b.deleted && b.messages.isEmpty && b.title == "" && b.updated == Self.t(2))
        // Deleting what isn't there does nothing.
        all.delete(UUID(), at: Self.t(11))
        #expect(all.all.count == 2)
    }

    @Test func deleteAllLeavesTombstonesAndKeepsWordings() throws {
        var all = AskConversations()
        all.append(Self.msg(1, at: 1), to: Self.idA)
        all.append(Self.msg(2, at: 2), to: Self.idB)
        all.delete(Self.idA, at: Self.t(3))
        all.learn("x", kind: try #require(QuestionKind.named("spendOn")), in: Self.idB, at: Self.t(4))
        all.deleteAll(at: Self.t(9))
        #expect(all.all.count == 2 && all.all.allSatisfy { $0.deleted && $0.messages.isEmpty && $0.title.isEmpty })
        // The earlier delete keeps its own date; the other takes this one.
        #expect(all.all.first { $0.id == Self.idA }?.updated == Self.t(3))
        #expect(all.all.first { $0.id == Self.idB }?.updated == Self.t(9))
        #expect(all.learned.kind(for: "x") != nil)
    }

    // MARK: Every answer's sentence reads back

    /// Reopening a conversation rereads each answer's sentence: every recorded question gives the same answer again.
    /// A "My best guess is..." answer is the same figures worded as the plain answer its sentence now asks. Three
    /// readings lose a detail the sentence doesn't carry (an account group, "leaving December out", two periods in one
    /// sentence); they are listed so a fix shows here, and so a new loss fails.
    static let sentenceLosses: Set<String> = ["n-spending-53", "n-accounts-03", "n-outside-16"]

    @Test func everyGoldenAnswerReadsBackFromItsSentence() async throws {
        let qs = try await QuestionReadingTests.questions()
        var checked = 0
        var lost = Set<String>()
        func figures(_ text: String) -> [String] {
            text.matches(of: /\$[\d,]+(\.\d+)?/).map { String($0.output.0) }
        }
        func check(_ id: String, _ kind: QuestionKind, _ reading: Reading) async {
            guard let original = await qs.answer(kind, reading) else { return }
            let m = AskChatMessage(from: .app, at: Self.t(0), text: original.text, turn: "answer", kindID: kind.id,
                                   sentence: SentencePart.plain(qs.sentence(kind, reading)))
            guard let above = await qs.above(from: m), above.kind == kind,
                  let again = await qs.answer(above.kind, above.reading) else { lost.insert(id); return }
            let guessed = original.text.hasPrefix("My best guess")
            if again.text == original.text || (guessed && figures(again.text) == figures(original.text)) { checked += 1 } else { lost.insert(id) }
        }
        for g in Golden.typed where g.answer != nil {
            guard let kind = QuestionKind.named(g.type) else { continue }
            await check(g.id, kind, await qs.read(g.normalized, for: kind, fill: QuestionReadingTests.fill(for: g)))
        }
        for g in Golden.tap {
            guard let kind = QuestionKind.named(g.type) else { continue }
            await check(g.key, kind, await qs.read(g.question, for: kind, fill: nil))
        }
        #expect(checked > 400, "checked \(checked)")
        #expect(lost == Self.sentenceLosses, "lost: \(lost.sorted())")
    }
}
