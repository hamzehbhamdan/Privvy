import Foundation
import MoneyCore
import Network
import os
#if os(macOS)
import AppKit
#endif

private let log = Logger(subsystem: "com.example.money", category: "devicesync")

/// Nearby: the Mac listens (Bonjour, keyed by the QR code's pairing); the iPhone connects and the two swap bundles.
extension DeviceSyncController {
    // MARK: iPhone

    /// Connects to the paired Mac and swaps bundles. A local change only connects when the Mac lacks something;
    /// launch, activation and Sync now always do, to fetch the Mac's changes.
    func exchangeWithMac(_ work: DeviceSyncWork) async {
        // Nil may mean the Keychain is locked, not unpaired: never make or replace a pairing here.
        guard let pairing = pairings.load() else { return }
        setPaired(true)
        guard let (snapshot, seq) = takeSnapshot(), let built = await build(snapshot, seq: seq) else { return }
        guard work.anyExchange || peerView.needsSend(built.bundle) else { return }
        let endpoint = NWEndpoint.service(name: pairing.serviceName, type: Self.serviceType, domain: "local.", interface: nil)
        let hello = NearbyHello(deviceID: built.state.deviceID, role: .phone)
        do {
            let (macHello, data) = try await NearbyClient.exchange(pairing: pairing, endpoint: endpoint, hello: hello,
                                                                   outgoing: built.data, timeout: nearbyTimeout)
            peerView.sent(built.bundle)
            cycles.resetRetries()
            clearProblem()
            if case .bundle(let bundle) = await decode(data), bundle.deviceID == macHello.deviceID, bundle.role == .mac {
                inbox.append(Inbound(bundle: bundle, waiter: nil))
            }
        } catch {
            exchangeFailed(error, userStarted: work.userStarted)
        }
    }

    /// Runs in the cycle that tried: the queue decides whether it counts and when it's tried again
    /// (`DeviceSyncCycleQueue.exchangeFailed`); this says so in the log and, for Sync now, in words.
    func exchangeFailed(_ error: Error, userStarted: Bool) {
        let code = Self.code(error)
        let otherVersion = if case DeviceSyncError.unsupportedVersion = error { true } else { false }
        switch cycles.exchangeFailed(counts: !otherVersion) {
        case .cutShort:
            // Stopped by a background deadline: not a failure, and nothing to back off from.
            log.notice("nearby exchange stopped at the background deadline")
        case .permanent:
            log.error("nearby exchange refused: other version")
            setProblem("Update Finances on your iPhone and Mac so they can sync.")
        case .counted(let attempt, _):
            log.notice("nearby exchange failed, code \(code, privacy: .public), attempt \(attempt, privacy: .public)")
            // Sync now: say what went wrong: the Mac wasn't found, or it was there and didn't answer (a pairing code it
            // has since replaced). A network failure the Nearby client didn't name is the Mac not found.
            if userStarted {
                setProblem(Self.sentence(for: error is DeviceSyncError ? error : DeviceSyncError.connectionFailed,
                                         during: .syncing))
            }
        }
    }

    // MARK: Mac

    /// Starts the listener if it isn't running, failed, or a wake or network change made it stale. A healthy one is
    /// left alone (restarting drops an exchange under way). Runs inside a cycle, so starts and restarts happen one at
    /// a time. A failed start is tried again with backoff, never given up on. (`DeviceSyncListenerPolicy` decides.)
    func ensureListener() async {
        guard role == .mac, mode == .nearby, canRun, let state else { return }
        guard let pairing = pairings.load() else { return }
        setPaired(true)
        switch listenerPolicy.action(hasListener: listener != nil, samePairing: listenerPairing == pairing) {
        case .keep:
            return
        case .replace:
            stopListener()
            listener = makeListener(pairing, deviceID: state.deviceID)
            listenerPairing = pairing
        case .start:
            // Started again in place: `start()` replaces the listener running, and drops its connections, itself.
            break
        }
        guard let current = listener else { return }
        listenerPolicy.startBegins()
        do {
            _ = try await current.start()
            switch listenerPolicy.startReturned(now: Date()) {
            case .running:
                listenerRetry?.cancel()
            case .retry(let retry):
                // It failed again before this start was taken in: one failure, counted here.
                let attempt = retry.attempt
                log.notice("nearby listener failed as it started, attempt \(attempt, privacy: .public)")
                scheduleListenerRetry(after: retry.after)
            }
        } catch {
            let retry = listenerPolicy.startThrew()
            let code = Self.code(error), attempt = retry.attempt
            log.error("nearby listener not started, code \(code, privacy: .public), attempt \(attempt, privacy: .public)")
            scheduleListenerRetry(after: retry.after)
        }
    }

    private func scheduleListenerRetry(after delay: TimeInterval) {
        listenerRetry?.cancel()
        listenerRetry = Task { [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled else { return }
            self?.request { $0.exchange = true }
        }
    }

    /// The running listener failed after it was ready (it reports this itself): started again, after a short wait.
    /// During a start, the start counts it (once) when it returns.
    private func listenerFailed() {
        guard let retry = listenerPolicy.failedAfterReady(hasListener: listener != nil) else { return }
        let attempt = retry.attempt
        log.notice("nearby listener failed, attempt \(attempt, privacy: .public)")
        scheduleListenerRetry(after: retry.after)
    }

    /// After a wake or a network change the listener may be advertising on an interface that's gone: it's started
    /// afresh now, in a cycle.
    func listenerNeedsRestart() {
        guard role == .mac, mode == .nearby, !paused, let app, !app.isDemo else { return }
        pathRestart?.cancel()
        listenerPolicy.needsRestart()
        listenerRetry?.cancel()
        request { $0.exchange = true }
    }

    #if os(macOS)
    /// Wake from sleep and network changes restart the listener.
    func installListenerObservers() {
        observers.append(NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification,
                                                                           object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.listenerNeedsRestart() }
        })
        let monitor = NWPathMonitor()
        monitor.pathUpdateHandler = { [weak self] path in
            // Only whether a network the phone could reach is up: VPN tunnels coming and going (utun) aren't a change.
            let usable = DeviceSyncListenerPolicy.isUsable(path.status, interfaces: path.availableInterfaces.map(\.type))
            Task { @MainActor in self?.pathChanged(usable: usable) }
        }
        monitor.start(queue: DispatchQueue(label: "com.example.money.devicesync.path"))
        pathMonitor = monitor
    }

    /// The first report is how things are at launch, not a change. Restarting drops connections under way, so not
    /// more than once a minute: a change sooner waits for it.
    private func pathChanged(usable: Bool) {
        switch listenerPolicy.pathChanged(usable: usable, now: Date()) {
        case .ignore:
            return
        case .restartNow:
            listenerNeedsRestart()
        case .restartAfter(let wait):
            pathRestart?.cancel()
            pathRestart = Task { [weak self] in
                try? await Task.sleep(for: .seconds(wait))
                guard !Task.isCancelled else { return }
                self?.listenerNeedsRestart()
            }
        }
    }
    #endif

    func makeListener(_ pairing: NearbyPairing, deviceID: String) -> NearbyListener {
        NearbyListener(pairing: pairing, hello: NearbyHello(deviceID: deviceID, role: .mac),
                       acceptPeer: { [weak self] hello in await self?.admitPhone(hello) ?? false },
                       outgoing: { [weak self] in await self?.macOutgoing() ?? Data() },
                       onReceive: { [weak self] hello, data in await self?.receiveFromPhone(hello, data) },
                       onFailure: { [weak self] in Task { @MainActor in self?.listenerFailed() } })
    }

    func stopListener() {
        listenerRetry?.cancel()
        pathRestart?.cancel()
        listener?.stop()
        listener = nil
        listenerPairing = nil
        listenerPolicy.stopped()
    }

    /// The bound phone only; before binding, one phone at a time (carry 12). The binding is decided here, before the
    /// reply is made: a different iPhone than the one this Mac synced with starts the records over now
    /// (`DeviceSyncApply.admit`), so the first reply already carries the new session and the iPhone starts over once.
    func admitPhone(_ hello: NearbyHello) async -> Bool {
        guard canRun, mode == .nearby, hello.role == .phone, let state, !Task.isCancelled else { return false }
        // The usual case, the phone it syncs with: nothing to decide, and no wait behind a running cycle.
        switch peerGate.admission(hello.deviceID, state: state, now: Date()) {
        case .refuse: return false
        case .letIn: return true
        case .decide: break
        }
        guard await gate.enter() else { return false }
        defer { gate.leave() }
        guard canRun, mode == .nearby, !Task.isCancelled, let (snapshot, seq) = takeSnapshot() else { return false }
        // Another iPhone may have bound this Mac while this one waited: decided again from the records as they are.
        switch peerGate.admission(hello.deviceID, state: snapshot, now: Date()) {
        case .refuse: return false
        case .letIn: return true
        case .decide: break
        }
        do {
            // Saved through `io` (with any change made meanwhile on top) when it changes anything.
            _ = try await DeviceSyncApply.admit(hello.deviceID, state: snapshot, io: io(since: seq))
            return true
        } catch {
            // Never a reply from records that weren't decided: the phone tries again.
            failed(error, in: .listener)
            return false
        }
    }

    /// The Mac's bundle for the phone that connected. Waits its turn behind a running cycle; gives up if the session
    /// is cancelled.
    func macOutgoing() async -> Data {
        guard await gate.enter() else { return Data() }
        defer { gate.leave() }
        guard canRun, !Task.isCancelled, let (snapshot, seq) = takeSnapshot() else { return Data() }
        return await build(snapshot, seq: seq)?.data ?? Data()
    }
}
