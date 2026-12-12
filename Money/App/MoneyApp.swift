import AppIntents
import MoneyCore
import SwiftUI
import UserNotifications

@main
struct MoneyApp: App {
    @State private var app: AppModel
    @State private var lock = AppLock()
    @Environment(\.scenePhase) private var phase

    init() {
        let model = AppModel()
        _app = State(initialValue: model)
        // Siri and Shortcuts answer from the same model the screens use (real data, or the demo while it's on).
        AppDependencyManager.shared.add(dependency: model)
        // The sync test profile (Debug, `-syncTestStore`) never refreshes banks in the background.
        if !AppProfile.isSyncTest {
            BackgroundSync.register { deadline in await AppModel.backgroundSync(deadline: deadline, app: model) }
        }
        // Before launch finishes, so a tap on a notification that launched the app isn't missed.
        NotificationRouter.shared.app = model
        UNUserNotificationCenter.current().delegate = NotificationRouter.shared
        MoneyNotifier.registerCategories()
    }

    var body: some Scene {
        WindowGroup {
            ZStack {
                switch app.phase {
                case .starting:
                    Theme.page.ignoresSafeArea().overlay(ProgressView())
                case .ready:
                    RootView()
                case .failed(let message):
                    Theme.page.ignoresSafeArea().overlay(Text(message).padding().multilineTextAlignment(.center))
                }
            }
            // The lock and privacy cover live in their own window above every sheet and alert.
            .background(ShieldWindowInstaller(lock: lock))
            .environment(app)
            .environment(lock)
            // Settings the screens keep (`@AppStorage`) go where the app's others do: the test profile has its own.
            .defaultAppStorage(AppProfile.defaults)
            .preferredColorScheme(.light)
            .task { await app.start() }
            .onChange(of: phase) { _, new in
                lock.isCovered = new != .active
                switch new {
                case .background:
                    lock.didEnterBackground()
                    if !AppProfile.isSyncTest { BackgroundSync.schedule() }
                case .active:
                    lock.willEnterForeground()
                    // Left open overnight, or a background refresh couldn't rebuild the numbers: they're rebuilt now.
                    Task { await app.refreshIfOutOfDate() }
                default: break
                }
            }
        }
    }
}
