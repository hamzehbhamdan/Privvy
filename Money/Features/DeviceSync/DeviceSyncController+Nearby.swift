import Foundation
import MoneyCore
import Network
import os
#if os(macOS)
import AppKit
#endif

private let log = Logger(subsystem: "com.example.money", category: "devicesync")

/// Nearby, on the group's keys: the Mac listens (Bonjour, under the group's service name for this epoch); the iPhone
/// connects and the two swap bundles inside the inner layer. Only devices that joined exchange; a hello must be a
/// member's, as the roster lists it.
extension DeviceSyncController: DeviceSyncTransports {
    // MARK: iPhone

    /// Connects to the Mac in its group and swaps bundles. A local change only connects when the Mac lacks something;
    /// launch, activation and Sync now always do, to fetch the Mac's changes. Nothing is exchanged before it's joined
    /// (and not while the new scan is needed).
    func exchangeWithMac(_ work: DeviceSyncWork) async {
        guard SyncGroupRules.mayExchange(groupStatus), let k = keyring, let g = k.group else {
            if groupStatus == .needsNewScan, work.anyExchange { await lookForOldMac() }
            return
        }
        guard let (snapshot, seq) = takeSnapshot(), let built = await build(snapshot, seq: seq) else { return }
        guard work.anyExchange || peerView.needsSend(built.bundle) else { return }
        let keys = NearbySessionKeys(group: g)
        let hello = NearbySessionHello(deviceID: k.identity.deviceID, engineID: built.state.deviceID, role: role)
        do {
            let (macHello, data) = try await NearbyClient.exchange(keys: keys, endpoint: NearbyTLS.endpoint(keys),
                                                                   hello: hello, outgoing: built.data,
                                                                   timeout: nearbyTimeout)
            peerView.sent(built.bundle)
            cycles.resetRetries()
            clearProblem()
            // The Mac in the group answered: an old one seen before is no longer the one to update.
            if oldMacSeen {
                oldMacSeen = false
                refreshGroup()
            }
            if case .bundle(let bundle) = await decode(data), bundle.deviceID == macHello.engineID,
               bundle.role == macHello.role {
                inbox.append(Inbound(bundle: bundle, waiter: nil))
            }
        } catch {
            exchangeFailed(error, userStarted: work.userStarted)
            if work.anyExchange { await lookForOldMac() }
        }
    }

    /// iPhone, joined or needing the new scan: is a Mac on the old version still advertising today's service
    /// (`"Finances-"`)? Then the line says to update it. Looked for only when an exchange was asked for and didn't go
    /// through (or couldn't run), for a few seconds.
    func lookForOldMac() async {
        guard role == .phone, mode == .nearby, groupStatus == .joined || groupStatus == .needsNewScan else { return }
        let paired = legacyPairings.load()?.serviceName
        let seen = await NearbyOldMac.seen(pairedName: paired, within: .seconds(3))
        guard seen != oldMacSeen else { return }
        oldMacSeen = seen
        refreshGroup()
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
            // The error can't tell which device is older: the neutral sentence, naming both.
            setProblem(Self.sentence(for: error, during: .syncing))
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
        guard let (k, g) = listenable else {
            if listener != nil { stopListener() }
            return
        }
        switch listenerPolicy.action(hasListener: listener != nil, samePairing: listenerGroup == g) {
        case .keep:
            return
        case .replace:
            stopListener()
            listener = makeListener(g, me: NearbySessionHello(deviceID: k.identity.deviceID, engineID: state.deviceID,
                                                              role: role))
            listenerGroup = g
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

    /// The keyring and group the Mac listens for: on Nearby, in a group, with nothing said against it (removed, closed)
    /// and no new scan needed. Nil when it shouldn't listen.
    var listenable: (SyncKeyring, SyncGroup)? {
        guard mode == .nearby, let k = keyring, let g = k.group,
              groupStatus == .joined || groupStatus == .alone else { return nil }
        return (k, g)
    }

    /// The listener answers to the group's keys of now. Called on every keyring save and status change: one made for
    /// other keys (an older epoch, a group left) stops at once, and a cycle starts the new one.
    func restartListener() {
        guard role == .mac else { return }
        let wanted = listenable?.1
        guard listenerGroup != wanted || (wanted == nil && listener != nil) else { return }
        if listener != nil { stopListener() }
        if wanted != nil, canRun { request { $0.exchange = true } }
    }

    func makeListener(_ group: SyncGroup, me: NearbySessionHello) -> NearbyListener {
        NearbyListener(keys: NearbySessionKeys(group: group), hello: me,
                       acceptPeer: { [weak self] hello in await self?.admitPhone(hello) ?? false },
                       outgoing: { [weak self] in await self?.macOutgoing() ?? Data() },
                       onReceive: { [weak self] hello, data in await self?.receiveFromPhone(hello, data) },
                       onEpoch: { [weak self] _, data in await self?.receiveEpoch(data) },
                       onFailure: { [weak self] in Task { @MainActor in self?.listenerFailed() } })
    }

    func stopListener() {
        listenerRetry?.cancel()
        pathRestart?.cancel()
        listener?.stop()
        listener = nil
        listenerGroup = nil
        listenerPolicy.stopped()
    }

    /// An epoch record the main sent in place of a bundle (its close, on Off): checked against the group
    /// (`SyncGroup.accept`) and saved, in turn with the cycles.
    func receiveEpoch(_ data: Data) async {
        guard await gate.enter() else { return }
        defer { gate.leave() }
        applyEpoch(data)
        publish()
    }

    /// The bound phone only; before binding, one phone at a time (carry 12). The binding is decided here, before the
    /// reply is made: a different iPhone than the one this Mac synced with starts the records over now
    /// (`DeviceSyncApply.admit`), so the first reply already carries the new session and the iPhone starts over once.
    /// The listener let in only a member of the group, by its hello; the engine is the one the roster lists.
    func admitPhone(_ hello: NearbySessionHello) async -> Bool {
        guard canRun, mode == .nearby, hello.role != role, listenable != nil, let state, !Task.isCancelled else {
            return false
        }
        // The usual case, the phone it syncs with: nothing to decide, and no wait behind a running cycle.
        switch peerGate.admission(hello.engineID, state: state, now: Date()) {
        case .refuse: return false
        case .letIn: return true
        case .decide: break
        }
        guard await gate.enter() else { return false }
        defer { gate.leave() }
        guard canRun, mode == .nearby, !Task.isCancelled, let (snapshot, seq) = takeSnapshot() else { return false }
        // Another iPhone may have bound this Mac while this one waited: decided again from the records as they are.
        switch peerGate.admission(hello.engineID, state: snapshot, now: Date()) {
        case .refuse: return false
        case .letIn: return true
        case .decide: break
        }
        do {
            // Saved through `io` (with any change made meanwhile on top) when it changes anything.
            _ = try await DeviceSyncApply.admit(hello.engineID, state: snapshot, io: io(since: seq))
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
