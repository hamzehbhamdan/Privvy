import Testing
import Foundation
@testable import MoneyCore

@Suite struct CSVParserTests {
    @Test func quotedFieldsEmbeddedCommasNewlinesAndEscapes() {
        let text = "a,b,c\n\"x, y\",\"line1\nline2\",\"say \"\"hi\"\"\"\n1,2,3\n"
        let rows = CSVParser.parse(text)
        #expect(rows == [["a", "b", "c"], ["x, y", "line1\nline2", "say \"hi\""], ["1", "2", "3"]])
    }

    @Test func bomCRLFAndEmptyRows() {
        let text = "\u{FEFF}Date,Amount\r\n11/03/2026,-4.50\r\n\r\n,\r\n11/04/2026,2.00\r\n"
        let rows = CSVParser.parse(text)
        #expect(rows == [["Date", "Amount"], ["11/03/2026", "-4.50"], ["11/04/2026", "2.00"]])
    }

    @Test func detectsSemicolonAndTab() {
        #expect(CSVParser.parse("a;b;c\n1,5;2,5;3\n") == [["a", "b", "c"], ["1,5", "2,5", "3"]])
        #expect(CSVParser.parse("a\tb\tc\n1\t2\t3") == [["a", "b", "c"], ["1", "2", "3"]])
        #expect(CSVParser.parse("only one column\nsecond line") == [["only one column"], ["second line"]])
    }
}

@Suite struct AmountParserTests {
    @Test(arguments: [
        ("1,234.56", 123_456), ("-1,234.56", -123_456), ("(1,234.56)", -123_456), ("1234.56-", -123_456),
        ("$1,234.56", 123_456), ("£12.50", 1250), ("€ 7,00", 700), ("12.00 CR", 1200), ("12.00 DR", 1200),
        ("1.234,56", 123_456), ("-1.234,56", -123_456), ("0.07", 7), (".5", 50), ("12", 1200), ("-$0.99", -99),
        ("1,234", 123_400), ("19.10", 1910), ("4.35", 435), ("1 234,56", 123_456),
    ] as [(String, Int)])
    func parses(_ text: String, _ cents: Int) {
        #expect(AmountParser.parse(text)?.cents == Int64(cents))
    }

    @Test func markersAndRejects() {
        #expect(AmountParser.parse("12.00 CR")?.marker == .credit)
        #expect(AmountParser.parse("12.00 dr")?.marker == .debit)
        #expect(AmountParser.parse("abc") == nil)
        #expect(AmountParser.parse("") == nil)
        #expect(AmountParser.parse("11/03") == nil)
        #expect(AmountParser.parse("1.2345") == nil)
    }

    @Test func decimalCommaHint() {
        #expect(AmountParser.parse("12,50", decimalComma: true)?.cents == 1250)
        #expect(AmountParser.parse("1.234", decimalComma: true)?.cents == 123_400)
        #expect(AmountParser.parse("1,234", decimalComma: false)?.cents == 123_400)
        #expect(AmountParser.detectDecimalComma(["1.234,56", "-45,30"]))
        #expect(!AmountParser.detectDecimalComma(["1,234.56", "45.30"]))
    }

    @Test func noFloatingPointDrift() {
        // 0.1 + 0.2 style cases and large values stay exact.
        #expect(AmountParser.parse("0.29")?.cents == 29)
        #expect(AmountParser.parse("1,000,000.01")?.cents == 100_000_001)
        #expect(AmountParser.parse("33.33")?.cents == 3333)
    }
}

@Suite struct DateParsingTests {
    @Test(arguments: [
        ("MM/dd/yyyy", "11/03/2026", PartialDate(day: 3, month: 11, year: 2026)),
        ("M/d/yy", "1/5/26", PartialDate(day: 5, month: 1, year: 2026)),
        ("dd/MM/yyyy", "13/11/2026", PartialDate(day: 13, month: 11, year: 2026)),
        ("yyyy-MM-dd", "2026-11-03", PartialDate(day: 3, month: 11, year: 2026)),
        ("dd MMM yyyy", "03 Nov 2026", PartialDate(day: 3, month: 11, year: 2026)),
        ("dd MMM yy", "03 Nov 26", PartialDate(day: 3, month: 11, year: 2026)),
        ("dd MMM", "3 November", PartialDate(day: 3, month: 11, year: nil)),
        ("MMM dd", "Nov 03", PartialDate(day: 3, month: 11, year: nil)),
        ("dd-MMM-yy", "03-Nov-26", PartialDate(day: 3, month: 11, year: 2026)),
        ("MMM d, yyyy", "Nov 3, 2026", PartialDate(day: 3, month: 11, year: 2026)),
        ("MMM d, yyyy", "Sept 3, 2026", PartialDate(day: 3, month: 9, year: 2026)),
    ] as [(String, String, PartialDate)])
    func formats(_ pattern: String, _ text: String, _ expected: PartialDate) throws {
        let spec = try #require(DateFormatSpec(pattern))
        #expect(spec.parse(text) == expected)
    }

    @Test func rejectsInvalid() throws {
        let spec = try #require(DateFormatSpec("MM/dd/yyyy"))
        #expect(spec.parse("13/01/2026") == nil)
        #expect(spec.parse("02/30/2026") == nil)
        #expect(spec.parse("11/03") == nil)
    }
}

@Suite struct StatementCSVTests {
    static let today = DayKey(2026, 12, 7)

    @Test func commaWithQuotedCommasAndBalance() throws {
        let text = """
        Date,Description,Amount,Balance
        11/03/2026,"COFFEE SHOP, DOWNTOWN",-4.50,995.50
        11/04/2026,"Payroll, ACME",2000.00,2995.50
        11/05/2026,"SMITH ""BEST"" BAGELS",-12.00,2983.50
        """
        let source = ImportSource.csv(rows: CSVParser.parse(text))
        let d = try #require(StatementReader.draft(source, today: Self.today))
        #expect(d.template.dateFormat == "MM/dd/yyyy")
        #expect(d.template.amountStyle == .minusIsOut)
        #expect(d.template.markers == ["date", "description", "amount", "balance"])
        #expect(d.rows.count == 3)
        #expect(d.rows[0].id == 1)
        #expect(d.rows[0].description == "COFFEE SHOP, DOWNTOWN")
        #expect(d.rows[0].amountCents == 450)
        #expect(d.rows[1].amountCents == -200_000)
        #expect(d.rows[2].description == "SMITH \"BEST\" BAGELS")
        #expect(d.rows[2].day == DayKey(2026, 11, 5))
        #expect(d.rows[2].balanceCents == 298_350)
        #expect(StatementReader.sourceText(source, rowID: 1) == "11/03/2026 · COFFEE SHOP, DOWNTOWN · -4.50 · 995.50")
        // Opening is the balance before the first row.
        let b = StatementReader.statementBalances(source, rows: d.rows)
        #expect(b.opening == 100_000 && b.closing == 298_350)
        #expect(StatementReader.checkBalances(rows: d.rows, opening: b.opening, closing: b.closing, owed: false).status == .matches)
    }

    @Test func semicolonEuropeanDecimals() throws {
        let text = "Date;Description;Amount;Balance\n03.11.2026;REWE MARKT;-45,30;954,70\n05.11.2026;GEHALT ACME;2.500,00;3.454,70\n07.11.2026;MIETE;-1.200,00;2.254,70\n"
        let source = ImportSource.csv(rows: CSVParser.parse(text))
        let d = try #require(StatementReader.draft(source, today: Self.today))
        #expect(d.template.dateFormat == "dd.MM.yyyy")
        #expect(d.rows.map(\.amountCents) == [4530, -250_000, 120_000])
        #expect(d.rows.map(\.balanceCents) == [95_470, 345_470, 225_470])
        #expect(d.rows[1].day == DayKey(2026, 11, 5))
    }

    @Test func debitCreditColumns() throws {
        let text = """
        Transaction Date,Description,Debit,Credit,Balance
        13/11/2026,TESCO EXPRESS,25.00,,975.00
        14/11/2026,SALARY,,1800.00,2775.00
        16/11/2026,RENT,700.00,,2075.00
        """
        let source = ImportSource.csv(rows: CSVParser.parse(text))
        let d = try #require(StatementReader.draft(source, today: Self.today))
        #expect(d.template.amountStyle == .separateColumns)
        #expect(d.template.dateFormat == "dd/MM/yyyy")
        #expect(d.rows.map(\.amountCents) == [2500, -180_000, 70_000])
        #expect(d.rows[0].day == DayKey(2026, 11, 13))
    }

    @Test func singleAmountColumnBOMAndCRLF() throws {
        let text = "\u{FEFF}Transaction Date,Post Date,Description,Category,Type,Amount\r\n"
            + "11/03/2026,11/04/2026,AMAZON MKTPLACE,Shopping,Sale,-54.20\r\n"
            + "11/05/2026,11/06/2026,PAYMENT THANK YOU,,Payment,500.00\r\n"
            + "11/08/2026,11/09/2026,UBER TRIP,Travel,Sale,-23.45\r\n"
        let source = ImportSource.csv(rows: CSVParser.parse(text))
        let d = try #require(StatementReader.draft(source, today: Self.today))
        #expect(d.template.csv?.date == 0)                      // transaction date, not post date
        #expect(d.template.amountStyle == .minusIsOut)          // Sale rows are negative
        #expect(d.rows.map(\.amountCents) == [5420, -50_000, 2345])
        #expect(d.rows[1].description == "PAYMENT THANK YOU")
    }

    @Test func cardCsvWithPositiveChargesPrefersMinusIsIn() throws {
        let text = "Date,Description,Amount\n11/03/2026,COFFEE,4.50\n11/04/2026,LUNCH,12.00\n11/05/2026,PAYMENT,-100.00\n11/06/2026,GAS,40.00\n"
        let d = try #require(StatementReader.draft(.csv(rows: CSVParser.parse(text)), today: Self.today))
        #expect(d.template.amountStyle == .minusIsIn)
        #expect(d.rows.map(\.amountCents) == [450, 1200, -10_000, 4000])
    }

    @Test func preambleAndNoHeaderInContentDetection() throws {
        let text = "Account: 1234\nExported 2026-12-01\nDate,Details,Paid out,Paid in\n2026-11-03,Coffee,4.50,\n2026-11-04,Refund,,10.00\n"
        let d = try #require(StatementReader.draft(.csv(rows: CSVParser.parse(text)), today: Self.today))
        #expect(d.rows.map(\.amountCents) == [450, -1000])
        #expect(d.rows[0].id == 3)
        let headerless = "2026-11-03,Coffee,-4.50\n2026-11-04,Refund,10.00\n2026-11-05,Lunch,-9.00\n"
        let h = try #require(StatementReader.draft(.csv(rows: CSVParser.parse(headerless)), today: Self.today))
        #expect(h.rows.map(\.amountCents) == [450, -1000, 900])
    }

    @Test func templateParsesNewFileAndMatches() throws {
        let a = "Date,Description,Amount,Balance\n11/03/2026,COFFEE,-4.50,995.50\n11/04/2026,LUNCH,-12.00,983.50\n"
        let b = "Date,Description,Amount,Balance\n12/01/2026,BREAD,-3.00,980.50\n12/02/2026,PAY,100.00,1080.50\n"
        var tpl = try #require(StatementReader.draft(.csv(rows: CSVParser.parse(a)), today: Self.today)).template
        tpl.name = "Checking"
        let other = StatementTemplate(name: "Other", kind: .csv, markers: ["posted", "memo"], dateFormat: "yyyy-MM-dd", amountStyle: .minusIsOut)
        let src = ImportSource.csv(rows: CSVParser.parse(b))
        #expect(StatementReader.match(src, templates: [other, tpl])?.name == "Checking")
        #expect(StatementReader.parse(src, with: tpl, today: Self.today).map(\.amountCents) == [300, -10_000])
    }
}
