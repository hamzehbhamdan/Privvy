#if canImport(PDFKit)
import Foundation
import PDFKit
import Testing
@testable import MoneyCore

/// End to end on the synthetic statements in tools/fixtures (made by tools/make_sample_statements.swift):
/// real PDF text layer → lines → draft → balance check, and the CSV the same way.
struct FixturePDFTests {
    static let fixtures = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("tools/fixtures")
    static let today = DayKey(2026, 12, 7)

    static func lines(_ name: String) throws -> [TextLine] {
        let doc = try #require(PDFDocument(url: fixtures.appendingPathComponent(name)))
        return (0..<doc.pageCount).flatMap { PDFTextLines.lines(doc.page(at: $0)!, index: $0) }
    }

    @Test func textLayerWordsAreClean() throws {
        let lines = try Self.lines("sample-uk-statement.pdf")
        let header = try #require(lines.first { $0.text.contains("Payment type") })
        #expect(header.words.map(\.text) == ["Date", "Payment", "type", "and", "details", "Paid", "out", "Paid", "in", "Balance"])
        #expect(lines.contains { $0.words.map(\.text) == ["Closing", "Balance", "3,092.03"] })
        #expect(lines.allSatisfy { $0.y >= 0 && $0.y <= 1 && $0.words.allSatisfy { $0.x >= 0 && $0.x < 1 } })
    }

    @Test func ukStatementPDFDraftsAndBalances() throws {
        let source = ImportSource.pdf(lines: try Self.lines("sample-uk-statement.pdf"))
        let draft = try #require(StatementReader.draft(source, today: Self.today))
        let rows = draft.rows
        #expect(rows.count == 10)
        #expect(rows.map(\.amountCents) == [8420, 185000, -312045, 675, 3200, 6500, 11248, -20000, 2799, 50000])
        #expect(rows[3].description == "VIS CORNER COFFEE CO REF 88412 CARD 4471")
        #expect(rows.first?.day == DayKey(2026, 11, 3))
        #expect(rows.last?.day == DayKey(2026, 11, 28))
        let b = StatementReader.statementBalances(source, rows: rows)
        #expect(b.opening == 245000)
        #expect(b.closing == 309203)
        let check = StatementReader.checkBalances(rows: rows, opening: b.opening, closing: b.closing, owed: false)
        #expect(check.status == .matches)
        #expect(StatementReader.match(source, templates: [draft.template])?.id == draft.template.id)
    }

    @Test func bankCSVDrafts() throws {
        let text = try String(contentsOf: Self.fixtures.appendingPathComponent("sample-bank.csv"), encoding: .utf8)
        let source = ImportSource.csv(rows: CSVParser.parse(text))
        let draft = try #require(StatementReader.draft(source, today: Self.today))
        #expect(draft.rows.map(\.amountCents) == [14218, -240000, 1549, 4810, -6000, 7135])
        #expect(draft.rows[0].description.contains("COSTCO WHSE #0412, SAMPLE CITY"))
        let b = StatementReader.statementBalances(source, rows: draft.rows)
        let check = StatementReader.checkBalances(rows: draft.rows, opening: b.opening, closing: b.closing, owed: false)
        #expect(check.status == .matches)
    }
}
#endif
