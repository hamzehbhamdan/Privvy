import Foundation

/// Exact dollars ⇄ cents conversion. Plaid amounts arrive as `Decimal`; nothing here touches `Double`.
public enum PlaidMoney {
    /// Round half-even to 2 places, then scale to cents.
    public static func cents(_ dollars: Decimal) -> Cents {
        let rounded = round(dollars, places: 2)
        return NSDecimalNumber(decimal: rounded * 100).int64Value
    }

    public static func cents(_ dollars: Decimal?) -> Cents? {
        dollars.map { cents($0) }
    }

    public static func dollars(cents: Cents) -> Decimal {
        Decimal(cents) / 100
    }

    /// Banker's rounding.
    public static func round(_ value: Decimal, places: Int) -> Decimal {
        var source = value
        var result = Decimal()
        NSDecimalRound(&result, &source, places, .bankers)
        return result
    }
}

// MARK: - Accounts

extension PlaidAccount {
    /// For credit and loan accounts `current` is the amount owed (positive), exactly as Plaid reports it.
    public func toDomain(itemID: String, asOf: Date? = nil) -> Account {
        Account(id: accountId, itemID: itemID, name: name, officialName: officialName, mask: mask,
                kind: AccountKind(plaidType: type), subtype: subtype,
                currentCents: PlaidMoney.cents(balances.current),
                availableCents: PlaidMoney.cents(balances.available),
                limitCents: PlaidMoney.cents(balances.limit),
                currency: balances.isoCurrencyCode ?? balances.unofficialCurrencyCode ?? "USD",
                balanceAsOf: asOf)
    }
}

// MARK: - Text

enum PlaidText {
    /// Nil for nil, empty or whitespace-only strings.
    static func nonBlank(_ s: String?) -> String? {
        guard let t = s?.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty else { return nil }
        return t
    }
}

// MARK: - Transactions

extension PlaidTransaction {
    /// Amount sign is kept as Plaid gives it: positive = money out. Returns nil only if the date is unreadable.
    public func toDomain() -> Transaction? {
        guard let day = DayKey(iso: date) else { return nil }
        return Transaction(
            id: transactionId, accountID: accountId, day: day,
            authorizedDay: authorizedDate.flatMap { DayKey(iso: $0) },
            amountCents: PlaidMoney.cents(amount), name: name, merchantName: PlaidText.nonBlank(merchantName),
            pfcPrimary: personalFinanceCategory?.primary, pfcDetailed: personalFinanceCategory?.detailed,
            pending: pending, pendingTransactionID: pendingTransactionId)
    }
}

// MARK: - Recurring

extension Cadence {
    public init(plaidFrequency: String) {
        switch plaidFrequency.uppercased() {
        case "WEEKLY": self = .weekly
        case "BIWEEKLY": self = .biweekly
        case "SEMI_MONTHLY": self = .semimonthly
        case "MONTHLY": self = .monthly
        case "ANNUALLY": self = .yearly
        default: self = .unknown
        }
    }
}

extension PlaidRecurringStream {
    public func toDomain(direction: StreamDirection) -> RecurringStream? {
        guard let last = lastDate.flatMap({ DayKey(iso: $0) }) else { return nil }
        let cadence = Cadence(plaidFrequency: frequency)
        let average = abs(PlaidMoney.cents(averageAmount?.amount) ?? PlaidMoney.cents(lastAmount?.amount) ?? 0)
        let lastCents = abs(PlaidMoney.cents(lastAmount?.amount) ?? average)
        let varies = average > 0 && abs(lastCents - average) * 10 > average
        let primary = personalFinanceCategory?.primary ?? ""
        let subscriptionCategories: Set<String> = ["ENTERTAINMENT", "PERSONAL_CARE", "GENERAL_SERVICES"]
        let periodic: Set<Cadence> = [.weekly, .monthly, .yearly]
        // Plaid sends "" rather than null for streams it couldn't name (often transfers); the app names those
        // from their transactions (`BillResolver`).
        return RecurringStream(
            id: streamId, accountID: accountId,
            merchant: PlaidText.nonBlank(merchantName) ?? PlaidText.nonBlank(description) ?? "",
            cadence: cadence, typicalCents: average, lastDay: last,
            nextDay: predictedNextDate.flatMap { DayKey(iso: $0) }, categoryID: nil,
            isSubscription: direction == .outflow && periodic.contains(cadence) && subscriptionCategories.contains(primary),
            isActive: isActive && status?.uppercased() != "TOMBSTONED",
            source: .plaid, direction: direction, amountVaries: varies,
            transactionIDs: transactionIds ?? [], detail: PlaidText.nonBlank(description),
            pfcPrimary: personalFinanceCategory?.primary, pfcDetailed: personalFinanceCategory?.detailed,
            firstDay: firstDate.flatMap { DayKey(iso: $0) })
    }
}

extension RecurringGetResponse {
    public func toDomain() -> [RecurringStream] {
        outflowStreams.compactMap { $0.toDomain(direction: .outflow) }
            + inflowStreams.compactMap { $0.toDomain(direction: .inflow) }
    }
}

// MARK: - Liabilities

extension PlaidCreditLiability {
    public func toDomain() -> Liability? {
        guard let accountId else { return nil }
        let apr = aprs?.first { $0.aprType == "purchase_apr" }?.aprPercentage ?? aprs?.compactMap(\.aprPercentage).first
        return Liability(
            accountID: accountId, aprPercent: apr,
            statementCents: PlaidMoney.cents(lastStatementBalance),
            statementDay: lastStatementIssueDate.flatMap { DayKey(iso: $0) },
            minPaymentCents: PlaidMoney.cents(minimumPaymentAmount),
            dueDay: nextPaymentDueDate.flatMap { DayKey(iso: $0) },
            lastPaymentCents: PlaidMoney.cents(lastPaymentAmount),
            lastPaymentDay: lastPaymentDate.flatMap { DayKey(iso: $0) })
    }
}

extension LiabilitiesGetResponse {
    public func toDomain() -> [Liability] {
        (liabilities.credit ?? []).compactMap { $0.toDomain() }
    }
}

// MARK: - Investments

extension PlaidSecurity {
    public func toDomain() -> Security {
        Security(id: securityId, ticker: tickerSymbol, name: name ?? tickerSymbol ?? "Unknown security", type: type)
    }
}

extension PlaidHolding {
    /// Kinds with a price per share. A bond's can be per $100 of its face value.
    static let pricedPerShare: Set<String> = ["equity", "etf", "mutual fund", "cryptocurrency", "cash"]

    /// Value comes from `institution_value` (what the institution reports), not quantity × price. When one of the three is
    /// missing the other two give it, for a `security` priced per share. Without a value, or a number of shares (cash needs
    /// none), the holding is `incomplete`.
    public func toDomain(security: Security? = nil) -> Holding {
        var (shares, price, value) = (quantity, institutionPrice, institutionValue)
        if pricedPerShare(security), let price {
            if let shares { value = value ?? shares * price }
            if let value, price != 0 { shares = shares ?? PlaidMoney.round(value / price, places: 6) }
        }
        if let shares, let value, shares != 0 { price = price ?? PlaidMoney.round(value / shares, places: 6) }
        let whole = value != nil && (shares != nil || InvestmentBackfill.isCash(security))
        return Holding(accountID: accountId, securityID: securityId, quantity: shares ?? 0, price: price ?? 0,
                       priceAsOf: institutionPriceAsOf.flatMap { DayKey(iso: $0) },
                       valueCents: PlaidMoney.cents(value) ?? 0, costBasisCents: PlaidMoney.cents(costBasis),
                       incomplete: whole ? nil : true)
    }

    private func pricedPerShare(_ security: Security?) -> Bool {
        security?.type.map(Self.pricedPerShare.contains) ?? false
    }
}

extension HoldingsGetResponse {
    /// One holding per account and security. An account can list a security more than once, by contribution source or
    /// vesting schedule, and Plaid says to add those up.
    public func toDomain() -> (holdings: [Holding], securities: [Security]) {
        let named = securities.map { $0.toDomain() }
        let byID = Dictionary(named.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        var out: [Holding] = []
        var place: [[String]: Int] = [:]
        for row in holdings {
            let security = byID[row.securityId], part = row.toDomain(security: security)
            let key = [part.accountID, part.securityID]
            if let i = place[key] {
                out[i] = out[i].adding(part, cash: InvestmentBackfill.isCash(security))
            } else {
                place[key] = out.count
                out.append(part)
            }
        }
        return (out, named)
    }
}

extension Holding {
    /// Both parts of one holding. A number missing from either is missing from the sum, which would look like the whole.
    func adding(_ other: Holding, cash: Bool) -> Holding {
        func sum<N: AdditiveArithmetic>(_ a: N?, _ b: N?) -> N? { a.flatMap { a in b.map { a + $0 } } }
        let shares = sum(reportedQuantity, other.reportedQuantity), value = sum(reportedValueCents, other.reportedValueCents)
        var both = price == 0 ? other : self   // it's the same security's price
        (both.quantity, both.valueCents) = (shares ?? 0, value ?? 0)
        both.costBasisCents = sum(costBasisCents, other.costBasisCents)
        both.incomplete = value != nil && (shares != nil || cash) ? nil : true
        return both
    }
}

extension PlaidInvestmentTransaction {
    /// Without an amount, or a number of shares where some may have moved, the row is `incomplete`. A price of 0 is none.
    public func toDomain() -> InvestmentTxn? {
        guard let day = DayKey(iso: date) else { return nil }
        let whole = amount != nil && (quantity != nil || !canMoveShares)
        return InvestmentTxn(id: investmentTransactionId, accountID: accountId, securityID: securityId, day: day,
                             type: type ?? typeFromWhatMoved, subtype: subtype, quantity: quantity ?? 0, price: price ?? 0,
                             amountCents: PlaidMoney.cents(amount) ?? 0, feesCents: PlaidMoney.cents(fees),
                             incomplete: whole ? nil : true)
    }

    /// Plaid's `cash` and `fee` rows move money. An `adjustment` is a change in the number of shares, whichever type it's under.
    private var canMoveShares: Bool {
        switch type {
        case "buy", "sell": true
        case "cash", "fee": subtype == "adjustment"
        default: securityId != nil
        }
    }

    /// The type of a row that has none, by Plaid's definitions of them: a purchase brings shares in and takes money out, a
    /// sale the reverse, a transfer changes a position some other way, and cash is only money. "" when that takes a number
    /// the row doesn't have.
    private var typeFromWhatMoved: String {
        guard let shares = quantity ?? (canMoveShares ? nil : 0) else { return "" }
        if shares == 0 { return "cash" }
        guard let amount else { return "" }
        if shares > 0, amount > 0 { return "buy" }
        if shares < 0, amount < 0 { return "sell" }
        return "transfer"
    }
}
