import Foundation

/// Lines up money moved between the user's own accounts in past net worth, once both sides have posted, so a
/// transfer that lands a few days after it leaves doesn't draw a dip and then a jump. Nothing is estimated: a leg
/// whose other side hasn't shown up yet counts as it is, and today is always the balances as the banks report them.
///
/// Bank and card legs are paired by `TransferMatcher` (`transferPairID`), and `CashSeries` moves both to the earlier
/// leg's day. Money between a bank and an investment account is paired here, because the two sides come from
/// different Plaid products and the investment side is a value, not a row in the cash walk.
public enum TransferAlignment {
    /// Cents to add to cash net worth per day (only non-zero days), for bank legs paired with an investment
    /// account's deposit or withdrawal.
    ///
    /// A posted transfer-like row in a counted bank account and a cash deposit, contribution, withdrawal or transfer
    /// in a counted investment account (`InvestmentReturns.cashFlow`) pair when the money goes opposite ways in the
    /// same amount, at most `maxDayGap` days apart; the closest pair wins and each row joins one pair. The investment
    /// value already moves on its own row's day, so the cash series is shifted on the days between, as if the bank
    /// row posted that day too. Rows already paired with another bank or card are left alone.
    public static func investmentLegs(accounts: [Account], transactions: [Transaction], investmentTxns: [InvestmentTxn],
                                      categories: [Category] = Category.seed, today: DayKey,
                                      maxDayGap: Int = 7) -> [DayKey: Cents] {
        let counted = accounts.filter(\.includeInNetWorth)
        let banks = Set(counted.filter { $0.kind == .depository && $0.currentCents != nil }.map(\.id))
        let investments = Set(counted.filter { $0.kind == .investment }.map(\.id))
        guard !banks.isEmpty, !investments.isEmpty else { return [:] }
        let kinds = Dictionary(categories.map { ($0.id, $0.kind) }, uniquingKeysWith: { a, _ in a })

        let bankLegs = transactions.filter {
            !$0.pending && $0.day <= today && $0.amountCents != 0 && $0.transferPairID == nil
                && banks.contains($0.accountID) && TransferMatcher.isTransferLike($0, kinds: kinds)
        }
        // Money into the investment account is positive, which is the bank row's Plaid sign (positive is money out).
        var brokerLegs: [Cents: [InvestmentTxn]] = [:]
        for t in investmentTxns where investments.contains(t.accountID) && t.day <= today {
            let flow = InvestmentReturns.cashFlow(t)
            if flow != 0 { brokerLegs[flow, default: []].append(t) }
        }
        guard !brokerLegs.isEmpty else { return [:] }

        var candidates: [(gap: Int, bank: Transaction, broker: InvestmentTxn)] = []
        for b in bankLegs {
            for t in brokerLegs[b.amountCents] ?? [] {
                let gap = abs(t.day.days(since: b.day))
                if gap <= maxDayGap { candidates.append((gap, b, t)) }
            }
        }
        candidates.sort { ($0.gap, $0.bank.day, $0.bank.id, $0.broker.id) < ($1.gap, $1.bank.day, $1.bank.id, $1.broker.id) }

        var usedBank: Set<String> = [], usedBroker: Set<String> = []
        var out: [DayKey: Cents] = [:]
        for c in candidates where !usedBank.contains(c.bank.id) && !usedBroker.contains(c.broker.id) {
            usedBank.insert(c.bank.id)
            usedBroker.insert(c.broker.id)
            let bankDay = c.bank.day, brokerDay = c.broker.day
            if bankDay < brokerDay {
                // Left the bank first: undo the bank row until the investment shows it.
                for d in DayRange(bankDay, brokerDay.adding(days: -1)).days { out[d, default: 0] += c.bank.amountCents }
            } else if brokerDay < bankDay {
                // Showed in the investment first: apply the bank row from that day.
                for d in DayRange(brokerDay, bankDay.adding(days: -1)).days { out[d, default: 0] -= c.bank.amountCents }
            }
        }
        return out.filter { $0.value != 0 }
    }
}
