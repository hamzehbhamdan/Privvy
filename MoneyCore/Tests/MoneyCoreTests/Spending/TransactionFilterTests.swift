// The transaction list's search and filters, as the iPhone and Mac lists and `finances tx` run them.
import Foundation
import Testing
@testable import MoneyCore

@Suite struct TransactionFilterTests {
    /// Checking, savings, a card and a brokerage; a hidden account and one left out of net worth (CLIQueriesTests).
    static let ins = CLIQueriesTests.insights()

    static func ids(_ f: TransactionFilter) -> Set<String> { Set(f.run(ins).rows.map(\.txn.id)) }

    @Test func noFilterIsEveryCountedRowNewestFirst() {
        let r = TransactionFilter().run(Self.ins)
        #expect(r.rows.map(\.txn.id) == Self.ins.countedRows.sorted { ($0.txn.day, $0.txn.id) > ($1.txn.day, $1.txn.id) }.map(\.txn.id))
        #expect(!r.rows.contains { $0.txn.accountID == "hid" || $0.txn.accountID == "off" })
    }

    /// The list's category and account narrow a query that names its own, and stand alone when it names none.
    @Test func filtersNarrowTheQuery() {
        #expect(Self.ids(TransactionFilter(categoryIDs: [.groceries])) == ["d1", "d3", "n1", "o1"])
        let smart = TransactionQuery(categoryIDs: [.groceries, .dining])
        #expect(Self.ids(TransactionFilter(query: smart)) == ["d1", "d2", "d3", "n1", "n2", "o1"])
        #expect(Self.ids(TransactionFilter(query: smart, categoryIDs: [.dining])) == ["d2", "n2"])
        #expect(Self.ids(TransactionFilter(query: smart, accountIDs: ["card"])) == ["d2", "n2"])
        #expect(Self.ids(TransactionFilter(query: TransactionQuery(accountIDs: ["chk", "card"]), accountIDs: ["card"])) == ["d2", "n2"])
    }

    /// The query's categories (or accounts) and the list's with none in common match nothing.
    @Test func filtersWithNothingInCommonMatchNothing() {
        let smart = TransactionQuery(categoryIDs: [.groceries])
        #expect(Self.ids(TransactionFilter(query: smart, categoryIDs: [.dining])).isEmpty)
        #expect(Self.ids(TransactionFilter(query: TransactionQuery(accountIDs: ["chk"]), accountIDs: ["card"])).isEmpty)
    }

    /// A month runs to today; one that hasn't started has no rows. It narrows a query's own period, too.
    @Test func monthNarrowsTheRows() {
        #expect(Self.ids(TransactionFilter(month: MonthKey(year: 2026, month: 11))) == ["inc-nov", "n1", "n2", "n3"])
        #expect(Self.ids(TransactionFilter(month: MonthKey(year: 2027, month: 1))).isEmpty)
        let lastWeek = TransactionQuery(period: .lastDays(7))   // Nov 30 to Dec 6
        #expect(Self.ids(TransactionFilter(query: lastWeek, month: MonthKey(year: 2026, month: 12))) == ["inc-dec", "d1", "d2", "d3"])
    }

    /// Given a later day than the insights', periods and the month run to that day.
    @Test func periodsEndAtTheDayGiven() {
        let lastWeek = TransactionFilter(query: TransactionQuery(period: .lastDays(7)))
        #expect(Set(lastWeek.run(Self.ins, today: DayKey(2026, 12, 9)).rows.map(\.txn.id)) == ["d2", "d3"])   // Dec 3 to 9
        let dec = TransactionFilter(month: MonthKey(year: 2026, month: 12))
        #expect(dec.run(Self.ins, today: DayKey(2026, 11, 30)).rows.isEmpty)
    }

    /// Merchant text matches the merchant or the bank's wording, ignoring case and surrounding spaces.
    @Test func merchantMatchesNameOrWording() {
        #expect(Self.ids(TransactionFilter(merchant: "  WHOLE ")) == ["d1", "n1", "o1"])
        #expect(Self.ids(TransactionFilter(merchant: "payroll")) == ["inc-dec", "inc-nov", "inc-oct"])
        #expect(Self.ids(TransactionFilter(merchant: " ")) == Set(Self.ins.countedRows.map(\.txn.id)))
    }

    /// The typed words, the amount bounds and the totals come from the query, over the filtered rows.
    @Test func queryAndTotals() {
        let r = TransactionFilter(query: TransactionQuery(text: "Party")).run(Self.ins)
        #expect(r.rows.map(\.txn.id) == ["d3"] && r.spendingCents == 1_500)
        let big = TransactionFilter(query: TransactionQuery(minCents: 3_000, maxCents: 6_000), merchant: "whole").run(Self.ins)
        #expect(Set(big.rows.map(\.txn.id)) == ["d1", "n1"] && big.spendingCents == 10_000 && big.incomeCents == 0)
    }
}
