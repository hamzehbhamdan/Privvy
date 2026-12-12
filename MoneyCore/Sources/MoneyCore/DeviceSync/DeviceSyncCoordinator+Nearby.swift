import Foundation
import os

private let log = Logger(subsystem: "com.example.money", category: "devicesync")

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
        let bound = state?.peerDeviceID
        let member = SyncGroupRules.mayExchange(groupStatus())
            && (keyring?.group?.members ?? []).contains { $0.engineID == bundle.deviceID && $0.role == bundle.role }
        return isOn && member && bundle.role != role && bundle.deviceID != state?.deviceID
            && (bound == nil || bundle.deviceID == bound)
    }
}
