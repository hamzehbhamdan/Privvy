import MoneyCore
import WidgetKit

struct MoneyEntry: TimelineEntry {
    let date: Date
    /// Nil when the app hasn't written a summary, widgets are turned off, or the phone hasn't been unlocked since restart.
    let snapshot: WidgetSnapshot?

    var day: DayKey { DayKey.today(now: date) }
}

/// Reads the App Group summary. Entries now and at each of the next two midnights, so "safe per day" and
/// "coming up" roll over even if the app doesn't sync; WidgetKit asks again after the last one.
struct MoneyProvider: TimelineProvider {
    func placeholder(in context: Context) -> MoneyEntry {
        MoneyEntry(date: Date(), snapshot: .preview)
    }

    func getSnapshot(in context: Context, completion: @escaping (MoneyEntry) -> Void) {
        let real = WidgetSnapshotFile.defaultURL.flatMap(WidgetSnapshotFile.read(from:))
        completion(MoneyEntry(date: Date(), snapshot: real ?? (context.isPreview ? .preview : nil)))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<MoneyEntry>) -> Void) {
        let snapshot = WidgetSnapshotFile.defaultURL.flatMap(WidgetSnapshotFile.read(from:))
        let now = Date()
        let calendar = Calendar.current
        var dates = [now]
        var next = calendar.startOfDay(for: now)
        for _ in 0..<2 {
            next = calendar.date(byAdding: .day, value: 1, to: next) ?? next.addingTimeInterval(86_400)
            dates.append(next)
        }
        let entries = dates.map { MoneyEntry(date: $0, snapshot: snapshot) }
        completion(Timeline(entries: entries, policy: .after(now.addingTimeInterval(4 * 3600))))
    }
}

extension WidgetSnapshot {
    /// Made-up numbers for the widget gallery.
    static let preview = WidgetSnapshot(
        writtenAt: Date(), today: DayKey.today().raw, isDemo: true, netWorthCents: 10_801_031,
        monthChangeCents: 212_400, monthChangeCashOnly: false,
        spark: [9_800_000, 9_850_000, 9_900_000, 9_870_000, 9_990_000, 10_050_000, 10_120_000, 10_300_000, 10_280_000,
                10_420_000, 10_500_000, 10_610_000, 10_580_000, 10_700_000, 10_801_031],
        budget: .init(month: DayKey.today().monthKey.string, planTotalCents: 362_500, spentCents: 221_229,
                      billsDueCents: 22_300, freeToSpendCents: 118_900, status: "close"),
        upcoming: [
            .init(id: "1", day: DayKey.today().adding(days: 2).raw, title: "Lakeview Electric", cents: 7_750, kind: "bill"),
            .init(id: "2", day: DayKey.today().adding(days: 3).raw, title: "CloudNote", cents: 499, kind: "bill"),
            .init(id: "3", day: DayKey.today().adding(days: 5).raw, title: "Paycheck", cents: 312_540, kind: "income"),
        ])
}
