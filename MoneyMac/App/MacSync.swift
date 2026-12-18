import Foundation
import MoneyCore

/// The Mac stays running, so instead of the iPhone's light background task it runs the normal full sync every few
/// hours while Finances is open, when macOS says it's a good time (on power, not busy). With device sync on it syncs
/// with the iPhone instead (DeviceSync), which owns the banks.
@MainActor
enum MacSync {
    private static var scheduler: NSBackgroundActivityScheduler?

    static func start(app: AppModel) {
        guard scheduler == nil else { return }
        let s = NSBackgroundActivityScheduler(identifier: AppIdentity.main.named("mac.sync"))
        s.repeats = true
        s.interval = 4 * 3600
        s.tolerance = 3600
        s.qualityOfService = .utility
        s.schedule { done in
            Task { @MainActor in
                if app.deviceSync.isOn {
                    // With device sync on, the banks come from the iPhone: sync with it (never in a demo), never Plaid.
                    await app.deviceSync.syncNow()
                } else if app.hasLinkedItems && !app.isDemo && !app.isSyncing {
                    await app.refresh()
                }
                done(.finished)
            }
        }
        scheduler = s
    }
}
