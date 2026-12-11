import Foundation

/// The small file the app writes for its widgets after each sync or edit (spec 12). Aggregates only:
/// no tokens, no account numbers, no transaction lists. Read by the widget extension from the App Group container.
public struct WidgetSnapshot: Codable, Sendable, Equatable {
    public static let currentVersion = 1

    public struct Budget: Codable, Sendable, Equatable {
        /// "yyyy-mm".
        public var month: String
        public var planTotalCents: Cents
        public var spentCents: Cents
        public var billsDueCents: Cents
        public var freeToSpendCents: Cents
        /// `BudgetStatus` raw value: onTrack, close, overPace.
        public var status: String

        public init(month: String, planTotalCents: Cents, spentCents: Cents, billsDueCents: Cents,
                    freeToSpendCents: Cents, status: String) {
            self.month = month
            self.planTotalCents = planTotalCents
            self.spentCents = spentCents
            self.billsDueCents = billsDueCents
            self.freeToSpendCents = freeToSpendCents
            self.status = status
        }
    }

    public struct Upcoming: Codable, Sendable, Equatable, Identifiable {
        public var id: String
        /// yyyymmdd.
        public var day: Int
        public var title: String
        public var cents: Cents
        /// bill, cardPayment, income.
        public var kind: String

        public init(id: String, day: Int, title: String, cents: Cents, kind: String) {
            self.id = id
            self.day = day
            self.title = title
            self.cents = cents
            self.kind = kind
        }
    }

    public var version: Int
    public var writtenAt: Date
    /// The day the numbers were computed for (yyyymmdd).
    public var today: Int
    public var isDemo: Bool
    public var netWorthCents: Cents
    /// Change over the last month, like for like (cash and debts only when investments started inside the month).
    public var monthChangeCents: Cents?
    public var monthChangeCashOnly: Bool
    /// Daily values for the last month, oldest first, for a sparkline. Cash and debts only when `monthChangeCashOnly`.
    public var spark: [Cents]
    public var budget: Budget?
    /// Next 7 days, soonest first, at most 4.
    public var upcoming: [Upcoming]

    public init(version: Int = WidgetSnapshot.currentVersion, writtenAt: Date, today: Int, isDemo: Bool,
                netWorthCents: Cents, monthChangeCents: Cents?, monthChangeCashOnly: Bool, spark: [Cents],
                budget: Budget?, upcoming: [Upcoming]) {
        self.version = version
        self.writtenAt = writtenAt
        self.today = today
        self.isDemo = isDemo
        self.netWorthCents = netWorthCents
        self.monthChangeCents = monthChangeCents
        self.monthChangeCashOnly = monthChangeCashOnly
        self.spark = spark
        self.budget = budget
        self.upcoming = upcoming
    }

    public var todayKey: DayKey { DayKey(raw: today) }

    /// Builds the snapshot from the app's current insights.
    public static func make(insights: Insights, isDemo: Bool, now: Date) -> WidgetSnapshot {
        let today = insights.today
        let change = NetWorthSeries.change(insights.netWorthDays, over: .oneMonth, today: today)
        let cashOnly = change?.cashOnly ?? false
        let start = NetWorthRange.oneMonth.startDay(today: today) ?? today
        let spark = insights.netWorthDays
            .filter { $0.day >= start && $0.day <= today }
            .sorted { $0.day < $1.day }
            .map { cashOnly ? $0.cashCents : $0.totalCents }

        var budget: Budget?
        if !insights.ledger.items.isEmpty {
            let s = insights.budget(month: insights.currentMonth).summary
            budget = Budget(month: insights.currentMonth.string, planTotalCents: s.planTotalCents, spentCents: s.spentCents,
                            billsDueCents: s.billsDueCents, freeToSpendCents: s.freeToSpendCents, status: s.status.rawValue)
        }
        // The ids are made up here from kind, day and position, so no Plaid stream or account id reaches the file.
        let upcoming = insights.upcoming(days: 7).prefix(4).enumerated().map { offset, item in
            Upcoming(id: "\(item.kind.rawValue)-\(item.day.raw)-\(offset)", day: item.day.raw, title: item.title,
                     cents: item.cents, kind: item.kind.rawValue)
        }
        return WidgetSnapshot(writtenAt: now, today: today.raw, isDemo: isDemo, netWorthCents: insights.netWorthCents,
                              monthChangeCents: change?.deltaCents, monthChangeCashOnly: cashOnly, spark: spark,
                              budget: budget, upcoming: Array(upcoming))
    }

    /// Safe to spend per day on `day`: the budget's free-to-spend as of the last sync over the days left from `day`,
    /// by the budget's own rule (`BudgetEngine.daysLeft`, `BudgetEngine.perDay`). Nil when the month has moved on.
    public func safePerDay(on day: DayKey) -> Cents? {
        guard let budget, let month = MonthKey(string: budget.month), month.contains(day) else { return nil }
        return BudgetEngine.perDay(budget.freeToSpendCents, daysLeft: BudgetEngine.daysLeft(in: month, today: day))
    }

    /// Upcoming items still ahead of `day`.
    public func upcoming(from day: DayKey) -> [Upcoming] {
        upcoming.filter { $0.day >= day.raw }
    }
}

/// Reads and writes the snapshot file. The file is protected until first unlock, like the store (D7), so widgets can
/// render while the phone is locked after it has been unlocked once since restart.
public enum WidgetSnapshotFile {
    /// macOS lets a sandboxed app into a `group.` container only when its provisioning profile lists the group, and
    /// the team's Mac profiles don't: TCC refuses the app without a prompt and the write fails. A team-prefixed group
    /// needs no profile, so the Mac app and its widgets use one. Matches `$(TeamIdentifierPrefix)com.example.money`.
    #if os(macOS)
    public static let appGroup = "ABCDE12345.com.example.money"
    #else
    public static let appGroup = "group.com.example.money"
    #endif
    public static let fileName = "widget-snapshot.json"

    /// The App Group file URL, or nil when the App Group isn't available (unsigned builds).
    public static var defaultURL: URL? {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: appGroup)?
            .appendingPathComponent(fileName)
    }

    public static func write(_ snapshot: WidgetSnapshot, to url: URL) throws {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        let data = try encoder.encode(snapshot)
        #if os(iOS)
        try data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        #else
        try data.write(to: url, options: .atomic)
        #endif
    }

    /// Nil when there's no file, it can't be read yet (before first unlock), or it's from another format version.
    public static func read(from url: URL) -> WidgetSnapshot? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        guard let s = try? decoder.decode(WidgetSnapshot.self, from: data), s.version == WidgetSnapshot.currentVersion else { return nil }
        return s
    }

    public static func delete(at url: URL) {
        try? FileManager.default.removeItem(at: url)
    }
}
