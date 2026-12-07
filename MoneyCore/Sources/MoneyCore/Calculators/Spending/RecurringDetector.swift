import Foundation

/// Merchants that are normally subscriptions, and the AI-tool subset.
public enum KnownSubscriptions {
    /// Normalized names (word sequences) of known subscription merchants.
    public static let names: [String] = [
        "netflix", "spotify", "disney plus", "hulu", "peacock", "max", "hbo max", "paramount plus", "apple",
        "icloud", "google one", "youtube", "chatgpt", "openai", "anthropic", "claude", "cursor", "perplexity",
        "notion", "slack", "zoom", "calendly", "clickup", "dropbox", "adobe", "microsoft 365", "microsoft",
        "amazon prime", "prime video", "audible", "nytimes", "new york times", "github", "figma", "canva",
        "midjourney", "replit", "1password", "grammarly", "duolingo", "linkedin",
    ]

    /// AI tool subscriptions (a subset of `names`).
    public static let aiTools: [String] = [
        "chatgpt", "openai", "anthropic", "claude", "cursor", "perplexity", "midjourney", "replit", "github copilot",
    ]

    /// True when the (raw or normalized) merchant is a known subscription service.
    public static func matches(_ merchant: String) -> Bool {
        containsPhrase(MerchantNormalizer.normalize(merchant), in: names)
    }

    /// True when the merchant is an AI tool subscription (ChatGPT, Claude, Cursor, Perplexity...).
    public static func isAITool(_ merchant: String) -> Bool {
        containsPhrase(MerchantNormalizer.normalize(merchant), in: aiTools)
    }

    private static func containsPhrase(_ normalized: String, in phrases: [String]) -> Bool {
        let tokens = normalized.split(separator: " ").map(String.init)
        return phrases.contains { phrase in
            let p = phrase.split(separator: " ").map(String.init)
            guard p.count <= tokens.count else { return false }
            return (0...(tokens.count - p.count)).contains { tokens[$0..<($0 + p.count)].elementsEqual(p) }
        }
    }
}

/// Local recurring-charge detection (spec 7.4 fallback).
public enum RecurringDetector {
    /// Day-gap windows per cadence.
    static let windows: [(Cadence, ClosedRange<Int>)] = [
        (.weekly, 6...8), (.biweekly, 13...15), (.monthly, 25...35), (.yearly, 350...380),
    ]

    /// Detects recurring outflows from posted spending rows.
    /// - Parameters:
    ///   - amountTolerance: max distance from the median amount, as a fraction (default 15%).
    ///   - minOccurrences: minimum number of matching charges (default 2).
    public static func detect(_ txns: [Transaction], today: DayKey, categories: [Category] = Category.seed,
                              amountTolerance: Double = 0.15, minOccurrences: Int = 2) -> [RecurringStream] {
        let kinds = Dictionary(categories.map { ($0.id, $0.kind) }, uniquingKeysWith: { a, _ in a })
        var groups: [String: [Transaction]] = [:]
        for t in txns where !t.pending && t.amountCents > 0 {
            let cat = t.categoryID ?? t.userCategoryID
            if let cat, let k = kinds[cat], k != .spending { continue }
            if t.pfcPrimary?.hasPrefix("TRANSFER_") == true || t.pfcDetailed == "LOAN_PAYMENTS_CREDIT_CARD_PAYMENT" { continue }
            groups[MerchantNormalizer.normalize(t), default: []].append(t)
        }
        var streams: [RecurringStream] = []
        for (key, group) in groups {
            if let s = stream(for: key, group, today: today, tolerance: amountTolerance, minOccurrences: minOccurrences) {
                streams.append(s)
            }
        }
        return streams.sorted { ($0.nextDay ?? $0.lastDay, $0.id) < ($1.nextDay ?? $1.lastDay, $1.id) }
    }

    /// Whether the stream's next expected day is still within its grace period.
    public static func isActive(nextDay: DayKey, cadence: Cadence, today: DayKey) -> Bool {
        nextDay >= today.adding(days: -(cadence.approxDays / 2))
    }

    /// The cadence a day gap belongs to, if any.
    public static func cadence(forGap gap: Int) -> Cadence? {
        windows.first { $0.1.contains(gap) }?.0
    }

    /// Median of cents (mean of the middle pair, rounded half up, for even counts).
    public static func median(_ values: [Cents]) -> Cents {
        let s = values.sorted()
        guard !s.isEmpty else { return 0 }
        if s.count % 2 == 1 { return s[s.count / 2] }
        let a = s[s.count / 2 - 1], b = s[s.count / 2]
        return (a + b + 1) / 2
    }

    /// The next expected charge day after `last`.
    public static func nextDay(after last: DayKey, cadence: Cadence, anchorDay: Int) -> DayKey {
        switch cadence {
        case .weekly: return last.adding(days: 7)
        case .biweekly: return last.adding(days: 14)
        case .yearly: return clamped(last.monthKey.adding(months: 12), anchorDay)
        default: return clamped(last.monthKey.adding(months: 1), anchorDay)
        }
    }

    static func clamped(_ m: MonthKey, _ day: Int) -> DayKey {
        DayKey(m.year, m.month, min(day, m.daysInMonth))
    }

    private static func stream(for key: String, _ group: [Transaction], today: DayKey,
                               tolerance: Double, minOccurrences: Int) -> RecurringStream? {
        guard group.count >= minOccurrences else { return nil }
        let med = median(group.map(\.amountCents))
        let band = Int64((Double(med) * tolerance).rounded())     // ratio only, not a money value
        let kept = group.filter { abs($0.amountCents - med) <= band }.sorted { ($0.day, $0.id) < ($1.day, $1.id) }
        guard kept.count >= minOccurrences else { return nil }

        let gaps = zip(kept.dropFirst(), kept).map { $0.day.days(since: $1.day) }
        var votes: [Cadence: Int] = [:]
        for g in gaps { if let c = cadence(forGap: g) { votes[c, default: 0] += 1 } }
        guard let best = votes.max(by: { ($0.value, $1.key.rawValue) < ($1.value, $0.key.rawValue) }),
              best.value >= minOccurrences - 1, best.value * 2 >= gaps.count else { return nil }
        let cadence = best.key

        let amounts = kept.map(\.amountCents)
        let typical = median(amounts)
        let spread = (amounts.max() ?? 0) - (amounts.min() ?? 0)
        let varies = typical > 0 && Double(spread) > Double(typical) * 0.02
        let last = kept[kept.count - 1]
        let anchor = kept.suffix(3).map(\.day.day).max() ?? last.day.day
        let next = nextDay(after: last.day, cadence: cadence, anchorDay: anchor)
        let subscription = !varies && KnownSubscriptions.matches(key)

        return RecurringStream(
            id: "local:\(key)", accountID: last.accountID, merchant: last.displayMerchant, cadence: cadence,
            typicalCents: typical, lastDay: last.day, nextDay: next, categoryID: last.categoryID ?? last.userCategoryID,
            isSubscription: subscription, isActive: isActive(nextDay: next, cadence: cadence, today: today),
            source: .local, direction: .outflow, amountVaries: varies,
            transactionIDs: kept.map(\.id), firstDay: kept.first?.day)
    }
}
