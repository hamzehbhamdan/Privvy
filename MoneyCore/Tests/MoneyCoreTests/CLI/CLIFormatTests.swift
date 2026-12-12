// What the finances tool prints: JSON with a fixed schema (pinned by golden files), plain tables, and CSV.
import Foundation
import Testing
@testable import MoneyCore

/// One fixed sample per kind of payload. No clocks, so the golden files never change by themselves.
enum CLISamples {
    static let upcoming = [
        CLIUpcoming(day: "2026-12-11", title: "Rent", amountCents: 150_000, kind: "bill"),
        CLIUpcoming(day: "2026-12-12", title: "Netflix", amountCents: 1_599, kind: "subscription"),
    ]
    static let checking = CLIAccount(
        id: "acc-1", name: "Everyday Checking", institution: "First Bank", kind: "checking", subtype: "checking",
        mask: "1234", balanceCents: 245_067, availableCents: 240_000, limitCents: nil, currency: "USD",
        includeInNetWorth: true, hidden: false, balanceAsOf: "2026-12-09T08:30:00Z")
    static let card = CLIAccount(
        id: "acc-2", name: "Travel Card", institution: "Big Card Co", kind: "credit", subtype: nil, mask: nil,
        balanceCents: -48_210, availableCents: nil, limitCents: 1_000_000, currency: "USD", includeInNetWorth: true,
        hidden: true, balanceAsOf: nil)
    static let tx1 = CLITransaction(
        id: "tx-1", day: "2026-12-08", account: "Everyday Checking", accountID: "acc-1", merchant: "Joe's Café ☕",
        name: "JOES CAFE 0042", amountCents: -1_250, category: "Dining", categoryID: "cat-dining", pending: false,
        note: "with Sam")
    static let tx2 = CLITransaction(
        id: "tx-2", day: "2026-12-07", account: "Everyday Checking", accountID: "acc-1", merchant: "Paycheck",
        name: "ACME PAYROLL", amountCents: 300_000, category: "Income", categoryID: "cat-income", pending: true,
        note: nil)

    static let payloads: [(type: String, payload: CLIPayload)] = [
        ("status", .status(CLIStatus(
            profile: "test", demo: true, cliLocked: false, unlockedUntil: "2026-12-10T08:30:00Z", access: "read",
            unlockFor: "24h", lockAfter: "5m", saveQuestions: false, syncMode: "icloud",
            lastSyncWithIPhone: "2026-12-09T07:00:00Z", engine: "ollama:llama3"))),
        ("summary", .summary(CLISummary(
            demo: false, asOf: "2026-12-09", netWorthCents: 12_345_600, monthSpentCents: 182_345,
            budgetPlanCents: 400_000, freeToSpendCents: 217_655, budgetStatus: "on-track", upcoming: upcoming,
            lastSyncWithIPhone: nil))),
        ("accounts", .accounts(CLIAccounts(
            demo: false, accounts: [checking, card], assetsCents: 245_067, debtsCents: 48_210,
            netWorthCents: 196_857))),
        ("transactions", .transactions(CLITransactions(
            demo: false, from: "2026-12-01", to: "2026-12-09", count: 2, matched: 12, truncated: true,
            spendingCents: 98_000,
            incomeCents: 300_000, transactions: [tx1, tx2]))),
        ("spending", .spending(CLISpending(
            demo: false, month: "2026-11", by: "category", totalCents: 250_000, previousTotalCents: 200_000,
            rows: [CLISpendingRow(key: "cat-dining", name: "Dining", cents: 90_000, previousCents: 60_000,
                                  changeCents: 30_000)]))),
        ("budget", .budget(CLIBudget(
            demo: false, month: "2026-12", planCents: 400_000, spentCents: 182_345, billsDueCents: 150_000,
            freeToSpendCents: 67_655, safePerDayCents: 3_075, status: "on-track", daysLeft: 22,
            lines: [CLIBudgetLine(category: "Dining", targetCents: 60_000, spentCents: 45_000, leftCents: 15_000,
                                  projectedCents: 58_000, status: "on-track", roomPerDayCents: 680)]))),
        ("bills", .bills(CLIBills(demo: false, bills: [
            CLIBill(merchant: "Netflix", category: "Entertainment", cadence: "monthly", typicalCents: 1_599,
                    nextDay: "2026-12-12", subscription: true, amountVaries: false),
            CLIBill(merchant: "City Power", category: "Utilities", cadence: "monthly", typicalCents: 8_000,
                    nextDay: nil, subscription: false, amountVaries: true),
        ]))),
        ("networth", .networth(CLINetWorth(
            demo: false, netWorthCents: 12_345_600, checkingCents: 245_067, savingsCents: 1_000_000,
            cashCents: 5_000, investmentsCents: 11_500_000, owedCents: 404_467,
            change: CLINetWorthChange(range: "3m", startDay: "2026-09-09", startCents: 11_000_000,
                                      endCents: 12_345_600, deltaCents: 1_345_600),
            history: [CLIDayValue(day: "2026-09-09", cents: 11_000_000),
                      CLIDayValue(day: "2026-12-09", cents: 12_345_600)]))),
        ("cashflow", .cashflow(CLICashFlow(demo: false, months: [
            CLIMonthFlow(month: "2026-10", incomeCents: 500_000, spendingCents: 420_000, netCents: 80_000),
            CLIMonthFlow(month: "2026-11", incomeCents: 500_000, spendingCents: 520_000, netCents: -20_000),
        ]))),
        ("investments", .investments(CLIInvestments(
            demo: false, totalCents: 11_500_000,
            holdings: [CLIHolding(account: "Brokerage", ticker: "VTI", name: "Total Market ETF", quantity: "10.5",
                                  priceCents: 27_000, valueCents: 283_500, costBasisCents: 250_000,
                                  gainCents: 33_500),
                       CLIHolding(account: "Brokerage", ticker: nil, name: "Money Market", quantity: "100",
                                  priceCents: nil, valueCents: 10_000, costBasisCents: nil, gainCents: nil)],
            returnPercent: 4.25, returnRange: "3m"))),
        ("answer", .answer(CLIAnswer(
            demo: false, question: "How much on food?", answer: "You spent $900.00 on Dining in November.\nThat is up.",
            answeredBy: "apple",
            sources: [CLISource(title: "Spending", detail: "November by category", value: "$900.00"),
                      CLISource(title: "Budget", detail: "Dining target", value: nil)],
            followUps: ["What about October?"], exports: [CLIExportNote(title: "Dining", format: "csv")],
            files: [CLIExportFile(title: "Dining", filename: "dining.csv", csv: "a,b\r\n1,2\r\n")],
            note: "One figure is a guess."))),
        ("settings", .settings(CLISettings(access: "read", unlockFor: "24h", lockAfter: "5m", saveQuestions: true))),
        ("unlocked", .unlocked(CLIUnlocked(unlockedUntil: "2026-12-10T08:30:00Z"))),
        ("locked", .locked(CLILocked())),
    ]

    static var allTypes: [String] { payloads.map(\.type) }
}

@Suite("CLI format")
struct CLIFormatTests {
    static let en = Locale(identifier: "en_US")
    static let now = CLITableWordsTests.now
    static let tz = CLITableWordsTests.chicago

    static func golden(_ name: String) throws -> String {
        let url = try #require(Bundle.module.url(forResource: name, withExtension: "json", subdirectory: "Golden"))
        return try String(contentsOf: url, encoding: .utf8)
    }

    @Test(arguments: CLISamples.payloads.map(\.type))
    func jsonGolden(_ type: String) throws {
        let payload = try #require(CLISamples.payloads.first { $0.type == type }).payload
        let out = CLIFormat.render(payload, as: .json, locale: Self.en)
        #expect(out == (try Self.golden(type)))
        #expect(out.hasSuffix("}\n") && out.filter { $0 == "\n" }.count == 1)
    }

    @Test func jsonCarriesSchemaAndType() throws {
        for (type, payload) in CLISamples.payloads {
            let object = try #require(try JSONSerialization.jsonObject(
                with: Data(CLIFormat.render(payload, as: .json).utf8)) as? [String: Any])
            #expect(object["schema"] as? Int == 1)
            #expect(object["type"] as? String == type)
        }
    }

    @Test func unlockAndLockUnderOff() {
        let unlocked = CLIFormat.render(.unlocked(CLIUnlocked(unlockedUntil: nil, touchIDOff: true)), as: .table)
        #expect(unlocked == "Touch ID is off for the command line; nothing to unlock.\n")
        let locked = CLIFormat.render(.locked(CLILocked(touchIDOff: true)), as: .table)
        #expect(locked == "Touch ID is off for the command line, so it stays open. Turn it on in Settings to lock it.\n")
        #expect(CLIFormat.render(.locked(CLILocked()), as: .table) == "Locked.\n")
        #expect(CLIFormat.render(.locked(CLILocked(touchIDOff: true)), as: .json)
            == "{\"schema\":1,\"touchIDOff\":true,\"type\":\"locked\"}\n")
        #expect(CLIFormat.render(.locked(CLILocked()), as: .json) == "{\"schema\":1,\"type\":\"locked\"}\n")
    }

    @Test func jsonOmitsNilsAndKeepsSlashes() throws {
        let out = CLIFormat.render(.unlocked(CLIUnlocked(unlockedUntil: nil)), as: .json)
        #expect(out == "{\"schema\":1,\"type\":\"unlocked\"}\n")
        let note = CLIFormat.render(.answer(CLIAnswer(
            demo: false, question: "q", answer: "a/b", answeredBy: "computed", sources: [], followUps: [], exports: [],
            files: [], note: nil)), as: .json)
        #expect(note.contains("\"a/b\""))
        #expect(!note.contains("null") && !note.contains("\"note\""))
    }

    @Test func errorGolden() throws {
        let e = CLIError(kind: .locked, message: "Finances is locked. Run `finances unlock` and touch the sensor.")
        #expect(CLIFormat.renderError(e, json: true) == (try Self.golden("error")))
    }

    @Test func errorJSONShape() {
        let e = CLIError(kind: .locked, message: "Finances is locked. Run `finances unlock` and touch the sensor.")
        #expect(CLIFormat.renderError(e, json: true) ==
            "{\"error\":{\"code\":3,\"kind\":\"locked\",\"message\":\"Finances is locked. Run `finances unlock` and touch the sensor.\"},\"schema\":1}\n")
        let n = CLIError(kind: .notAllowed, message: "x/y")
        #expect(CLIFormat.renderError(n, json: true) ==
            "{\"error\":{\"code\":4,\"kind\":\"not-allowed\",\"message\":\"x/y\"},\"schema\":1}\n")
        #expect(CLIFormat.renderError(e, json: false) ==
            "finances: Finances is locked. Run `finances unlock` and touch the sensor.\n")
    }

    // MARK: Tables

    private func transactions(_ txs: [CLITransaction], demo: Bool = false) -> CLIPayload {
        .transactions(CLITransactions(demo: demo, from: "2026-12-01", to: "2026-12-09", count: txs.count,
                                      matched: txs.count, truncated: false, spendingCents: 0, incomeCents: 0,
                                      transactions: txs))
    }

    private func tx(merchant: String, amount: Int64, note: String? = nil) -> CLITransaction {
        CLITransaction(id: "t", day: "2026-12-08", account: "Checking", accountID: "a", merchant: merchant,
                       name: merchant, amountCents: amount, category: "Dining", categoryID: "c", pending: false,
                       note: note)
    }

    @Test func tableAlignsAndFlattensNewlines() {
        let out = CLIFormat.render(transactions([
            tx(merchant: "Line one\nline two\ttabbed\r\nend", amount: -1_250),
            tx(merchant: "Short", amount: -123_456),
        ]), as: .table, locale: Self.en, now: Self.now, timeZone: Self.tz)
        let lines = out.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        #expect(!out.contains("\t") && !out.contains("\r"))
        let rows = lines.filter { $0.hasPrefix("Dec 8") }
        #expect(rows.count == 2)
        #expect(rows[0].contains("Line one line two tabbed  end"))
        // Amounts are right-aligned: both rows end at the same column with the money flush right.
        #expect(rows[0].count == rows[1].count)
        #expect(rows[0].hasSuffix("-$12.50") && rows[1].hasSuffix("-$1,234.56"))
        let header = lines.first { $0.hasPrefix("Date") }
        #expect(header?.hasSuffix("Amount") == true)
        #expect(header?.count == rows[0].count)
    }

    @Test func emojiMerchantKeepsColumns() {
        let out = CLIFormat.render(transactions([
            tx(merchant: "Joe's Café ☕", amount: -500), tx(merchant: "Plain", amount: -500),
            tx(merchant: "👨‍👩‍👧 Family", amount: -500),
        ]), as: .table, locale: Self.en, now: Self.now, timeZone: Self.tz)
        let rows = out.split(separator: "\n").filter { $0.hasPrefix("Dec 8") }.map(String.init)
        #expect(rows.count == 3)
        // The category column starts at the same Character offset in every row.
        let offsets = rows.map { row in row.range(of: "Dining").map { row.distance(from: row.startIndex, to: $0.lowerBound) } }
        #expect(Set(offsets).count == 1)
    }

    /// One-shot output stays as it always was: laid out by Character, byte for byte (the session counts columns).
    @Test func oneShotTablesStillCountCharacters() {
        let out = CLIFormat.render(transactions([tx(merchant: "Joe's Café ☕", amount: -500),
                                                 tx(merchant: "Plain", amount: -500)]),
                                   as: .table, locale: Self.en, now: Self.now, timeZone: Self.tz)
        #expect(out.contains("Joe's Café ☕  Dining") && out.contains("Plain         Dining"))
    }

    @Test func maskShownAsDots() {
        let out = CLIFormat.render(.accounts(CLISamples.payloadAccounts), as: .table, locale: Self.en)
        #expect(out.contains("•••• 1234"))
        #expect(!out.contains("•••• nil"))
        #expect(out.contains("$2,450.67"))
        #expect(out.contains("-$482.10"))
    }

    @Test func demoBanner() {
        let banner = "Demo data (Finances is showing its demo)."
        for (type, payload) in CLISamples.payloads {
            let out = CLIFormat.render(payload, as: .table, locale: Self.en)
            // Only the status sample is a demo one.
            let shouldShow = type == "status"
            #expect(out.hasPrefix(banner + "\n") == shouldShow, "\(type)")
        }
        let demo = CLIFormat.render(transactions([tx(merchant: "A", amount: 1)], demo: true), as: .table)
        #expect(demo.hasPrefix(banner + "\n"))
        let real = CLIFormat.render(transactions([tx(merchant: "A", amount: 1)]), as: .table)
        #expect(!real.contains("Demo data"))
    }

    @Test func everyPayloadRendersAsTableAndEndsWithNewline() {
        for (type, payload) in CLISamples.payloads {
            let out = CLIFormat.render(payload, as: .table, locale: Self.en)
            #expect(!out.isEmpty && out.hasSuffix("\n") && !out.hasSuffix("\n\n"), "\(type)")
            #expect(!out.contains("\r") && !out.contains("\t"), "\(type)")
        }
    }

    @Test func tableContent() {
        func table(_ type: String) -> String {
            CLIFormat.render(CLISamples.payloads.first { $0.type == type }!.payload, as: .table, locale: Self.en,
                             now: Self.now, timeZone: Self.tz)
        }
        #expect(table("summary").contains("$123,456.00"))
        #expect(table("summary").contains("Rent"))
        #expect(table("budget").contains("Safe per day"))
        #expect(table("bills").contains("Netflix"))
        #expect(table("networth").contains("+$13,456.00"))
        #expect(table("cashflow").contains("-$200.00"))
        #expect(table("investments").contains("VTI"))
        #expect(table("settings").contains("Save questions  On"))
        let answer = table("answer")
        #expect(answer.hasPrefix("You spent $900.00 on Dining in November.\nThat is up.\n"))
        #expect(answer.contains("What about October?"))
        #expect(answer.contains("Spending"))
        #expect(answer.contains("One figure is a guess."))
        let tx = table("transactions")
        #expect(tx.contains("12 matched from Dec 1 to Dec 9: spending $980.00, income $3,000.00."))
        #expect(tx.contains("Showing the newest 2 of 12. Use -n or --all to see more."))
        #expect(!tx.contains("12 transactions"))
        let summary = table("summary")
        #expect(summary.contains("Free to spend") && summary.contains("$2,176.55"))
        #expect(summary.contains("All spending this month") && summary.contains("$1,823.45"))
        #expect(!summary.contains("Budget left") && !summary.contains("Spent this month"))
    }

    /// An answer that offers a file says how to save it; with the files saved, the table doesn't say it again.
    @Test func answerOffersFilesWithSave() {
        let one = CLIFormat.render(CLISamples.payloads.first { $0.type == "answer" }!.payload, as: .table, locale: Self.en)
        #expect(one.contains("This answer offers a file; run again with --save DIR to save it.\n  - Dining (csv)"))
        #expect(!one.contains("Exports available in Finances"))
        let two = CLIFormat.render(.answer(CLIAnswer(
            demo: false, question: "q", answer: "a", answeredBy: "computed", sources: [], followUps: [],
            exports: [CLIExportNote(title: "Dining", format: "csv"), CLIExportNote(title: "Groceries", format: "excel")],
            files: [], note: nil)), as: .table, locale: Self.en)
        #expect(two.contains("This answer offers files; run again with --save DIR to save them."))
        let none = CLIFormat.render(.answer(CLIAnswer(
            demo: false, question: "q", answer: "a", answeredBy: "computed", sources: [], followUps: [], exports: [],
            files: [], note: nil)), as: .table, locale: Self.en)
        #expect(!none.contains("--save"))
    }

    @Test func helpAnswerSaysSo() {
        let out = CLIFormat.render(.answer(CLIAnswer(
            demo: false, question: "q", answer: "Ask about your spending.", answeredBy: "help", sources: [],
            followUps: [], exports: [], files: [], note: nil)), as: .table, locale: Self.en)
        #expect(out.hasSuffix("\nThis is Finances' help text; the question wasn't answered.\n"))
        #expect(!out.contains("Answered by"))
    }

    // MARK: CSV

    /// A minimal RFC 4180 reader, to prove the writer's output round-trips.
    static func readCSV(_ text: String) -> [[String]] {
        var rows: [[String]] = [], row: [String] = [], field = "", quoted = false
        var chars = Array(text.unicodeScalars)[...]
        while let c = chars.popFirst() {
            if quoted {
                if c == "\"" {
                    if chars.first == "\"" { field.unicodeScalars.append("\""); chars.removeFirst() } else { quoted = false }
                } else { field.unicodeScalars.append(c) }
            } else if c == "\"" { quoted = true }
            else if c == "," { row.append(field); field = "" }
            else if c == "\r", chars.first == "\n" {
                chars.removeFirst(); row.append(field); field = ""; rows.append(row); row = []
            } else { field.unicodeScalars.append(c) }
        }
        if !field.isEmpty || !row.isEmpty { row.append(field); rows.append(row) }
        return rows
    }

    @Test func csvQuotesCommaQuoteNewline() throws {
        let nasty = "Joe's \"Best\", Café\n2"
        let out = CLIFormat.render(transactions([tx(merchant: nasty, amount: -1_250, note: "a,b\r\nc")]), as: .csv)
        #expect(out.contains("\"Joe's \"\"Best\"\", Café\n2\""))
        let rows = Self.readCSV(out)
        #expect(rows.count == 2)
        let header = rows[0]
        #expect(rows[1].count == header.count)
        #expect(rows[1][header.firstIndex(of: "merchant")!] == nasty)
        #expect(rows[1][header.firstIndex(of: "note")!] == "a,b\r\nc")
        #expect(rows[1][header.firstIndex(of: "amount")!] == "-12.50")
        #expect(rows[1][header.firstIndex(of: "day")!] == "2026-12-08")
        #expect(out.hasSuffix("\r\n"))
    }

    @Test func csvFormulaTextIsNeutralised() throws {
        let out = CLIFormat.render(transactions([tx(merchant: "=HYPERLINK(\"x\")", amount: -1_250)]), as: .csv)
        let rows = Self.readCSV(out)
        let header = rows[0]
        #expect(rows[1][header.firstIndex(of: "merchant")!] == "'=HYPERLINK(\"x\")")
        #expect(rows[1][header.firstIndex(of: "amount")!] == "-12.50")
        let plus = CLIFormat.render(transactions([tx(merchant: "+1 @home", amount: 5, note: "-x")]), as: .csv)
        let r = Self.readCSV(plus)
        #expect(r[1][r[0].firstIndex(of: "merchant")!] == "'+1 @home")
        #expect(r[1][r[0].firstIndex(of: "note")!] == "'-x")
    }

    @Test func escapeSequencesNeverReachTheTerminal() {
        let evil = "\u{1B}]0;pwned\u{07}Shop\u{9B}2J"
        func clean(_ out: String, _ what: String) {
            for bad in ["\u{1B}", "\u{07}", "\u{9B}"] { #expect(!out.contains(bad), "\(what)") }
            #expect(out.contains("Shop"), "\(what)")
        }
        let p = transactions([tx(merchant: evil, amount: -1, note: evil)])
        clean(CLIFormat.render(p, as: .table, locale: Self.en), "table")
        clean(CLIFormat.render(p, as: .csv), "csv")
        let json = CLIFormat.render(p, as: .json)
        clean(json, "json")
        #expect(json.contains("\\u009b"))   // escaped, not dropped: the data is still exact
        clean(CLIFormat.renderError(CLIError(kind: .other, message: evil), json: false), "error")
        clean(CLIFormat.renderError(CLIError(kind: .other, message: evil), json: true), "error json")
        let answer = CLIAnswer(demo: false, question: evil, answer: evil, answeredBy: evil, sources: [
            CLISource(title: evil, detail: evil, value: evil)], followUps: [evil], exports: [], files: [], note: evil)
        clean(CLIFormat.render(.answer(answer), as: .table), "answer")
        #expect(CLIText.safe("a\u{7F}b\u{85}c\u{80}d\u{9F}e") == "a b c d e")
    }

    @Test func answerKeepsLineBreaks() {
        let out = CLIFormat.render(.answer(CLIAnswer(
            demo: false, question: "q", answer: "one\ntwo\u{1B}[0m\r\nthree", answeredBy: "apple", sources: [],
            followUps: [], exports: [], files: [], note: "n1\nn2")), as: .table)
        #expect(out.hasPrefix("one\ntwo [0m \nthree\n"))
        #expect(out.contains("Note: n1\nn2"))
    }

    @Test func csvHasNoBOM() {
        for (type, payload) in CLISamples.payloads where ["accounts", "transactions", "spending", "cashflow"].contains(type) {
            let bytes = Array(CLIFormat.render(payload, as: .csv).utf8)
            #expect(Array(bytes.prefix(3)) != [0xEF, 0xBB, 0xBF], "\(type)")
            #expect(!CLIFormat.render(payload, as: .csv).hasPrefix("\u{FEFF}"))
        }
        let table = ExportTable(dataset: .accounts, columns: [.init(title: "a", width: 5)], rows: [[.text("x")]])
        #expect(CSVWriter.data(table) == Data([0xEF, 0xBB, 0xBF]) + Data(CSVWriter.text(table).utf8))
    }

    @Test func csvHeadersAndMoneyAsDecimalDollars() throws {
        func csv(_ type: String) -> [[String]] {
            Self.readCSV(CLIFormat.render(CLISamples.payloads.first { $0.type == type }!.payload, as: .csv))
        }
        let accounts = csv("accounts")
        #expect(accounts[0].first == "id")
        #expect(accounts.count == 3)
        #expect(accounts[1][accounts[0].firstIndex(of: "balance")!] == "2450.67")
        #expect(accounts[2][accounts[0].firstIndex(of: "balance")!] == "-482.10")
        #expect(accounts[2][accounts[0].firstIndex(of: "mask")!] == "")
        #expect(accounts[1][accounts[0].firstIndex(of: "mask")!] == "1234")
        #expect(accounts[2][accounts[0].firstIndex(of: "hidden")!] == "true")
        let spending = csv("spending")
        #expect(spending[0] == ["key", "name", "amount", "previousAmount", "change"])
        #expect(spending[1] == ["cat-dining", "Dining", "900.00", "600.00", "300.00"])
        let cash = csv("cashflow")
        #expect(cash[0] == ["month", "income", "spending", "net"])
        #expect(cash[2] == ["2026-11", "5000.00", "5200.00", "-200.00"])
        let tx = csv("transactions")
        #expect(tx.count == 3)
        #expect(tx[1].count == tx[0].count)
        #expect(!tx.flatMap { $0 }.contains { $0.contains("$") })
    }

    @Test func csvDollarEdgeCases() {
        func cell(_ cents: Int64) -> String {
            let out = CLIFormat.render(.cashflow(CLICashFlow(demo: false, months: [
                CLIMonthFlow(month: "m", incomeCents: cents, spendingCents: 0, netCents: 0)])), as: .csv)
            return Self.readCSV(out)[1][1]
        }
        #expect(cell(0) == "0.00")
        #expect(cell(5) == "0.05")
        #expect(cell(-5) == "-0.05")
        #expect(cell(100) == "1.00")
        #expect(cell(123_456_789) == "1234567.89")
        #expect(cell(Int64.min) == "-92233720368547758.08")
    }
}

extension CLISamples {
    static var payloadAccounts: CLIAccounts {
        if case .accounts(let a) = payloads.first(where: { $0.type == "accounts" })!.payload { return a }
        fatalError()
    }
}

/// Tables with one text cell far wider than an 80-column Full-screen pane, and big amounts beside it.
enum CLILongSamples {
    static let merchant = "Comcast Cable Communications Northern Illinois Area Payments"  // 60 Characters
    static let accountName = "Everyday Checking for Household Bills, Groceries and Rent 01"  // 60
    static let brokerage = "Individual Brokerage Account Held at Example Securities 7701"  // 60

    static let payloads: [(name: String, payload: CLIPayload, amounts: [String])] = [
        ("transactions-long", .transactions(CLITransactions(
            demo: false, from: "2025-12-01", to: "2026-12-09", count: 3, matched: 3, truncated: false,
            spendingCents: 1_246_567, incomeCents: 300_000, transactions: [
                CLITransaction(id: "t1", day: "2026-12-08", account: "Everyday Checking", accountID: "a1",
                               merchant: merchant, name: "COMCAST", amountCents: -1_234_567, category: "Utilities",
                               categoryID: "c1", pending: false, note: nil),
                CLITransaction(id: "t2", day: "2026-12-07", account: "Everyday Checking", accountID: "a1",
                               merchant: "Comcast Cable Communications", name: "COMCAST", amountCents: -12_000,
                               category: "Utilities", categoryID: "c1", pending: true, note: nil),
                CLITransaction(id: "t3", day: "2025-12-28", account: "Everyday Checking", accountID: "a1",
                               merchant: "Paycheck", name: "ACME PAYROLL", amountCents: 300_000, category: "Income",
                               categoryID: "c2", pending: false, note: nil),
            ])), ["-$12,345.67", "-$120.00", "$3,000.00"]),
        ("accounts-long", .accounts(CLIAccounts(
            demo: false, accounts: [
                CLIAccount(id: "a1", name: accountName, institution: "First Bank of the Midwest", kind: "checking",
                           subtype: "checking", mask: "1234", balanceCents: 123_456_789, availableCents: 123_000_000,
                           limitCents: nil, currency: "USD", includeInNetWorth: true, hidden: false, balanceAsOf: nil),
                CLIAccount(id: "a2", name: "Travel Card", institution: "Big Card Co", kind: "credit", subtype: nil,
                           mask: nil, balanceCents: -4_821_000, availableCents: nil, limitCents: 10_000_000,
                           currency: "USD", includeInNetWorth: true, hidden: true, balanceAsOf: nil),
            ], assetsCents: 123_456_789, debtsCents: 4_821_000, netWorthCents: 118_635_789)),
         ["$1,234,567.89", "-$48,210.00"]),
        ("investments-long", .investments(CLIInvestments(
            demo: false, totalCents: 123_456_789,
            holdings: [CLIHolding(account: brokerage, ticker: "VTI", name: "Vanguard Total Stock Market Index Fund ETF",
                                  quantity: "1234.5678", priceCents: 27_000, valueCents: 123_446_789,
                                  costBasisCents: 100_000_000, gainCents: 23_446_789),
                       CLIHolding(account: "Brokerage", ticker: nil, name: "Money Market", quantity: "100",
                                  priceCents: nil, valueCents: 10_000, costBasisCents: nil, gainCents: nil)],
            returnPercent: 4.25, returnRange: "3m")), ["$1,234,467.89", "+$234,467.89", "$100.00"]),
    ]
}

@Suite("CLI tables fitted to a width")
struct CLIFormatFitTests {
    private static func render(_ payload: CLIPayload, width: Int?, color: Bool = false) -> String {
        CLIFormat.render(payload, as: .table, locale: Locale(identifier: "en_US"), color: color,
                         now: CLIFormatTests.now, timeZone: CLIFormatTests.tz, width: width)
    }

    private func render(_ type: String, width: Int?) -> String {
        Self.render(CLISamples.payloads.first { $0.type == type }!.payload, width: width)
    }

    /// Every sample, the long ones too, by name.
    static let all: [(name: String, payload: CLIPayload)] =
        CLISamples.payloads.map { ($0.type, $0.payload) } + CLILongSamples.payloads.map { ($0.name, $0.payload) }

    /// The table in `text` whose header starts with `first` and names `answer`: its header and rows, up to the
    /// blank line after it.
    static func tableLines(_ text: String, first: String, answer: String) -> [String] {
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        guard let start = lines.firstIndex(where: { $0.hasPrefix(first) && $0.contains(answer) }) else { return [] }
        return Array(lines[start...].prefix { !$0.isEmpty })
    }

    struct Case: CustomTestStringConvertible, Sendable {
        var type: String, first: String, answer: String, dropped: String
        var testDescription: String { type }
    }

    /// The table type, its first column, its answer column, and the column that goes first.
    static let cases = [
        Case(type: "accounts", first: "Name", answer: "Balance", dropped: "Account"),
        Case(type: "transactions", first: "Date", answer: "Amount", dropped: "Account"),
        Case(type: "spending", first: "Category", answer: "Change", dropped: "Last month"),
        Case(type: "budget", first: "Category", answer: "Status", dropped: "Projected"),
        Case(type: "bills", first: "Merchant", answer: "Typical", dropped: "Kind"),
        Case(type: "investments", first: "Account", answer: "Value", dropped: "Name"),
        Case(type: "summary", first: "Due", answer: "Amount", dropped: "Kind"),
    ]

    @Test(arguments: cases)
    func tightWidthDropsColumnsButKeepsFirstAndAnswer(_ c: Case) {
        let header = { (text: String) in text.split(separator: "\n").first { $0.hasPrefix(c.first) && $0.contains(c.answer) }.map(String.init) }
        let full = header(render(c.type, width: nil))!
        #expect(full.contains(c.dropped))
        let tight = header(render(c.type, width: 24))!
        #expect(!tight.contains(c.dropped), "\(c.type): \(tight)")
        #expect(tight.hasPrefix(c.first) && tight.contains(c.answer), "\(c.type): \(tight)")
    }

    /// The header and every row, not just the header, fit an 80-column window's pane (61 columns).
    @Test(arguments: cases)
    func atWidth61NoTableLineIsWider(_ c: Case) {
        let text = render(c.type, width: 61)
        let table = Self.tableLines(text, first: c.first, answer: c.answer)
        #expect(table.count >= 2, "\(c.type): \(text)")
        for line in table { #expect(CLIScreenText.width(line) <= 61, "\(c.type): \(line)") }
    }

    struct LongCase: CustomTestStringConvertible, Sendable {
        var name: String, first: String, answer: String, rows: Int
        var testDescription: String { name }
    }

    static let longCases = [
        LongCase(name: "transactions-long", first: "Date", answer: "Amount", rows: 3),
        LongCase(name: "accounts-long", first: "Name", answer: "Balance", rows: 2),
        LongCase(name: "investments-long", first: "Account", answer: "Value", rows: 2),
    ]

    /// A 60-character merchant, account name or brokerage account in an 80-column window's pane: the name is cut
    /// with "…", and every line fits with every amount whole. With colour too, counted as the pane counts.
    @Test(arguments: longCases)
    func aLongNameIsCutNotTheAmounts(_ c: LongCase) throws {
        let sample = try #require(CLILongSamples.payloads.first { $0.name == c.name })
        let text = Self.render(sample.payload, width: 61)
        let table = Self.tableLines(text, first: c.first, answer: c.answer)
        #expect(table.count == 1 + c.rows, "\(text)")
        for line in table { #expect(CLIScreenText.width(line) <= 61, "\(line)") }
        for amount in sample.amounts {
            #expect(table.contains { $0.hasSuffix(amount) || $0.contains(amount + " ") }, "\(amount) in \(table)")
        }
        #expect(table.contains { $0.contains("…") })
        for name in [CLILongSamples.merchant, CLILongSamples.accountName, CLILongSamples.brokerage] {
            #expect(!text.contains(name))
        }
        // The title of every column shown stays whole.
        #expect(table[0].hasPrefix(c.first) && table[0].contains(c.answer))

        let colored = Self.render(sample.payload, width: 61, color: true)
            .split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        let plain = text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        let start = try #require(plain.firstIndex(of: table[0]))
        for line in colored[start ..< start + table.count] { #expect(CLIScreenText.width(line) <= 61, "\(line)") }
    }

    /// In an 80-column window's pane every line fits: a table by its fit, and the lines that aren't a table (the
    /// totals, the change, the notes) wrap at spaces, so none of their figures is lost to the pane's clip.
    @Test(arguments: all.map(\.name))
    func atWidth61EveryLineFitsAndTheProseIsWhole(_ name: String) throws {
        let payload = try #require(Self.all.first { $0.name == name }).payload
        for color in [false, true] {
            let text = Self.render(payload, width: 61, color: color)
            for line in text.split(separator: "\n") { #expect(CLIScreenText.width(String(line)) <= 61, "\(line)") }
        }
        let prose = [
            "3 matched from Dec 1, 2025 to Dec 9: spending $12,465.67, income $3,000.00.",
            "12 matched from Dec 1 to Dec 9: spending $980.00, income $3,000.00.",
            "Over 3 months, since Sep 9: +$13,456.00 ($110,000.00 to $123,456.00)",
            "This answer offers a file; run again with --save DIR to save it.",
        ]
        let natural = Self.render(payload, width: nil)
        let joined = Self.render(payload, width: 61).replacingOccurrences(of: "\n", with: " ")
        for sentence in prose where natural.contains(sentence) { #expect(joined.contains(sentence)) }
    }

    /// The merchant from the review: long enough, with "(pending)", to push every amount out of the pane.
    @Test func aPendingMerchantIsCutAndTheAmountsStay() {
        let text = Self.render(CLILongSamples.payloads[0].payload, width: 61)
        let rows = Self.tableLines(text, first: "Date", answer: "Amount")
        #expect(rows.count == 4)
        #expect(rows.allSatisfy { CLIScreenText.width($0) <= 61 })
        #expect(rows[1].hasPrefix("Dec 8 ") && rows[1].hasSuffix("  -$12,345.67"))
        #expect(rows[2].contains("  Comcast Cable Communica… (pending)  ") && rows[2].hasSuffix("  -$120.00"))
        #expect(rows[3].hasPrefix("Dec 28, 2025  Paycheck") && rows[3].hasSuffix("  $3,000.00"))
        // Every row ends at the same column: the amounts are still flush right.
        #expect(Set(rows.map { CLIScreenText.width($0) }).count == 1)
    }

    /// A cut name keeps the " (pending)" or " (hidden)" after it whole: the name is what's shortened. Only when
    /// there's no room for a Character of the name beside it is it cut like any text.
    @Test func aCutNameKeepsItsMark() {
        #expect(CLITable.cut("Comcast Cable Communications (pending)", to: 25) == "Comcast Cable… (pending)")
        #expect(CLITable.cut("Travel Card (hidden)", to: 15) == "Trave… (hidden)")
        #expect(CLITable.cut("Travel Card (hidden)", to: 11) == "T… (hidden)")
        #expect(CLITable.cut("Travel Card (hidden)", to: 10) == "Travel Ca…")
        #expect(CLITable.cut("Travel Card (hidden)", to: 20) == "Travel Card (hidden)")

        var t = CLITable([("Name", .left), ("Balance", .right)])
        t.add(["Everyday Checking for Household Bills (hidden)", "$1,234.56"])
        t.fit(36, dropping: [])
        #expect(t.lines().map { $0.printed(color: false) }[1] == "Everyday Checki… (hidden)  $1,234.56")
    }

    /// The widest text column loses a Character at a time (the leftmost when two are as wide), never below its
    /// title; a right-aligned column is never cut.
    @Test func theWidestTextColumnIsCutFirst() {
        var t = CLITable([("A", .left), ("B", .left), ("N", .right)])
        t.add([String(repeating: "a", count: 30), String(repeating: "b", count: 20), "12345"])
        t.fit(40, dropping: [])
        let lines = t.lines().map { $0.printed(color: false) }
        #expect(lines[1]
            == String(repeating: "a", count: 14) + "…  " + String(repeating: "b", count: 15) + "…  12345")
        #expect(lines[0] == "A" + String(repeating: " ", count: 14) + "  B" + String(repeating: " ", count: 15)
                + "      N")

        // Too narrow even with every text column down to its title: cut that far, and left to the caller's clip.
        var narrow = CLITable([("Title", .left), ("N", .right)])
        narrow.add(["A long name", "1,234,567.89"])
        narrow.fit(10, dropping: [])
        #expect(narrow.lines().map { $0.printed(color: false) } == ["Title             N", "A lo…  1,234,567.89"])
    }

    /// With no width (one-shot output), every sample prints exactly as it did before tables were fitted to a pane:
    /// pinned in `Golden/Tables`, with colour on.
    @Test(arguments: all.map(\.name))
    func widthNilMatchesThePinnedRendering(_ name: String) throws {
        let payload = try #require(Self.all.first { $0.name == name }).payload
        let url = try #require(Bundle.module.url(forResource: name, withExtension: "txt", subdirectory: "Golden/Tables"))
        let pinned = try String(contentsOf: url, encoding: .utf8)
        #expect(Self.render(payload, width: nil, color: true) == pinned)
    }

    /// One-shot output counts Characters; with a width, a table counts columns, so the "☕" in the transactions sample
    /// takes two and one fewer space follows it. That's the only difference a width makes to a table that fits.
    static func inColumns(_ text: String) -> String { text.replacingOccurrences(of: "☕ ", with: "☕") }

    @Test func aWideEnoughWidthDropsNothing() {
        for type in ["budget", "accounts", "transactions"] {
            #expect(render(type, width: 300) == Self.inColumns(render(type, width: nil)))
        }
    }

    /// At exactly its own width, a table is printed as it is: nothing dropped, nothing shortened.
    @Test(arguments: all.map(\.name))
    func aTableThatFitsIsUnchanged(_ name: String) throws {
        let payload = try #require(Self.all.first { $0.name == name }).payload
        let natural = Self.render(payload, width: nil)
        let widest = natural.split(separator: "\n").map { CLIScreenText.width(String($0)) }.max() ?? 0
        #expect(Self.render(payload, width: widest) == Self.inColumns(natural))
        #expect(Self.render(payload, width: widest, color: true)
                == Self.inColumns(Self.render(payload, width: nil, color: true)))
    }

    // MARK: The session's lines

    private let prose = CLIPayload.answer(CLIAnswer(
        demo: false, question: "Where did my groceries go?",
        answer: "You spent $1,234.56 at Whole Foods Market in November, $210.00 more than in October. That merchant "
            + "is your biggest grocery spend this year, ahead of Trader Joe's.\n- Whole Foods Market: $1,234.56\n"
            + "- Trader Joe's: $456.78 across eleven separate visits",
        answeredBy: "ollama:gemma4:26b",
        sources: [CLISource(title: "Spending", detail: "November by merchant, groceries only", value: "$1,234.56")],
        followUps: ["How does that compare with the same month last year?"], exports: [], files: [],
        note: "October's figure leaves out one pending purchase that hasn't settled yet."))

    private func words(_ lines: [String]) -> [String] {
        lines.joined(separator: " ").split(whereSeparator: { $0 == " " }).map(String.init)
    }

    /// Inline at 40 columns: the answer wraps at 39, breaking only at spaces (no "merchan" / "t is"), and every word
    /// is still there, in order. With colour too: the codes take no room.
    @Test func anAnswerWrapsAtSpacesToTheWindow() {
        for color in [false, true] {
            let whole = Self.render(prose, width: nil, color: color)
            let lines = CLIFormat.lines(prose, width: 39, color: color, locale: CLIFormatTests.en,
                                        now: CLIFormatTests.now, timeZone: CLIFormatTests.tz)
            for line in lines { #expect(CLIScreenText.width(line) <= 39, "\(line)") }
            let plain = { (s: String) in s.replacingOccurrences(of: "\u{1B}\\[[0-9;]*m", with: "",
                                                                 options: .regularExpression) }
            #expect(words(lines.map(plain)) == words(plain(whole).split(separator: "\n").map(String.init)))
            // More lines than the answer has, blank ones included (without the empty one after its last break).
            #expect(lines.count > whole.split(separator: "\n", omittingEmptySubsequences: false).count - 1)
        }
    }

    /// A table is never wrapped into broken rows: it's fitted to the width, as Full screen fits its views.
    @Test func aTableIsFittedNotWrapped() {
        let payload = CLIPayload.transactions(CLITransactions(
            demo: false, from: "2026-12-01", to: "2026-12-09", count: 1, matched: 1, truncated: false,
            spendingCents: 1_234_567, incomeCents: 0, transactions: [
                CLITransaction(id: "t", day: "2026-12-08", account: "Everyday Checking", accountID: "a",
                               merchant: "Comcast Cable Communications Northern Illinois Area Payments",
                               name: "COMCAST", amountCents: -1_234_567, category: "Utilities", categoryID: "c",
                               pending: false, note: nil),
            ]))
        let lines = CLIFormat.lines(payload, width: 39, color: false, locale: CLIFormatTests.en,
                                    now: CLIFormatTests.now, timeZone: CLIFormatTests.tz)
        let fitted = Self.render(payload, width: 39)
        #expect(lines.joined(separator: "\n") + "\n" == fitted)
        #expect(lines[0].hasPrefix("Date") && lines[1].hasSuffix("-$12,345.67"))
    }
}
