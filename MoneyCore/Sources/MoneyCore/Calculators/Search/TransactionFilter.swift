import Foundation

/// The transaction list's search and filters: the iPhone and Mac lists, `finances tx` and Ask's transaction search all
/// run this. A query (typed words, or a sentence read into one) narrowed by the list's own filters, over the rows from
/// counted accounts.
public struct TransactionFilter: Hashable, Sendable {
    public var query: TransactionQuery
    /// Only these categories. When the query names categories too, only the ones in both; with none in both,
    /// nothing matches.
    public var categoryIDs: [CategoryID]
    /// Only these accounts, combined with the query's own as for categories.
    public var accountIDs: [String]
    /// Only this month, through today; a month that hasn't started has no rows.
    public var month: MonthKey?
    /// Only rows whose merchant or bank wording contains this, ignoring case and surrounding spaces.
    public var merchant: String?
    /// Only rows at these merchants (`MerchantNormalizer` keys): the places a phrase covers, "coffee" being every coffee
    /// shop.
    public var places: Set<String>?

    public init(query: TransactionQuery = TransactionQuery(), categoryIDs: [CategoryID] = [], accountIDs: [String] = [],
                month: MonthKey? = nil, merchant: String? = nil, places: Set<String>? = nil) {
        self.query = query
        self.categoryIDs = categoryIDs
        self.accountIDs = accountIDs
        self.month = month
        self.merchant = merchant
        self.places = places
    }

    /// The matching rows, newest first, with their totals. Periods and the month end at `today`: the day `insights`
    /// was computed for unless given (`finances tx` passes the day it was asked on).
    public func run(_ insights: Insights, today: DayKey? = nil) -> TransactionSearchResult {
        let today = today ?? insights.today
        var q = query
        if !categoryIDs.isEmpty {
            q.categoryIDs = q.categoryIDs.isEmpty ? categoryIDs : q.categoryIDs.filter(categoryIDs.contains)
        }
        if !accountIDs.isEmpty {
            q.accountIDs = q.accountIDs.isEmpty ? accountIDs : q.accountIDs.filter(accountIDs.contains)
        }
        if (!categoryIDs.isEmpty && q.categoryIDs.isEmpty) || (!accountIDs.isEmpty && q.accountIDs.isEmpty) {
            return TransactionSearchResult(rows: [], spendingCents: 0, incomeCents: 0)
        }
        var rows = insights.countedRows
        // The month narrows the rows first, so the text search only reads that month.
        if let month {
            let days = QueryPeriod.month(month).range(today: today)
            rows = days.map { d in rows.filter { d.contains($0.txn.day) } } ?? []
        }
        if let merchant = merchant?.trimmingCharacters(in: .whitespaces), !merchant.isEmpty {
            rows = rows.filter {
                $0.txn.displayMerchant.localizedCaseInsensitiveContains(merchant)
                    || $0.txn.name.localizedCaseInsensitiveContains(merchant)
            }
        }
        if let places { rows = rows.filter { places.contains(MerchantNormalizer.normalize($0.txn)) } }
        return TransactionSearch.run(q, rows: rows, today: today) { insights.category($0).name }
    }
}
