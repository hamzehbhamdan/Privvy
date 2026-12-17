import Testing
import Foundation
@testable import MoneyCore

@Suite struct QuestionSentenceTests {
    struct Item { let id: String; let kind: QuestionKind; let reading: Reading }

    /// Every golden with an answer (typed, read with Apple's recorded fill) and every tap item, read as the app reads.
    static func items(_ qs: Questions) async -> [Item] {
        var out: [Item] = []
        for g in Golden.typed {
            guard let kind = QuestionKind.named(g.type), g.answer != nil else { continue }
            out.append(Item(id: g.id, kind: kind, reading: await qs.read(g.normalized, for: kind, fill: QuestionReadingTests.fill(for: g))))
        }
        for g in Golden.tap {
            guard let kind = QuestionKind.named(g.type) else { continue }
            out.append(Item(id: g.key, kind: kind, reading: await qs.read(g.question, for: kind, fill: nil)))
        }
        return out
    }

    /// Readings by a list of places (one the person saved, one not) for each kind whose thing blank takes a list.
    static func listItems(_ qs: Questions) async -> [Item] {
        var out: [Item] = []
        for id in ["spendOn", "purchaseCount", "spendCompare", "spendAverage", "monthCompare"] {
            guard let kind = QuestionKind.named(id), var base = await qs.defaultReading(kind) else { continue }
            for (phrase, title) in [("coffee", "Coffee"), ("tea", "Tea")] {
                var r = base
                r = qs.setting(r, .thing, to: .thing(.list(phrase: phrase, title: title)), in: kind)
                base = await qs.defaultReading(kind) ?? base
                out.append(Item(id: "list-\(id)-\(phrase)", kind: kind, reading: r))
            }
        }
        return out
    }

    /// "coffee" is saved; "tea" is not.
    static func questionsWithLists() async throws -> Questions {
        Questions(data: AskData(insights: try await AskWorld.insights()), savedLists: [("coffee", "Coffee")])
    }

    static func blanks(_ qs: Questions, _ kind: QuestionKind, _ r: Reading) -> [Blank] {
        qs.sentence(kind, r).compactMap { if case .blank(let b) = $0 { return b } else { return nil } }
    }

    @Test func sentenceAloneGivesTheSameAnswer() async throws {
        let qs = try await Self.questionsWithLists()
        let lists = await Self.listItems(qs)
        #expect(lists.count == 10, "list readings: \(lists.count)")
        let items = await Self.items(qs) + lists
        var checked = 0
        for item in items {
            // Lead lines (a guess, what the data can't separate) belong to typing; the sentence doesn't carry them.
            var plain = item.reading
            plain.notes = []
            plain.loose = []
            let want = await qs.answer(item.kind, plain)?.text
            #expect(want != nil, "\(item.id) has an answer")
            var rebuilt = try #require(await qs.defaultReading(item.kind), "\(item.id): no default reading")
            for b in Self.blanks(qs, item.kind, item.reading) { rebuilt = qs.setting(rebuilt, b.slot, to: b.value, in: item.kind) }
            // What the sentence's own words say rather than a blank ("How much interest came in…", "What would dropping
            // … save"): the app keeps it when a blank changes, so it's carried over here too.
            rebuilt.interestOnly = item.reading.interestOnly
            rebuilt.interestAccounts = item.reading.interestAccounts
            rebuilt.asksSaving = item.reading.asksSaving
            rebuilt.biggest = item.reading.biggest
            if item.kind.id == "recurringCompare" { rebuilt.together = item.reading.together }
            let got = await qs.answer(item.kind, rebuilt)?.text
            #expect(got == want, "\(item.id) \(item.kind.id): \(qs.sentence(item.kind, item.reading))")
            checked += 1
        }
        #expect(checked >= 400, "checked \(checked)")
    }

    /// A reading's words that aren't blanks show in its sentence.
    @Test func sentenceSaysWhatItsWordsAsk() async throws {
        let qs = try await Self.questionsWithLists()
        for (q, kind, word) in [("how much interest did my savings earn this year", "incomeIn", "interest"),
                                ("if I cancel Streamflix how much would I save", "recurringOne", "save"),
                                ("if I stopped going to DashDine how much would I save a year", "spendAverage", "save"),
                                ("if I cancel Streamflix and TuneBox what would I save", "recurringCompare", "save"),
                                ("if I cancel Streamflix and TuneBox what would I save", "recurringOne", "tunebox"),
                                ("what's the biggest thing I bought this month", "bigPurchases", "biggest")] {
            let k = try #require(QuestionKind.named(kind))
            let r = await qs.read(q, for: k, fill: nil)
            let text = SentencePart.plain(qs.sentence(k, r))
            #expect(text.lowercased().contains(word), "\(q): \(text)")
            #expect(await qs.answer(k, r) != nil, "\(q) has an answer")
        }
    }

    @Test func everyBlankListHoldsItsValue() async throws {
        let qs = try await Self.questionsWithLists()
        var checked = 0
        for item in await Self.items(qs) + (await Self.listItems(qs)) {
            for b in Self.blanks(qs, item.kind, item.reading) {
                let options = qs.options(for: b.slot, in: item.kind, item.reading)
                #expect(options.contains(b.value), "\(item.id) \(b.slot): \(b.text)")
                #expect(!b.text.isEmpty, "\(item.id) \(b.slot) has words")
                #expect(b.text == qs.text(of: b.value, in: item.kind, slot: b.slot), "\(item.id) \(b.slot): text")
                checked += 1
            }
        }
        #expect(checked > 400, "checked \(checked)")
    }

    @Test func pairsSwap() async throws {
        let qs = try await QuestionReadingTests.questions()
        let dining = Thing.category(CategoryID(rawValue: "dining")), shopping = Thing.category(CategoryID(rawValue: "shopping"))
        var r = Reading()
        r.things = [dining, shopping]
        #expect(r.setting(.thing2, to: .thing(dining)).things == [shopping, dining])
        #expect(r.setting(.thing, to: .thing(shopping)).things == [shopping, dining])
        let nov = MonthKey(year: 2026, month: 11), oct = MonthKey(year: 2026, month: 10)
        var m = Reading()
        m.months = [nov, oct]
        #expect(m.setting(.month2, to: .month(nov)).months == [oct, nov])
        #expect(m.setting(.month, to: .month(oct)).months == [oct, nov])
        #expect(m.setting(.month2, to: .month(MonthKey(year: 2026, month: 9))).months == [nov, MonthKey(year: 2026, month: 9)])
        // Accounts, bills and spans, with the data in hand.
        let accounts = qs.options(for: .account, in: QuestionKind.named("balanceCompare")!, Reading())
        guard case .account(let a) = accounts[0], case .account(let b) = accounts[1] else { Issue.record("accounts"); return }
        let compare = QuestionKind.named("balanceCompare")!
        var c = Reading()
        c.accounts = [a, b]
        #expect(qs.setting(c, .account2, to: .account(a), in: compare).accounts == [b, a])
        #expect(qs.setting(c, .account, to: .account(b), in: compare).accounts == [b, a])
        let streams = qs.options(for: .stream, in: QuestionKind.named("recurringCompare")!, Reading())
        guard case .stream(let s1) = streams[0], case .stream(let s2) = streams[1] else { Issue.record("streams"); return }
        var sr = Reading()
        sr.streams = [s1, s2]
        #expect(qs.setting(sr, .stream2, to: .stream(s1), in: QuestionKind.named("recurringCompare")!).streams == [s2, s1])
        var nw = Reading()
        nw.spans = [.oneMonth, .threeMonths]
        nw.span = .threeMonths
        let swapped = nw.setting(.span2, to: .span(.oneMonth))
        #expect(swapped.spans == [.threeMonths, .oneMonth])
    }

    /// A span set on the one-span reading keeps `span` and `spans` as a typed reading has them.
    @Test func spansStayConsistent() async throws {
        var r = Reading()
        r = r.setting(.span, to: .span(.sixMonths))
        #expect(r.span == .sixMonths && r.spans == [.sixMonths])
        r.spans = [.oneMonth, .threeMonths]
        r = r.setting(.span, to: .span(.oneYear))
        #expect(r.spans == [.oneYear, .threeMonths] && r.span == .oneYear)
    }


    /// The combinations the goldens may not hold: spans, averages, groups of accounts, several things paid, a named card.
    @Test func combinationsReadFromWordsRoundTrip() async throws {
        let qs = try await QuestionReadingTests.questions()
        let cases: [(String, String)] = [
            ("incomeAverage", "what's my average monthly income over the last 4 months"),
            ("spendAverage", "what do I spend in a typical month this year"),
            ("spendAverage", "average spending on dining over the last 12 months"),
            ("cashFlow", "how much did I have left each month over the last 3 months"),
            ("cashFlow", "how much did I have left after spending"),
            ("netWorthChange", "how has my net worth changed over the last month and the last three months"),
            ("netWorthHigh", "what's the highest my net worth has been"),
            ("payFrom", "what would be left in checking and savings together after paying rent and phone"),
            ("payFrom", "what would be left in checking after paying my credit cards"),
            ("payFrom", "what would be left in checking after paying my card payment"),
            ("payFrom", "what would be left in checking after paying $400"),
            ("balance", "how much is in checking and savings"),
            ("balanceCompare", "is my 401k bigger than my checking and savings combined"),
            ("cardPayment", "when is my granite card payment due"),
            ("monthCompare", "did I spend more on dining in november than in october"),
            ("monthCompare", "did I spend more last month than this month"),
            ("spendOn", "how much did I spend on groceries"),
            ("spendTotal", "how much did I spend in the last 30 days"),
            ("upcoming", "what's due before the end of the month"),
        ]
        var answered = 0
        for (id, words) in cases {
            let kind = QuestionKind.named(id)!
            let r = await qs.read(words, for: kind, fill: nil)
            guard let want = await qs.answer(kind, r)?.text else { continue }
            var plain = r
            plain.notes = []; plain.loose = []
            var rebuilt = try #require(await qs.defaultReading(kind))
            for b in Self.blanks(qs, kind, r) {
                rebuilt = qs.setting(rebuilt, b.slot, to: b.value, in: kind)
                #expect(qs.options(for: b.slot, in: kind, r).contains(b.value), "\(words): \(b.slot)")
            }
            let want2 = try #require(await qs.answer(kind, plain)?.text)
            #expect(await qs.answer(kind, rebuilt)?.text == want2, "\(words): \(qs.sentence(kind, r))")
            _ = want
            answered += 1
        }
        #expect(answered >= 15, "answered \(answered)")
    }

    /// The sentences, as built for the default readings of the demo world: every question is shown and reads whole.
    @Test func everySentenceReadsWhole() async throws {
        let qs = try await QuestionReadingTests.questions()
        var lines: [String] = []
        for kind in QuestionKind.all {
            let r = try #require(await qs.defaultReading(kind), "\(kind.id) has a default")
            let text = qs.sentence(kind, r).map { part -> String in
                switch part { case .words(let w): return w; case .blank(let b): return "[\(b.text)]" }
            }.joined()
            #expect(text.hasSuffix("?") || kind.id == "allBalances", "\(kind.id): \(text)")
            lines.append("\(kind.id): \(text)")
        }
        print(lines.joined(separator: "\n"))
    }
}
