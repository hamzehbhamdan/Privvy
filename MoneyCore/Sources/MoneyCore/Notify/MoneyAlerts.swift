import Foundation

/// A heads-up the app can show as a local notification.
public struct MoneyAlert: Identifiable, Hashable, Sendable {
    public enum Kind: String, CaseIterable, Sendable { case largeCharge, unusualCharge, newSubscription, priceIncrease }

    /// Stable across syncs: "charge:<txn id>", "sub:<merchant key>" or "price:<merchant key>:<day>".
    public var id: String
    public var kind: Kind
    public var day: DayKey
    public var cents: Cents
    public var title: String
    public var body: String
    public var transactionID: String?
}

public struct AlertSettings: Sendable, Equatable {
    public var kinds: Set<MoneyAlert.Kind>
    public var largeChargeCents: Cents

    public init(kinds: Set<MoneyAlert.Kind> = Set(MoneyAlert.Kind.allCases), largeChargeCents: Cents = 50_000) {
        self.kinds = kinds
        self.largeChargeCents = largeChargeCents
    }
}

public enum MoneyAlerts {
    static let unusualMinimumCents: Cents = 5_000
    static let unusualMultiple: Cents = 3
    static let unusualMinimumHistory = 3
    static let unusualLookbackDays = 365
    static let newSubscriptionDays = 60
    static let priceIncreaseMinimumCents: Cents = 100

    /// Alerts for activity on or after `since`, newest first.
    public static func detect(_ insights: Insights, settings: AlertSettings, since: DayKey) -> [MoneyAlert] {
        var out: [MoneyAlert] = []
        // Spending charges in counted, visible accounts (the classifier drops everything else).
        let charges = insights.summary.rows.filter { $0.flow == .spending && $0.txn.amountCents > 0 }.map(\.txn)

        if settings.kinds.contains(.largeCharge) || settings.kinds.contains(.unusualCharge) {
            out += chargeAlerts(insights, charges: charges, settings: settings, since: since)
        }
        if settings.kinds.contains(.newSubscription) || settings.kinds.contains(.priceIncrease) {
            let byMerchant = Dictionary(grouping: charges, by: { MerchantNormalizer.normalize($0) })
            let historyStart = insights.ledger.transactions.map(\.day).min()
            var seen = Set<String>()
            for stream in insights.bills {
                // The bill's own charges when it lists them; the key comes from how the bank names them, so it stays
                // the same if the bill's display name changes.
                let ids = Set(stream.transactionIDs)
                let listed = charges.filter { ids.contains($0.id) || $0.pendingTransactionID.map(ids.contains) == true }
                    .sorted { ($0.day, $0.id) < ($1.day, $1.id) }
                let key = listed.last.map { MerchantNormalizer.normalize($0) } ?? MerchantNormalizer.normalize(stream.merchant)
                let group = ids.isEmpty ? byMerchant[key] ?? [] : listed + (byMerchant[key] ?? []).filter { t in
                    !listed.contains { $0.id == t.id } && t.day > (listed.last?.day ?? stream.lastDay)
                }
                guard !group.isEmpty, seen.insert(key).inserted else { continue }
                if settings.kinds.contains(.newSubscription),
                   let a = newSubscription(stream, key: key, group: group, insights: insights, since: since, historyStart: historyStart) {
                    out.append(a)
                }
                if settings.kinds.contains(.priceIncrease),
                   let a = priceIncrease(stream, key: key, group: group, since: since) {
                    out.append(a)
                }
            }
        }
        return out.sorted { ($1.day, $0.id) < ($0.day, $1.id) }
    }

    // MARK: Charges

    private static func chargeAlerts(_ insights: Insights, charges: [Transaction], settings: AlertSettings,
                                     since: DayKey) -> [MoneyAlert] {
        let wantLarge = settings.kinds.contains(.largeCharge), wantUnusual = settings.kinds.contains(.unusualCharge)
        let posted = Dictionary(grouping: charges.filter { !$0.pending }, by: { MerchantNormalizer.normalize($0) })
        // A known bill at its usual amount (rent, tuition, insurance) is expected, however large: no alert.
        var expected: [String: Cents] = [:]
        let txnByID = Dictionary(insights.ledger.transactions.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        for b in insights.bills where b.isActive && b.typicalCents > 0 {
            let keys = Set([MerchantNormalizer.normalize(b.merchant)] + b.transactionIDs.compactMap { txnByID[$0] }.map { MerchantNormalizer.normalize($0) })
            for key in keys { expected[key] = max(expected[key] ?? 0, b.typicalCents) }
        }
        func isUsualBill(_ t: Transaction) -> Bool {
            guard let typical = expected[MerchantNormalizer.normalize(t)] else { return false }
            return t.amountCents <= typical + max(100, typical / 10)
        }
        // The same id can appear twice if a pending row and its posted replacement are both present: posted wins.
        var byID: [String: MoneyAlert] = [:]
        for t in charges where t.day >= since {
            let id = "charge:" + (t.pendingTransactionID ?? t.id)
            let place = "\(t.displayMerchant) on \(insights.ledger.account(t.accountID)?.name ?? "your account")"
            var alert: MoneyAlert?
            if wantLarge && t.amountCents >= settings.largeChargeCents && !isUsualBill(t) {
                alert = MoneyAlert(id: id, kind: .largeCharge, day: t.day, cents: t.amountCents, title: "Large charge",
                                   body: "\(money(t.amountCents)) at \(place).", transactionID: t.id)
            } else if wantUnusual, t.amountCents >= unusualMinimumCents {
                let from = t.day.adding(days: -unusualLookbackDays)
                let prior = (posted[MerchantNormalizer.normalize(t)] ?? []).filter {
                    $0.day < t.day && $0.day >= from && $0.id != t.id && $0.id != t.pendingTransactionID
                }.map(\.amountCents)
                if prior.count >= unusualMinimumHistory {
                    let usual = RecurringDetector.median(prior)
                    if usual > 0, t.amountCents >= usual * unusualMultiple {
                        let times = (t.amountCents + usual / 2) / usual
                        alert = MoneyAlert(id: id, kind: .unusualCharge, day: t.day, cents: t.amountCents,
                                           title: "Unusual charge",
                                           body: "\(money(t.amountCents)) at \(place), about \(times) times your usual \(money(usual)).",
                                           transactionID: t.id)
                    }
                }
            }
            if let alert, byID[id] == nil || !t.pending { byID[id] = alert }
        }
        return Array(byID.values)
    }

    // MARK: Subscriptions

    private static func newSubscription(_ stream: RecurringStream, key: String, group: [Transaction],
                                        insights: Insights, since: DayKey, historyStart: DayKey?) -> MoneyAlert? {
        let posted = group.filter { !$0.pending }
        guard let first = posted.map(\.day).min(), let latest = group.max(by: { ($0.day, $0.id) < ($1.day, $1.id) }),
              first >= insights.today.adding(days: -newSubscriptionDays), latest.day >= since else { return nil }
        // With too little history before the first charge, every old subscription would look new.
        let lookback = min(max(7, stream.cadence.approxDays), 35)
        guard let historyStart, historyStart <= first.adding(days: -lookback) else { return nil }
        return MoneyAlert(id: "sub:" + key, kind: .newSubscription, day: latest.day, cents: latest.amountCents,
                          title: "New subscription",
                          body: "\(stream.merchant) looks like a new subscription: \(money(latest.amountCents)) \(cadencePhrase(stream.cadence)).",
                          transactionID: latest.id)
    }

    private static func priceIncrease(_ stream: RecurringStream, key: String, group: [Transaction],
                                      since: DayKey) -> MoneyAlert? {
        // Posted rows only, so the id (which carries the day) cannot change when a pending row posts.
        let rows = group.filter { !$0.pending }.sorted { ($0.day, $0.id) < ($1.day, $1.id) }
        guard rows.count >= 3, let latest = rows.last, latest.day >= since else { return nil }
        let previous = rows[rows.count - 2], before = rows[rows.count - 3]
        // A set price that went up, not a bill that's different every time (electricity, water). The stream's own
        // "varies" flag can't decide this: after one increase, the local detector marks the stream as varying.
        guard abs(previous.amountCents - before.amountCents) <= max(10, previous.amountCents / 100) else { return nil }
        let rise = latest.amountCents - previous.amountCents
        let needed = max(priceIncreaseMinimumCents, (previous.amountCents * 5 + 99) / 100)
        guard rise > 0, rise >= needed else { return nil }
        return MoneyAlert(id: "price:\(key):\(latest.day.iso)", kind: .priceIncrease, day: latest.day,
                          cents: latest.amountCents, title: "Price increase",
                          body: "\(stream.merchant) went from \(money(previous.amountCents)) to \(money(latest.amountCents)) \(cadencePhrase(stream.cadence)).",
                          transactionID: latest.id)
    }

    // MARK: Text

    private static func money(_ cents: Cents) -> String {
        MoneyFormat.string(cents, showCents: true, locale: Locale(identifier: "en_US"))
    }

    private static func cadencePhrase(_ c: Cadence) -> String {
        switch c {
        case .weekly: "a week"
        case .biweekly: "every two weeks"
        case .semimonthly: "twice a month"
        case .monthly, .unknown: "a month"
        case .quarterly: "a quarter"
        case .yearly: "a year"
        }
    }
}
