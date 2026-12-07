import Testing
import Foundation
@testable import MoneyCore

@Suite struct ValueStatementTests {
    static let today = DayKey(2026, 12, 7)
    typealias F = StmtFx

    /// A line with a label on the left and an amount right-aligned.
    static func row(_ p: Int, _ y: Double, _ label: String, _ amount: String? = nil) -> TextLine {
        if let a = amount { return F.line(p, y, [F.words(label, x: 0.06), F.right(a, edge: 0.90)]) }
        return F.text(p, y, label)
    }

    /// Quarterly 401(k) statement; the layout stays the same, numbers and period change.
    static func k401(period: String, begin: String, contrib: String, change: String, end: String, vested: String) -> [TextLine] {
        var y = 0.05
        func next() -> Double { y += 0.025; return y }
        var l: [TextLine] = []
        l.append(F.text(0, next(), "Sample Retirement Services"))
        l.append(F.text(0, next(), "401(k) Quarterly Statement"))
        l.append(F.text(0, next(), "Statement period \(period)"))
        l.append(F.text(0, next(), "Participant: Pat Example Account 00001234"))
        l.append(row(0, next(), "Beginning Balance", begin))
        l.append(row(0, next(), "Contributions", contrib))
        l.append(row(0, next(), "Change in Value", change))
        l.append(row(0, next(), "Ending Balance", end))
        l.append(row(0, next(), "Vested Balance", vested))
        l.append(F.text(0, next(), "Fund Units Price Value"))
        l.append(F.line(0, next(), [F.words("Sample Growth Fund", x: 0.06), F.right("120.553", edge: 0.55),
                                    F.right("$41.20", edge: 0.72), F.right("$4,966.78", edge: 0.90)]))
        l.append(F.line(0, next(), [F.words("Sample Bond Fund", x: 0.06), F.right("88.100", edge: 0.55),
                                    F.right("$12.50", edge: 0.72), F.right("$1,101.25", edge: 0.90)]))
        l.append(F.text(0, next(), "Allocation 60.5% stocks 39.5% bonds"))
        return l
    }

    @Test func quarterly401k() {
        let lines = Self.k401(period: "07/01/2026 \u{2013} 09/30/2026", begin: "$48,210.55", contrib: "3,000.00",
                              change: "1,422.10", end: "$52,632.65", vested: "$50,100.00")
        let d = ValueStatementReader.draft(.pdf(lines: lines), today: Self.today)
        #expect(d.periodStart == DayKey(2026, 7, 1))
        #expect(d.periodEnd == DayKey(2026, 9, 30))
        #expect(d.opening?.cents == 4_821_055)
        #expect(d.closing?.cents == 5_263_265)
        #expect(d.closing?.labelKey == "ending balance")
        #expect(d.looksLikeInvestment)
        #expect(d.markers.contains("sample retirement services"))
        // Fund rows read the rightmost amount; units and price are not figures.
        let fund = d.figures.first { $0.labelKey.hasPrefix("sample growth fund") }
        #expect(fund?.cents == 496_678)
        #expect(!d.figures.contains { $0.cents == 4_120 })
        // Percentages are ignored.
        #expect(!d.figures.contains { $0.labelKey.contains("allocation") })
    }

    @Test func monthNamePeriod() {
        let lines = Self.k401(period: "July 1, 2026 through September 30, 2026", begin: "100.00", contrib: "1.00",
                              change: "2.00", end: "103.00", vested: "90.00")
        let d = ValueStatementReader.draft(.pdf(lines: lines), today: Self.today)
        #expect(d.periodStart == DayKey(2026, 7, 1))
        #expect(d.periodEnd == DayKey(2026, 9, 30))
    }

    @Test func wholeLifePolicy() {
        let lines = [
            F.text(0, 0.05, "Harbor Mutual Life"),
            F.text(0, 0.08, "Whole Life Policy Annual Statement"),
            F.text(0, 0.11, "As of June 15, 2026"),
            Self.row(0, 0.16, "Total cash value", "$12,345.67"),
            Self.row(0, 0.19, "Death benefit", "$500,000.00"),
            Self.row(0, 0.22, "Annual premium", "$4,800.00"),
            Self.row(0, 0.25, "Policy loan", "$0.00"),
        ]
        let d = ValueStatementReader.draft(.pdf(lines: lines), today: Self.today)
        #expect(d.periodEnd == DayKey(2026, 6, 15))
        #expect(d.periodStart == nil)
        #expect(d.closing?.cents == 1_234_567)
        #expect(d.opening == nil)
        #expect(d.looksLikeInvestment)
    }

    @Test func futureDatesAreIgnored() {
        let lines = [F.text(0, 0.05, "Harbor Mutual Life Policy"), F.text(0, 0.08, "As of June 15, 2031"),
                     Self.row(0, 0.12, "Total cash value", "$1,000.00")]
        #expect(ValueStatementReader.draft(.pdf(lines: lines), today: Self.today).periodEnd == nil)
    }

    @Test func labelAboveValue() {
        let lines = [
            F.text(0, 0.05, "Sample Retirement Services"),
            F.text(0, 0.08, "IRA Statement"),
            F.text(0, 0.11, "Quarter ending 9/30/26"),
            F.text(0, 0.20, "Beginning Balance"),
            F.text(0, 0.23, "$10,000.00"),
            F.text(0, 0.30, "Ending Balance"),
            F.text(0, 0.33, "$10,450.25"),
            F.text(0, 0.50, "Contributions"),
            F.text(0, 0.53, "$500.00"),
        ]
        let d = ValueStatementReader.draft(.pdf(lines: lines), today: Self.today)
        #expect(d.periodEnd == DayKey(2026, 9, 30))
        #expect(d.opening?.cents == 1_000_000)
        #expect(d.closing?.cents == 1_045_025)
        #expect(d.closing?.label == "Ending Balance")
        #expect(d.figures.count == 3)
        // Too far below the label: no figure.
        let far = [F.text(0, 0.20, "Ending Balance"), F.text(0, 0.60, "$10,450.25")]
        #expect(ValueStatementReader.draft(.pdf(lines: far), today: Self.today).figures.isEmpty)
    }

    @Test func bankStatementIsNotInvestment() {
        let d = ValueStatementReader.draft(.pdf(lines: StmtFx.ukNovember()), today: Self.today)
        #expect(!d.looksLikeInvestment)
        #expect(d.markers.contains("barclays"))
    }

    @Test func learnThenMatchAndApply() throws {
        let q3 = Self.k401(period: "07/01/2026 - 09/30/2026", begin: "$48,210.55", contrib: "3,000.00", change: "1,422.10",
                           end: "$52,632.65", vested: "$50,100.00")
        let d3 = ValueStatementReader.draft(.pdf(lines: q3), today: Self.today)
        let vested = try #require(d3.figures.first { $0.labelKey == "vested balance" })
        let layout = ValueStatementReader.learn(name: "Sample 401(k)", draft: d3, closing: vested, opening: d3.opening,
                                                accountID: "acc1", now: Date(timeIntervalSince1970: 1_800_000_000))
        #expect(layout.closingKey == "vested balance")
        #expect(layout.openingKey == "beginning balance")

        // Next quarter: different numbers and dates; the heuristic would choose Ending Balance.
        let q4 = Self.k401(period: "10/01/2026 - 11/30/2026", begin: "$52,632.65", contrib: "2,000.00", change: "-310.40",
                           end: "$54,322.25", vested: "$51,900.00")
        let src = ImportSource.pdf(lines: q4)
        let matched = try #require(ValueStatementReader.match(src, layouts: [layout]))
        #expect(matched.id == layout.id)
        let d4 = ValueStatementReader.draft(src, today: Self.today)
        #expect(d4.closing?.labelKey == "ending balance")
        let applied = ValueStatementReader.apply(matched, to: d4)
        #expect(applied.closing?.cents == 5_190_000)
        #expect(applied.opening?.cents == 5_263_265)
        #expect(applied.periodEnd == DayKey(2026, 11, 30))
    }

    @Test func applyFallsBackWhenKeyMissing() {
        let q = Self.k401(period: "07/01/2026 - 09/30/2026", begin: "1.00", contrib: "1.00", change: "1.00", end: "5.00", vested: "4.00")
        let d = ValueStatementReader.draft(.pdf(lines: q), today: Self.today)
        let layout = ValueLayout(name: "x", markers: ["a"], closingKey: "no such label", openingKey: "nor this", accountID: nil,
                                 createdAt: Date())
        let a = ValueStatementReader.apply(layout, to: d)
        #expect(a.closing == d.closing)
        #expect(a.opening == d.opening)
    }

    @Test func unrelatedStatementDoesNotMatch() throws {
        let q = Self.k401(period: "07/01/2026 - 09/30/2026", begin: "1.00", contrib: "1.00", change: "1.00", end: "5.00", vested: "4.00")
        let d = ValueStatementReader.draft(.pdf(lines: q), today: Self.today)
        let layout = ValueStatementReader.learn(name: "k", draft: d, closing: try #require(d.closing), opening: nil, accountID: nil,
                                                now: Date())
        #expect(ValueStatementReader.match(.pdf(lines: StmtFx.ukNovember()), layouts: [layout]) == nil)
        // Same institution words but the closing label is absent.
        let policy = [F.text(0, 0.05, "Sample Retirement Services"), F.text(0, 0.08, "401(k) Quarterly Statement"),
                      Self.row(0, 0.12, "Total cash value", "$1,000.00")]
        #expect(ValueStatementReader.match(.pdf(lines: policy), layouts: [layout]) == nil)
    }

    @Test func negativeAndPercentAmounts() {
        let lines = [
            F.text(0, 0.05, "Harbor Mutual Annuity"),
            F.text(0, 0.08, "Policy value statement as of 9/30/2026"),
            Self.row(0, 0.12, "Net change", "(1,234.56)"),
            Self.row(0, 0.15, "Rate of return 7.25%"),
            Self.row(0, 0.18, "Account value", "-250.00"),
            Self.row(0, 0.21, "Surrender charge 4.5%", "$0.00"),
            F.text(0, 0.24, "Account number 12345678 Year 2026"),
        ]
        let d = ValueStatementReader.draft(.pdf(lines: lines), today: Self.today)
        #expect(d.closing?.cents == -25_000)
        #expect(d.figures.first { $0.labelKey == "net change" }?.cents == -123_456)
        #expect(!d.figures.contains { $0.labelKey.contains("rate of return") })
        #expect(d.periodEnd == DayKey(2026, 9, 30))
    }

    @Test func csvSource() {
        let rows = [
            ["Sample Retirement Services", ""],
            ["Statement period", "07/01/2026 - 09/30/2026"],
            ["Item", "Amount"],
            ["Beginning Balance", "$48,210.55"],
            ["Employer match", "1,500.00"],
            ["Ending Balance", "52,632.65"],
            ["Vested Balance", "50,100.00"],
        ]
        let d = ValueStatementReader.draft(.csv(rows: rows), today: Self.today)
        #expect(d.periodStart == DayKey(2026, 7, 1))
        #expect(d.periodEnd == DayKey(2026, 9, 30))
        #expect(d.opening?.cents == 4_821_055)
        #expect(d.opening?.page == nil)
        #expect(d.closing?.id == 5)
        #expect(d.looksLikeInvestment)
    }
}
