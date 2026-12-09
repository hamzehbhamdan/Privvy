import Foundation
import MoneyCore

/// Daily closes per ticker from Yahoo's public chart endpoint (unofficial). The S&P 500 feeds the comparison line and
/// the backfill's estimates; held tickers are fetched only after the user turns on "Look up prices for my funds".
/// Requests carry only the ticker: no cookies, no identifiers, no amounts. Cached in Caches for 12 hours per ticker.
actor PriceHistory {
    static let shared = PriceHistory()
    static let sp500 = "^GSPC"
    /// UserDefaults key for the Settings toggle that allows fetching prices for held tickers.
    static let backfillKey = "investments.backfillPrices"

    /// Off until the user turns it on (Settings, or the prompt on the Investments chart).
    static var backfillEnabled: Bool {
        AppProfile.defaults.object(forKey: backfillKey) as? Bool ?? false
    }

    private struct Cached: Codable {
        var fetchedAt: Date
        var closes: [IndexClose]
    }

    private static let maxAge: TimeInterval = 12 * 3600
    private var memory: [String: Cached] = [:]
    /// Tickers that failed (unknown symbol, no data, offline), with when they can be tried again.
    private var failed: [String: Date] = [:]
    private static let retryAfter: TimeInterval = 15 * 60

    // MARK: Reading

    /// Fresh cached closes if any, else a fetch. Falls back to stale cached closes when the fetch fails.
    func closes(for ticker: String) async -> [IndexClose]? {
        let cached = cached(ticker)
        if let cached, Date().timeIntervalSince(cached.fetchedAt) < Self.maxAge { return cached.closes }
        if let fresh = await fetchAndStore(ticker) { return fresh }
        return cached?.closes
    }

    /// Whatever is cached, fresh or stale, without touching the network.
    func cachedCloses(for tickers: [String]) -> [String: [IndexClose]] {
        var out: [String: [IndexClose]] = [:]
        for t in tickers { if let c = cached(t) { out[t] = c.closes } }
        return out
    }

    /// Fetches tickers whose cache is missing or older than 12 hours, a few at a time.
    /// Returns true when anything new arrived.
    func refresh(_ tickers: [String]) async -> Bool {
        let stale = tickers.filter { t in
            !isCoolingDown(t) && (cached(t).map { Date().timeIntervalSince($0.fetchedAt) >= Self.maxAge } ?? true)
        }
        guard !stale.isEmpty else { return false }
        var changed = false
        for chunk in stride(from: 0, to: stale.count, by: 4).map({ Array(stale[$0..<min($0 + 4, stale.count)]) }) {
            let results = await withTaskGroup(of: Bool.self) { group in
                for t in chunk { group.addTask { await self.fetchAndStore(t) != nil } }
                var any = false
                for await ok in group where ok { any = true }
                return any
            }
            changed = changed || results
        }
        return changed
    }

    /// Removes every cached price file (used by Delete all data).
    func clear() {
        memory = [:]
        failed = [:]
        if let dir = Self.directory { try? FileManager.default.removeItem(at: dir) }
    }

    private func isCoolingDown(_ ticker: String) -> Bool {
        failed[ticker].map { $0 > Date() } ?? false
    }

    // MARK: Cache

    private func cached(_ ticker: String) -> Cached? {
        if let m = memory[ticker] { return m }
        guard let url = Self.fileURL(ticker), let data = try? Data(contentsOf: url),
              let entry = try? JSONDecoder().decode(Cached.self, from: data) else { return nil }
        memory[ticker] = entry
        return entry
    }

    private func fetchAndStore(_ ticker: String) async -> [IndexClose]? {
        guard let fresh = await Self.fetch(ticker) else {
            failed[ticker] = Date().addingTimeInterval(Self.retryAfter)
            return nil
        }
        failed[ticker] = nil
        let entry = Cached(fetchedAt: Date(), closes: fresh)
        memory[ticker] = entry
        if let url = Self.fileURL(ticker), let data = try? JSONEncoder().encode(entry) {
            try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            // Same class as the app's store: readable by background syncs after the first unlock.
            try? data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        }
        return fresh
    }

    private static var directory: URL? {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?.appendingPathComponent("prices", isDirectory: true)
    }

    private static func fileURL(_ ticker: String) -> URL? {
        let safe = ticker.map { $0.isLetter || $0.isNumber ? String($0) : "_" }.joined()
        return directory?.appendingPathComponent("\(safe).json")
    }

    // MARK: Network

    private static func fetch(_ ticker: String) async -> [IndexClose]? {
        // The sync test profile looks nothing up online (cached closes still show).
        guard !AppProfile.isSyncTest else { return nil }
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: ".-")
        guard let symbol = ticker.addingPercentEncoding(withAllowedCharacters: allowed),
              let url = URL(string: "https://query1.finance.yahoo.com/v8/finance/chart/\(symbol)?range=2y&interval=1d")
        else { return nil }
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 15
        config.timeoutIntervalForResource = 15
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.urlCache = nil
        config.httpAdditionalHeaders = ["User-Agent": "Mozilla/5.0"]
        let session = URLSession(configuration: config)
        defer { session.finishTasksAndInvalidate() }
        var request = URLRequest(url: url)
        request.timeoutInterval = 15
        request.httpShouldHandleCookies = false
        guard let (data, response) = try? await session.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200
        else { return nil }
        return IndexSeries.parseYahooChart(data)
    }
}

/// Daily S&P 500 closes, for the comparison line and the backfill's estimates.
enum MarketIndex {
    static func closes() async -> [IndexClose]? {
        await PriceHistory.shared.closes(for: PriceHistory.sp500)
    }
}
