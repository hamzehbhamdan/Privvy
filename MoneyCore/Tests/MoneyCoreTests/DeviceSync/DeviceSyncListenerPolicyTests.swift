import Foundation
import Network
import Synchronization
import Testing
@testable import MoneyCore

/// `DeviceSyncListenerPolicy`: when the Mac's Nearby listener is started, left alone or started again, and how its
/// failures back off. Plain values and explicit times, except `startingAStaleListenerAgainInPlaceIsSafe`, which starts
/// a real listener on loopback (never the local network) to show that the restart the policy asks for is safe.
@Suite(.timeLimit(.minutes(1))) struct DeviceSyncListenerPolicyTests {
    typealias Policy = DeviceSyncListenerPolicy
    typealias Retry = DeviceSyncListenerPolicy.Retry

    let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    /// A listener whose start returned at `time` and runs.
    func running(at time: Date? = nil) -> Policy {
        var p = Policy()
        p.startBegins()
        _ = p.startReturned(now: time ?? t0)
        return p
    }

    // MARK: Healthy, stale, failed

    /// However often a cycle asks (activation, Sync now, the Mac's scheduled sync, a retry already waiting), and
    /// whatever the network does that isn't a change, a running listener with no wake or change since it started is
    /// left alone: a restart would drop an exchange under way.
    @Test func aHealthyListenerIsNeverRestarted() {
        var p = running(at: t0)
        #expect(p.isRunning && !p.isStale && !p.isStarting)
        for _ in 0..<100 { #expect(p.action(hasListener: true, samePairing: true) == .keep) }

        #expect(p.pathChanged(usable: true, now: t0) == .ignore)
        #expect(p.pathChanged(usable: true, now: t0.addingTimeInterval(120)) == .ignore)
        #expect(p.pathChanged(usable: true, now: t0.addingTimeInterval(3600)) == .ignore)
        // A failure report with no listener (one stopped on its way out) isn't this one's.
        #expect(p.failedAfterReady(hasListener: false) == nil)
        #expect(p.action(hasListener: true, samePairing: true) == .keep)
        #expect(p.failures == 0)
    }

    /// No listener yet, or one for another pairing (a new QR code): stopped, and a new one made.
    @Test func noListenerOrAnotherPairingIsReplaced() {
        #expect(Policy().action(hasListener: false, samePairing: false) == .replace)
        let p = running()
        #expect(p.action(hasListener: true, samePairing: false) == .replace)
        #expect(p.action(hasListener: false, samePairing: false) == .replace)
        #expect(p.action(hasListener: false, samePairing: true) == .replace)
    }

    /// The same pairing's listener that isn't running (a start threw, it failed after it was ready, it was stopped) or
    /// is stale (a wake, a network change) is started again in place.
    @Test func aListenerThatIsntHealthyIsStartedAgainInPlace() {
        var threw = Policy()
        threw.startBegins()
        _ = threw.startThrew()
        #expect(threw.action(hasListener: true, samePairing: true) == .start)

        var failed = running()
        _ = failed.failedAfterReady(hasListener: true)
        #expect(failed.action(hasListener: true, samePairing: true) == .start)

        var stopped = running()
        stopped.stopped()
        #expect(!stopped.isRunning)
        #expect(stopped.action(hasListener: true, samePairing: true) == .start)

        var stale = running()
        stale.needsRestart()
        #expect(stale.isRunning && stale.isStale)
        #expect(stale.action(hasListener: true, samePairing: true) == .start)

        var starting = running()
        starting.startBegins()
        #expect(starting.isStarting && !starting.isRunning && !starting.isStale)
        #expect(starting.action(hasListener: true, samePairing: true) == .start)
    }

    // MARK: Backoff

    /// Failed starts are tried again after 5 s, 30 s, 2 min, then every 10 min, never given up on. A start that works
    /// starts the backoff over.
    @Test func failedStartsBackOffAndAreNeverGivenUp() {
        var p = Policy()
        var waits: [TimeInterval] = []
        for attempt in 1...7 {
            p.startBegins()
            let retry = p.startThrew()
            #expect(retry.attempt == attempt)
            #expect(p.failures == attempt)
            #expect(!p.isStarting && !p.isRunning)
            waits.append(retry.after)
        }
        #expect(waits == [5, 30, 120, 600, 600, 600, 600])

        p.startBegins()
        #expect(p.startReturned(now: t0) == .running)
        #expect(p.failures == 0)
        #expect(p.failedAfterReady(hasListener: true) == Retry(attempt: 1, after: 5))

        // Failures of every kind share the one backoff.
        p.startBegins()
        #expect(p.startThrew() == Retry(attempt: 2, after: 30))
        p.startBegins()
        #expect(p.failedAfterReady(hasListener: true) == nil)
        #expect(p.startReturned(now: t0) == .retry(Retry(attempt: 3, after: 120)))
        p.startBegins()
        #expect(p.startThrew() == Retry(attempt: 4, after: 600))
    }

    /// The listener reports a failure (maybe more than one) while a start is under way: none is counted then; the start
    /// counts one when it returns, so a failure isn't counted twice and the backoff doesn't skip a step.
    @Test func aFailureDuringAStartIsCountedOnceWhenTheStartReturns() {
        var p = running(at: t0)
        #expect(p.failedAfterReady(hasListener: true) == Retry(attempt: 1, after: 5))

        p.startBegins()
        for _ in 0..<3 { #expect(p.failedAfterReady(hasListener: true) == nil) }
        #expect(p.failures == 1)
        #expect(p.isStarting)
        #expect(p.startReturned(now: t0.addingTimeInterval(10)) == .retry(Retry(attempt: 2, after: 30)))
        #expect(p.failures == 2)
        #expect(!p.isRunning && !p.isStarting)
        #expect(p.action(hasListener: true, samePairing: true) == .start)
        // The start did return: it counts as one for the minute network changes wait.
        #expect(p.startedAt == t0.addingTimeInterval(10))
        // Nothing lingers: the next start that works runs, with the backoff over.
        p.startBegins()
        #expect(p.startReturned(now: t0.addingTimeInterval(40)) == .running)
        #expect(p.failures == 0)
        #expect(p.action(hasListener: true, samePairing: true) == .keep)

        // A start that throws counts one, however many were reported during it, and doesn't move `startedAt`.
        var q = Policy()
        q.startBegins()
        #expect(q.failedAfterReady(hasListener: true) == nil)
        #expect(q.failedAfterReady(hasListener: true) == nil)
        #expect(q.startThrew() == Retry(attempt: 1, after: 5))
        #expect(q.failures == 1)
        #expect(q.startedAt == nil)
        // A late report once the start is over, with nothing running, isn't another failure.
        #expect(q.failedAfterReady(hasListener: true) == nil)
        #expect(q.failures == 1)
    }

    /// A running listener that fails (it reports this itself, once) is counted once; a second report, or one with no
    /// listener, isn't another failure.
    @Test func aFailureAfterReadyIsCountedOnce() {
        var p = running()
        #expect(p.failedAfterReady(hasListener: true) == Retry(attempt: 1, after: 5))
        #expect(!p.isRunning)
        #expect(p.failedAfterReady(hasListener: true) == nil)
        #expect(p.failures == 1)

        var q = running()
        q.stopped()
        #expect(q.failedAfterReady(hasListener: false) == nil)
        #expect(q.failures == 0)
    }

    /// Stopping the listener (a new pairing, another mode, the demo) keeps the failures; turning sync off starts the
    /// backoff over.
    @Test func stoppingKeepsTheBackoffAndTurningOffStartsItOver() {
        var p = Policy()
        for _ in 1...2 {
            p.startBegins()
            _ = p.startThrew()
        }
        p.stopped()
        #expect(p.failures == 2)
        p.startBegins()
        #expect(p.startThrew() == Retry(attempt: 3, after: 120))

        p.resetFailures()
        #expect(p.failures == 0)
        p.startBegins()
        #expect(p.startThrew() == Retry(attempt: 1, after: 5))
    }

    // MARK: Wakes and network changes

    /// A wake restarts the listener at once, even within a minute of its start (only network changes wait for the
    /// minute), and starts the backoff over so a listener that was backing off is tried right away.
    @Test func aWakeRestartsAtOnceAndStartsTheBackoffOver() {
        var p = running(at: t0)
        p.needsRestart()
        #expect(p.isStale)
        #expect(p.action(hasListener: true, samePairing: true) == .start)
        p.startBegins()
        #expect(!p.isStale)
        #expect(p.startReturned(now: t0.addingTimeInterval(5)) == .running)
        #expect(p.action(hasListener: true, samePairing: true) == .keep)

        var q = Policy()
        for _ in 1...3 {
            q.startBegins()
            _ = q.startThrew()
        }
        #expect(q.failures == 3)
        q.needsRestart()
        #expect(q.failures == 0)
        #expect(q.action(hasListener: true, samePairing: true) == .start)
        q.startBegins()
        #expect(q.startThrew() == Retry(attempt: 1, after: 5))
    }

    /// The first report is how things are at launch. A change restarts the listener at once if it started a minute ago
    /// or more; sooner, once the minute is up. A listener that never started restarts at once.
    @Test func networkChangesRestartAtMostOnceAMinute() {
        func at(_ s: TimeInterval) -> Date { t0.addingTimeInterval(s) }
        var p = running(at: t0)
        #expect(p.pathChanged(usable: true, now: at(0)) == .ignore)
        #expect(p.pathChanged(usable: false, now: at(10)) == .restartAfter(50))
        // Back again 5 s later: still within the minute, so the restart waits for the rest of it.
        #expect(p.pathChanged(usable: true, now: at(15)) == .restartAfter(45))
        #expect(p.pathChanged(usable: false, now: at(60)) == .restartNow)
        #expect(p.pathChanged(usable: true, now: at(75)) == .restartNow)
        // Once restarted, the minute counts from that start.
        p.needsRestart()
        p.startBegins()
        _ = p.startReturned(now: at(80))
        #expect(p.pathChanged(usable: false, now: at(110)) == .restartAfter(30))

        var never = Policy()
        #expect(never.pathChanged(usable: false, now: at(0)) == .ignore)
        #expect(never.pathChanged(usable: true, now: at(1)) == .restartNow)

        // A start that threw isn't a start for the minute.
        var threw = Policy()
        threw.startBegins()
        _ = threw.startThrew()
        #expect(threw.pathChanged(usable: true, now: at(0)) == .ignore)
        #expect(threw.pathChanged(usable: false, now: at(1)) == .restartNow)
    }

    /// Only whether a network the phone could reach is up counts. A VPN tunnel (utun, `.other`) connecting and
    /// disconnecting is never a change, and a tunnel left up with no network isn't a network.
    @Test func aVPNOnlyPathChangeIsIgnored() {
        func usable(_ status: NWPath.Status, _ interfaces: [NWInterface.InterfaceType]) -> Bool {
            Policy.isUsable(status, interfaces: interfaces)
        }
        #expect(usable(.satisfied, [.wifi]))
        #expect(usable(.satisfied, [.wiredEthernet]))
        #expect(usable(.satisfied, [.cellular]))
        #expect(usable(.satisfied, [.wifi, .other]))
        #expect(usable(.satisfied, [.loopback, .other, .wiredEthernet]))
        #expect(!usable(.satisfied, [.other]))
        #expect(!usable(.satisfied, [.loopback]))
        #expect(!usable(.satisfied, [.loopback, .other]))
        #expect(!usable(.satisfied, []))
        #expect(!usable(.unsatisfied, [.wifi]))
        #expect(!usable(.requiresConnection, [.wifi]))

        var p = running(at: t0)
        var now = t0
        #expect(p.pathChanged(usable: usable(.satisfied, [.wifi]), now: now) == .ignore)
        for i in 0..<20 {
            now = now.addingTimeInterval(300)
            let interfaces: [NWInterface.InterfaceType] = i.isMultiple(of: 2) ? [.wifi, .other] : [.wifi]
            #expect(p.pathChanged(usable: usable(.satisfied, interfaces), now: now) == .ignore, "VPN change \(i)")
        }
        #expect(p.action(hasListener: true, samePairing: true) == .keep)

        // The network going is a change; a VPN tunnel left up after it isn't the network coming back; the network is.
        #expect(p.pathChanged(usable: usable(.unsatisfied, []), now: now.addingTimeInterval(300)) == .restartNow)
        #expect(p.pathChanged(usable: usable(.satisfied, [.other]), now: now.addingTimeInterval(600)) == .ignore)
        #expect(p.pathChanged(usable: usable(.satisfied, [.wifi, .other]), now: now.addingTimeInterval(900))
                == .restartNow)
    }

    // MARK: Random events

    /// Random starts (with failure reports during them, then returning or throwing), failures after ready, stops,
    /// wakes, network changes and turn-offs, checked against a plain count kept alongside: each start counts at most
    /// one failure however many are reported during it, every retry waits the backoff's step for its attempt, and the
    /// listener is left alone exactly when it's running and not stale.
    @Test(arguments: DeviceSyncSimulationTests.seeds(200, salt: 0x115_7E4))
    func randomEventsCountEachFailureOnce(seed: UInt64) {
        var rng = SplitMix64(seed: seed)
        var p = Policy()
        var failures = 0
        var now = t0
        var lastUsable: Bool?
        let schedule = DeviceSyncBackoff.listenerSchedule
        for step in 1...60 {
            let where_ = Comment(rawValue: "seed \(seed), step \(step)")
            func expectRetry(_ r: Retry) {
                failures += 1
                #expect(r.attempt == failures, where_)
                #expect(r.after == schedule[min(failures, schedule.count) - 1], where_)
            }
            now = now.addingTimeInterval(Double(Int.random(in: 0...90, using: &rng)))
            switch Int.random(in: 0..<7, using: &rng) {
            case 0, 1:
                let before = p.failures
                p.startBegins()
                let reports = Int.random(in: 0...3, using: &rng)
                for _ in 0..<reports { #expect(p.failedAfterReady(hasListener: true) == nil, where_) }
                if Bool.random(using: &rng) {
                    switch p.startReturned(now: now) {
                    case .running:
                        #expect(reports == 0, where_)
                        failures = 0
                    case .retry(let r):
                        #expect(reports > 0, where_)
                        expectRetry(r)
                    }
                } else {
                    expectRetry(p.startThrew())
                }
                #expect(p.failures <= before + 1 || p.failures == 0, where_)
            case 2:
                let wasRunning = p.isRunning
                let has = Int.random(in: 0..<4, using: &rng) > 0
                if let r = p.failedAfterReady(hasListener: has) {
                    #expect(wasRunning && has, where_)
                    expectRetry(r)
                } else {
                    #expect(!wasRunning || !has, where_)
                }
            case 3:
                p.stopped()
            case 4:
                p.needsRestart()
                failures = 0
            case 5:
                let usable = Bool.random(using: &rng)
                let change = p.pathChanged(usable: usable, now: now)
                let since = now.timeIntervalSince(p.startedAt ?? .distantPast)
                switch change {
                case .ignore: #expect(lastUsable == nil || lastUsable == usable, where_)
                case .restartNow: #expect(lastUsable != nil && lastUsable != usable && since >= 60, where_)
                case .restartAfter(let wait):
                    #expect(lastUsable != nil && lastUsable != usable && since < 60, where_)
                    #expect(wait > 0 && wait <= 60 && abs(wait - (60 - since)) < 0.001, where_)
                }
                lastUsable = usable
            default:
                p.resetFailures()
                failures = 0
            }
            #expect(p.failures == failures, where_)
            #expect(!(p.isRunning && p.isStarting), where_)
            let healthy = p.isRunning && !p.isStale
            #expect((p.action(hasListener: true, samePairing: true) == .keep) == healthy, where_)
            #expect(p.action(hasListener: true, samePairing: false) == .replace, where_)
        }
    }

    // MARK: Starting again in place (carry from Task 8)

    /// A stale listener (after a wake or a network change) is started again on the same `NearbyListener`, without
    /// `stop()` first (`Action.start`). That's safe: `start()` swaps the running listener for a new one itself, so
    /// afterwards exactly one listener is running, it serves, and the swap isn't reported as a failure (which would
    /// count one and restart it again).
    @Test func startingAStaleListenerAgainInPlaceIsSafe() async throws {
        let pairing = NearbyPairing.generate(macDeviceID: "mac-test")
        let macHello = NearbyHello(deviceID: "mac-test", role: .mac)
        let phoneHello = NearbyHello(deviceID: "phone-test", role: .phone)
        let reports = Reports()
        let listener = NearbyListener(pairing: pairing, hello: macHello, acceptPeer: { _ in true },
                                      outgoing: { Data("mac".utf8) }, onReceive: { _, _ in },
                                      onFailure: { reports.add() })
        defer { listener.stop() }

        var policy = Policy()
        #expect(policy.action(hasListener: false, samePairing: false) == .replace)
        policy.startBegins()
        _ = try await listener.start(advertise: false)
        #expect(policy.startReturned(now: t0) == .running)

        for round in 1...3 {
            policy.needsRestart()
            #expect(policy.action(hasListener: true, samePairing: true) == .start, "round \(round)")
            policy.startBegins()
            let port = try await listener.start(advertise: false)
            #expect(policy.startReturned(now: t0.addingTimeInterval(Double(round))) == .running, "round \(round)")
            #expect(await Self.eventually { listener.liveListenerCount == 1 },
                    "round \(round): \(listener.liveListenerCount) listeners running")
            #expect(listener.currentPort == port, "round \(round)")
            let (hello, _) = try await NearbyClient.exchange(pairing: pairing,
                                                             endpoint: .hostPort(host: "127.0.0.1", port: port),
                                                             hello: phoneHello, outgoing: Data("phone".utf8),
                                                             timeout: .seconds(5))
            #expect(hello == macHello, "round \(round)")
            #expect(reports.count == 0, "round \(round): the swap was reported as a failure")
        }
        #expect(policy.action(hasListener: true, samePairing: true) == .keep)
    }

    static func eventually(within limit: Duration = .seconds(5), _ condition: () -> Bool) async -> Bool {
        let deadline = ContinuousClock.now + limit
        while !condition() {
            guard ContinuousClock.now < deadline else { return false }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return true
    }

    final class Reports: Sendable {
        private let n = Mutex(0)
        func add() { n.withLock { $0 += 1 } }
        var count: Int { n.withLock { $0 } }
    }
}
