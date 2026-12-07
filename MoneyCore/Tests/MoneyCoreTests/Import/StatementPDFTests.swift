import Testing
import Foundation
@testable import MoneyCore

@Suite struct StatementPDFTests {
    static let today = DayKey(2026, 12, 7)

    @Test func ukStatementDraftReadsThreeColumnsWithCarriedDatesAndWraps() throws {
        let source = ImportSource.pdf(lines: StmtFx.ukNovember())
        let d = try #require(StatementReader.draft(source, today: Self.today))
        #expect(d.template.dateFormat == "dd MMM yy")
        #expect(d.template.amountStyle == .separateColumns)
        #expect(d.template.markers.contains("barclays"))
        #expect(d.template.markers.contains("paid out"))
        #expect(d.template.name == "" && d.template.accountID == nil)
        #expect(d.rows.count == 9)

        let r = d.rows
        #expect(r[0].day == DayKey(2026, 11, 3))
        #expect(r[0].description == "VIS TESCO STORES 3214")
        #expect(r[0].amountCents == 4520)                       // money out is positive
        #expect(r[1].day == DayKey(2026, 11, 3))                // date carried to the next line of the day
        #expect(r[1].amountCents == 1099)
        #expect(r[1].balanceCents == 114_381)
        #expect(r[2].day == DayKey(2026, 11, 5))
        #expect(r[2].amountCents == -250_000)                   // paid in is negative
        #expect(r[2].balanceCents == nil)
        #expect(r[3].description == "TFR J SMITH RENT NOVEMBER 2026 REF 8841")
        #expect(r[3].amountCents == 75_000)
        #expect(r[8].day == DayKey(2026, 11, 30))
        #expect(r[8].page == 1)
        #expect(r.map(\.id) == r.map(\.id).sorted())
        #expect(!r.contains { $0.description.lowercased().contains("balance") })
    }

    @Test func ukStatementBalancesCheck() throws {
        let source = ImportSource.pdf(lines: StmtFx.ukNovember())
        let d = try #require(StatementReader.draft(source, today: Self.today))
        let b = StatementReader.statementBalances(source, rows: d.rows)
        #expect(b.opening == 120_000)
        #expect(b.closing == 286_482)
        let check = StatementReader.checkBalances(rows: d.rows, opening: b.opening, closing: b.closing, owed: false)
        #expect(check.status == .matches)
    }

    @Test func ukStatementSourceTextIncludesWrappedLine() throws {
        let source = ImportSource.pdf(lines: StmtFx.ukNovember())
        let d = try #require(StatementReader.draft(source, today: Self.today))
        let t = StatementReader.sourceText(source, rowID: d.rows[3].id)
        #expect(t.contains("TFR J SMITH RENT"))
        #expect(t.contains("NOVEMBER 2026 REF 8841"))
        #expect(!t.contains("ATM LLOYDS"))
    }

    @Test func ukStatementTemplateParsesNextMonthAndMatches() throws {
        let nov = ImportSource.pdf(lines: StmtFx.ukNovember())
        var tpl = try #require(StatementReader.draft(nov, today: Self.today)).template
        tpl.name = "Barclays Current"
        let dec = ImportSource.pdf(lines: StmtFx.ukDecember())
        let rows = StatementReader.parse(dec, with: tpl, today: Self.today)
        #expect(rows.count == 3)
        #expect(rows[0].day == DayKey(2026, 12, 2) && rows[0].amountCents == 6210)
        #expect(rows[1].amountCents == -250_000 && rows[1].balanceCents == 530_272)
        #expect(rows[2].description == "DD GYM MEMBERSHIP")
        #expect(StatementReader.match(dec, templates: [tpl])?.name == "Barclays Current")
        #expect(StatementReader.match(.csv(rows: [["a", "b"]]), templates: [tpl]) == nil)
        let b = StatementReader.statementBalances(dec, rows: rows)
        #expect(StatementReader.checkBalances(rows: rows, opening: b.opening, closing: b.closing, owed: false).status == .matches)
    }

    @Test func usSingleAmountColumnWithPeriodYear() throws {
        let source = ImportSource.pdf(lines: StmtFx.usBank())
        let d = try #require(StatementReader.draft(source, today: DayKey(2027, 3, 1)))
        #expect(d.template.dateFormat == "MM/dd")
        #expect(d.template.amountStyle == .minusIsOut)
        #expect(d.rows.count == 5)
        #expect(d.rows[0].day == DayKey(2026, 11, 2))           // year comes from the statement period, not today
        #expect(d.rows[0].amountCents == -200_000)
        #expect(d.rows[1].description == "WHOLE FOODS MARKET")
        #expect(d.rows[1].amountCents == 6412)
        #expect(d.rows[4].amountCents == -85)
        let b = StatementReader.statementBalances(source, rows: d.rows)
        #expect(b.opening == 300_000 && b.closing == 442_124)
        #expect(StatementReader.checkBalances(rows: d.rows, opening: b.opening, closing: b.closing, owed: false).status == .matches)
    }

    @Test func creditCardPositiveChargesAndOwedBalance() throws {
        let source = ImportSource.pdf(lines: StmtFx.creditCard())
        let d = try #require(StatementReader.draft(source, today: Self.today))
        #expect(d.template.amountStyle == .minusIsIn)
        #expect(d.rows.count == 7)
        #expect(d.rows[0].amountCents == 5420)                  // a charge is money out
        #expect(d.rows[1].amountCents == -50_000)               // a payment is money in
        #expect(d.rows[6].amountCents == -1250)
        #expect(!d.rows.contains { $0.description.lowercased().contains("minimum") })
        let b = StatementReader.statementBalances(source, rows: d.rows)
        #expect(b.opening == 120_000 && b.closing == 101_388)
        #expect(StatementReader.checkBalances(rows: d.rows, opening: b.opening, closing: b.closing, owed: true).status == .matches)
        // A bank-account reading of the same numbers does not balance.
        if case .mismatch = StatementReader.checkBalances(rows: d.rows, opening: b.opening, closing: b.closing, owed: false).status {} else {
            Issue.record("expected a mismatch")
        }
    }

    @Test func decemberToJanuaryYearsAreRight() throws {
        let lines = StmtFx.singleColumn(
            title: "Some Bank", period: "Statement period 01 Dec 2026 to 05 Jan 2027", header: ["Date", "Description", "Amount"],
            preface: [], rows: [("03 Dec", "COFFEE", "-4.50"), ("28 Dec", "GROCERIES", "-60.00"), ("02 Jan", "SALARY", "1,500.00"),
                                ("04 Jan", "BOOKS", "-20.00")], trailer: [])
        let d = try #require(StatementReader.draft(.pdf(lines: lines), today: DayKey(2027, 2, 1)))
        #expect(d.template.dateFormat == "dd MMM")
        #expect(d.rows.map(\.day) == [DayKey(2026, 12, 3), DayKey(2026, 12, 28), DayKey(2027, 1, 2), DayKey(2027, 1, 4)])
    }

    @Test func yearlessDatesWithoutPeriodNeverLandAfterToday() throws {
        let lines = StmtFx.singleColumn(
            title: "Some Bank", period: "Account statement", header: ["Date", "Description", "Amount"], preface: [],
            rows: [("28 Dec", "GROCERIES", "-60.00"), ("02 Jan", "SALARY", "1,500.00"), ("04 Jan", "BOOKS", "-20.00")], trailer: [])
        let d = try #require(StatementReader.draft(.pdf(lines: lines), today: DayKey(2027, 1, 20)))
        #expect(d.rows.map(\.day) == [DayKey(2026, 12, 28), DayKey(2027, 1, 2), DayKey(2027, 1, 4)])
        #expect(d.rows.allSatisfy { $0.day <= DayKey(2027, 1, 20) })
    }

    @Test func europeanDecimalCommaInPDF() throws {
        let lines = StmtFx.singleColumn(
            title: "Beispiel Bank", period: "Statement period 01.11.2026 - 30.11.2026", header: ["Date", "Description", "Amount"],
            preface: [], rows: [("03.11.2026", "REWE MARKT", "-1.234,56"), ("05.11.2026", "GEHALT", "2.500,00"),
                                ("07.11.2026", "BAECKER", "-3,20")], trailer: [])
        let d = try #require(StatementReader.draft(.pdf(lines: lines), today: Self.today))
        #expect(d.rows.map(\.amountCents) == [123_456, -250_000, 320])
        #expect(d.rows[0].day == DayKey(2026, 11, 3))
    }

    @Test func noRowsReturnsNil() {
        let lines = [StmtFx.text(0, 0.1, "Welcome to your bank"), StmtFx.text(0, 0.2, "Nothing to see here")]
        #expect(StatementReader.draft(.pdf(lines: lines), today: Self.today) == nil)
        #expect(StatementReader.draft(.csv(rows: []), today: Self.today) == nil)
    }
}
