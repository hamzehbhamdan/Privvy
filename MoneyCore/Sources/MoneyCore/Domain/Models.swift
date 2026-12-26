import Foundation

// Plain value types shared by calculators, sync, the store and the UI.
// SwiftData @Model classes (Store/) convert to and from these. Calculators only ever see these.

public enum AccountKind: String, Codable, Sendable, CaseIterable {
    case depository, credit, loan, investment, other

    /// Plaid account `type` → kind. Brokerage is Plaid's legacy name for investment.
    public init(plaidType: String) {
        switch plaidType {
        case "depository": self = .depository
        case "credit": self = .credit
        case "loan": self = .loan
        case "investment", "brokerage": self = .investment
        default: self = .other
        }
    }

    /// True when Plaid's balance is an amount owed (subtracts from net worth).
    public var isLiability: Bool { self == .credit || self == .loan }
}

/// Whether a bank's `current` balance already includes pending rows (spec 7.6a).
public enum PendingInclusion: String, Codable, Sendable {
    case unknown, yes, no
}

public enum HistoryStatus: String, Codable, Sendable {
    case unchecked, verified, drift, insufficient
}

public enum ItemStatus: String, Codable, Sendable {
    case ok, loginRequired, pendingExpiration, error
}

public struct Item: Identifiable, Hashable, Codable, Sendable {
    public var id: String                 // plaid item_id
    public var institutionID: String?
    public var institutionName: String
    public var status: ItemStatus
    public var lastSyncAt: Date?
    public var transactionsCursor: String?
    public var historyComplete: Bool
    public var investmentsHistoryComplete: Bool
    /// Last day investment transactions were fetched through. The next fetch starts 14 days earlier.
    public var investmentsSyncedThrough: DayKey?
    public var lastErrorCode: String?
    public var liabilitiesFetchedAt: Date?

    public init(id: String, institutionID: String? = nil, institutionName: String, status: ItemStatus = .ok,
                lastSyncAt: Date? = nil, transactionsCursor: String? = nil, historyComplete: Bool = false,
                investmentsHistoryComplete: Bool = false, lastErrorCode: String? = nil, liabilitiesFetchedAt: Date? = nil,
                investmentsSyncedThrough: DayKey? = nil) {
        self.id = id
        self.institutionID = institutionID
        self.institutionName = institutionName
        self.status = status
        self.lastSyncAt = lastSyncAt
        self.transactionsCursor = transactionsCursor
        self.historyComplete = historyComplete
        self.investmentsHistoryComplete = investmentsHistoryComplete
        self.lastErrorCode = lastErrorCode
        self.liabilitiesFetchedAt = liabilitiesFetchedAt
        self.investmentsSyncedThrough = investmentsSyncedThrough
    }
}

public struct Account: Identifiable, Hashable, Codable, Sendable {
    public var id: String                 // plaid account_id
    public var itemID: String
    public var name: String
    public var officialName: String?
    public var mask: String?
    public var kind: AccountKind
    public var subtype: String?
    /// Plaid `current`: for banks the balance, for cards/loans the amount owed (positive = owed).
    public var currentCents: Cents?
    public var availableCents: Cents?
    public var limitCents: Cents?
    public var currency: String
    public var balanceAsOf: Date?
    public var includeInNetWorth: Bool
    public var isHidden: Bool
    public var currentIncludesPending: PendingInclusion
    public var historyStatus: HistoryStatus
    public var historyReliableFrom: DayKey?

    public init(id: String, itemID: String, name: String, officialName: String? = nil, mask: String? = nil,
                kind: AccountKind, subtype: String? = nil, currentCents: Cents? = nil, availableCents: Cents? = nil,
                limitCents: Cents? = nil, currency: String = "USD", balanceAsOf: Date? = nil,
                includeInNetWorth: Bool = true, isHidden: Bool = false,
                currentIncludesPending: PendingInclusion = .unknown,
                historyStatus: HistoryStatus = .unchecked, historyReliableFrom: DayKey? = nil) {
        self.id = id
        self.itemID = itemID
        self.name = name
        self.officialName = officialName
        self.mask = mask
        self.kind = kind
        self.subtype = subtype
        self.currentCents = currentCents
        self.availableCents = availableCents
        self.limitCents = limitCents
        self.currency = currency
        self.balanceAsOf = balanceAsOf
        self.includeInNetWorth = includeInNetWorth
        self.isHidden = isHidden
        self.currentIncludesPending = currentIncludesPending
        self.historyStatus = historyStatus
        self.historyReliableFrom = historyReliableFrom
    }

    /// In net worth and not hidden: only then do the account's rows count in lists, search and spending.
    public var isCounted: Bool { includeInNetWorth && !isHidden }

    /// Signed contribution to net worth today: banks/investments add, cards/loans subtract.
    public var netWorthCents: Cents {
        let c = currentCents ?? 0
        return kind.isLiability ? -c : c
    }

    public var displayName: String {
        if let mask, !mask.isEmpty { return "\(name) ••\(mask)" }
        return name
    }
}

public struct CategoryID: RawRepresentable, Hashable, Codable, Sendable, ExpressibleByStringLiteral, Comparable, CustomStringConvertible {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }
    public init(_ raw: String) { self.rawValue = raw }
    public init(stringLiteral value: String) { self.rawValue = value }
    public var description: String { rawValue }
    public static func < (a: CategoryID, b: CategoryID) -> Bool { a.rawValue < b.rawValue }

    public init(from decoder: Decoder) throws {
        rawValue = try decoder.singleValueContainer().decode(String.self)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        try c.encode(rawValue)
    }
}

public enum CategoryKind: String, Codable, Sendable {
    case spending, income, transfer, excluded
}

public struct Category: Identifiable, Hashable, Codable, Sendable {
    public var id: CategoryID
    public var name: String
    public var colorHex: String
    public var kind: CategoryKind
    /// Fixed lines (rent, utilities) keep their baseline in the budget builder.
    public var isFixed: Bool
    /// Work (reimbursable) defaults to false: left out of budget totals (D4).
    public var countsInBudget: Bool
    public var sortOrder: Int

    public init(id: CategoryID, name: String, colorHex: String, kind: CategoryKind,
                isFixed: Bool = false, countsInBudget: Bool = true, sortOrder: Int) {
        self.id = id
        self.name = name
        self.colorHex = colorHex
        self.kind = kind
        self.isFixed = isFixed
        self.countsInBudget = countsInBudget
        self.sortOrder = sortOrder
    }
}

public enum CategorySource: String, Codable, Sendable {
    case rule, user, merchantMap, plaid, model, none
}

public struct Transaction: Identifiable, Hashable, Codable, Sendable {
    public var id: String                 // plaid transaction_id
    public var accountID: String
    /// Posted (or pending) date from Plaid `date`.
    public var day: DayKey
    public var authorizedDay: DayKey?
    /// Plaid sign: positive = money leaves the account.
    public var amountCents: Cents
    public var name: String
    public var merchantName: String?
    public var pfcPrimary: String?
    public var pfcDetailed: String?
    public var pending: Bool
    public var pendingTransactionID: String?
    public var categoryID: CategoryID?
    public var categorySource: CategorySource
    /// When set, categorySource == .user and the pipeline must not change it.
    public var userCategoryID: CategoryID?
    public var transferPairID: String?
    public var possibleDuplicate: Bool
    public var note: String?

    public init(id: String, accountID: String, day: DayKey, authorizedDay: DayKey? = nil, amountCents: Cents,
                name: String, merchantName: String? = nil, pfcPrimary: String? = nil, pfcDetailed: String? = nil,
                pending: Bool = false, pendingTransactionID: String? = nil, categoryID: CategoryID? = nil,
                categorySource: CategorySource = .none, userCategoryID: CategoryID? = nil,
                transferPairID: String? = nil, possibleDuplicate: Bool = false, note: String? = nil) {
        self.id = id
        self.accountID = accountID
        self.day = day
        self.authorizedDay = authorizedDay
        self.amountCents = amountCents
        self.name = name
        self.merchantName = merchantName
        self.pfcPrimary = pfcPrimary
        self.pfcDetailed = pfcDetailed
        self.pending = pending
        self.pendingTransactionID = pendingTransactionID
        self.categoryID = categoryID
        self.categorySource = categorySource
        self.userCategoryID = userCategoryID
        self.transferPairID = transferPairID
        self.possibleDuplicate = possibleDuplicate
        self.note = note
    }

    /// The category the row counts and shows under: the one set by hand, else the stored one (a rule's, the model's or
    /// Plaid's). They differ only until the next recompute after something left them apart (Undo first sync), which
    /// stores the hand-set one too. Every screen and calculator reads a row's category here.
    public var effectiveCategoryID: CategoryID? { userCategoryID ?? categoryID }

    /// Merchant name if Plaid gave one, otherwise the raw name.
    public var displayMerchant: String {
        if let m = merchantName, !m.trimmingCharacters(in: .whitespaces).isEmpty { return m }
        return name
    }
}

public enum RuleMatchKind: String, Codable, Sendable {
    /// matchValue compared with the normalized merchant.
    case merchantEquals, merchantContains
    /// matchValue is a Plaid v2 detailed category, e.g. FOOD_AND_DRINK_COFFEE.
    case pfcDetailed
    /// matchValue is "minCents...maxCents" (inclusive, Plaid sign).
    case amountRange
    /// matchValue is an account id.
    case account
}

public struct Rule: Identifiable, Hashable, Codable, Sendable {
    public var id: UUID
    public var matchKind: RuleMatchKind
    public var matchValue: String
    public var categoryID: CategoryID
    /// Lower number wins.
    public var priority: Int

    public init(id: UUID = UUID(), matchKind: RuleMatchKind, matchValue: String, categoryID: CategoryID, priority: Int = 100) {
        self.id = id
        self.matchKind = matchKind
        self.matchValue = matchValue
        self.categoryID = categoryID
        self.priority = priority
    }
}

public enum Confidence: String, Codable, Sendable {
    case high, medium, low
}

public struct MerchantMapping: Hashable, Codable, Sendable {
    public var normalizedMerchant: String
    public var categoryID: CategoryID
    public var source: CategorySource
    public var confidence: Confidence?
    public var updatedAt: Date

    public init(normalizedMerchant: String, categoryID: CategoryID, source: CategorySource,
                confidence: Confidence? = nil, updatedAt: Date) {
        self.normalizedMerchant = normalizedMerchant
        self.categoryID = categoryID
        self.source = source
        self.confidence = confidence
        self.updatedAt = updatedAt
    }
}

public enum Cadence: String, Codable, Sendable {
    case weekly, biweekly, semimonthly, monthly, quarterly, yearly, unknown

    /// The words the Spending screens and `privvy` tables show.
    public var label: String {
        switch self {
        case .weekly: "Weekly"
        case .biweekly: "Every 2 weeks"
        case .semimonthly: "Twice a month"
        case .monthly: "Monthly"
        case .quarterly: "Quarterly"
        case .yearly: "Yearly"
        case .unknown: "Recurring"
        }
    }

    /// Approximate days between charges, for projection.
    public var approxDays: Int {
        switch self {
        case .weekly: 7
        case .biweekly: 14
        case .semimonthly: 15
        case .monthly: 30
        case .quarterly: 91
        case .yearly: 365
        case .unknown: 30
        }
    }

    /// What a charge of `typical` costs per month on average at this cadence.
    public func monthlyCents(_ typical: Cents) -> Cents {
        switch self {
        case .weekly: typical * 52 / 12
        case .biweekly: typical * 26 / 12
        case .semimonthly: typical * 2
        case .quarterly: typical / 3
        case .yearly: typical / 12
        case .monthly, .unknown: typical
        }
    }
}

public enum StreamDirection: String, Codable, Sendable {
    case outflow, inflow
}

public enum StreamSource: String, Codable, Sendable {
    case plaid, local
}

public struct RecurringStream: Identifiable, Hashable, Codable, Sendable {
    public var id: String
    public var accountID: String?
    public var merchant: String
    public var cadence: Cadence
    /// Positive cents, regardless of direction.
    public var typicalCents: Cents
    public var lastDay: DayKey
    public var nextDay: DayKey?
    public var categoryID: CategoryID?
    public var isSubscription: Bool
    public var isActive: Bool
    public var source: StreamSource
    public var direction: StreamDirection
    public var amountVaries: Bool
    /// The charges (or deposits) behind the stream: Plaid's `transaction_ids`, or the rows the local detector grouped.
    public var transactionIDs: [String]
    /// Plaid's description of the stream (usually the raw bank wording), kept for naming.
    public var detail: String?
    public var pfcPrimary: String?
    public var pfcDetailed: String?
    /// First charge seen.
    public var firstDay: DayKey?
    /// Days of the month it's due on, worked out from its charges (two for twice a month). Not stored.
    public var daysOfMonth: [Int]

    public init(id: String, accountID: String? = nil, merchant: String, cadence: Cadence, typicalCents: Cents,
                lastDay: DayKey, nextDay: DayKey? = nil, categoryID: CategoryID? = nil, isSubscription: Bool = false,
                isActive: Bool = true, source: StreamSource, direction: StreamDirection = .outflow, amountVaries: Bool = false,
                transactionIDs: [String] = [], detail: String? = nil, pfcPrimary: String? = nil, pfcDetailed: String? = nil,
                firstDay: DayKey? = nil, daysOfMonth: [Int] = []) {
        self.id = id
        self.accountID = accountID
        self.merchant = merchant
        self.cadence = cadence
        self.typicalCents = typicalCents
        self.lastDay = lastDay
        self.nextDay = nextDay
        self.categoryID = categoryID
        self.isSubscription = isSubscription
        self.isActive = isActive
        self.source = source
        self.direction = direction
        self.amountVaries = amountVaries
        self.transactionIDs = transactionIDs
        self.detail = detail
        self.pfcPrimary = pfcPrimary
        self.pfcDetailed = pfcDetailed
        self.firstDay = firstDay
        self.daysOfMonth = daysOfMonth
    }

    enum CodingKeys: String, CodingKey {
        case id, accountID, merchant, cadence, typicalCents, lastDay, nextDay, categoryID, isSubscription, isActive
        case source, direction, amountVaries, transactionIDs, detail, pfcPrimary, pfcDetailed, firstDay, daysOfMonth
    }

    /// Backups written before the newer fields existed still decode.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        accountID = try c.decodeIfPresent(String.self, forKey: .accountID)
        merchant = try c.decode(String.self, forKey: .merchant)
        cadence = try c.decode(Cadence.self, forKey: .cadence)
        typicalCents = try c.decode(Cents.self, forKey: .typicalCents)
        lastDay = try c.decode(DayKey.self, forKey: .lastDay)
        nextDay = try c.decodeIfPresent(DayKey.self, forKey: .nextDay)
        categoryID = try c.decodeIfPresent(CategoryID.self, forKey: .categoryID)
        isSubscription = try c.decode(Bool.self, forKey: .isSubscription)
        isActive = try c.decode(Bool.self, forKey: .isActive)
        source = try c.decode(StreamSource.self, forKey: .source)
        direction = try c.decode(StreamDirection.self, forKey: .direction)
        amountVaries = try c.decode(Bool.self, forKey: .amountVaries)
        transactionIDs = try c.decodeIfPresent([String].self, forKey: .transactionIDs) ?? []
        detail = try c.decodeIfPresent(String.self, forKey: .detail)
        pfcPrimary = try c.decodeIfPresent(String.self, forKey: .pfcPrimary)
        pfcDetailed = try c.decodeIfPresent(String.self, forKey: .pfcDetailed)
        firstDay = try c.decodeIfPresent(DayKey.self, forKey: .firstDay)
        daysOfMonth = try c.decodeIfPresent([Int].self, forKey: .daysOfMonth) ?? []
    }
}

public struct Liability: Hashable, Codable, Sendable {
    public var accountID: String
    public var aprPercent: Decimal?
    public var statementCents: Cents?
    public var statementDay: DayKey?
    public var minPaymentCents: Cents?
    public var dueDay: DayKey?
    public var lastPaymentCents: Cents?
    public var lastPaymentDay: DayKey?

    public init(accountID: String, aprPercent: Decimal? = nil, statementCents: Cents? = nil, statementDay: DayKey? = nil,
                minPaymentCents: Cents? = nil, dueDay: DayKey? = nil, lastPaymentCents: Cents? = nil, lastPaymentDay: DayKey? = nil) {
        self.accountID = accountID
        self.aprPercent = aprPercent
        self.statementCents = statementCents
        self.statementDay = statementDay
        self.minPaymentCents = minPaymentCents
        self.dueDay = dueDay
        self.lastPaymentCents = lastPaymentCents
        self.lastPaymentDay = lastPaymentDay
    }
}

extension Liability {
    /// True when the card's latest statement has already been paid: a payment landed on or after the statement day
    /// and, when both amounts are known, it covered the statement. Unsure counts as not paid.
    public var statementPaid: Bool {
        guard let statementDay, let lastPaymentDay, lastPaymentDay >= statementDay else { return false }
        if let statementCents, let lastPaymentCents { return abs(lastPaymentCents) >= statementCents }
        return true
    }
}

public struct Security: Identifiable, Hashable, Codable, Sendable {
    public var id: String                 // plaid security_id
    public var ticker: String?
    public var name: String
    public var type: String?

    public init(id: String, ticker: String? = nil, name: String, type: String? = nil) {
        self.id = id
        self.ticker = ticker
        self.name = name
        self.type = type
    }
}

public struct Holding: Hashable, Codable, Sendable {
    public var accountID: String
    public var securityID: String
    public var quantity: Decimal
    public var price: Decimal
    public var priceAsOf: DayKey?
    public var valueCents: Cents
    public var costBasisCents: Cents?
    /// True when the bank left out its value or how many shares there are, and it's 0 here. Nil otherwise.
    public var incomplete: Bool?

    public init(accountID: String, securityID: String, quantity: Decimal, price: Decimal, priceAsOf: DayKey? = nil,
                valueCents: Cents, costBasisCents: Cents? = nil, incomplete: Bool? = nil) {
        self.accountID = accountID
        self.securityID = securityID
        self.quantity = quantity
        self.price = price
        self.priceAsOf = priceAsOf
        self.valueCents = valueCents
        self.costBasisCents = costBasisCents
        self.incomplete = incomplete
    }

    /// The value, or nil when the bank left it out.
    public var reportedValueCents: Cents? { incomplete == true && valueCents == 0 ? nil : valueCents }
    /// The shares, or nil when the bank left them out: none can't be worth something.
    public var reportedQuantity: Decimal? { quantity == 0 && (incomplete == true || valueCents != 0) ? nil : quantity }
    /// What it's worth over what it cost, when both are known.
    public var gainCents: Cents? {
        guard let costBasisCents, let reportedValueCents else { return nil }
        return reportedValueCents - costBasisCents
    }
}

public struct InvestmentTxn: Identifiable, Hashable, Codable, Sendable {
    public var id: String
    public var accountID: String
    public var securityID: String?
    public var day: DayKey
    public var type: String
    public var subtype: String?
    public var quantity: Decimal
    public var price: Decimal
    public var amountCents: Cents
    public var feesCents: Cents?
    /// True when the bank left out its amount or how many shares moved, and it's 0 here. Nil otherwise.
    public var incomplete: Bool?

    public init(id: String, accountID: String, securityID: String? = nil, day: DayKey, type: String, subtype: String? = nil,
                quantity: Decimal, price: Decimal, amountCents: Cents, feesCents: Cents? = nil, incomplete: Bool? = nil) {
        self.id = id
        self.accountID = accountID
        self.securityID = securityID
        self.day = day
        self.type = type
        self.subtype = subtype
        self.quantity = quantity
        self.price = price
        self.amountCents = amountCents
        self.feesCents = feesCents
        self.incomplete = incomplete
    }

    /// The amount, or nil when the bank left it out.
    public var reportedAmountCents: Cents? { incomplete == true && amountCents == 0 ? nil : amountCents }
    /// The shares, or nil when the bank left them out.
    public var reportedQuantity: Decimal? { incomplete == true && quantity == 0 ? nil : quantity }
}

public enum SnapshotSource: String, Codable, Sendable {
    case live, assets, statement, rebuilt, carried
}

/// One account's balance on one day. For cards/loans, `balanceCents` is the amount owed (positive).
/// Manual assets use `ManualAsset.snapshotAccountID`.
public struct BalanceSnapshot: Hashable, Codable, Sendable {
    public var accountID: String
    public var day: DayKey
    public var balanceCents: Cents
    public var source: SnapshotSource

    /// A manual asset's value rather than an account's balance.
    public var isManualAssetValue: Bool { accountID.hasPrefix(ManualAsset.snapshotAccountPrefix) }

    public init(accountID: String, day: DayKey, balanceCents: Cents, source: SnapshotSource) {
        self.accountID = accountID
        self.day = day
        self.balanceCents = balanceCents
        self.source = source
    }
}

public struct ManualAsset: Identifiable, Hashable, Codable, Sendable {
    public var id: UUID
    public var name: String
    public var valueCents: Cents
    public var includeInNetWorth: Bool
    public var updatedAt: Date

    public init(id: UUID = UUID(), name: String, valueCents: Cents, includeInNetWorth: Bool = true, updatedAt: Date) {
        self.id = id
        self.name = name
        self.valueCents = valueCents
        self.includeInNetWorth = includeInNetWorth
        self.updatedAt = updatedAt
    }

    /// A manual asset's dated values are snapshots under an account id of its own: this prefix and the asset's id.
    public static let snapshotAccountPrefix = "manual:"
    public static func snapshotAccountID(_ id: UUID) -> String { snapshotAccountPrefix + id.uuidString }
    public var snapshotAccountID: String { Self.snapshotAccountID(id) }

    /// The asset's dated values, oldest first, from `snapshots` (any mix of accounts).
    public func values(in snapshots: [BalanceSnapshot]) -> [BalanceSnapshot] {
        let accountID = snapshotAccountID
        return snapshots.filter { $0.accountID == accountID }.sorted { $0.day < $1.day }
    }
}

public enum InvestmentsSource: String, Codable, Sendable {
    case reading, carried, rebuilt, estimated, none
}

public struct NetWorthDay: Hashable, Codable, Sendable {
    public var day: DayKey
    public var totalCents: Cents
    /// Banks + cards + manual assets.
    public var cashCents: Cents
    public var investmentsCents: Cents?
    public var investmentsSource: InvestmentsSource
    /// True when any counted account is drifting/unchecked on this day, or the day is before its coverage.
    public var approximate: Bool
    /// Time-weighted growth of the investment accounts (1.0 on their first day; see `InvestmentReturns`).
    /// Money added or withdrawn doesn't move it.
    public var investmentsGrowth: Double?

    public init(day: DayKey, totalCents: Cents, cashCents: Cents, investmentsCents: Cents?,
                investmentsSource: InvestmentsSource, approximate: Bool = false, investmentsGrowth: Double? = nil) {
        self.day = day
        self.totalCents = totalCents
        self.cashCents = cashCents
        self.investmentsCents = investmentsCents
        self.investmentsSource = investmentsSource
        self.approximate = approximate
        self.investmentsGrowth = investmentsGrowth
    }
}

public struct HistoryCheckResult: Hashable, Codable, Sendable {
    public var accountID: String
    public var day: DayKey
    public var knownCents: Cents
    public var rebuiltCents: Cents
    public var anchorSource: SnapshotSource
    public var checkedAt: Date

    public var diffCents: Cents { rebuiltCents - knownCents }

    public init(accountID: String, day: DayKey, knownCents: Cents, rebuiltCents: Cents, anchorSource: SnapshotSource, checkedAt: Date) {
        self.accountID = accountID
        self.day = day
        self.knownCents = knownCents
        self.rebuiltCents = rebuiltCents
        self.anchorSource = anchorSource
        self.checkedAt = checkedAt
    }
}

public enum BudgetCreator: String, Codable, Sendable {
    case builder, user, model
}

public struct BudgetPlan: Hashable, Codable, Sendable {
    public var month: MonthKey
    public var lines: [CategoryID: Cents]
    public var notes: [CategoryID: String]
    public var savingsGoalCents: Cents
    public var createdBy: BudgetCreator

    public init(month: MonthKey, lines: [CategoryID: Cents], notes: [CategoryID: String] = [:],
                savingsGoalCents: Cents = 0, createdBy: BudgetCreator) {
        self.month = month
        self.lines = lines
        self.notes = notes
        self.savingsGoalCents = savingsGoalCents
        self.createdBy = createdBy
    }
}

/// Everything the UI and calculators need, loaded from the store in one read.
public struct Ledger: Sendable {
    public var items: [Item]
    public var accounts: [Account]
    public var transactions: [Transaction]
    public var categories: [Category]
    public var rules: [Rule]
    public var merchantMap: [MerchantMapping]
    public var recurring: [RecurringStream]
    public var liabilities: [Liability]
    public var securities: [Security]
    public var holdings: [Holding]
    public var investmentTxns: [InvestmentTxn]
    public var snapshots: [BalanceSnapshot]
    public var manualAssets: [ManualAsset]
    public var budgets: [BudgetPlan]
    public var historyChecks: [HistoryCheckResult]

    public init(items: [Item] = [], accounts: [Account] = [], transactions: [Transaction] = [],
                categories: [Category] = Category.seed, rules: [Rule] = [], merchantMap: [MerchantMapping] = [],
                recurring: [RecurringStream] = [], liabilities: [Liability] = [], securities: [Security] = [],
                holdings: [Holding] = [], investmentTxns: [InvestmentTxn] = [], snapshots: [BalanceSnapshot] = [],
                manualAssets: [ManualAsset] = [], budgets: [BudgetPlan] = [], historyChecks: [HistoryCheckResult] = []) {
        self.items = items
        self.accounts = accounts
        self.transactions = transactions
        self.categories = categories
        self.rules = rules
        self.merchantMap = merchantMap
        self.recurring = recurring
        self.liabilities = liabilities
        self.securities = securities
        self.holdings = holdings
        self.investmentTxns = investmentTxns
        self.snapshots = snapshots
        self.manualAssets = manualAssets
        self.budgets = budgets
        self.historyChecks = historyChecks
    }

    public func account(_ id: String) -> Account? { accounts.first { $0.id == id } }
    /// A manual asset's dated values, oldest first.
    public func manualValues(_ asset: ManualAsset) -> [BalanceSnapshot] { asset.values(in: snapshots) }
    public func category(_ id: CategoryID?) -> Category? {
        guard let id else { return nil }
        return categories.first { $0.id == id }
    }
}
