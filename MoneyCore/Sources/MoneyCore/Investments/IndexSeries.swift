import Foundation

/// One daily close of a market index, on its US trading date.
public struct IndexClose: Hashable, Codable, Sendable {
    public var day: DayKey
    public var close: Double

    public init(day: DayKey, close: Double) {
        self.day = day
        self.close = close
    }
}

/// Pure helpers for comparing a portfolio with a market index: parsing, date alignment, % normalisation.
public enum IndexSeries {
    /// Parses Yahoo's chart JSON (`chart.result[0].timestamp` and `indicators.quote[0].close`). Entries with a missing
    /// close are skipped; each timestamp maps to its America/New_York calendar day. Returns nil if the shape is wrong.
    public static func parseYahooChart(_ data: Data) -> [IndexClose]? {
        struct Root: Decodable {
            struct Chart: Decodable {
                struct Result: Decodable {
                    struct Indicators: Decodable {
                        struct Quote: Decodable { let close: [Double?]? }
                        let quote: [Quote]
                    }
                    let timestamp: [Int]?
                    let indicators: Indicators
                }
                let result: [Result]?
            }
            let chart: Chart
        }
        guard let root = try? JSONDecoder().decode(Root.self, from: data),
              let result = root.chart.result?.first,
              let stamps = result.timestamp,
              let closes = result.indicators.quote.first?.close
        else { return nil }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/New_York") ?? .gmt
        var out: [IndexClose] = []
        for (i, t) in stamps.enumerated() where i < closes.count {
            guard let close = closes[i], close.isFinite, close > 0 else { continue }
            let c = calendar.dateComponents([.year, .month, .day], from: Date(timeIntervalSince1970: TimeInterval(t)))
            guard let y = c.year, let m = c.month, let d = c.day else { continue }
            out.append(IndexClose(day: DayKey(y, m, d), close: close))
        }
        out.sort { $0.day < $1.day }
        // One close per day: keep the last.
        var unique: [IndexClose] = []
        for c in out {
            if unique.last?.day == c.day { unique[unique.count - 1] = c } else { unique.append(c) }
        }
        return unique.isEmpty ? nil : unique
    }

    /// The close in effect on each day, carrying the last close forward over weekends and holidays.
    /// Days before the first close are nil.
    public static func align(_ closes: [IndexClose], to days: [DayKey]) -> [Double?] {
        let sorted = closes.sorted { $0.day < $1.day }
        var i = 0
        var last: Double?
        return days.map { day in
            while i < sorted.count, sorted[i].day <= day {
                last = sorted[i].close
                i += 1
            }
            return last
        }
    }

    /// Fractional change from the first non-nil value (0.05 = +5%). Nil stays nil; a non-positive base gives all nil.
    public static func percentChange(_ values: [Double?]) -> [Double?] {
        guard let base = values.compactMap({ $0 }).first, base > 0 else { return values.map { _ in nil } }
        return values.map { $0.map { $0 / base - 1 } }
    }
}
