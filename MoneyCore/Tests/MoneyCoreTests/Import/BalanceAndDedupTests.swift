import Testing
import Foundation
@testable import MoneyCore

@Suite struct BalanceCheckTests {
    static func row(_ id: Int, _ d: Int, _ cents: Int64, bal: Int64? = nil, _ desc: String = "X") -> ParsedRow {
        ParsedRow(id: id, day: DayKey(2026, 11, d), description: desc, amountCents: cents, balanceCents: bal)
    }

    @Test func matchesWithinACent() {
        let rows = [Self.row(1, 1, 1000), Self.row(2, 2, -2500)]
        #expect(StatementReader.checkBalances(rows: rows, opening: 10_000, closing: 11_500, owed: false).status == .matches)
        #expect(StatementReader.checkBalances(rows: rows, opening: 10_000, closing: 11_501, owed: false).status == .matches)
        #expect(StatementReader.checkBalances(rows: rows, opening: 10_000, closing: 8_500, owed: true).status == .matches)
    }

    @Test func mismatchReportsDiffAndFirstBadRow() {
        // Bank account: 1000.00 - 45.00 - 10.00 + 200.00 = 1145.00, but the statement says 1155.00 and row 3's balance is off.
        let rows = [
            Self.row(1, 1, 4500, bal: 95_500), Self.row(2, 2, 1000, bal: 94_500),
            Self.row(3, 3, -20_000, bal: 124_500), Self.row(4, 4, 0, bal: 124_500),
        ]
        let r = StatementReader.checkBalances(rows: rows, opening: 100_000, closing: 115_500, owed: false)
        guard case .mismatch(let diff, let bad) = r.status else { Issue.record("expected mismatch"); return }
        #expect(diff == -1000)                       // computed 1145.00 minus printed 1155.00
        #expect(bad == 3)
        #expect(r.openingCents == 100_000 && r.closingCents == 115_500)
    }

    @Test func mismatchWithoutRunningBalancesHasNoBadRow() {
        let rows = [Self.row(1, 1, 1000)]
        let r = StatementReader.checkBalances(rows: rows, opening: 0, closing: 5000, owed: false)
        #expect(r.status == .mismatch(diffCents: -6000, firstBadRowID: nil))
    }

    @Test func unavailableWhenEitherBalanceMissing() {
        let rows = [Self.row(1, 1, 1000)]
        #expect(StatementReader.checkBalances(rows: rows, opening: nil, closing: 5, owed: false).status == .unavailable)
        #expect(StatementReader.checkBalances(rows: rows, opening: 5, closing: nil, owed: true).status == .unavailable)
    }

    @Test func newestFirstCSVIsRecognized() throws {
        let text = "Date,Description,Amount,Balance\n11/05/2026,PAY,2000.00,2983.50\n11/04/2026,LUNCH,-12.00,983.50\n11/03/2026,COFFEE,-4.50,995.50\n"
        let src = ImportSource.csv(rows: CSVParser.parse(text))
        let d = try #require(StatementReader.draft(src, today: DayKey(2026, 12, 7)))
        let b = StatementReader.statementBalances(src, rows: d.rows)
        #expect(b.opening == 100_000 && b.closing == 298_350)
        #expect(StatementReader.checkBalances(rows: d.rows, opening: b.opening, closing: b.closing, owed: false).status == .matches)
    }

    @Test func pdfWithWrongRunningBalanceIsFlagged() throws {
        var lines = StmtFx.ukNovember()
        // Corrupt the printed balance of "VIS SHELL 4451" (77.98 -> 87.98) in a copy of the statement.
        for i in lines.indices where lines[i].words.contains(where: { $0.text == "2,779.82" }) {
            lines[i].words = lines[i].words.map { w in
                w.text == "2,779.82" ? TextWord(text: "2,789.82", x: w.x, width: w.width) : w
            }
        }
        let src = ImportSource.pdf(lines: lines)
        let d = try #require(StatementReader.draft(src, today: DayKey(2026, 12, 7)))
        let b = StatementReader.statementBalances(src, rows: d.rows)
        let shell = try #require(d.rows.first { $0.description.contains("SHELL") })
        let r = StatementReader.checkBalances(rows: d.rows, opening: b.opening, closing: b.closing, owed: false)
        #expect(r.status == .matches)           // opening and closing still agree with the transactions
        // Dropping a row makes the totals disagree and the first wrong running balance is reported.
        let short = d.rows.filter { !$0.description.contains("AMAZON") }
        guard case .mismatch(let diff, let bad) = StatementReader.checkBalances(rows: short, opening: b.opening, closing: b.closing, owed: false).status
        else { Issue.record("expected mismatch"); return }
        #expect(diff == 2399)
        #expect(bad == shell.id)
    }
}

@Suite struct ImportDedupTests {
    static let acct = "acct1"

    static func tx(_ id: String, _ day: DayKey, _ cents: Int64, _ name: String, account: String = acct) -> Transaction {
        Transaction(id: id, accountID: account, day: day, amountCents: cents, name: name)
    }

    static func row(_ id: Int, _ day: DayKey, _ cents: Int64, _ desc: String) -> ParsedRow {
        ParsedRow(id: id, day: day, description: desc, amountCents: cents)
    }

    @Test func overlappingStatementKeepsItsExtraIdenticalRow() {
        let d = DayKey(2026, 11, 3)
        let rows = [Self.row(1, d, 450, "COFFEE"), Self.row(2, d, 450, "COFFEE")]
        // The account already holds the first "COFFEE 4.50" (occurrence 0).
        let stored = Self.tx(ImportDedup.transactionID(accountID: Self.acct, row: rows[0], occurrence: 0), d, 450, "COFFEE")
        let (new, dups) = ImportDedup.split(rows, accountID: Self.acct, existing: [stored])
        #expect(new.count == 1 && dups.count == 1)
        let ids = ImportDedup.transactionIDs(for: new, accountID: Self.acct, existingIDs: [stored.id])
        #expect(ids.count == 1 && ids[0] != stored.id)
        #expect(ids[0] == ImportDedup.transactionID(accountID: Self.acct, row: rows[0], occurrence: 1))
        // Nothing stored: numbering starts at 0 and identical rows stay distinct.
        let fresh = ImportDedup.transactionIDs(for: rows, accountID: Self.acct, existingIDs: [])
        #expect(Set(fresh).count == 2 && fresh[0] == stored.id)
    }

    @Test func keyIgnoresCaseDigitsAndPunctuation() {
        let d = DayKey(2026, 11, 3)
        let a = ImportDedup.key(accountID: "a", day: d, amountCents: 450, description: "SQ *Blue Bottle #123 Chicago IL")
        let b = ImportDedup.key(accountID: "a", day: d, amountCents: 450, description: "blue bottle")
        #expect(a == b)
        #expect(ImportDedup.key(accountID: "a", day: d, amountCents: 450, description: "TESCO 3214") ==
                ImportDedup.key(accountID: "a", day: d, amountCents: 450, description: "Tesco-9911"))
        #expect(ImportDedup.key(accountID: "a", day: d, amountCents: 451, description: "x") != ImportDedup.key(accountID: "a", day: d, amountCents: 450, description: "x"))
        #expect(ImportDedup.key(accountID: "b", day: d, amountCents: 450, description: "x") != ImportDedup.key(accountID: "a", day: d, amountCents: 450, description: "x"))
        #expect(ImportDedup.key(accountID: "a", day: d.adding(days: 1), amountCents: 450, description: "x") != ImportDedup.key(accountID: "a", day: d, amountCents: 450, description: "x"))
    }

    @Test func splitIsCountAware() {
        let d = DayKey(2026, 11, 3)
        let existing = [Self.tx("1", d, 450, "Coffee Shop"), Self.tx("2", d, 999, "Lunch"),
                        Self.tx("3", d, 450, "Coffee Shop", account: "other")]
        let rows = [Self.row(0, d, 450, "COFFEE SHOP"), Self.row(1, d, 450, "COFFEE SHOP"), Self.row(2, d, 999, "LUNCH"),
                    Self.row(3, d, 123, "NEW THING")]
        let r = ImportDedup.split(rows, accountID: Self.acct, existing: existing)
        // One coffee already exists, so the first of the two identical rows is a duplicate and the second is new.
        #expect(r.duplicates.map(\.id) == [0, 2])
        #expect(r.new.map(\.id) == [1, 3])
        // Nothing existing: both identical rows are kept.
        let none = ImportDedup.split(rows, accountID: Self.acct, existing: [])
        #expect(none.new.count == 4 && none.duplicates.isEmpty)
        // Two existing copies cover both.
        let two = ImportDedup.split(Array(rows.prefix(2)), accountID: Self.acct, existing: [Self.tx("1", d, 450, "Coffee Shop"), Self.tx("9", d, 450, "Coffee Shop")])
        #expect(two.new.isEmpty && two.duplicates.count == 2)
    }

    @Test func transactionIDsAreStable() {
        let r = Self.row(5, DayKey(2026, 11, 3), 450, "COFFEE SHOP")
        let a = ImportDedup.transactionID(accountID: Self.acct, row: r, occurrence: 0)
        #expect(a.hasPrefix("imp:"))
        #expect(a == ImportDedup.transactionID(accountID: Self.acct, row: r, occurrence: 0))
        #expect(a != ImportDedup.transactionID(accountID: Self.acct, row: r, occurrence: 1))
        #expect(a != ImportDedup.transactionID(accountID: "acct2", row: r, occurrence: 0))
        // The row's position in the file doesn't matter, so re-importing a shifted file gives the same ids.
        let moved = Self.row(99, DayKey(2026, 11, 3), 450, "COFFEE SHOP")
        #expect(a == ImportDedup.transactionID(accountID: Self.acct, row: moved, occurrence: 0))
        #expect(a.count > 8 && a.count < 40)
    }

    @Test func fileFingerprintIsSHA256Hex() {
        #expect(ImportDedup.fileFingerprint(Data("abc".utf8)) == "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
        #expect(ImportDedup.fileFingerprint(Data("abc".utf8)) != ImportDedup.fileFingerprint(Data("abd".utf8)))
    }
}
