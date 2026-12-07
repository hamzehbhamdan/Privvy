import Foundation

/// Money that has left one counted account and not yet shown up in another (a card payment or a move to
/// savings that posts a few days apart, or is still pending on one side). Without an adjustment, net worth
/// dips for those days and jumps back when the other side lands.
public enum TransferTransit {
    /// Cents to ADD to counted cash net worth on each day (only non-zero days are present).
    ///
    /// - Both legs posted and matched (`pairs`): nothing; `CashSeries` already aligns them.
    /// - One posted transfer-like leg with no counterpart, no older than `maxLagDays`, and a plausible
    ///   counted counterpart account: `leg.amountCents` (Plaid sign cancels the leg) from its day through today.
    ///   Once the lag window passes the leg is treated as a real outflow and nothing is added on any day.
    /// - Posted leg with a pending counterpart: adjusted on days before today; on today only when the pending
    ///   counterpart is not already reflected in its account's reported current balance.
    /// - Unmatched pending leg whose account's current includes pending: adjusted on today only.
    /// - Accounts left out of net worth, investments and rows the user categorized as non-transfers never take part.
    ///   Hidden accounts that still count toward net worth do.
    /// - Already in the other balance: banks often update a balance before they list the row behind it. When a
    ///   target account's balance has moved by exactly the leg's amount since its last reading before the leg
    ///   (`readings`, the live balances saved at each sync) and its listed rows don't explain it, the other side
    ///   has landed. Nothing is on its way; instead the leg's history is lined up as if both sides posted on the
    ///   leg's day (`-leg.amountCents` on every earlier day back to `historyWindowDays`), since walking back from
    ///   that balance carries the unlisted row into every earlier day.
    ///
    /// A leg with no visible other side counts as on its way only when it plausibly moves between counted accounts
    /// (`plausible`): what happened to the same kind of leg before (did it ever pair with a counted account?), else
    /// last digits in its description that name a counted account, else wording.
    public static func adjustments(accounts: [Account], transactions: [Transaction], categories: [Category],
                                   pairs: [String: String], today: DayKey,
                                   pendingOverrides: [String: PendingInclusion] = [:],
                                   readings: [BalanceSnapshot] = [],
                                   maxLagDays: Int = 7,
                                   historyWindowDays: Int = CashSeries.defaultWindowDays) -> [DayKey: Cents] {
        let counted = accounts.filter {
            $0.includeInNetWorth && ($0.kind == .depository || $0.kind.isLiability) && $0.currentCents != nil
        }
        guard counted.count >= 2 else { return [:] }
        let byID = Dictionary(counted.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let kinds = Dictionary(categories.map { ($0.id, $0.kind) }, uniquingKeysWith: { a, _ in a })

        let rows = transactions.filter {
            byID[$0.accountID] != nil && $0.amountCents != 0 && $0.day <= today
                && TransferMatcher.isTransferLike($0, kinds: kinds)
        }
        let open = rows.filter { $0.pending || pairs[$0.id] == nil }
        let byTxn = Dictionary(open.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })

        var partner: [String: String] = [:]
        for (a, b) in TransferMatcher.matchPending(open, categories: categories, accounts: counted) {
            partner[a] = b
            partner[b] = a
        }

        func reflected(_ t: Transaction) -> Bool {
            guard let a = byID[t.accountID] else { return false }
            return (pendingOverrides[a.id] ?? a.currentIncludesPending) == .yes
        }
        // First posted day per counted account, and every transfer-like row by account, for the history rule.
        var firstDay: [String: DayKey] = [:]
        for t in transactions where !t.pending && byID[t.accountID] != nil {
            firstDay[t.accountID] = min(firstDay[t.accountID] ?? t.day, t.day)
        }
        let rowsByAccount = Dictionary(grouping: rows.filter { !$0.pending }, by: \.accountID)

        /// Where the other side of a leg would land: a bank for a card's payment, a card or loan for a bank's card
        /// payment, another bank for a plain transfer.
        func targets(of t: Transaction) -> [Account] {
            guard let a = byID[t.accountID] else { return [] }
            let cardPayment = !a.kind.isLiability && isCardPayment(t, kinds: kinds)
            return counted.filter { $0.id != a.id }
                .filter { a.kind.isLiability || !cardPayment ? $0.kind == .depository : $0.kind.isLiability }
        }

        let liveReadings = Dictionary(grouping: readings.filter { $0.source == .live && byID[$0.accountID] != nil },
                                      by: \.accountID).mapValues { $0.sorted { $0.day < $1.day } }

        /// True when a target account's balance already includes this leg's other side, though no row lists it.
        func alreadyLanded(_ t: Transaction) -> Bool {
            for target in targets(of: t) {
                guard let current = target.currentCents,
                      let reading = liveReadings[target.id]?.last(where: { $0.day < t.day }) else { continue }
                let sign: Cents = target.kind.isLiability ? -1 : 1
                let includesPending = (pendingOverrides[target.id] ?? target.currentIncludesPending) == .yes
                let mine = transactions.filter {
                    $0.accountID == target.id && $0.day >= reading.day && $0.day <= today && (!$0.pending || includesPending)
                }
                // Net worth change the listed rows explain (Plaid sign: positive is money out). Rows dated the
                // reading's day may or may not be in it, so both ways are tried.
                let after = mine.filter { $0.day > reading.day }.reduce(Cents(0)) { $0 + $1.amountCents }
                let onDay = mine.filter { $0.day == reading.day }.reduce(Cents(0)) { $0 + $1.amountCents }
                let unexplained = sign * (current - reading.balanceCents) + after
                let tolerance = max(Cents(100), abs(t.amountCents) / 200)
                if abs(unexplained - t.amountCents) <= tolerance || abs(unexplained + onDay - t.amountCents) <= tolerance {
                    return true
                }
            }
            return false
        }

        func plausible(_ t: Transaction) -> Bool {
            guard let a = byID[t.accountID] else { return false }
            let cardPayment = !a.kind.isLiability && isCardPayment(t, kinds: kinds)
            let targets = targets(of: t)
            guard !targets.isEmpty else { return false }
            // Payment apps and wires usually mean money paid to someone else.
            if !a.kind.isLiability, !cardPayment, TransferKeywords.isPeerPayment(t) { return false }

            // What actually happened to this kind of leg before is the best evidence, then the digits it names.
            switch historyVerdict(t, account: a, targets: targets) {
            case .yes: return true
            case .no: return false
            case .unknown: break
            }
            switch digitsVerdict(t, own: a, targets: targets) {
            case .yes: return true
            case .no: return false
            case .unknown: break
            }
            // Nothing else to go on: a payment between a counted bank and a counted card is assumed to be ours; a
            // plain transfer needs wording that points at one of the user's own bank accounts.
            if a.kind.isLiability || cardPayment { return true }
            return TransferKeywords.pointsAtOwnAccount(t, masks: targets.compactMap(\.mask))
        }

        /// Earlier settled legs of the same kind from the same account (same description; for a card, any payment
        /// if none has the same description), on days every possible target account already had history.
        /// If any paired with a counted account, this one probably will too; if none did, its other side is an
        /// account that isn't counted (a card or bank that isn't linked), so it's money in or out, not in transit.
        func historyVerdict(_ t: Transaction, account a: Account, targets: [Account]) -> Verdict {
            let starts = targets.map { firstDay[$0.id] }
            guard !starts.contains(where: { $0 == nil }), let covered = starts.compactMap({ $0 }).max() else { return .unknown }
            let from = max(covered, today.adding(days: -historyDays))
            let settled = today.adding(days: -(maxLagDays + 1))
            guard from <= settled else { return .unknown }
            let earlier = (rowsByAccount[a.id] ?? []).filter {
                $0.id != t.id && $0.day >= from && $0.day <= settled && ($0.amountCents > 0) == (t.amountCents > 0)
            }
            let key = MerchantNormalizer.normalize(t)
            var same = earlier.filter { MerchantNormalizer.normalize($0) == key }
            if same.isEmpty && a.kind.isLiability { same = earlier }
            guard !same.isEmpty else { return .unknown }
            return same.contains { pairs[$0.id] != nil } ? .yes : .no
        }

        var out: [DayKey: Cents] = [:]
        func add(_ cents: Cents, from: DayKey, through: DayKey) {
            guard from <= through else { return }
            for d in DayRange(from, through).days { out[d, default: 0] += cents }
        }

        for t in open {
            if !t.pending {
                if let other = partner[t.id].flatMap({ byTxn[$0] }) {
                    add(t.amountCents, from: t.day, through: today.adding(days: -1))
                    if !reflected(other) { add(t.amountCents, from: today, through: today) }
                } else if plausible(t), today.days(since: t.day) <= maxLagDays {
                    if alreadyLanded(t) {
                        add(-t.amountCents, from: today.adding(days: -historyWindowDays), through: t.day.adding(days: -1))
                    } else {
                        add(t.amountCents, from: t.day, through: today)
                    }
                }
            } else if let other = partner[t.id].flatMap({ byTxn[$0] }) {
                // Posted counterparts are handled from their side; pending pairs once, from the lower id.
                guard other.pending, t.id < other.id else { continue }
                if reflected(t) && !reflected(other) { add(t.amountCents, from: today, through: today) }
                if reflected(other) && !reflected(t) { add(other.amountCents, from: today, through: today) }
            } else if reflected(t), plausible(t) {
                // A pending leg is only in today's balance; if the other side already landed, line up the past.
                if alreadyLanded(t) {
                    add(-t.amountCents, from: today.adding(days: -historyWindowDays), through: today.adding(days: -1))
                } else {
                    add(t.amountCents, from: today, through: today)
                }
            }
        }
        return out.filter { $0.value != 0 }
    }

    /// How far back `historyVerdict` looks for earlier legs of the same kind.
    static let historyDays = 180

    enum Verdict { case yes, no, unknown }

    /// Last digits in the description ("x4821", "...4821", "ending in 4821", "CHK 4821"). Digits naming a target
    /// account mean yes; digits naming none of them (an account that isn't linked or counted, or an investment
    /// account, whose value comes from its own readings) mean no; no digits, or only this account's own, mean unknown.
    static func digitsVerdict(_ t: Transaction, own: Account, targets: [Account]) -> Verdict {
        func matches(_ digits: String, _ a: Account) -> Bool {
            guard let m = a.mask, m.count >= 2 else { return false }
            return digits.hasSuffix(m)
        }
        let found = TransferKeywords.maskedDigits(t).filter { !matches($0, own) }
        guard !found.isEmpty else { return .unknown }
        return found.contains(where: { d in targets.contains { matches(d, $0) } }) ? .yes : .no
    }

    /// Card/loan payment wording or category (as opposed to a plain account-to-account transfer).
    private static func isCardPayment(_ t: Transaction, kinds: [CategoryID: CategoryKind]) -> Bool {
        if t.categoryID == .cardPayment || t.userCategoryID == .cardPayment { return true }
        if t.pfcPrimary?.uppercased().hasPrefix("LOAN_PAYMENTS") == true { return true }
        return TransferKeywords.isPaymentLike(t)
    }
}
