import AppKit
import SwiftUI

/// The Mac's version of the iPhone lock rules (spec 11): locked at launch, right away when the Mac sleeps or its
/// screen locks, and after 5 minutes with Finances not the active app.
@MainActor
enum MacLockMonitor {
    private static var installed = false
    /// Locks the window 5 minutes after Finances stops being the active app.
    private static var awayTimer: Task<Void, Never>?

    static func install(lock: AppLock) {
        guard !installed else { return }
        installed = true
        let workspace = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.willSleepNotification, NSWorkspace.screensDidSleepNotification,
                     NSWorkspace.sessionDidResignActiveNotification] {
            workspace.addObserver(forName: name, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { lock.lockNow() }
            }
        }
        DistributedNotificationCenter.default().addObserver(forName: .init("com.apple.screenIsLocked"), object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { lock.lockNow() }
        }
        let center = NotificationCenter.default
        // A Mac window stays on screen while you use other apps, so waiting until you come back (as the iPhone does)
        // would leave the numbers showing behind them. The window locks itself once the 5 minutes are up.
        center.addObserver(forName: NSApplication.didResignActiveNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated {
                lock.didEnterBackground()
                awayTimer?.cancel()
                awayTimer = Task { @MainActor in
                    guard (try? await Task.sleep(for: lock.timeout)) != nil, !NSApplication.shared.isActive else { return }
                    lock.lockNow()
                }
            }
        }
        center.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated {
                awayTimer?.cancel()
                awayTimer = nil
                // Still checked on return, in case the timer was held back while the Mac was busy or asleep.
                lock.willEnterForeground()
            }
        }
    }
}
