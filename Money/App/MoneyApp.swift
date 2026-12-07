import MoneyCore
import SwiftUI

@main
struct MoneyApp: App {
    @State private var app = AppModel()
    @State private var lock = AppLock()
    @Environment(\.scenePhase) private var phase

    init() {
        BackgroundSync.register { deadline in await AppModel.backgroundSync(deadline: deadline) }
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
                if lock.isLocked { LockScreen(lock: lock) }
                if phase != .active && !lock.isLocked { PrivacyCover() }
            }
            .environment(app)
            .environment(lock)
            .preferredColorScheme(.light)
            .task { await app.start() }
            .onChange(of: phase) { _, new in
                switch new {
                case .background:
                    lock.didEnterBackground()
                    BackgroundSync.schedule()
                case .active:
                    lock.willEnterForeground()
                default: break
                }
            }
        }
    }
}
