import AppIntents
import Combine
import MoneyCore
import SwiftUI
import UserNotifications

@main
struct FinancesApp: App {
    @State private var app: AppModel
    @State private var lock: AppLock
    @State private var router = MacRouter()

    init() {
        // One Finances per profile: a second copy quits here, before the store opens or anything starts.
        guard CLIInstanceLock.take() else { exit(0) }
        let model = AppModel()
        _app = State(initialValue: model)
        let lock = AppLock()
        _lock = State(initialValue: lock)
        // The command-line tool's settings set the window's away time, and a Touch ID in the window starts the CLI's
        // unlock clock too: one Touch ID, both clocks.
        CLIAccess.shared.attach(lock: lock)
        lock.onAuthenticated = { CLIAccess.shared.recordWindowUnlock() }
        // The `finances` command-line tool's socket, in every build and both profiles; it needs the model and the lock.
        // It listens even while command-line access is off, and Finances launches whether or not it could start.
        CLIServer.start(app: model, lock: lock)
        // Siri and Shortcuts answer from the same model the window uses (real data, or the demo while it's on).
        AppDependencyManager.shared.add(dependency: model)
        NotificationRouter.shared.app = model
        UNUserNotificationCenter.current().delegate = NotificationRouter.shared
        MoneyNotifier.registerCategories()
    }

    var body: some Scene {
        // One window: closing it keeps Finances running so it can sync and notify; the Dock icon brings it back.
        Window("Finances", id: "main") {
            MacRootView()
                .environment(app)
                .environment(lock)
                .environment(router)
                // Settings the screens keep (`@AppStorage`) go where the app's others do: the test profile has its own.
                .defaultAppStorage(AppProfile.defaults)
                .preferredColorScheme(.light)
                // Left open overnight, or a background refresh couldn't rebuild the numbers: they're rebuilt when
                // Finances comes to the front, as on the iPhone, and at midnight, since a Mac window often stays in front.
                .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                    Task { await app.refreshIfOutOfDate() }
                }
                .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged).receive(on: DispatchQueue.main)) { _ in
                    Task { await app.refreshIfOutOfDate() }
                }
                .task {
                    #if DEBUG
                    MacDebug.applyWindowSize()
                    #endif
                    MacLockMonitor.install(lock: lock)
                    // The sync test profile (Debug, `-syncTestStore`) never refreshes on a schedule.
                    if !AppProfile.isSyncTest { MacSync.start(app: app) }
                    await app.start()
                    #if DEBUG
                    await MacDebug.runOllamaChecks(app: app)
                    #endif
                }
        }
        .defaultSize(width: 1320, height: 860)
        .windowToolbarStyle(.unified)
        .commands { MacCommands(app: app, lock: lock, router: router) }

        Settings {
            MacSettingsView()
                .environment(app)
                .environment(lock)
                .defaultAppStorage(AppProfile.defaults)
                .preferredColorScheme(.light)
        }
    }
}
