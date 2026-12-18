import Foundation
import os

private let log = Logger(subsystem: AppIdentity.main.baseID, category: "devicesync")

/// Nearby's steps: what the iPhone and the Mac take from each other. Only devices that joined exchange; a hello must be
/// a member's, as the roster lists it.
extension DeviceSyncCoordinator {
    /// A bundle as it arrived, read before anything is written.
    public enum Decoded: Sendable {
        case bundle(DeviceSyncBundle)
        /// Not a bundle: dropped.
        case malformed
        /// Made by a newer version of Finances: this one can't read it until it's updated.
        case newerVersion
    }

    /// Reads a bundle off the main actor, before anything is written: one that doesn't decode is dropped, the state
    /// untouched. One from a newer version of Finances says so (`DeviceSyncScreen.bundleNeedsNewerVersion`): updating
    /// is the only fix.
    public func decode(_ data: Data) async -> Decoded {
        do {
            return .bundle(try await Task.detached(priority: .utility) { try DeviceSyncCodec.decode(data) }.value)
        } catch {
            let code = (error as NSError).code
            log.error("bundle dropped, code \(code, privacy: .public)")
            guard case DeviceSyncError.unsupportedVersion = error else { return .malformed }
            screen?.bundleNeedsNewerVersion(error)
            return .newerVersion
        }
    }

    /// The iPhone's Nearby cycle: connects to the Mac in its group and swaps bundles (`DeviceSyncTransports.exchange`).
    /// A local change only connects when the Mac lacks something; `anyExchange` (launch, activation, Sync now) always
    /// does, to fetch the Mac's changes. Nothing is exchanged before it's joined. Gone through, the bundle counts as
    /// sent (`peerView`), the retries start over, the screen hears of it, and the Mac's bundle comes back if it's the
    /// one the Mac's hello names. Nil when nothing was tried; the error when the exchange failed.
    func exchangeWithMac(anyExchange: Bool) async -> Result<DeviceSyncBundle?, Error>? {
        guard SyncGroupRules.mayExchange(groupStatus()), let k = keyring, let g = k.group, let transports else {
            return nil
        }
        guard let built = await buildBundle() else { return nil }
        guard anyExchange || peerView.needsSend(built.bundle) else { return nil }
        let hello = NearbySessionHello(deviceID: k.identity.deviceID, engineID: built.state.deviceID, role: role)
        let macHello: NearbySessionHello, data: Data
        do {
            (macHello, data) = try await transports.exchange(keys: NearbySessionKeys(group: g), hello: hello,
                                                             outgoing: built.data)
        } catch {
            return .failure(error)
        }
        peerView.sent(built.bundle)
        cycles?.resetRetries()
        screen?.exchangeWentThrough()
        guard case .bundle(let bundle) = await decode(data), bundle.deviceID == macHello.engineID,
              bundle.role == macHello.role else { return .success(nil) }
        return .success(bundle)
    }

    /// The Mac's Nearby cycle: its listener runs on the group's keys of now, answering as this device, or with nothing
    /// to listen for (`listenable`) one running stops (`DeviceSyncTransports.listen`).
    public func listen() async {
        guard role == .mac, mode == .nearby, canRun, let state, let transports else { return }
        guard let (k, g) = listenable else {
            await transports.listen(nil)
            return
        }
        await transports.listen((g, NearbySessionHello(deviceID: k.identity.deviceID, engineID: state.deviceID, role: role)))
    }

    /// The keyring and group the Mac listens for: on Nearby, joined or alone in its group, with nothing said against it
    /// (removed, closed). Nil when it shouldn't listen.
    public var listenable: (SyncKeyring, SyncGroup)? {
        guard mode == .nearby, let k = keyring, let g = k.group else { return nil }
        let status = groupStatus()
        return status == .joined || status == .alone ? (k, g) : nil
    }

    /// The Mac lets an iPhone in: the bound one only; before binding, one at a time (`NearbyPeerGate`). The binding is
    /// decided here, before the reply is made: a different iPhone than the one this Mac synced with starts the records
    /// over now (`DeviceSyncApply.admit`), so the first reply already carries the new session and the iPhone starts
    /// over once. The listener let in only a member of the group, by its hello; the engine is the one the roster lists.
    public func admitPhone(_ hello: NearbySessionHello) async -> Bool {
        guard canRun, mode == .nearby, hello.role != role, listenable != nil, let state, !Task.isCancelled else {
            return false
        }
        // The usual case, the phone it syncs with: nothing to decide, and no wait behind a running cycle.
        switch peerGate.admission(hello.engineID, state: state, now: environment.now()) {
        case .refuse: return false
        case .letIn: return true
        case .decide: break
        }
        guard await gate.enter() else { return false }
        defer { gate.leave() }
        guard canRun, mode == .nearby, !Task.isCancelled, let cycleHost, let (snapshot, seq) = takeSnapshot() else {
            return false
        }
        // Another iPhone may have bound this Mac while this one waited: decided again from the records as they are.
        switch peerGate.admission(hello.engineID, state: snapshot, now: environment.now()) {
        case .refuse: return false
        case .letIn: return true
        case .decide: break
        }
        do {
            // Saved through `io` (with any change made meanwhile on top) when it changes anything.
            _ = try await DeviceSyncApply.admit(hello.engineID, state: snapshot, io: cycleHost.io(since: seq))
            return true
        } catch {
            // Never a reply from records that weren't decided: the phone tries again.
            screen?.failed(error, in: .listener)
            return false
        }
    }

    /// The Mac's bundle for the iPhone it let in (`buildBundle`). Waits its turn behind a running cycle; empty if the
    /// session was cancelled, a cycle can't run, or the bundle couldn't be made.
    public func macOutgoing() async -> Data {
        guard await gate.enter() else { return Data() }
        defer { gate.leave() }
        guard canRun, !Task.isCancelled else { return Data() }
        return await buildBundle()?.data ?? Data()
    }

    /// The Mac's side of an exchange: the iPhone's bundle counts only as the engine and kind its hello names, and only
    /// if `takesNearbyBundle` lets it in. Nil when it doesn't.
    public func receiveFromPhone(_ hello: NearbySessionHello, _ data: Data) async -> DeviceSyncBundle? {
        guard case .bundle(let bundle) = await decode(data), bundle.deviceID == hello.engineID,
              bundle.role == hello.role, takesNearbyBundle(bundle) else { return nil }
        return bundle
    }

    /// Whether a bundle that came over Nearby goes to the merge: sync is on; it's from another member of this device's
    /// group, joined, by the engine ID and role the roster lists for it (nothing is merged before a join); from the
    /// other kind of device; and once bound, only from that device. (iCloud's are opened and queued by the iCloud
    /// cycle.)
    public func takesNearbyBundle(_ bundle: DeviceSyncBundle) -> Bool {
        // Sync on first: with it off, the group status would load the saved state.
        guard isFromThePeer(bundle) else { return false }
        return SyncGroupRules.mayExchange(groupStatus())
            && (keyring?.group?.members ?? []).contains { $0.engineID == bundle.deviceID && $0.role == bundle.role }
    }

    /// Whether a member's bundle opened from iCloud goes to the merge, under the rules Nearby's keep too: sync is on,
    /// it's from the other kind of device, and once bound only from that device. One from a device of the other kind
    /// this one isn't bound to is a stray, and the screen hears of it. (The iCloud cycle checks the group and the
    /// member before, and consumes one turned away.)
    public func takesICloudBundle(_ bundle: DeviceSyncBundle) -> Bool {
        if isFromThePeer(bundle) { return true }
        if let state, DeviceSyncPolicy.isFromAnotherDevice(bundle, state: state) {
            log.notice("bundle from a device this one isn't bound to was ignored")
            screen?.strayBundleIgnored()
        }
        return false
    }

    /// Sync is on, and the bundle is from the other kind of device, not this one, and once bound only from that device.
    private func isFromThePeer(_ bundle: DeviceSyncBundle) -> Bool {
        let bound = state?.peerDeviceID
        return isOn && bundle.role != role && bundle.deviceID != state?.deviceID
            && (bound == nil || bundle.deviceID == bound)
    }
}
