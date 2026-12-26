import Foundation

// Transactions, recurring, liabilities and investments wire types. See DTOs.swift for conventions.

// MARK: - Transactions

public struct PlaidPFC: Codable, Hashable, Sendable {
    public var primary: String?
    public var detailed: String?
    public var confidenceLevel: String?
}

public struct PlaidTransaction: Codable, Hashable, Sendable {
    public var transactionId: String
    public var accountId: String
    /// Dollars. Positive = money leaves the account.
    public var amount: Decimal
    public var date: String
    public var authorizedDate: String?
    public var name: String
    public var merchantName: String?
    public var pending: Bool
    public var pendingTransactionId: String?
    public var personalFinanceCategory: PlaidPFC?
    public var isoCurrencyCode: String?
}

public struct PlaidRemovedTransaction: Codable, Hashable, Sendable {
    public var transactionId: String
    public var accountId: String?
}

public struct TransactionsSyncRequest: Codable, Hashable, Sendable {
    public struct Options: Codable, Hashable, Sendable {
        public var includePersonalFinanceCategory: Bool = true
    }

    public var accessToken: String
    public var cursor: String?
    public var count: Int
    public var options: Options = Options()
}

public struct TransactionsSyncResponse: Codable, Hashable, Sendable {
    public var added: [PlaidTransaction]
    public var modified: [PlaidTransaction]
    public var removed: [PlaidRemovedTransaction]
    public var nextCursor: String
    public var hasMore: Bool
    /// NOT_READY, INITIAL_UPDATE_COMPLETE or HISTORICAL_UPDATE_COMPLETE.
    public var transactionsUpdateStatus: String?
    public var requestId: String?

    public var isHistoricalUpdateComplete: Bool { transactionsUpdateStatus == "HISTORICAL_UPDATE_COMPLETE" }

    public init(added: [PlaidTransaction] = [], modified: [PlaidTransaction] = [], removed: [PlaidRemovedTransaction] = [],
                nextCursor: String, hasMore: Bool, transactionsUpdateStatus: String? = nil, requestId: String? = nil) {
        self.added = added
        self.modified = modified
        self.removed = removed
        self.nextCursor = nextCursor
        self.hasMore = hasMore
        self.transactionsUpdateStatus = transactionsUpdateStatus
        self.requestId = requestId
    }

    enum CodingKeys: String, CodingKey {
        case added, modified, removed, nextCursor, hasMore, transactionsUpdateStatus, requestId
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        added = try c.decodeIfPresent([PlaidTransaction].self, forKey: .added) ?? []
        modified = try c.decodeIfPresent([PlaidTransaction].self, forKey: .modified) ?? []
        removed = try c.decodeIfPresent([PlaidRemovedTransaction].self, forKey: .removed) ?? []
        nextCursor = try c.decodeIfPresent(String.self, forKey: .nextCursor) ?? ""
        hasMore = try c.decodeIfPresent(Bool.self, forKey: .hasMore) ?? false
        transactionsUpdateStatus = try c.decodeIfPresent(String.self, forKey: .transactionsUpdateStatus)
        requestId = try c.decodeIfPresent(String.self, forKey: .requestId)
    }
}

// MARK: - Recurring

public struct PlaidStreamAmount: Codable, Hashable, Sendable {
    public var amount: Decimal?
    public var isoCurrencyCode: String?
}

public struct PlaidRecurringStream: Codable, Hashable, Sendable {
    public var streamId: String
    public var accountId: String
    public var merchantName: String?
    public var description: String?
    /// WEEKLY, BIWEEKLY, SEMI_MONTHLY, MONTHLY, ANNUALLY, UNKNOWN.
    public var frequency: String
    public var averageAmount: PlaidStreamAmount?
    public var lastAmount: PlaidStreamAmount?
    public var firstDate: String?
    public var lastDate: String?
    public var predictedNextDate: String?
    public var isActive: Bool
    /// MATURE, EARLY_DETECTION, TOMBSTONED.
    public var status: String?
    public var personalFinanceCategory: PlaidPFC?
    /// The transactions Plaid grouped into this stream.
    public var transactionIds: [String]?

    public init(streamId: String, accountId: String, merchantName: String? = nil, description: String? = nil,
                frequency: String, averageAmount: PlaidStreamAmount? = nil, lastAmount: PlaidStreamAmount? = nil,
                firstDate: String? = nil, lastDate: String? = nil, predictedNextDate: String? = nil, isActive: Bool,
                status: String? = nil, personalFinanceCategory: PlaidPFC? = nil, transactionIds: [String]? = nil) {
        self.streamId = streamId
        self.accountId = accountId
        self.merchantName = merchantName
        self.description = description
        self.frequency = frequency
        self.averageAmount = averageAmount
        self.lastAmount = lastAmount
        self.firstDate = firstDate
        self.lastDate = lastDate
        self.predictedNextDate = predictedNextDate
        self.isActive = isActive
        self.status = status
        self.personalFinanceCategory = personalFinanceCategory
        self.transactionIds = transactionIds
    }
}

public struct RecurringGetResponse: Codable, Hashable, Sendable {
    public var inflowStreams: [PlaidRecurringStream]
    public var outflowStreams: [PlaidRecurringStream]
    public var requestId: String?

    public init(inflowStreams: [PlaidRecurringStream] = [], outflowStreams: [PlaidRecurringStream] = [], requestId: String? = nil) {
        self.inflowStreams = inflowStreams
        self.outflowStreams = outflowStreams
        self.requestId = requestId
    }

    enum CodingKeys: String, CodingKey { case inflowStreams, outflowStreams, requestId }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        inflowStreams = try c.decodeIfPresent([PlaidRecurringStream].self, forKey: .inflowStreams) ?? []
        outflowStreams = try c.decodeIfPresent([PlaidRecurringStream].self, forKey: .outflowStreams) ?? []
        requestId = try c.decodeIfPresent(String.self, forKey: .requestId)
    }
}

// MARK: - Liabilities

public struct PlaidAPR: Codable, Hashable, Sendable {
    public var aprPercentage: Decimal?
    public var aprType: String?
}

public struct PlaidCreditLiability: Codable, Hashable, Sendable {
    public var accountId: String?
    public var aprs: [PlaidAPR]?
    public var isOverdue: Bool?
    public var lastPaymentAmount: Decimal?
    public var lastPaymentDate: String?
    public var lastStatementIssueDate: String?
    public var lastStatementBalance: Decimal?
    public var minimumPaymentAmount: Decimal?
    public var nextPaymentDueDate: String?
}

public struct PlaidLiabilities: Codable, Hashable, Sendable {
    public var credit: [PlaidCreditLiability]?
}

public struct LiabilitiesGetResponse: Codable, Hashable, Sendable {
    public var accounts: [PlaidAccount]?
    public var liabilities: PlaidLiabilities
    public var requestId: String?
}

// MARK: - Investments

public struct PlaidSecurity: Codable, Hashable, Sendable {
    public var securityId: String
    public var name: String?
    public var tickerSymbol: String?
    public var type: String?
    public var isCashEquivalent: Bool?
}

public struct PlaidHolding: Codable, Hashable, Sendable {
    public var accountId: String
    public var securityId: String
    // Null when the institution doesn't give them.
    public var quantity: Decimal?
    public var institutionPrice: Decimal?
    public var institutionPriceAsOf: String?
    public var institutionValue: Decimal?
    public var costBasis: Decimal?
    public var isoCurrencyCode: String?
}

public struct HoldingsGetResponse: Codable, Hashable, Sendable {
    public var accounts: [PlaidAccount]?
    public var holdings: [PlaidHolding]
    public var securities: [PlaidSecurity]
    public var requestId: String?
}

public struct PlaidInvestmentTransaction: Codable, Hashable, Sendable {
    public var investmentTransactionId: String
    public var accountId: String
    public var securityId: String?
    public var date: String
    public var name: String?
    // Null when the institution doesn't give them, as are the price and type.
    public var quantity: Decimal?
    /// Dollars. Positive = money out of the account (buys).
    public var amount: Decimal?
    public var price: Decimal?
    public var fees: Decimal?
    public var type: String?
    public var subtype: String?
    public var isoCurrencyCode: String?
}

public struct InvestmentTransactionsGetRequest: Codable, Hashable, Sendable {
    public struct Options: Codable, Hashable, Sendable {
        public var offset: Int
        public var count: Int
    }

    public var accessToken: String
    public var startDate: String
    public var endDate: String
    public var options: Options
}

public struct InvestmentTransactionsGetResponse: Codable, Hashable, Sendable {
    public var accounts: [PlaidAccount]?
    public var investmentTransactions: [PlaidInvestmentTransaction]
    public var securities: [PlaidSecurity]?
    public var totalInvestmentTransactions: Int
    public var requestId: String?
}
