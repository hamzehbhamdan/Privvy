import Foundation
import Testing
@testable import MoneyCore

@Suite("Export")
struct ExportTests {
    let today = DayKey(2026, 12, 8)

    var ledger: Ledger {
        Ledger(
            items: [Item(id: "i1", institutionName: "Harbor Bank"), Item(id: "i2", institutionName: "Granite")],
            accounts: [
                Account(id: "chk", itemID: "i1", name: "Everyday Checking", mask: "4821", kind: .depository,
                        subtype: "checking", currentCents: 250_000),
                Account(id: "card", itemID: "i2", name: "Granite Card", mask: "1177", kind: .credit,
                        subtype: "credit card", currentCents: 52_010, limitCents: 500_000),
                Account(id: "brk", itemID: "i1", name: "Brokerage", mask: "9001", kind: .investment,
                        subtype: "brokerage", currentCents: 1_002_674),
            ],
            transactions: [
                Transaction(id: "t1", accountID: "card", day: DayKey(2026, 12, 5), amountCents: 545, name: "STARBUCKS #123",
                            merchantName: "Starbucks", categoryID: .dining),
                Transaction(id: "t2", accountID: "card", day: DayKey(2026, 11, 20), amountCents: 625, name: "STARBUCKS #123",
                            merchantName: "Starbucks", categoryID: .dining),
                Transaction(id: "t3", accountID: "card", day: DayKey(2026, 11, 12), amountCents: 8_138, name: "GREENLEAF MKT",
                            merchantName: "Greenleaf Market", categoryID: .groceries, note: "=SUM(A1:A9) party"),
                Transaction(id: "t4", accountID: "chk", day: DayKey(2026, 12, 1), amountCents: -420_000, name: "ACME PAYROLL",
                            categoryID: .salary),
                Transaction(id: "t5", accountID: "chk", day: DayKey(2026, 10, 3), amountCents: 12_000,
                            name: "Café Rio, \"Downtown\"", merchantName: "Café Rio", categoryID: .dining),
            ],
            securities: [
                Security(id: "s1", ticker: "VTI", name: "Vanguard Total Stock Market ETF", type: "etf"),
                Security(id: "s2", ticker: "BND", name: "Vanguard Total Bond Market ETF", type: "etf"),
            ],
            holdings: [
                Holding(accountID: "brk", securityID: "s2", quantity: Decimal(string: "55.5")!, price: Decimal(string: "72.1034")!,
                        valueCents: 400_174),
                Holding(accountID: "brk", securityID: "s1", quantity: 20, price: Decimal(string: "301.25")!, priceAsOf: today,
                        valueCents: 602_500, costBasisCents: 500_000),
            ],
            investmentTxns: [
                InvestmentTxn(id: "it1", accountID: "brk", securityID: "s1", day: DayKey(2026, 11, 3), type: "buy",
                              quantity: 2, price: 290, amountCents: 58_000, feesCents: 0),
                InvestmentTxn(id: "it2", accountID: "brk", securityID: "s2", day: DayKey(2026, 12, 1), type: "cash",
                              subtype: "dividend", quantity: 0, price: 0, amountCents: -1_234),
            ],
            manualAssets: [ManualAsset(name: "Cash at home", valueCents: 30_000, updatedAt: Date(timeIntervalSince1970: 1_796_000_000))])
    }

    var export: DataExport {
        let days = (0..<10).map { i in
            NetWorthDay(day: today.adding(days: -i), totalCents: 1_000_000 + Cents(i), cashCents: 200_000,
                        investmentsCents: 800_000 + Cents(i), investmentsSource: .reading)
        }
        return DataExport(insights: Insights(ledger: ledger, netWorthDays: days, today: today))
    }

    func ids(_ r: ExportRequest) -> [String] { export.transactions(r).map(\.txn.id) }

    // MARK: Tables

    @Test func transactionsFilterAndUseStatementSigns() {
        #expect(ids(ExportRequest()) == ["t1", "t4", "t2", "t3", "t5"])
        #expect(ids(ExportRequest(range: DayRange(DayKey(2026, 11, 1), DayKey(2026, 11, 30)))) == ["t2", "t3"])
        #expect(ids(ExportRequest(accountIDs: ["chk"])) == ["t4", "t5"])
        #expect(ids(ExportRequest(text: "starbucks")) == ["t1", "t2"])
        #expect(ids(ExportRequest(text: "cafe")) == ["t5"])
        #expect(ids(ExportRequest(text: "party")) == ["t3"])
        let starbucks = MerchantNormalizer.normalize(ledger.transactions[0])
        #expect(ids(ExportRequest(merchantKeys: [starbucks])) == ["t1", "t2"])
        #expect(ids(ExportRequest(categoryIDs: [.groceries])) == ["t3"])
        #expect(ids(ExportRequest(direction: .moneyIn)) == ["t4"])
        #expect(ids(ExportRequest(direction: .moneyOut)) == ["t1", "t2", "t3", "t5"])
        #expect(ids(ExportRequest(minCents: 1_000)) == ["t4", "t3", "t5"])
        #expect(ids(ExportRequest(maxCents: 1_000)) == ["t1", "t2"])
        // Spending and income go by how each transaction counts, not its sign.
        #expect(Set(ids(ExportRequest(direction: .income))) == Set(export.transactions(ExportRequest()).filter { $0.flow == .income }.map(\.txn.id)))
        #expect(ids(ExportRequest(direction: .income)).contains("t4"))
        #expect(!ids(ExportRequest(direction: .spending)).contains("t4"))

        let table = export.table(.transactions, ExportRequest())
        #expect(table.columns.map(\.title) == ["Date", "Merchant", "Description", "Category", "Type", "Amount", "Account", "Status", "Note"])
        // Money out is negative, money in positive, as on a bank statement.
        #expect(table.rows[0][5] == .money(-545))
        #expect(table.rows[1][5] == .money(420_000))
        #expect(table.rows[0][4] == .text("Spending"))
        #expect(table.rows[1][4] == .text("Income"))
        #expect(table.rows[0][6] == .text("Granite Card ••1177"))
        #expect(table.rows[0][0] == .day(DayKey(2026, 12, 5)))
    }

    @Test func otherTables() {
        let all = export.table(.accounts, ExportRequest())
        #expect(all.rows.count == 4)
        #expect(all.rows[3][0] == .text("Cash at home"))
        #expect(all.rows[1][1] == .text("Granite"))
        #expect(all.rows[1][2] == .text("Credit card"))
        // Picking accounts leaves out manual assets, which belong to none.
        #expect(export.table(.accounts, ExportRequest(accountIDs: ["card"])).rows.count == 1)

        let holdings = export.table(.holdings, ExportRequest())
        #expect(holdings.rows.map { $0[1] } == [.text("VTI"), .text("BND")])
        #expect(holdings.rows[0][9] == .money(102_500))
        #expect(holdings.rows[1][9] == .empty)
        #expect(holdings.rows[1][4] == .number(Decimal(string: "55.5")!))
        #expect(holdings.rows[1][5] == .dollars(Decimal(string: "72.1034")!))
        #expect(export.holdings(ExportRequest(investment: "bond")).map(\.securityID) == ["s2"])
        #expect(export.holdings(ExportRequest(investment: "vti")).map(\.securityID) == ["s1"])

        let activity = export.table(.investmentActivity, ExportRequest())
        #expect(activity.rows.map { $0[2] } == [.text("BND"), .text("VTI")])
        #expect(activity.rows[0][8] == .money(1_234))
        #expect(activity.rows[1][8] == .money(-58_000))
        #expect(activity.rows[0][5] == .text("Dividend"))
        #expect(export.activity(ExportRequest(investment: "VTI")).map(\.id) == ["it1"])

        let worth = export.table(.netWorth, ExportRequest(range: DayRange(today.adding(days: -2), today)))
        #expect(worth.rows.map { $0[0] } == [.day(today.adding(days: -2)), .day(today.adding(days: -1)), .day(today)])
    }

    /// Blank, not zero.
    @Test func whatTheBankLeftOutIsBlank() {
        var ledger = self.ledger
        ledger.holdings = [Holding(accountID: "brk", securityID: "s1", quantity: 0, price: 0, valueCents: 0, costBasisCents: 5_000, incomplete: true)]
        ledger.investmentTxns = [InvestmentTxn(id: "p", accountID: "brk", securityID: "s1", day: DayKey(2026, 11, 3), type: "buy", quantity: 0,
                                               price: 0, amountCents: 0, incomplete: true)]
        let export = DataExport(insights: Insights(ledger: ledger, netWorthDays: [], today: today))
        let held = export.table(.holdings, ExportRequest()).rows[0], traded = export.table(.investmentActivity, ExportRequest()).rows[0]
        #expect([held[4], held[5], held[7], held[9]] == [.empty, .empty, .empty, .empty] && held[8] == .money(5_000))
        #expect([traded[6], traded[7], traded[8]] == [.empty, .empty, .empty])
    }

    @Test func summaryTitleAndFileName() {
        let coffee = export.summary(ExportRequest(text: "starbucks"))
        #expect(coffee.title == "Starbucks transactions")
        #expect(coffee.detail == "All dates · 2 transactions · CSV")
        #expect(coffee.moneyOutCents == 1_170)
        #expect(coffee.moneyInCents == 0)
        #expect(export.title(ExportRequest(merchantKeys: [], merchantLabel: "Coffee")) == "Coffee transactions")
        #expect(export.title(ExportRequest(categoryIDs: [.groceries])) == "Groceries transactions")
        #expect(export.title(ExportRequest(direction: .income)) == "Income transactions")
        #expect(export.title(ExportRequest(direction: .moneyIn)) == "Transactions")
        #expect(export.title(ExportRequest(accountIDs: ["card"])) == "Granite Card transactions")
        #expect(export.title(ExportRequest(datasets: [.holdings], investment: "vti")) == "VTI holdings")
        #expect(export.title(ExportRequest(datasets: [.transactions, .holdings])) == "Your data")
        #expect(export.title(ExportRequest(datasets: ExportRequest.Dataset.allCases)) == "All your data")
        let nov = export.summary(ExportRequest(datasets: [.transactions, .accounts], format: .excel,
                                               range: DayRange(DayKey(2026, 11, 1), DayKey(2026, 11, 30))))
        #expect(nov.detail == "Nov 1–30 · 2 transactions · 4 accounts · Excel")
        #expect(nov.rowCount == 6)

        #expect(export.fileName(ExportRequest(text: "starbucks")) == "Privvy – Starbucks transactions – 2026-12-08.csv")
        #expect(export.fileName(ExportRequest(format: .excel), demo: true) == "Privvy Demo – Transactions – 2026-12-08.xlsx")
        #expect(export.fileName(ExportRequest(datasets: [.transactions, .holdings])).hasSuffix(".zip"))
        #expect(export.fileName(ExportRequest(text: "a/b:c")) == "Privvy – A B C transactions – 2026-12-08.csv")
    }

    // MARK: CSV

    @Test func csvEscapesAndFormats() {
        #expect(CSVWriter.field("plain") == "plain")
        #expect(CSVWriter.field("a,b") == "\"a,b\"")
        #expect(CSVWriter.field("say \"hi\"") == "\"say \"\"hi\"\"\"")
        #expect(CSVWriter.field("two\nlines") == "\"two\nlines\"")
        // Text a spreadsheet would run as a formula can't.
        #expect(CSVWriter.field("=SUM(A1)") == "'=SUM(A1)")
        #expect(CSVWriter.field("+1 555") == "'+1 555")
        #expect(CSVWriter.field("@cmd") == "'@cmd")
        #expect(CSVWriter.field("-5 off") == "'-5 off")
        #expect(CSVWriter.field(.money(-545)) == "-5.45")
        #expect(CSVWriter.field(.money(100)) == "1.00")
        #expect(CSVWriter.field(.money(-420_000)) == "-4200.00")
        #expect(CSVWriter.field(.money(7)) == "0.07")
        #expect(CSVWriter.field(.dollars(Decimal(string: "72.1034")!)) == "72.1034")
        #expect(CSVWriter.field(.number(20)) == "20")
        #expect(CSVWriter.field(.day(DayKey(2026, 12, 5))) == "2026-12-05")
        #expect(CSVWriter.field(.empty) == "")

        let data = CSVWriter.data(export.table(.transactions, ExportRequest()))
        #expect(data.prefix(3) == Data([0xEF, 0xBB, 0xBF]))
        let text = String(decoding: data.dropFirst(3), as: UTF8.self)
        let lines = text.components(separatedBy: "\r\n")
        #expect(lines.count == 7)   // header, 5 rows, and the empty string after the last line end
        #expect(lines[0] == "Date,Merchant,Description,Category,Type,Amount,Account,Status,Note")
        #expect(lines[1] == "2026-12-05,Starbucks,STARBUCKS #123,Drinks & dining,Spending,-5.45,Granite Card ••1177,Posted,")
        #expect(lines[4].hasSuffix(",'=SUM(A1:A9) party"))
        #expect(lines[5].contains(",\"Café Rio, \"\"Downtown\"\"\","))
    }

    /// A file says what an unknown cadence is; the app's words cover the rest.
    @Test func cadenceWords() {
        #expect(DataExport.often(.unknown) == "Irregular" && DataExport.often(.monthly) == "Monthly")
    }

    // MARK: Zip and Excel

    @Test func crc32() {
        #expect(CRC32.checksum(Data("123456789".utf8)) == 0xCBF4_3926)
        #expect(CRC32.checksum(Data()) == 0)
    }

    @Test func zipReadsBack() throws {
        let files = [(path: "Transactions.csv", data: Data("a,b\r\n".utf8)), (path: "Café.csv", data: Data(repeating: 7, count: 1000))]
        let zip = try ZipWriter.data(files)
        let read = try Self.unzip(zip)
        #expect(read.map(\.path) == ["Transactions.csv", "Café.csv"])
        #expect(read.map(\.data) == files.map(\.data))
        try Self.checkWithUnzip(zip, name: "x.zip")
    }

    @Test func excelWorkbook() throws {
        let r = ExportRequest(datasets: [.transactions, .holdings], format: .excel)
        let data = try export.data(r)
        let parts = try Self.unzip(data)
        #expect(parts.map(\.path) == ["[Content_Types].xml", "_rels/.rels", "docProps/app.xml", "xl/workbook.xml",
                                      "xl/_rels/workbook.xml.rels", "xl/styles.xml", "xl/worksheets/sheet1.xml",
                                      "xl/worksheets/sheet2.xml"])
        // Every part is well-formed XML.
        for part in parts {
            let parser = XMLParser(data: part.data)
            #expect(parser.parse(), "\(part.path) isn't well-formed XML")
        }
        let sheet = String(decoding: parts[6].data, as: UTF8.self)
        #expect(sheet.contains("<c r=\"A1\" s=\"1\" t=\"inlineStr\"><is><t xml:space=\"preserve\">Date</t></is></c>"))
        #expect(sheet.contains("<c r=\"F2\" s=\"2\"><v>-5.45</v></c>"))
        #expect(sheet.contains("<c r=\"A2\" s=\"3\"><v>\(XLSXWriter.serial(DayKey(2026, 12, 5)))</v></c>"))
        // A formula-looking note stays text.
        #expect(sheet.contains("<t xml:space=\"preserve\">=SUM(A1:A9) party</t>"))
        #expect(!sheet.contains("<f>"))
        #expect(sheet.contains("Café Rio, &quot;Downtown&quot;"))
        #expect(sheet.contains("<autoFilter ref=\"A1:I6\"/>"))
        let workbook = String(decoding: parts[3].data, as: UTF8.self)
        #expect(workbook.contains("<sheet name=\"Transactions\" sheetId=\"1\" r:id=\"rId1\"/>"))
        #expect(workbook.contains("<sheet name=\"Holdings\" sheetId=\"2\" r:id=\"rId2\"/>"))
        try Self.checkWithUnzip(data, name: "x.xlsx")
    }

    @Test func excelDetails() {
        #expect(XLSXWriter.serial(DayKey(1970, 1, 1)) == 25_569)
        #expect(XLSXWriter.serial(DayKey(2025, 1, 1)) == 45_658)
        #expect([0, 25, 26, 51, 701, 702].map(XLSXWriter.column) == ["A", "Z", "AA", "AZ", "ZZ", "AAA"])
        #expect(XLSXWriter.sheetNames(["Transactions", "Transactions", "A:B/C?", String(repeating: "x", count: 40)])
                == ["Transactions", "Transactions 2", "ABC", String(repeating: "x", count: 31)])
        #expect(XLSXWriter.escape("<a & \"b\">\u{0001}\u{0008}ok\t") == "&lt;a &amp; &quot;b&quot;&gt;ok\t")
    }

    @Test func csvExportOfSeveralTablesIsAZip() throws {
        let data = try export.data(ExportRequest(datasets: [.transactions, .accounts]))
        #expect(try Self.unzip(data).map(\.path) == ["Transactions.csv", "Accounts.csv"])
        let one = try export.data(ExportRequest())
        #expect(one.prefix(3) == Data([0xEF, 0xBB, 0xBF]))
    }

    // MARK: Requests

    @Test func requestsRoundTripAndTolerateOtherVersions() throws {
        let full = ExportRequest(datasets: [.transactions, .holdings], format: .excel, range: DayRange(DayKey(2026, 11, 1), today),
                                 accountIDs: ["chk", "card"], text: "coffee", merchantKeys: ["starbucks"], merchantLabel: "Coffee",
                                 categoryIDs: [.dining], investment: "VTI", minCents: 100, maxCents: 9_999, direction: .moneyOut)
        let data = try JSONEncoder().encode(full)
        #expect(try JSONDecoder().decode(ExportRequest.self, from: data) == full)
        #expect(try JSONDecoder().decode(ExportRequest.self, from: Data("{}".utf8)) == ExportRequest())
        let other = try JSONDecoder().decode(ExportRequest.self, from: Data(#"{"datasets":["futureThing","accounts"],"format":"excel","direction":"sideways"}"#.utf8))
        #expect(other.datasets == [.accounts])
        #expect(other.format == .excel)
        #expect(other.direction == .all)
    }

    @Test func readsRequestsFromASentence() {
        #expect(ExportIntent.wants("Export my Starbucks transactions as a CSV"))
        #expect(ExportIntent.wants("can I get that in a spreadsheet?"))
        #expect(ExportIntent.wants("download my transactions"))
        #expect(!ExportIntent.wants("How much did I spend on coffee?"))
        #expect(!ExportIntent.wants("What's my net worth?"))

        func parse(_ q: String) -> ExportIntent.Parsed { ExportIntent.parse(q, ledger: ledger, today: today) }

        let a = parse("Export my Starbucks transactions from last month as a CSV")
        #expect(a.request.datasets == [.transactions])
        #expect(a.request.format == .csv)
        #expect(a.request.range == DayRange(DayKey(2026, 11, 1), DayKey(2026, 11, 30)))
        #expect(a.phrase == "starbucks")
        #expect(a.request.accountIDs == nil)

        let b = parse("Download my Granite Card spending over $50 to Excel")
        #expect(b.request.format == .excel)
        #expect(b.request.accountIDs == ["card"])
        #expect(b.request.minCents == 5_001)
        #expect(b.request.direction == .spending)
        #expect(b.phrase == nil)

        let c = parse("spreadsheet of my VTI trades this year")
        #expect(c.request.datasets == [.investmentActivity])
        #expect(c.request.investment == "VTI")
        #expect(c.request.format == .excel)
        #expect(c.request.range == DayRange(DayKey(2026, 1, 1), today))

        #expect(parse("export everything").request.datasets == ExportRequest.Dataset.allCases)
        #expect(parse("export transactions on the card ending in 4821").request.accountIDs == ["chk"])
        #expect(parse("export my checking account transactions").request.accountIDs == ["chk"])
        #expect(parse("export my credit card transactions to csv").request.accountIDs == ["card"])
        #expect(parse("export my holdings").request.datasets == [.holdings])
        #expect(parse("export my holdings in all my accounts").request.datasets == [.holdings])
        #expect(parse("export my holdings in all my accounts").request.accountIDs == nil)
        #expect(parse("export my grocery transactions").request.categoryIDs == [.groceries])
        #expect(parse("export my grocery transactions").phrase == nil)
        #expect(parse("export my net worth history as a spreadsheet").request.datasets == [.netWorth])
        #expect(parse("export my bills and subscriptions").request.datasets == [.recurring])
        #expect(parse("export my income this year").request.direction == .income)
        #expect(parse("export my accounts and balances").request.datasets == [.accounts])
    }

    @Test func followUpsAndPieces() {
        #expect(ExportIntent.format(in: "as a spreadsheet") == .excel)
        #expect(ExportIntent.format(in: "csv please") == .csv)
        #expect(ExportIntent.format(in: "export it") == nil)
        #expect(ExportIntent.refersBack("can I get that as a spreadsheet?"))
        #expect(ExportIntent.refersBack("export those"))
        #expect(!ExportIntent.refersBack("export my transactions this year"))
        #expect(ExportIntent.accounts(named: "credit card", ledger: ledger) == ["card"])
        #expect(ExportIntent.accounts(named: "4821", ledger: ledger) == ["chk"])
        #expect(ExportIntent.accounts(named: "Harbor Bank", ledger: ledger) == ["chk", "brk"])
        #expect(ExportIntent.accounts(named: "", ledger: ledger).isEmpty)

        func parse(_ q: String) -> ExportIntent.Parsed { ExportIntent.parse(q, ledger: ledger, today: today) }
        #expect(!parse("can I get that as a spreadsheet?").namesSubject)
        #expect(!parse("can I get that as a spreadsheet?").namedTables)
        #expect(parse("can I get that as a spreadsheet?").format == .excel)
        #expect(parse("export my holdings").namedTables)
        #expect(parse("export my starbucks transactions").namesSubject)
        #expect(parse("export my checking transactions").namesSubject)
        #expect(parse("export it").format == nil)

        let card = parse("Download my credit card transactions over $50 this year")
        #expect(card.request.accountIDs == ["card"])
        #expect(card.request.minCents == 5_001)
        #expect(card.request.range == DayRange(DayKey(2026, 1, 1), today))
        #expect(card.phrase == nil)
    }

    // MARK: Helpers

    /// Reads a stored (uncompressed) zip by walking its local headers, checking each file's CRC.
    static func unzip(_ data: Data) throws -> [(path: String, data: Data)] {
        struct Bad: Error {}
        let b = [UInt8](data)
        func u16(_ i: Int) -> Int { Int(b[i]) | Int(b[i + 1]) << 8 }
        func u32(_ i: Int) -> UInt32 { UInt32(b[i]) | UInt32(b[i + 1]) << 8 | UInt32(b[i + 2]) << 16 | UInt32(b[i + 3]) << 24 }
        var out: [(String, Data)] = []
        var i = 0
        while i + 30 <= b.count, u32(i) == 0x0403_4B50 {
            guard u16(i + 8) == 0 else { throw Bad() }
            let crc = u32(i + 14), size = Int(u32(i + 18)), nameLength = u16(i + 26), extra = u16(i + 28)
            let name = String(decoding: b[(i + 30)..<(i + 30 + nameLength)], as: UTF8.self)
            let start = i + 30 + nameLength + extra
            let body = Data(b[start..<(start + size)])
            guard CRC32.checksum(body) == crc else { throw Bad() }
            out.append((name, body))
            i = start + size
        }
        return out
    }

    /// Asks the system's own unzip to test the archive, when it's there: a second opinion on the format.
    static func checkWithUnzip(_ data: Data, name: String) throws {
        #if os(macOS)
        let tool = URL(fileURLWithPath: "/usr/bin/unzip")
        guard FileManager.default.isExecutableFile(atPath: tool.path) else { return }
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent(name)
        try data.write(to: file)
        let p = Process()
        p.executableURL = tool
        p.arguments = ["-tq", file.path]
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = pipe
        try p.run()
        p.waitUntilExit()
        let output = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        #expect(p.terminationStatus == 0, "unzip -t: \(output)")
        #endif
    }
}
