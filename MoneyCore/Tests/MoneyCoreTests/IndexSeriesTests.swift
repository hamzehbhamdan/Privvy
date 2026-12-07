import Foundation
import Testing
@testable import MoneyCore

@Suite struct IndexSeriesTests {
    @Test func parsesYahooChartAndSkipsNullCloses() throws {
        // 2026-12-01 14:30 UTC, 12-02 14:30 UTC (null close), 12-03 02:00 UTC (= Dec 2 evening in New York)
        let json = """
        {"chart":{"result":[{"timestamp":[1796135400,1796221800,1796263200],
        "indicators":{"quote":[{"close":[6000.5,null,6100.25]}]}}],"error":null}}
        """
        let closes = try #require(IndexSeries.parseYahooChart(Data(json.utf8)))
        #expect(closes.count == 2)
        #expect(closes[0].day == DayKey(2026, 12, 1))
        #expect(closes[0].close == 6000.5)
        #expect(closes[1].day == DayKey(2026, 12, 2))
    }

    @Test func rejectsBadShape() {
        #expect(IndexSeries.parseYahooChart(Data("{}".utf8)) == nil)
        #expect(IndexSeries.parseYahooChart(Data("{\"chart\":{\"result\":null}}".utf8)) == nil)
    }

    @Test func carriesLastCloseOverWeekend() {
        let closes = [IndexClose(day: DayKey(2026, 12, 4), close: 100), IndexClose(day: DayKey(2026, 12, 7), close: 110)]
        let days = [DayKey(2026, 12, 3), DayKey(2026, 12, 4), DayKey(2026, 12, 5), DayKey(2026, 12, 6), DayKey(2026, 12, 7)]
        #expect(IndexSeries.align(closes, to: days) == [nil, 100, 100, 100, 110])
    }

    @Test func normalisesToFirstValue() {
        let p = IndexSeries.percentChange([nil, 200, 210, 190])
        #expect(p[0] == nil)
        #expect(p[1] == 0)
        #expect(abs((p[2] ?? 0) - 0.05) < 1e-9)
        #expect(abs((p[3] ?? 0) + 0.05) < 1e-9)
        #expect(IndexSeries.percentChange([0, 5]).allSatisfy { $0 == nil })
    }
}
