import Foundation

/// One value in an exported table. Money and dates stay typed, so a spreadsheet can add them up and sort them.
public enum ExportCell: Sendable, Equatable {
    case text(String)
    case money(Cents)
    /// A dollar amount with more precision than cents: a share price.
    case dollars(Decimal)
    case number(Decimal)
    case day(DayKey)
    case empty
}

/// One sheet of an export: a CSV file, or a sheet in the Excel workbook.
public struct ExportTable: Sendable, Equatable {
    public struct Column: Sendable, Equatable {
        public var title: String
        /// About how many characters wide, for Excel.
        public var width: Int
    }

    public var dataset: ExportRequest.Dataset
    public var columns: [Column]
    public var rows: [[ExportCell]]
    public var name: String { dataset.title }
}

/// What an export holds, in words: for the Export screen, Ask's file card and what Ask's model is told.
/// Counts and totals only.
public struct ExportSummary: Sendable, Equatable {
    /// "Starbucks transactions", "Holdings", "Your data".
    public var title: String
    /// "Nov 1 – Dec 8 · 12 transactions · CSV".
    public var detail: String
    /// Rows in each table, in the request's order.
    public var counts: [ExportRequest.Dataset: Int]
    public var rowCount: Int
    /// Transactions only: what they add up to each way.
    public var moneyOutCents: Cents
    public var moneyInCents: Cents
}

/// Builds exports from the same numbers the app shows. Everything is read from `Insights`; nothing is sent anywhere.
///
/// Signs follow a bank statement: money out of an account is negative, money in is positive. Plaid's own sign is
/// the other way round, so amounts are flipped here, once.
public struct DataExport: Sendable {
    public let insights: Insights
    private var ledger: Ledger { insights.ledger }
    private var today: DayKey { insights.today }

    public init(insights: Insights) {
        self.insights = insights
    }

    // MARK: Tables

    public func tables(_ r: ExportRequest) -> [ExportTable] {
        r.datasets.map { table($0, r) }
    }

    public func table(_ dataset: ExportRequest.Dataset, _ r: ExportRequest) -> ExportTable {
        switch dataset {
        case .transactions: transactionsTable(r)
        case .accounts: accountsTable(r)
        case .holdings: holdingsTable(r)
        case .investmentActivity: activityTable(r)
        case .netWorth: netWorthTable(r)
        case .recurring: recurringTable(r)
        }
    }

    public func count(_ dataset: ExportRequest.Dataset, _ r: ExportRequest) -> Int {
        switch dataset {
        case .transactions: transactions(r).count
        case .accounts: accounts(r).count + manualAssets(r).count
        case .holdings: holdings(r).count
        case .investmentActivity: activity(r).count
        case .netWorth: netWorthDays(r).count
        case .recurring: recurring(r).count
        }
    }

    // MARK: Transactions

    /// Newest first.
    public func transactions(_ r: ExportRequest) -> [ClassifiedTransaction] {
        let words = Self.words(r.text)
        return insights.summary.rows.filter { row in
            let t = row.txn
            if let range = r.range, !range.contains(t.day) { return false }
            if let ids = r.accountIDs, !ids.contains(t.accountID) { return false }
            if !r.categoryIDs.isEmpty, !r.categoryIDs.contains(row.categoryID) { return false }
            if let keys = r.merchantKeys, !keys.contains(MerchantNormalizer.normalize(t)) { return false }
            if !words.isEmpty, !Self.contains(words, in: [t.displayMerchant, t.name, t.note ?? ""]) { return false }
            switch r.direction {
            case .all: break
            case .moneyOut: if t.amountCents <= 0 { return false }
            case .moneyIn: if t.amountCents >= 0 { return false }
            case .spending: if row.flow != .spending { return false }
            case .income: if row.flow != .income { return false }
            }
            let size = abs(t.amountCents)
            if let lo = r.minCents, size < lo { return false }
            if let hi = r.maxCents, size > hi { return false }
            return true
        }
        .sorted { ($0.txn.day, $0.txn.id) > ($1.txn.day, $1.txn.id) }
    }

    private func transactionsTable(_ r: ExportRequest) -> ExportTable {
        let rows = transactions(r).map { row -> [ExportCell] in
            let t = row.txn
            return [.day(t.day), .text(t.displayMerchant), .text(t.name), .text(insights.category(row.categoryID).name),
                    .text(Self.kind(row)), .money(-t.amountCents), .text(insights.accountName(t.accountID)),
                    .text(t.pending ? "Pending" : "Posted"), Self.text(t.note)]
        }
        return ExportTable(dataset: .transactions, columns: [
            .init(title: "Date", width: 12), .init(title: "Merchant", width: 28), .init(title: "Description", width: 36),
            .init(title: "Category", width: 20), .init(title: "Type", width: 14), .init(title: "Amount", width: 14),
            .init(title: "Account", width: 26), .init(title: "Status", width: 10), .init(title: "Note", width: 30),
        ], rows: rows)
    }

    /// What kind of money movement a row is, as the app counts it.
    static func kind(_ row: ClassifiedTransaction) -> String {
        switch row.flow {
        case .spending: row.txn.amountCents < 0 ? "Refund" : "Spending"
        case .income: "Income"
        case .internalTransfer: "Transfer"
        case .cardPayment: "Card payment"
        case .movedOut: "Moved out"
        case .movedIn: "Moved in"
        case .excluded: "Not counted"
        }
    }

    // MARK: Accounts

    public func accounts(_ r: ExportRequest) -> [Account] {
        ledger.accounts.filter { a in r.accountIDs.map { $0.contains(a.id) } ?? true }
    }

    /// Manual assets have no account to pick, so they're in only when every account is.
    public func manualAssets(_ r: ExportRequest) -> [ManualAsset] {
        r.accountIDs == nil ? ledger.manualAssets : []
    }

    private func accountsTable(_ r: ExportRequest) -> ExportTable {
        var rows: [[ExportCell]] = accounts(r).map { a in
            let bank = ledger.items.first { $0.id == a.itemID }?.institutionName
            return [.text(a.name), Self.text(bank), .text(Self.type(a.kind)), Self.text(a.subtype), Self.text(a.mask),
                    a.currentCents.map(ExportCell.money) ?? .empty, a.availableCents.map(ExportCell.money) ?? .empty,
                    a.limitCents.map(ExportCell.money) ?? .empty,
                    a.balanceAsOf.map { .day(DayKey.today(now: $0)) } ?? .empty,
                    .text(a.includeInNetWorth ? "Yes" : "No"), .text(a.isHidden ? "Yes" : "No")]
        }
        rows += manualAssets(r).map { m in
            [.text(m.name), .text("Added by you"), .text("Manual asset"), .empty, .empty, .money(m.valueCents), .empty, .empty,
             .day(DayKey.today(now: m.updatedAt)), .text(m.includeInNetWorth ? "Yes" : "No"), .text("No")]
        }
        return ExportTable(dataset: .accounts, columns: [
            .init(title: "Account", width: 28), .init(title: "Institution", width: 22), .init(title: "Type", width: 14),
            .init(title: "Subtype", width: 14), .init(title: "Last 4", width: 8), .init(title: "Balance", width: 14),
            .init(title: "Available", width: 14), .init(title: "Credit limit", width: 14), .init(title: "As of", width: 12),
            .init(title: "In net worth", width: 12), .init(title: "Hidden", width: 8),
        ], rows: rows)
    }

    static func type(_ kind: AccountKind) -> String {
        switch kind {
        case .depository: "Bank"
        case .credit: "Credit card"
        case .loan: "Loan"
        case .investment: "Investment"
        case .other: "Other"
        }
    }

    // MARK: Investments

    private func security(_ id: String?) -> Security? {
        guard let id else { return nil }
        return ledger.securities.first { $0.id == id }
    }

    /// 0 is no price.
    private static func price(_ price: Decimal) -> ExportCell { price == 0 ? .empty : .dollars(price) }

    /// Biggest first.
    public func holdings(_ r: ExportRequest) -> [Holding] {
        ledger.holdings.filter { h in
            (r.accountIDs.map { $0.contains(h.accountID) } ?? true) && Self.matches(security(h.securityID), r.investment)
        }
        .sorted { ($0.valueCents, $0.securityID) > ($1.valueCents, $1.securityID) }
    }

    private func holdingsTable(_ r: ExportRequest) -> ExportTable {
        let rows = holdings(r).map { h -> [ExportCell] in
            let s = security(h.securityID)
            return [.text(insights.accountName(h.accountID)), Self.text(s?.ticker), .text(s?.name ?? "Unknown"), Self.text(s?.type),
                    h.reportedQuantity.map(ExportCell.number) ?? .empty, Self.price(h.price),
                    h.priceAsOf.map(ExportCell.day) ?? .empty, h.reportedValueCents.map(ExportCell.money) ?? .empty,
                    h.costBasisCents.map(ExportCell.money) ?? .empty, h.gainCents.map(ExportCell.money) ?? .empty]
        }
        return ExportTable(dataset: .holdings, columns: [
            .init(title: "Account", width: 26), .init(title: "Ticker", width: 8), .init(title: "Name", width: 36),
            .init(title: "Type", width: 14), .init(title: "Quantity", width: 12), .init(title: "Price", width: 12),
            .init(title: "Price as of", width: 12), .init(title: "Value", width: 14), .init(title: "Cost basis", width: 14),
            .init(title: "Gain", width: 14),
        ], rows: rows)
    }

    /// Newest first.
    public func activity(_ r: ExportRequest) -> [InvestmentTxn] {
        ledger.investmentTxns.filter { t in
            (r.range.map { $0.contains(t.day) } ?? true)
                && (r.accountIDs.map { $0.contains(t.accountID) } ?? true)
                && (r.investment.trimmingCharacters(in: .whitespaces).isEmpty || Self.matches(security(t.securityID), r.investment))
        }
        .sorted { ($0.day, $0.id) > ($1.day, $1.id) }
    }

    private func activityTable(_ r: ExportRequest) -> ExportTable {
        let rows = activity(r).map { t -> [ExportCell] in
            let s = security(t.securityID)
            return [.day(t.day), .text(insights.accountName(t.accountID)), Self.text(s?.ticker), Self.text(s?.name),
                    .text(t.type.capitalized), Self.text(t.subtype?.capitalized), t.reportedQuantity.map(ExportCell.number) ?? .empty,
                    Self.price(t.price), t.reportedAmountCents.map { .money(-$0) } ?? .empty, t.feesCents.map(ExportCell.money) ?? .empty]
        }
        return ExportTable(dataset: .investmentActivity, columns: [
            .init(title: "Date", width: 12), .init(title: "Account", width: 26), .init(title: "Ticker", width: 8),
            .init(title: "Name", width: 32), .init(title: "Type", width: 12), .init(title: "Subtype", width: 14),
            .init(title: "Quantity", width: 12), .init(title: "Price", width: 12), .init(title: "Amount", width: 14),
            .init(title: "Fees", width: 10),
        ], rows: rows)
    }

    // MARK: Net worth

    /// Oldest first, as a chart reads.
    public func netWorthDays(_ r: ExportRequest) -> [NetWorthDay] {
        insights.netWorthDays.filter { d in r.range.map { $0.contains(d.day) } ?? true }
    }

    private func netWorthTable(_ r: ExportRequest) -> ExportTable {
        let rows = netWorthDays(r).map { d -> [ExportCell] in
            [.day(d.day), .money(d.totalCents), .money(d.cashCents), d.investmentsCents.map(ExportCell.money) ?? .empty,
             .text(d.approximate ? "Yes" : "No")]
        }
        return ExportTable(dataset: .netWorth, columns: [
            .init(title: "Date", width: 12), .init(title: "Net worth", width: 16), .init(title: "Banks, cards and cash", width: 20),
            .init(title: "Investments", width: 16), .init(title: "Approximate", width: 12),
        ], rows: rows)
    }

    // MARK: Bills and income

    public func recurring(_ r: ExportRequest) -> [RecurringStream] {
        let words = Self.words(r.text)
        return (insights.bills + insights.incomeStreams).filter { s in
            if let ids = r.accountIDs, !(s.accountID.map(ids.contains) ?? false) { return false }
            if !r.categoryIDs.isEmpty, !(s.categoryID.map(r.categoryIDs.contains) ?? false) { return false }
            if let keys = r.merchantKeys, !keys.contains(MerchantNormalizer.normalize(s.merchant)) { return false }
            if !words.isEmpty, !Self.contains(words, in: [s.merchant, s.detail ?? ""]) { return false }
            switch r.direction {
            case .all: return true
            case .moneyOut, .spending: return s.direction == .outflow
            case .moneyIn, .income: return s.direction == .inflow
            }
        }
    }

    private func recurringTable(_ r: ExportRequest) -> ExportTable {
        let rows = recurring(r).map { s -> [ExportCell] in
            let out = s.direction == .outflow
            return [.text(s.merchant), .text(out ? (s.isSubscription ? "Subscription" : "Bill") : "Income"),
                    .text(insights.category(s.categoryID).name), .money(out ? -s.typicalCents : s.typicalCents),
                    .text(Self.often(s.cadence)), .day(s.lastDay), s.nextDay.map(ExportCell.day) ?? .empty,
                    s.accountID.map { .text(insights.accountName($0)) } ?? .empty]
        }
        return ExportTable(dataset: .recurring, columns: [
            .init(title: "Name", width: 28), .init(title: "Kind", width: 14), .init(title: "Category", width: 20),
            .init(title: "Usual amount", width: 14), .init(title: "How often", width: 14), .init(title: "Last", width: 12),
            .init(title: "Next", width: 12), .init(title: "Account", width: 26),
        ], rows: rows)
    }

    /// The app's words for a cadence, except that a file says what an unknown one is.
    static func often(_ c: Cadence) -> String { c == .unknown ? "Irregular" : c.label }

    // MARK: Summary and file

    public func summary(_ r: ExportRequest) -> ExportSummary {
        var counts: [ExportRequest.Dataset: Int] = [:]
        for d in r.datasets { counts[d] = count(d, r) }
        var out: Cents = 0, into: Cents = 0
        if r.datasets.contains(.transactions) {
            for row in transactions(r) {
                if row.txn.amountCents > 0 { out += row.txn.amountCents } else { into -= row.txn.amountCents }
            }
        }
        var parts: [String] = []
        if r.datasets.contains(where: \.usesDates) { parts.append(r.range.map { $0.shortLabel(today: today) } ?? "All dates") }
        parts += r.datasets.map { d in
            let n = counts[d] ?? 0
            return "\(n.formatted()) \(n == 1 ? d.rowNoun : d.rowNoun + "s")"
        }
        parts.append(r.format.title)
        return ExportSummary(title: title(r), detail: parts.joined(separator: " · "), counts: counts,
                             rowCount: counts.values.reduce(0, +), moneyOutCents: out, moneyInCents: into)
    }

    /// "Starbucks transactions", "Groceries transactions", "VTI holdings", "Transactions", "Your data".
    public func title(_ r: ExportRequest) -> String {
        guard r.datasets.count == 1, let d = r.datasets.first else {
            return r.datasets.count == ExportRequest.Dataset.allCases.count ? "All your data" : "Your data"
        }
        var label: String?
        if d.usesMerchant {
            let words = r.text.trimmingCharacters(in: .whitespaces)
            if let m = r.merchantLabel, !m.isEmpty { label = m } else if !words.isEmpty { label = words.capitalized }
            if label == nil, r.categoryIDs.count == 1, let c = r.categoryIDs.first { label = insights.category(c).name }
        }
        if label == nil, d.usesInvestment, !r.investment.trimmingCharacters(in: .whitespaces).isEmpty {
            let q = r.investment.trimmingCharacters(in: .whitespaces)
            label = ledger.securities.first { $0.ticker?.caseInsensitiveCompare(q) == .orderedSame }?.ticker ?? q.capitalized
        }
        if label == nil, d.usesAccounts, let ids = r.accountIDs, ids.count == 1, let a = ledger.account(ids.first!) {
            label = a.name
        }
        if label == nil, d == .transactions, r.direction == .spending || r.direction == .income { label = r.direction.title }
        guard let label else { return d.title }
        return "\(label) \(d.title.lowercased())"
    }

    /// "Privvy – Starbucks transactions – 2026-12-08.csv". The demo's files say so.
    public func fileName(_ r: ExportRequest, demo: Bool = false) -> String {
        let bad = CharacterSet(charactersIn: "/\\:?%*|\"<>").union(.controlCharacters).union(.newlines)
        let name = title(r).components(separatedBy: bad).joined(separator: " ")
        return "\(demo ? "Privvy Demo" : "Privvy") – \(name) – \(today.iso).\(r.fileExtension)"
    }

    /// The file's bytes: one CSV, a zip of CSVs (one per table), or an Excel workbook.
    public func data(_ r: ExportRequest) throws -> Data {
        let tables = tables(r)
        switch r.format {
        case .excel:
            return try XLSXWriter.data(tables)
        case .csv:
            if tables.count == 1, let t = tables.first { return CSVWriter.data(t) }
            return try ZipWriter.data(tables.map { (path: "\($0.name).csv", data: CSVWriter.data($0)) })
        }
    }

    // MARK: Matching words

    static func words(_ text: String) -> [String] {
        text.split(whereSeparator: \.isWhitespace).map(String.init)
    }

    /// Every word somewhere in the texts, ignoring case and accents.
    static func contains(_ words: [String], in texts: [String]) -> Bool {
        let all = texts.joined(separator: "\n")
        return words.allSatisfy { all.range(of: $0, options: [.caseInsensitive, .diacriticInsensitive]) != nil }
    }

    /// A ticker exactly, or every word in the ticker or name. An empty query matches everything.
    static func matches(_ s: Security?, _ query: String) -> Bool {
        let q = query.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return true }
        guard let s else { return false }
        if let t = s.ticker, t.caseInsensitiveCompare(q) == .orderedSame { return true }
        return contains(words(q), in: [s.ticker ?? "", s.name])
    }

    static func text(_ s: String?) -> ExportCell {
        guard let s, !s.trimmingCharacters(in: .whitespaces).isEmpty else { return .empty }
        return .text(s)
    }
}
