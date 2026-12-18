import Foundation
import MoneyCore
import os
import UserNotifications

private let log = Logger(subsystem: AppIdentity.main.baseID, category: "notify")

/// What the user turned on in Settings → Notifications. Stored in UserDefaults; nothing here is secret.
struct NotificationPrefs: Equatable, Sendable {
    var recap: Bool
    var alerts: Bool
    var kinds: Set<MoneyAlert.Kind>
    var largeChargeCents: Cents
    /// Notifications say only "Open Finances to see it", with no merchant or amount.
    var hideDetails: Bool

    static let recapKey = "notify.recap"
    static let alertsKey = "notify.alerts"
    static let kindsKey = "notify.kinds"
    static let largeKey = "notify.largeCents"
    static let hideKey = "notify.hideDetails"

    static func load(_ d: UserDefaults = AppProfile.defaults) -> NotificationPrefs {
        let kinds = (d.stringArray(forKey: kindsKey) ?? MoneyAlert.Kind.allCases.map(\.rawValue))
            .compactMap(MoneyAlert.Kind.init(rawValue:))
        let large = d.object(forKey: largeKey) as? Int
        return NotificationPrefs(recap: d.bool(forKey: recapKey), alerts: d.bool(forKey: alertsKey), kinds: Set(kinds),
                                 largeChargeCents: large.map { Cents($0) } ?? AlertSettings().largeChargeCents,
                                 hideDetails: d.bool(forKey: hideKey))
    }

    func save(_ d: UserDefaults = AppProfile.defaults) {
        d.set(recap, forKey: Self.recapKey)
        d.set(alerts, forKey: Self.alertsKey)
        d.set(MoneyAlert.Kind.allCases.filter { kinds.contains($0) }.map(\.rawValue), forKey: Self.kindsKey)
        d.set(Int(largeChargeCents), forKey: Self.largeKey)
        d.set(hideDetails, forKey: Self.hideKey)
    }

    var alertSettings: AlertSettings { AlertSettings(kinds: kinds, largeChargeCents: largeChargeCents) }
}

/// Local notifications: a recap every Sunday at 6 PM and heads-ups for large or unusual charges, new subscriptions and
/// price increases. Built on the phone from the same numbers as the screens after each sync; nothing is sent anywhere.
/// Bodies never carry account numbers, and when previews are hidden (the iPhone default while locked) they show
/// only "Open Finances to see it".
enum MoneyNotifier {
    static let recapID = "money.recap"
    static let recapCategory = "money.recap"
    static let alertCategory = "money.alert"
    /// userInfo keys for taps.
    static let tabKey = "tab"
    static let transactionKey = "txn"

    /// Alert ids already shown, with the day they were shown (pruned after 120 days).
    private static let sentKey = "notify.sent"
    /// Alerts look at activity on or after this day: the day alerts were turned on, so nothing old floods in.
    private static let sinceKey = "notify.since"
    /// At most this many alerts per sync; the rest are marked seen.
    static let maxPerRun = 3

    // MARK: Setup

    /// Placeholders for hidden previews. Called once at launch.
    static func registerCategories() {
        let placeholder = "Open Finances to see it"
        UNUserNotificationCenter.current().setNotificationCategories([
            UNNotificationCategory(identifier: recapCategory, actions: [], intentIdentifiers: [],
                                   hiddenPreviewsBodyPlaceholder: placeholder, options: []),
            UNNotificationCategory(identifier: alertCategory, actions: [], intentIdentifiers: [],
                                   hiddenPreviewsBodyPlaceholder: placeholder, options: []),
        ])
    }

    /// Asks for permission when it hasn't been asked yet. True when notifications can be shown. The sync test profile
    /// never asks (the answer would be the real profile's too).
    static func requestPermission() async -> Bool {
        guard !AppProfile.isSyncTest else { return await isAuthorized() }
        let center = UNUserNotificationCenter.current()
        switch await center.notificationSettings().authorizationStatus {
        case .authorized, .provisional, .ephemeral: return true
        case .denied: return false
        case .notDetermined:
            return (try? await center.requestAuthorization(options: [.alert, .sound, .badge])) ?? false
        @unknown default: return false
        }
    }

    static func isAuthorized() async -> Bool {
        switch await UNUserNotificationCenter.current().notificationSettings().authorizationStatus {
        case .authorized, .provisional, .ephemeral: true
        default: false
        }
    }

    /// Starts alerts from today: everything detected now counts as already seen.
    static func startAlerts(insights: Insights, prefs: NotificationPrefs) {
        let d = AppProfile.defaults
        d.set(insights.today.iso, forKey: sinceKey)
        var sent = sentIDs()
        for a in MoneyAlerts.detect(insights, settings: prefs.alertSettings, since: insights.today.adding(days: -14)) {
            sent[a.id] = insights.today.iso
        }
        saveSent(sent)
    }

    /// Removes the scheduled recap and any shown notifications (turning everything off, Delete all data). The sync test
    /// profile leaves them: they're the real profile's.
    static func clear(recap: Bool = true, alerts: Bool = true) {
        guard !AppProfile.isSyncTest else { return }
        let center = UNUserNotificationCenter.current()
        if recap {
            center.removePendingNotificationRequests(withIdentifiers: [recapID])
            center.removeDeliveredNotifications(withIdentifiers: [recapID])
        }
        if alerts {
            Task {
                let ids = await center.deliveredNotifications().map(\.request.identifier).filter { $0 != recapID }
                center.removeDeliveredNotifications(withIdentifiers: ids)
            }
        }
    }

    static func forgetHistory() {
        AppProfile.defaults.removeObject(forKey: sentKey)
        AppProfile.defaults.removeObject(forKey: sinceKey)
    }

    // MARK: After each sync

    /// Reschedules the recap and shows new alerts. Called after the app reloads its numbers and after background syncs.
    /// Never in the sync test profile: its numbers are made up.
    static func update(insights: Insights, prefs: NotificationPrefs, now: Date = Date()) async {
        guard prefs.recap || prefs.alerts, !AppProfile.isSyncTest else { return }
        guard await isAuthorized() else { return }
        if prefs.recap { await scheduleRecap(insights: insights, prefs: prefs, now: now) }
        if prefs.alerts { await deliverAlerts(insights: insights, prefs: prefs) }
    }

    /// The next Sunday 6 PM (today if it's Sunday before 6).
    static func nextRecapDate(after now: Date, calendar: Calendar = .current) -> Date? {
        calendar.nextDate(after: now, matching: DateComponents(hour: 18, minute: 0, weekday: 1), matchingPolicy: .nextTime)
    }

    static func recapContent(insights: Insights, weekEnding end: DayKey, hideDetails: Bool) -> UNMutableNotificationContent {
        let recap = WeeklyRecap.build(insights, weekEnding: end)
        let content = UNMutableNotificationContent()
        content.title = recap.title
        // Fewer than three days of the week synced: a recap would be mostly empty, so just point at the app.
        let thin = recap.throughDay < recap.range.start.adding(days: 2)
        content.body = hideDetails || thin ? "Your weekly recap is ready. Open Finances to see how your week went." : recap.body
        if thin { content.title = "Your week" }
        content.categoryIdentifier = recapCategory
        content.threadIdentifier = recapCategory
        content.userInfo = [tabKey: Tab.home.rawValue]
        content.interruptionLevel = .passive
        return content
    }

    private static func scheduleRecap(insights: Insights, prefs: NotificationPrefs, now: Date) async {
        guard let fire = nextRecapDate(after: now) else { return }
        let end = DayKey.today(now: fire)
        let content = recapContent(insights: insights, weekEnding: end, hideDetails: prefs.hideDetails)
        let parts = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute], from: fire)
        let request = UNNotificationRequest(identifier: recapID, content: content,
                                            trigger: UNCalendarNotificationTrigger(dateMatching: parts, repeats: false))
        do {
            try await UNUserNotificationCenter.current().add(request)
        } catch {
            log.error("Recap scheduling failed")
        }
    }

    static func alertContent(_ alert: MoneyAlert, hideDetails: Bool) -> UNMutableNotificationContent {
        let content = UNMutableNotificationContent()
        content.title = alert.title
        content.body = hideDetails ? "Open Finances to see it." : alert.body
        content.categoryIdentifier = alertCategory
        content.threadIdentifier = alertCategory
        var info: [String: String] = [tabKey: Tab.spending.rawValue]
        if let t = alert.transactionID { info[transactionKey] = t }
        content.userInfo = info
        content.sound = .default
        return content
    }

    private static func deliverAlerts(insights: Insights, prefs: NotificationPrefs) async {
        let d = AppProfile.defaults
        let since: DayKey
        if let iso = d.string(forKey: sinceKey), let day = DayKey(iso: iso) {
            // Never older than a week, so a phone that slept for a month doesn't dig up old charges.
            since = max(day, insights.today.adding(days: -7))
        } else {
            // Alerts on but never started (an old install): start now, silently.
            startAlerts(insights: insights, prefs: prefs)
            return
        }
        var sent = sentIDs()
        let fresh = MoneyAlerts.detect(insights, settings: prefs.alertSettings, since: since).filter { sent[$0.id] == nil }
        guard !fresh.isEmpty else { return }
        for alert in fresh.prefix(maxPerRun) {
            let request = UNNotificationRequest(identifier: alert.id,
                                                content: alertContent(alert, hideDetails: prefs.hideDetails), trigger: nil)
            do {
                try await UNUserNotificationCenter.current().add(request)
            } catch {
                log.error("Alert delivery failed")
            }
        }
        for alert in fresh { sent[alert.id] = insights.today.iso }
        saveSent(sent)
    }

    // MARK: Seen ids

    private static func sentIDs() -> [String: String] {
        AppProfile.defaults.dictionary(forKey: sentKey) as? [String: String] ?? [:]
    }

    private static func saveSent(_ sent: [String: String]) {
        let cutoff = DayKey.today().adding(days: -120).iso
        AppProfile.defaults.set(sent.filter { $0.value >= cutoff }, forKey: sentKey)
    }

    #if DEBUG
    /// Simulator testing: `-notifyNow` shows the recap and up to three alerts from the last 30 days (large charges
    /// from $100) a few seconds after launch, demo data included, ignoring what was already shown.
    static func debugFire(insights: Insights, prefs: NotificationPrefs) async {
        guard !AppProfile.isSyncTest, await requestPermission() else { return }
        let center = UNUserNotificationCenter.current()
        let trigger = { UNTimeIntervalNotificationTrigger(timeInterval: 3, repeats: false) }
        let lastSunday = insights.today.adding(days: -insights.today.weekday)
        try? await center.add(UNNotificationRequest(
            identifier: recapID + ".debug",
            content: recapContent(insights: insights, weekEnding: lastSunday, hideDetails: prefs.hideDetails),
            trigger: trigger()))
        // A $100 threshold so demo data has a charge to show.
        var settings = prefs.alertSettings
        settings.largeChargeCents = min(settings.largeChargeCents, 10_000)
        let alerts = MoneyAlerts.detect(insights, settings: settings, since: insights.today.adding(days: -30))
        for (i, a) in alerts.prefix(maxPerRun).enumerated() {
            try? await center.add(UNNotificationRequest(identifier: a.id + ".debug",
                                                        content: alertContent(a, hideDetails: prefs.hideDetails),
                                                        trigger: UNTimeIntervalNotificationTrigger(timeInterval: 4 + Double(i), repeats: false)))
        }
    }
    #endif
}

/// Shows notifications while the app is open and turns a tap into a tab (and, for an alert, the charge).
@MainActor
final class NotificationRouter: NSObject, UNUserNotificationCenterDelegate {
    static let shared = NotificationRouter()
    weak var app: AppModel?

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                            willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        [.banner, .list, .sound]
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                            didReceive response: UNNotificationResponse) async {
        let info = response.notification.request.content.userInfo
        let tab = (info[MoneyNotifier.tabKey] as? String).flatMap(Tab.init(rawValue:)) ?? .home
        let transactionID = info[MoneyNotifier.transactionKey] as? String
        await MainActor.run {
            app?.openRequest = AppModel.OpenRequest(tab: tab, transactionID: transactionID)
        }
    }
}
