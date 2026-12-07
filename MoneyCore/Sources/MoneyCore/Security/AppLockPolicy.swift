import Foundation

/// Pure app-lock decision (spec 11): lock on cold launch and after the app has been in the background too long.
public enum AppLockPolicy {
    public static let defaultTimeout: TimeInterval = 300

    /// - Parameters:
    ///   - lastBackgroundAt: when the app last went to the background, nil if it has not since launch.
    ///   - isFirstLaunch: true for a cold launch of the process.
    public static func shouldLock(lastBackgroundAt: Date?, now: Date, timeout: TimeInterval = defaultTimeout,
                                  isFirstLaunch: Bool) -> Bool {
        if isFirstLaunch { return true }
        guard let last = lastBackgroundAt else { return false }
        let elapsed = now.timeIntervalSince(last)
        // A clock that moved backwards cannot be trusted: lock.
        if elapsed < 0 { return true }
        return elapsed >= timeout
    }
}
