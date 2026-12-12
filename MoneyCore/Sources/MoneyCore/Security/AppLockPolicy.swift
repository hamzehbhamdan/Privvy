import Foundation

/// Whether the app lock comes on when the app comes back to the front (spec 11). `AppLock` asks it on every return.
/// The lock is also on at every launch, and the Mac locks at once on sleep, screen lock and Lock Finances; those don't
/// depend on time away, so they aren't decided here.
public enum AppLockPolicy {
    /// How long the app can be away before it locks: five minutes, unless the Mac's "Lock after" sets another.
    public static let defaultTimeout: Duration = .seconds(300)

    /// True when the app was away `timeout` or longer, or when the time away is negative (a clock that can't be
    /// trusted locks). Times are the continuous clock's: it keeps counting while the device sleeps and ignores
    /// wall-clock changes.
    /// - Parameters:
    ///   - backgroundedAt: when the app last left the front, nil if it hasn't since the last return. Nil never locks.
    ///   - now: the continuous clock's time on return.
    public static func shouldLock(backgroundedAt: ContinuousClock.Instant?, now: ContinuousClock.Instant,
                                  timeout: Duration = defaultTimeout) -> Bool {
        guard let backgroundedAt else { return false }
        let away = now - backgroundedAt
        return away >= timeout || away < .zero
    }
}
