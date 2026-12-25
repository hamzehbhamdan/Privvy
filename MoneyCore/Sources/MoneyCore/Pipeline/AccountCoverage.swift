import Foundation

/// What the app holds for one account and how far back it goes (Settings → Account history).
public struct AccountCoverage: Equatable, Sendable {
    public var accountID: String
    /// Every stored transaction, pending ones included.
    public var transactions = 0
    public var pending = 0
    /// Earliest and latest transaction days.
    public var firstDay: DayKey?
    public var lastDay: DayKey?
    /// Investment rows: buys, sells, dividends, deposits and the like.
    public var investmentTxns = 0
    public var firstInvestmentDay: DayKey?
    public var holdings = 0
    /// Balances saved by syncs, one per day.
    public var readings = 0
    public var firstReading: DayKey?
    /// Statement balances: the card's latest statement from the bank, and ones imported or entered.
    public var statements = 0
    /// First day this account's balance is known in net worth history: `HistoryCoverage` for a bank or card, its
    /// earliest reading, statement or investment row otherwise.
    public var historyFrom: DayKey?

    public init(accountID: String) { self.accountID = accountID }

    /// One entry per account in the ledger. Days after `today` are no history.
    public static func build(_ ledger: Ledger, today: DayKey) -> [String: AccountCoverage] {
        var out = Dictionary(uniqueKeysWithValues: ledger.accounts.map { ($0.id, AccountCoverage(accountID: $0.id)) })
        func update(_ id: String, _ change: (inout AccountCoverage) -> Void) {
            guard var c = out[id] else { return }
            change(&c)
            out[id] = c
        }
        func earlier(_ a: DayKey?, _ b: DayKey) -> DayKey { min(a ?? b, b) }
        let starts = HistoryCoverage.starts(accounts: ledger.accounts, items: ledger.items, transactions: ledger.transactions,
                                            snapshots: ledger.snapshots, today: today)
        for t in ledger.transactions {
            update(t.accountID) { c in
                c.transactions += 1
                if t.pending { c.pending += 1 }
                c.firstDay = earlier(c.firstDay, t.day)
                c.lastDay = max(c.lastDay ?? t.day, t.day)
            }
        }
        for t in ledger.investmentTxns {
            update(t.accountID) { c in
                c.investmentTxns += 1
                c.firstInvestmentDay = earlier(c.firstInvestmentDay, t.day)
            }
        }
        for h in ledger.holdings { update(h.accountID) { $0.holdings += 1 } }
        var firstStatement: [String: DayKey] = [:]
        for s in ledger.snapshots {
            switch s.source {
            case .live:
                update(s.accountID) { c in
                    c.readings += 1
                    c.firstReading = earlier(c.firstReading, s.day)
                }
            case .statement, .assets:
                update(s.accountID) { $0.statements += 1 }
                firstStatement[s.accountID] = earlier(firstStatement[s.accountID], s.day)
            case .rebuilt, .carried:
                break
            }
        }
        for l in ledger.liabilities where l.statementCents != nil {
            update(l.accountID) { $0.statements += 1 }
            if let d = l.statementDay { firstStatement[l.accountID] = earlier(firstStatement[l.accountID], d) }
        }
        for a in ledger.accounts {
            update(a.id) { c in
                if a.kind == .depository || a.kind.isLiability {
                    c.historyFrom = starts[a.id] ?? c.firstReading
                } else {
                    c.historyFrom = [c.firstReading, c.firstInvestmentDay, firstStatement[a.id]].compactMap { $0 }.min()
                }
            }
        }
        return out
    }
}
