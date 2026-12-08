import AppKit
import SwiftUI

/// The Mac's version of the iPhone lock rules (spec 11): locked at launch, right away when the Mac sleeps or its
/// screen locks, and after 5 minutes with Finances not the active app.
@MainActor
enum MacLockMonitor {
    private static var installed = false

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
        center.addObserver(forName: NSApplication.didResignActiveNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { lock.didEnterBackground() }
        }
        center.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { lock.willEnterForeground() }
        }
    }
}
