import Foundation
import Network

/// When the Mac's Nearby listener is started, left alone or started again, and how its failures back off. The
/// controller holds the listener and the timers; this decides.
///
/// - A healthy listener (running, and no wake or network change since it started) is never restarted: a restart drops
///   an exchange under way.
/// - A failed start, or a failure after it was ready, is tried again after 5 s, 30 s, 2 min, then every 10 min, never
///   given up on (`DeviceSyncBackoff.listenerDelay`). A success, a wake or a network change starts the backoff over.
/// - A failure the listener reports while a start is under way is counted once, when that start returns.
/// - A wake makes it stale at once. A network change does too, but not within a minute of the last start (each
///   restart drops connections): a change sooner waits for the minute to be up. Only whether a network the phone could
///   reach is up counts: a VPN tunnel coming or going isn't a change.
public struct DeviceSyncListenerPolicy: Equatable, Sendable {
    /// Network changes restart the listener at most once in this long.
    public static let restartSpacing: TimeInterval = 60

    public enum Action: Equatable, Sendable {
        /// Healthy: left alone.
        case keep
        /// The same pairing's listener isn't running, failed, or is stale: started again, in place.
        /// `NearbyListener.start()` replaces the listener running (and drops its connections) itself, so the old one
        /// isn't stopped first.
        case start
        /// None yet, or one for another pairing: that one is stopped, and a new one made and started.
        case replace
    }

    /// A failure counted: start again after `after` seconds. `attempt` is the failures in a row, this one included.
    public struct Retry: Equatable, Sendable {
        public let attempt: Int
        public let after: TimeInterval
    }

    public enum StartResult: Equatable, Sendable {
        case running
        /// It failed while it was starting: counted once, here.
        case retry(Retry)
    }

    public enum PathChange: Equatable, Sendable {
        /// The first report, the same as the last, or only a VPN tunnel changing.
        case ignore
        case restartNow
        /// Within a minute of the last start: restart once this many seconds have passed.
        case restartAfter(TimeInterval)
    }

    public private(set) var isRunning = false
    /// A wake or a network change since it started: it's started afresh on the next cycle.
    public private(set) var isStale = false
    /// A start is under way.
    public private(set) var isStarting = false
    /// Failures in a row, for the backoff.
    public private(set) var failures = 0
    /// When the last start returned without throwing.
    public private(set) var startedAt: Date?
    /// The listener reported a failure during the start under way.
    private var failedWhileStarting = false
    /// Whether a network the phone could reach was up, as last reported. Nil before the first report.
    private var lastPathUsable: Bool?

    public init() {}

    /// What to do with the listener there is, for the pairing saved now.
    public func action(hasListener: Bool, samePairing: Bool) -> Action {
        guard hasListener, samePairing else { return .replace }
        return isRunning && !isStale ? .keep : .start
    }

    // MARK: Starts

    public mutating func startBegins() {
        isStale = false
        isRunning = false
        isStarting = true
        failedWhileStarting = false
    }

    /// `start()` returned. It's running, unless it reported a failure meanwhile: then that one failure counts now.
    public mutating func startReturned(now: Date) -> StartResult {
        isStarting = false
        startedAt = now
        if failedWhileStarting {
            failedWhileStarting = false
            return .retry(countFailure())
        }
        isRunning = true
        failures = 0
        return .running
    }

    /// `start()` threw: one failure, however many the listener reported during it.
    public mutating func startThrew() -> Retry {
        isStarting = false
        failedWhileStarting = false
        return countFailure()
    }

    // MARK: Failures and stops

    /// The listener reported that it failed after it was ready (`NearbyListener`'s `onFailure`). Counted and tried
    /// again if it was running; during a start, left for that start to count; otherwise (already counted, stopped,
    /// no listener) nothing.
    public mutating func failedAfterReady(hasListener: Bool) -> Retry? {
        guard hasListener else { return nil }
        if isStarting {
            failedWhileStarting = true
            return nil
        }
        guard isRunning else { return nil }
        isRunning = false
        return countFailure()
    }

    /// The listener was stopped (a new pairing, another mode, sync off, the demo). Its failures still count.
    public mutating func stopped() {
        isRunning = false
    }

    /// Sync turned off: the backoff starts over.
    public mutating func resetFailures() {
        failures = 0
    }

    // MARK: Wakes and network changes

    /// A wake, or a network change once its minute is up: the listener may be advertising on an interface that's gone,
    /// so it's started afresh on the next cycle, at once (the backoff starts over).
    public mutating func needsRestart() {
        isStale = true
        failures = 0
    }

    /// The network as `NWPathMonitor` reports it now (`isUsable`). Ignored the first time and when it's the same as
    /// last time; otherwise the listener restarts, at once if it started a minute ago or more, or once the minute is up.
    public mutating func pathChanged(usable: Bool, now: Date) -> PathChange {
        defer { lastPathUsable = usable }
        guard let last = lastPathUsable, last != usable else { return .ignore }
        let since = now.timeIntervalSince(startedAt ?? .distantPast)
        guard since < Self.restartSpacing else { return .restartNow }
        return .restartAfter(Self.restartSpacing - since)
    }

    /// Whether a network the phone could reach is up. A VPN tunnel (utun, `.other`) and loopback don't count, so one
    /// coming or going isn't a change.
    public static func isUsable(_ status: NWPath.Status, interfaces: [NWInterface.InterfaceType]) -> Bool {
        status == .satisfied && interfaces.contains { $0 != .loopback && $0 != .other }
    }

    private mutating func countFailure() -> Retry {
        failures += 1
        return Retry(attempt: failures, after: DeviceSyncBackoff.listenerDelay(afterFailures: failures))
    }
}
