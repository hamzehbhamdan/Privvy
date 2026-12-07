import Foundation

/// How a transaction counts in spending and cash-flow views (spec 7.2).
public enum FlowClass: String, Sendable, Hashable, CaseIterable {
    /// Counts toward spending. Negative amounts (refunds) reduce their category.
    case spending
    /// Counts as income (INCOME-kind categories).
    case income
    /// Transfer between two counted, linked accounts: neither income nor spending.
    case internalTransfer
    /// Credit card payment: neither income nor spending.
    case cardPayment
    /// Transfer out to an unlinked or excluded account ("Moved out").
    case movedOut
    /// Transfer in from an unlinked or excluded account ("Moved in").
    case movedIn
    /// Ignored: excluded category, or any row on a hidden or uncounted account.
    case excluded
}

/// A transaction together with its classification.
public struct ClassifiedTransaction: Sendable, Hashable {
    public var txn: Transaction
    public var flow: FlowClass
    /// Effective category (never nil).
    public var categoryID: CategoryID
    /// Pending rows are included in views; the UI shows a badge.
    public var isPending: Bool { txn.pending }
}

/// Classifies transactions given their category kind and account status.
public struct SpendingClassifier: Sendable {
    private let categories: [CategoryID: Category]
    private let accounts: [String: Account]
    /// pairID → accounts of the legs seen in the input.
    private let pairAccounts: [String: [(id: String, account: String)]]

    /// `transactions` is only used to look up the other leg of matched transfers.
    public init(transactions: [Transaction] = [], accounts: [Account], categories: [Category]) {
        self.categories = Dictionary(categories.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        self.accounts = Dictionary(accounts.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        var pairs: [String: [(id: String, account: String)]] = [:]
        for t in transactions {
            if let p = t.transferPairID { pairs[p, default: []].append((t.id, t.accountID)) }
        }
        self.pairAccounts = pairs
    }

    /// The category a row is filed under: stored category, else the user's, else uncategorized.
    public static func effectiveCategory(_ t: Transaction) -> CategoryID {
        t.categoryID ?? t.userCategoryID ?? .uncategorized
    }

    /// Whether the account counts: linked, in net worth and not hidden. Unknown accounts count.
    public func isCounted(accountID: String) -> Bool {
        guard let a = accounts[accountID] else { return true }
        return a.includeInNetWorth && !a.isHidden
    }

    /// Classifies one transaction.
    public func classify(_ t: Transaction) -> FlowClass {
        let id = Self.effectiveCategory(t)
        let kind = categories[id]?.kind ?? .spending
        if kind == .excluded { return .excluded }
        // Rows on hidden or uncounted accounts never show; their counterpart leg shows as moved out/in.
        guard isCounted(accountID: t.accountID) else { return .excluded }
        if id == .cardPayment || t.pfcDetailed == "LOAN_PAYMENTS_CREDIT_CARD_PAYMENT" { return .cardPayment }
        switch kind {
        case .transfer:
            if t.amountCents == 0 { return .internalTransfer }
            if let pair = t.transferPairID, partnerIsCounted(pair, except: t.id) {
                return .internalTransfer
            }
            return t.amountCents > 0 ? .movedOut : .movedIn
        case .income:
            return .income
        case .spending:
            return .spending
        case .excluded:
            return .excluded
        }
    }

    /// Classifies and tags one transaction.
    public func classified(_ t: Transaction) -> ClassifiedTransaction {
        ClassifiedTransaction(txn: t, flow: classify(t), categoryID: Self.effectiveCategory(t))
    }

    private func partnerIsCounted(_ pair: String, except id: String) -> Bool {
        let others = (pairAccounts[pair] ?? []).filter { $0.id != id }
        // Partner not in the input: trust the stored pair.
        guard !others.isEmpty else { return true }
        return others.contains { isCounted(accountID: $0.account) }
    }
}
