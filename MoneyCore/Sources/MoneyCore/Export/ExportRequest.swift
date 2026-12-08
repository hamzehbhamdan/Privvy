import Foundation

/// What to export and which rows: the filters on the Export screen, and what Ask's export tool fills in.
/// Saved in Ask's chat history, so a chat can make its file again; reading tolerates keys it doesn't know or lacks.
public struct ExportRequest: Codable, Sendable, Hashable {
    public enum Dataset: String, Codable, Sendable, CaseIterable, Identifiable {
        case transactions, accounts, holdings, investmentActivity, netWorth, recurring

        public var id: String { rawValue }

        public var title: String {
            switch self {
            case .transactions: "Transactions"
            case .accounts: "Accounts"
            case .holdings: "Holdings"
            case .investmentActivity: "Investment activity"
            case .netWorth: "Net worth"
            case .recurring: "Bills and income"
            }
        }

        /// "transaction", for "12 transactions".
        public var rowNoun: String {
            switch self {
            case .transactions: "transaction"
            case .accounts: "account"
            case .holdings: "holding"
            case .investmentActivity: "trade"
            case .netWorth: "day"
            case .recurring: "recurring item"
            }
        }

        /// Whether the dates apply. Accounts and holdings are as of today.
        public var usesDates: Bool { self == .transactions || self == .investmentActivity || self == .netWorth }
        public var usesAccounts: Bool { self != .netWorth }
        public var usesInvestment: Bool { self == .holdings || self == .investmentActivity }
        public var usesMerchant: Bool { self == .transactions || self == .recurring }
    }

    public enum Format: String, Codable, Sendable, CaseIterable, Identifiable {
        case csv, excel

        public var id: String { rawValue }
        public var title: String { self == .csv ? "CSV" : "Excel" }
    }

    /// Money out and in go by the sign of each amount, so they include transfers and card payments. Spending and
    /// income go by how the app counts each transaction, the same way the rest of the app adds them up.
    public enum Direction: String, Codable, Sendable, CaseIterable, Identifiable {
        case all, moneyOut, moneyIn, spending, income

        public var id: String { rawValue }
        public var title: String {
            switch self {
            case .all: "In and out"
            case .moneyOut: "Money out"
            case .moneyIn: "Money in"
            case .spending: "Spending"
            case .income: "Income"
            }
        }
    }

    public var datasets: [Dataset]
    public var format: Format
    /// Nil: all dates.
    public var range: DayRange?
    /// Nil: every account, hidden ones too.
    public var accountIDs: Set<String>?
    /// Words that must all appear in the merchant, the bank's description or the note. Empty for any.
    public var text: String
    /// The places a phrase like "coffee" covers (`MerchantNormalizer` keys), as Ask worked them out. Nil for no limit.
    public var merchantKeys: Set<String>?
    /// What those places are called in titles: "Coffee", "Starbucks".
    public var merchantLabel: String?
    /// Empty for any category.
    public var categoryIDs: Set<CategoryID>
    /// A ticker, or words in an investment's name. Empty for any.
    public var investment: String
    /// Limits on the size of each transaction, either way.
    public var minCents: Cents?
    public var maxCents: Cents?
    public var direction: Direction

    public init(datasets: [Dataset] = [.transactions], format: Format = .csv, range: DayRange? = nil,
                accountIDs: Set<String>? = nil, text: String = "", merchantKeys: Set<String>? = nil,
                merchantLabel: String? = nil, categoryIDs: Set<CategoryID> = [], investment: String = "",
                minCents: Cents? = nil, maxCents: Cents? = nil, direction: Direction = .all) {
        self.datasets = datasets
        self.format = format
        self.range = range
        self.accountIDs = accountIDs
        self.text = text
        self.merchantKeys = merchantKeys
        self.merchantLabel = merchantLabel
        self.categoryIDs = categoryIDs
        self.investment = investment
        self.minCents = minCents
        self.maxCents = maxCents
        self.direction = direction
    }

    enum CodingKeys: String, CodingKey {
        case datasets, format, range, accountIDs, text, merchantKeys, merchantLabel, categoryIDs, investment
        case minCents, maxCents, direction
    }

    /// Missing keys take their defaults, and a dataset this version doesn't know is skipped, so a chat saved by
    /// another version still opens.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let raw = try? c.decodeIfPresent([String].self, forKey: .datasets)
        let datasets = (raw ?? []).compactMap(Dataset.init(rawValue:))
        self.init(
            datasets: datasets.isEmpty ? [.transactions] : datasets,
            format: (try? c.decodeIfPresent(Format.self, forKey: .format)) ?? .csv,
            range: (try? c.decodeIfPresent(DayRange.self, forKey: .range)),
            accountIDs: (try? c.decodeIfPresent(Set<String>.self, forKey: .accountIDs)),
            text: (try? c.decodeIfPresent(String.self, forKey: .text)) ?? "",
            merchantKeys: (try? c.decodeIfPresent(Set<String>.self, forKey: .merchantKeys)),
            merchantLabel: (try? c.decodeIfPresent(String.self, forKey: .merchantLabel)),
            categoryIDs: (try? c.decodeIfPresent(Set<CategoryID>.self, forKey: .categoryIDs)) ?? [],
            investment: (try? c.decodeIfPresent(String.self, forKey: .investment)) ?? "",
            minCents: (try? c.decodeIfPresent(Cents.self, forKey: .minCents)),
            maxCents: (try? c.decodeIfPresent(Cents.self, forKey: .maxCents)),
            direction: (try? c.decodeIfPresent(Direction.self, forKey: .direction)) ?? .all)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(datasets.map(\.rawValue), forKey: .datasets)
        try c.encode(format, forKey: .format)
        try c.encodeIfPresent(range, forKey: .range)
        try c.encodeIfPresent(accountIDs.map { $0.sorted() }, forKey: .accountIDs)
        try c.encode(text, forKey: .text)
        try c.encodeIfPresent(merchantKeys.map { $0.sorted() }, forKey: .merchantKeys)
        try c.encodeIfPresent(merchantLabel, forKey: .merchantLabel)
        try c.encode(categoryIDs.sorted(), forKey: .categoryIDs)
        try c.encode(investment, forKey: .investment)
        try c.encodeIfPresent(minCents, forKey: .minCents)
        try c.encodeIfPresent(maxCents, forKey: .maxCents)
        try c.encode(direction, forKey: .direction)
    }

    /// One table is one CSV file; several are a zip of CSV files. Excel is always one workbook.
    public var fileExtension: String {
        switch format {
        case .excel: "xlsx"
        case .csv: datasets.count == 1 ? "csv" : "zip"
        }
    }
}
