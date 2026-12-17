import Testing
import Foundation
@testable import MoneyCore

@Suite struct QuestionReadingTests {
    static func questions() async throws -> Questions {
        Questions(data: AskData(insights: try await AskWorld.insights()))
    }

    /// Apple's fill, as the golden recorded it: the golden's own `thing=`, `account=` or `stream=` value.
    static func fill(for g: GoldenTyped) -> @Sendable (String, [String]) async -> String? {
        let filled = g.details.filter { $0.hasPrefix("thing=") || $0.hasPrefix("account=") || $0.hasPrefix("stream=") }
        return { about, _ in
            let key = about.contains("spending category") ? "thing=" : about.contains("accounts") ? "account=" : "stream="
            return filled.first { $0.hasPrefix(key) }.map { String($0.dropFirst(key.count)) }
        }
    }

    @Test func readsEveryGoldenAsThePrototypeDid() async throws {
        let qs = try await Self.questions()
        var checked = 0
        for g in Golden.typed {
            guard let kind = QuestionKind.named(g.type) else { continue }
            if g.details.contains("unknowable") || g.details.contains("past") { continue }
            let r = await qs.read(g.normalized, for: kind, fill: Self.fill(for: g))
            var want = Self.readSinceRound3[g.id]
                ?? g.details.filter { !$0.hasPrefix("missing:") && !["unknowable", "past", "beforeData"].contains($0) }
            var got = qs.describe(r)
            // The reading holds spendByCategory's default period; the prototype's answer chose it later.
            if kind.id == "spendByCategory", !want.contains(where: { $0.hasPrefix("period=") }) {
                #expect(got.contains { $0.hasPrefix("period=") }, "\(g.id) has a default period")
                got.removeAll { $0.hasPrefix("period=") }
                want.removeAll { $0.hasPrefix("period=") }
            }
            #expect(got == want, "\(g.id): \(g.normalized)")
            checked += 1
        }
        #expect(checked >= 213, "checked \(checked)")
    }

    /// Goldens read better since round 3: a bare amount after "over" or "bigger than" is read (`QuestionWords.amount`);
    /// since Dec 17, "since last december" is a year of net worth, and two places compared as a habit ("do I spend
    /// more on…") are compared over this year.
    static let readSinceRound3: [String: [String]] = [
        "n-spending-56": ["period=this month", "amount=$75.00"],
        "n-spending-60": ["period=in October", "amount=$500.00"],
        "n-outside-19": ["amount=$200.00"],
        "n-netWorth-07": ["span=oneYear"],
        "n-bills-17": ["period=this year", "things=Streamflix"],
    ]

    @Test func wordsTheAnswersReadAreInTheReading() async throws {
        let qs = try await Self.questions()
        func read(_ words: String, _ id: String) async -> Reading {
            await qs.read(words, for: QuestionKind.named(id)!, fill: nil)
        }
        #expect(await read("what's my average monthly income over the last 4 months", "incomeAverage").overMonths == 4)
        #expect(await read("what do I spend on dining in a typical month", "spendAverage").overMonths == 6)
        #expect(await read("average spending this year", "spendAverage").overMonths == 11)
        #expect(await read("how much did I have left each month over the last 3 months", "cashFlow").overMonths == 3)
        #expect(await read("how has my net worth changed over the last month and the last three months", "netWorthChange").spans
                == [.oneMonth, .threeMonths])
        #expect(await read("what would be left in checking and savings together after paying rent", "payFrom").together)
        #expect(await read("how much freelance income came in last month", "incomeIn").notes
                == ["I can't tell which of it is freelance income; here's everything that came in."])
        #expect(await read("where did my money go each month", "spendByCategory").period?.words == "this month")
    }
}
