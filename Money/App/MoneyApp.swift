import SwiftUI
import MoneyCore

@main
struct MoneyApp: App {
    @State private var lock = AppLock()
    @Environment(\.scenePhase) private var phase

    var body: some Scene {
        WindowGroup {
            ZStack {
                Text("Money \(DayKey.today().iso)")
                if lock.isLocked { LockScreen(lock: lock) }
                if phase != .active && !lock.isLocked { PrivacyCover() }
            }
            .preferredColorScheme(.light)
            .onChange(of: phase) { _, new in
                switch new {
                case .background: lock.didEnterBackground()
                case .active: lock.willEnterForeground()
                default: break
                }
            }
        }
    }
}
