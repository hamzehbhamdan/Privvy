import Testing
import Foundation
@testable import MoneyCore

@Suite struct QuestionAnswerTests {
    @Test func everyTypedGoldenAnswersAsMeasured() async throws {
        let qs = try await QuestionReadingTests.questions()
        var checked = 0
        for g in Golden.typed {
            guard let kind = QuestionKind.named(g.type), let want = g.answer else { continue }
            let r = await qs.read(g.normalized, for: kind, fill: QuestionReadingTests.fill(for: g))
            let a = await qs.answer(kind, r)
            let (wantWhat, wantText) = Self.answeredSinceRound3[g.id] ?? (g.interpretation, want)
            #expect(a?.description == wantWhat, "\(g.id) description")
            #expect(a?.text == wantText, "\(g.id) text")
            checked += 1
        }
        #expect(checked == 213, "checked \(checked)")
    }

    /// Goldens answered differently on purpose since round 3 (Dec 17): "since last december" is a year of net worth,
    /// and interest asked about alone is the interest (the owner: interest an account earned is answerable). Dec 18:
    /// "the last 3 months" is three calendar months, this one included (not 90 days), and "since March" averages the
    /// months from March (not the last six).
    static let answeredSinceRound3: [String: (String?, String)] = [
        "n-income-04": ("Income over the last 3 months (since Oct 1)",
                        "$12,518.40 came in over the last 3 months (since Oct 1): Salary $12,501.60, Interest $16.80."),
        "n-income-11": ("Average monthly income over the last 9 full months",
                        "Your income averaged $6,257.76 a month over the last 9 full months (March to November), from $6,256.20 in March to $6,259.42 in November. That includes interest: Salary $6,250.80 a month and Interest $6.96 a month."),
        "n-netWorth-07": ("How net worth changed over the last year",
                          "Over the last year your net worth went up $43,819.66, from $63,601.35 to $107,421.01. Investment values through Dec 9 are estimates."),
        "n-outside-02": ("Interest that came in this year", "$72.12 of interest came in this year, across your accounts."),
    ]

    @Test func everyTapGoldenAnswersAsMeasured() async throws {
        let qs = try await QuestionReadingTests.questions()
        var checked = 0
        for g in Golden.tap {
            let kind = try #require(QuestionKind.named(g.type), "no kind \(g.type)")
            #expect(g.text != "(none)", "\(g.key) has no answer in the golden")
            let r = await qs.read(g.question, for: kind, fill: nil)
            let a = await qs.answer(kind, r)
            #expect(a?.text == g.text, "\(g.key) text")
            #expect(a?.description == g.interpretation, "\(g.key) description")
            checked += 1
        }
        #expect(checked == 214, "checked \(checked)")
    }
}
