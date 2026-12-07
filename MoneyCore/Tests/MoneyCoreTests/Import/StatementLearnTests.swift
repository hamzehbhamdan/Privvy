import Testing
import Foundation
@testable import MoneyCore

@Suite struct StatementLearnTests {
    static let today = DayKey(2026, 12, 7)

    // MARK: CSV

    @Test func userFlipsTheSign() throws {
        // Two charges and two payments: the draft cannot tell which sign is money out and guesses a minus means out.
        let a = "Date,Description,Amount\n11/03/2026,COFFEE,4.50\n11/04/2026,REFUND,-20.00\n11/05/2026,LUNCH,12.00\n11/06/2026,PAYMENT,-100.00\n"
        let src = ImportSource.csv(rows: CSVParser.parse(a))
        let d = try #require(StatementReader.draft(src, today: Self.today))
        #expect(d.template.amountStyle == .minusIsOut)
        #expect(d.rows[0].amountCents == -450)          // wrong: the coffee is a charge

        let samples = [
            ConfirmedSample(rowID: d.rows[0].id, day: DayKey(2026, 11, 3), description: "COFFEE", amountCents: 450),
            ConfirmedSample(rowID: d.rows[1].id, day: DayKey(2026, 11, 4), description: "REFUND", amountCents: -2000),
        ]
        let learned = try #require(StatementReader.learn(src, draft: d.template, samples: samples, name: "Orchard Card", today: Self.today))
        #expect(learned.name == "Orchard Card")
        #expect(learned.amountStyle == .minusIsIn)
        #expect(StatementReader.parse(src, with: learned, today: Self.today).map(\.amountCents) == [450, -2000, 1200, -10_000])

        let next = ImportSource.csv(rows: CSVParser.parse("Date,Description,Amount\n12/01/2026,BREAD,3.00\n12/02/2026,PAY,-50.00\n"))
        #expect(StatementReader.match(next, templates: [learned])?.name == "Orchard Card")
        #expect(StatementReader.parse(next, with: learned, today: Self.today).map(\.amountCents) == [300, -5000])
    }

    @Test func userCorrectsSwappedDayAndMonth() throws {
        // 4 Jan, 4 Feb, 4 Mar: read month-first it looks like three days in April, so the draft guesses wrong.
        let a = "Date,Description,Amount\n04/01/2026,RENT,-700.00\n04/02/2026,RENT,-700.00\n04/03/2026,RENT,-700.00\n"
        let src = ImportSource.csv(rows: CSVParser.parse(a))
        let d = try #require(StatementReader.draft(src, today: Self.today))
        #expect(d.template.dateFormat == "MM/dd/yyyy")
        #expect(d.rows[0].day == DayKey(2026, 4, 1))

        let samples = [
            ConfirmedSample(rowID: d.rows[0].id, day: DayKey(2026, 1, 4), description: "RENT", amountCents: 70_000),
            ConfirmedSample(rowID: d.rows[1].id, day: DayKey(2026, 2, 4), description: "RENT", amountCents: 70_000),
        ]
        let learned = try #require(StatementReader.learn(src, draft: d.template, samples: samples, name: "UK", today: Self.today))
        #expect(learned.dateFormat == "dd/MM/yyyy")
        let b = ImportSource.csv(rows: CSVParser.parse("Date,Description,Amount\n05/04/2026,SHOP,-10.00\n"))
        #expect(StatementReader.parse(b, with: learned, today: Self.today).first?.day == DayKey(2026, 4, 5))
    }

    @Test func csvTrimsDescriptionToOneColumn() throws {
        let a = "Date,Description,Memo,Amount\n11/03/2026,COFFEE,card 1234,-4.50\n11/04/2026,LUNCH,card 1234,-12.00\n"
        let src = ImportSource.csv(rows: CSVParser.parse(a))
        var draft = try #require(StatementReader.draft(src, today: Self.today)).template
        draft.csv?.description = [1, 2]                  // pretend the draft joined description and memo
        let samples = [ConfirmedSample(rowID: 1, day: DayKey(2026, 11, 3), description: "COFFEE", amountCents: 450)]
        let learned = try #require(StatementReader.learn(src, draft: draft, samples: samples, name: "X", today: Self.today))
        #expect(learned.csv?.description == [1])
        #expect(StatementReader.parse(src, with: learned, today: Self.today).map(\.description) == ["COFFEE", "LUNCH"])
    }

    @Test func csvAmountVersusBalanceColumn() throws {
        // No headers to go by: the draft takes the left number as the amount, but it is the running balance.
        let a = "2026-11-03,COFFEE,995.50,-4.50\n2026-11-04,LUNCH,983.50,-12.00\n2026-11-05,PAY,2983.50,2000.00\n"
        let src = ImportSource.csv(rows: CSVParser.parse(a))
        var draft = try #require(StatementReader.draft(src, today: Self.today)).template
        draft.csv?.amount = 2
        draft.csv?.balance = 3
        draft.csv?.paidOut = nil; draft.csv?.paidIn = nil
        draft.amountStyle = .minusIsOut
        let samples = [
            ConfirmedSample(rowID: 0, day: DayKey(2026, 11, 3), description: "COFFEE", amountCents: 450),
            ConfirmedSample(rowID: 2, day: DayKey(2026, 11, 5), description: "PAY", amountCents: -200_000),
        ]
        let learned = try #require(StatementReader.learn(src, draft: draft, samples: samples, name: "Y", today: Self.today))
        #expect(learned.csv?.amount == 3)
        #expect(learned.csv?.balance == 2)
        #expect(StatementReader.parse(src, with: learned, today: Self.today).map(\.balanceCents) == [99_550, 98_350, 298_350])
    }

    @Test func inconsistentSamplesGiveNil() throws {
        let a = "Date,Description,Amount\n11/03/2026,COFFEE,-4.50\n11/04/2026,LUNCH,-12.00\n"
        let src = ImportSource.csv(rows: CSVParser.parse(a))
        let d = try #require(StatementReader.draft(src, today: Self.today))
        let samples = [ConfirmedSample(rowID: 1, day: DayKey(2026, 11, 3), description: "COFFEE", amountCents: 99_999)]
        #expect(StatementReader.learn(src, draft: d.template, samples: samples, name: "Z", today: Self.today) == nil)
    }

    // MARK: PDF

    @Test func pdfUserTrimsPaymentTypeAndTemplateWorksNextMonth() throws {
        let nov = ImportSource.pdf(lines: StmtFx.ukNovember())
        let d = try #require(StatementReader.draft(nov, today: Self.today))
        let samples = [
            ConfirmedSample(rowID: d.rows[0].id, day: DayKey(2026, 11, 3), description: "TESCO STORES 3214", amountCents: 4520),
            ConfirmedSample(rowID: d.rows[1].id, day: DayKey(2026, 11, 3), description: "NETFLIX.COM", amountCents: 1099),
        ]
        let learned = try #require(StatementReader.learn(nov, draft: d.template, samples: samples, name: "Barclays Current", today: Self.today))
        #expect(learned.name == "Barclays Current")
        let rows = StatementReader.parse(nov, with: learned, today: Self.today)
        #expect(rows.count == 9)
        #expect(rows[0].description == "TESCO STORES 3214")
        #expect(rows[3].description == "J SMITH RENT NOVEMBER 2026 REF 8841")

        let dec = ImportSource.pdf(lines: StmtFx.ukDecember())
        #expect(StatementReader.match(dec, templates: [learned])?.name == "Barclays Current")
        let decRows = StatementReader.parse(dec, with: learned, today: Self.today)
        #expect(decRows.map(\.description) == ["WAITROSE 0042", "ACME PAYROLL LTD", "GYM MEMBERSHIP"])
        #expect(decRows.map(\.amountCents) == [6210, -250_000, 3000])
    }

    @Test func pdfUserFlipsSignOfSingleColumn() throws {
        // A card statement with as many credits as charges: the draft can't tell, the user fixes it.
        let lines = StmtFx.singleColumn(
            title: "Orchard Rewards Card", period: "Billing period 11/01/2026 - 11/30/2026", header: ["Date", "Description", "Amount"],
            preface: [], rows: [("11/04", "AMAZON", "54.20"), ("11/06", "PAYMENT THANK YOU", "-500.00"),
                                ("11/09", "UBER TRIP", "23.45"), ("11/12", "REFUND SHOP", "-12.50")], trailer: [])
        let src = ImportSource.pdf(lines: lines)
        let d = try #require(StatementReader.draft(src, today: Self.today))
        #expect(d.template.amountStyle == .minusIsOut)
        #expect(d.rows[0].amountCents == -5420)
        let samples = [
            ConfirmedSample(rowID: d.rows[0].id, day: DayKey(2026, 11, 4), description: "AMAZON", amountCents: 5420),
            ConfirmedSample(rowID: d.rows[1].id, day: DayKey(2026, 11, 6), description: "PAYMENT THANK YOU", amountCents: -50_000),
        ]
        let learned = try #require(StatementReader.learn(src, draft: d.template, samples: samples, name: "Card", today: Self.today))
        #expect(learned.amountStyle == .minusIsIn)
        #expect(StatementReader.parse(src, with: learned, today: Self.today).map(\.amountCents) == [5420, -50_000, 2345, -1250])
    }

    @Test func pdfUserFixesDateFormat() throws {
        // "04/01" is 4 January in this bank's statements, not April 1.
        let lines = StmtFx.singleColumn(
            title: "Some Bank", period: "Account statement", header: ["Date", "Description", "Amount"], preface: [],
            rows: [("04/01/2026", "RENT", "-700.00"), ("04/02/2026", "RENT", "-700.00"), ("04/03/2026", "RENT", "-700.00")], trailer: [])
        let src = ImportSource.pdf(lines: lines)
        let d = try #require(StatementReader.draft(src, today: Self.today))
        #expect(d.template.dateFormat == "MM/dd/yyyy")
        let samples = [ConfirmedSample(rowID: d.rows[0].id, day: DayKey(2026, 1, 4), description: "RENT", amountCents: 70_000)]
        let learned = try #require(StatementReader.learn(src, draft: d.template, samples: samples, name: "Some", today: Self.today))
        #expect(learned.dateFormat == "dd/MM/yyyy")
        #expect(StatementReader.parse(src, with: learned, today: Self.today).map(\.day) == [DayKey(2026, 1, 4), DayKey(2026, 2, 4), DayKey(2026, 3, 4)])
    }

    @Test func pdfUserFixesAmountVersusBalanceColumn() throws {
        let nov = StmtFx.oddColumns(rows: [
            ("03 Nov 26", "TESCO STORES", "1,000.00", "-45.20"), ("04 Nov 26", "ACME PAYROLL", "3,454.80", "2,500.00"),
            ("06 Nov 26", "RENT", "2,704.80", "-750.00"), ("09 Nov 26", "SHELL", "2,664.80", "-40.00"),
        ])
        let src = ImportSource.pdf(lines: nov)
        let d = try #require(StatementReader.draft(src, today: Self.today))
        // Both numeric columns are filled on every row, so the draft reads the left one as the amount.
        #expect(d.template.pdf?.amount != nil && d.template.pdf?.balance != nil)
        #expect(d.rows[0].amountCents != 4520)

        let samples = [
            ConfirmedSample(rowID: d.rows[0].id, day: DayKey(2026, 11, 3), description: "TESCO STORES", amountCents: 4520),
            ConfirmedSample(rowID: d.rows[1].id, day: DayKey(2026, 11, 4), description: "ACME PAYROLL", amountCents: -250_000),
        ]
        let learned = try #require(StatementReader.learn(src, draft: d.template, samples: samples, name: "Metro", today: Self.today))
        #expect(StatementReader.parse(src, with: learned, today: Self.today).map(\.amountCents) == [4520, -250_000, 75_000, 4000])
        #expect(StatementReader.parse(src, with: learned, today: Self.today).map(\.balanceCents) == [100_000, 345_480, 270_480, 266_480])

        // A second statement of the same bank: matched by its markers and read correctly.
        let dec = ImportSource.pdf(lines: StmtFx.oddColumns(rows: [
            ("02 Dec 26", "WAITROSE", "2,602.70", "-62.10"), ("05 Dec 26", "ACME PAYROLL", "5,102.70", "2,500.00"),
        ]))
        #expect(StatementReader.match(dec, templates: [learned])?.name == "Metro")
        let rows = StatementReader.parse(dec, with: learned, today: Self.today)
        #expect(rows.map(\.amountCents) == [6210, -250_000])
        #expect(rows.map(\.day) == [DayKey(2026, 12, 2), DayKey(2026, 12, 5)])
    }
}
