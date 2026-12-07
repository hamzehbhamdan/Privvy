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
    /// Value comes from `institution_value` (what the institution reports), not quantity × price.
    public func toDomain() -> Holding {
        Holding(accountID: accountId, securityID: securityId, quantity: quantity, price: institutionPrice,
                priceAsOf: institutionPriceAsOf.flatMap { DayKey(iso: $0) },
                valueCents: PlaidMoney.cents(institutionValue), costBasisCents: PlaidMoney.cents(costBasis))
    }
}

extension PlaidInvestmentTransaction {
    public func toDomain() -> InvestmentTxn? {
        guard let day = DayKey(iso: date) else { return nil }
        return InvestmentTxn(id: investmentTransactionId, accountID: accountId, securityID: securityId, day: day,
                             type: type, subtype: subtype, quantity: quantity, price: price,
                             amountCents: PlaidMoney.cents(amount), feesCents: PlaidMoney.cents(fees))
    }
}
