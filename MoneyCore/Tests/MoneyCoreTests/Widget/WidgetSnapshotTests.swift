import Foundation
import Testing
@testable import MoneyCore

@Suite struct WidgetSnapshotTests {
    static let today = DayKey(2026, 12, 4)
    static let noon = Date(timeIntervalSince1970: TimeInterval(today.daysSinceEpoch) * 86_400 + 12 * 3600)

    @Test func snapshotMatchesInsights() async throws {
        let insights = try await InsightsTests.demoInsights()
        let s = WidgetSnapshot.make(insights: insights, isDemo: true, now: Self.noon)
        #expect(s.netWorthCents == insights.netWorthCents)
        #expect(s.today == Self.today.raw)
        let budget = insights.budget(month: insights.currentMonth).summary
        #expect(s.budget?.freeToSpendCents == budget.freeToSpendCents)
        #expect(s.budget?.spentCents == budget.spentCents)
        // Same rule as the engine on the day it was written.
        #expect(s.safePerDay(on: Self.today) == budget.safePerDayCents)
        #expect(s.upcoming.count <= 4)
        #expect(s.upcoming.map(\.day) == s.upcoming.map(\.day).sorted())
        // Demo investments are first read today but their past is backfilled, so the month change covers everything.
        #expect(!s.monthChangeCashOnly)
        #expect(s.spark.count >= 28)
        #expect(s.spark.last == insights.netWorthDays.first { $0.day == Self.today }?.totalCents)
    }

    @Test func safePerDayCountsDown() throws {
        let s = sample(free: 31_000)
        #expect(s.safePerDay(on: DayKey(2026, 12, 1)) == 1_000)    // 31 days left
        #expect(s.safePerDay(on: DayKey(2026, 12, 31)) == 31_000)  // last day
        #expect(s.safePerDay(on: DayKey(2027, 1, 1)) == nil)       // new month: stale
        #expect(sample(free: -500).safePerDay(on: DayKey(2026, 12, 10)) == 0)
    }

    @Test func fileRoundTripsAndRejectsOtherVersions() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent(WidgetSnapshotFile.fileName)
        #expect(WidgetSnapshotFile.read(from: url) == nil)
        let s = sample(free: 12_345)
        try WidgetSnapshotFile.write(s, to: url)
        #expect(WidgetSnapshotFile.read(from: url) == s)
        var old = s
        old.version = 0
        try WidgetSnapshotFile.write(old, to: url)
        #expect(WidgetSnapshotFile.read(from: url) == nil)
        WidgetSnapshotFile.delete(at: url)
        #expect(!FileManager.default.fileExists(atPath: url.path))
    }

    /// macOS refuses the sandboxed Mac app a `group.` container its profile doesn't list, so the Mac uses a
    /// team-prefixed group. The iPhone keeps `group.`, which its profile does list.
    @Test func macUsesTheTeamPrefixedGroup() {
        #if os(macOS)
        #expect(WidgetSnapshotFile.appGroup == "ABCDE12345.com.example.money")
        #else
        #expect(WidgetSnapshotFile.appGroup == "group.com.example.money")
        #endif
    }

    /// The writer (the app) and the reader (the widget extension) must both claim the group the code opens.
    @Test func entitlementsClaimTheSnapshotGroup() throws {
        var root = URL(fileURLWithPath: #filePath)
        for _ in 0..<5 { root.deleteLastPathComponent() }
        func groups(_ path: String) throws -> [String] {
            let data = try Data(contentsOf: root.appendingPathComponent(path))
            let plist = try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
            return plist?["com.apple.security.application-groups"] as? [String] ?? []
        }
        for mac in ["MoneyMac/Resources/Finances.entitlements", "MoneyMac/Widgets/FinancesWidgets.entitlements"] {
            let g = try groups(mac)
            #expect(g.contains("$(TeamIdentifierPrefix)com.example.money"), "\(mac)")
            #expect(!g.contains { $0.hasPrefix("group.") }, "\(mac) claims a group. container macOS refuses")
        }
        for phone in ["Money/Resources/Money.entitlements", "MoneyWidgets/MoneyWidgets.entitlements"] {
            #expect(try groups(phone) == ["group.com.example.money"], "\(phone)")
        }
    }

    @Test func snapshotHoldsNoIdentifiers() throws {
        let data = try JSONEncoder().encode(sample(free: 100))
        let text = String(decoding: data, as: UTF8.self)
        for word in ["access", "token", "secret", "mask", "accountID"] { #expect(!text.contains(word)) }
    }

    private func sample(free: Cents) -> WidgetSnapshot {
        WidgetSnapshot(writtenAt: Date(timeIntervalSince1970: 1_800_000_000), today: DayKey(2026, 12, 4).raw, isDemo: false,
                       netWorthCents: 1_000_000, monthChangeCents: 5_000, monthChangeCashOnly: false, spark: [1, 2, 3],
                       budget: .init(month: "2026-12", planTotalCents: 300_000, spentCents: 100_000, billsDueCents: 20_000,
                                     freeToSpendCents: free, status: "onTrack"),
                       upcoming: [.init(id: "a", day: DayKey(2026, 12, 8).raw, title: "Electric", cents: 7_750, kind: "bill")])
    }
}
