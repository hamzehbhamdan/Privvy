import Foundation
import MoneyCore

/// Daily S&P 500 closes from Yahoo's public chart endpoint. Unofficial, fetched only when the user turns the
/// comparison on, and the request carries nothing about the user. Cached in memory and in Caches for 6 hours.
actor MarketIndex {
    static let shared = MarketIndex()

    private struct Cached: Codable {
        var fetchedAt: Date
        var closes: [IndexClose]
    }

    private static let maxAge: TimeInterval = 6 * 3600
    private static let url = URL(string: "https://query1.finance.yahoo.com/v8/finance/chart/%5EGSPC?range=2y&interval=1d")!

    private var memory: Cached?

    private var cacheURL: URL? {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?.appendingPathComponent("sp500-closes.json")
    }

    /// Fresh cached closes if any, else a fetch. Falls back to stale cached closes when the fetch fails.
    func closes() async -> [IndexClose]? {
        let cached = memory ?? readDisk()
        if let cached {
            memory = cached
            if Date().timeIntervalSince(cached.fetchedAt) < Self.maxAge { return cached.closes }
        }
        if let fresh = await fetch() {
            let entry = Cached(fetchedAt: Date(), closes: fresh)
            memory = entry
            writeDisk(entry)
            return fresh
        }
        return cached?.closes
    }

    private func fetch() async -> [IndexClose]? {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 15
        config.timeoutIntervalForResource = 15
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.urlCache = nil
        config.httpAdditionalHeaders = ["User-Agent": "Mozilla/5.0"]
        let session = URLSession(configuration: config)
        defer { session.finishTasksAndInvalidate() }
        var request = URLRequest(url: Self.url)
        request.timeoutInterval = 15
        request.httpShouldHandleCookies = false
        guard let (data, response) = try? await session.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200
        else { return nil }
        return IndexSeries.parseYahooChart(data)
    }

    private func readDisk() -> Cached? {
        guard let cacheURL, let data = try? Data(contentsOf: cacheURL) else { return nil }
        return try? JSONDecoder().decode(Cached.self, from: data)
    }

    private func writeDisk(_ entry: Cached) {
        guard let cacheURL, let data = try? JSONEncoder().encode(entry) else { return }
        try? data.write(to: cacheURL, options: .atomic)
    }
}
