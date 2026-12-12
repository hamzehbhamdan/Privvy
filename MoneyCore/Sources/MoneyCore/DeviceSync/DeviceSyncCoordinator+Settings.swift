import Foundation

/// What Settings › Sync turns: sync on, and the transport it runs over.
extension DeviceSyncCoordinator {
    /// What turning sync on, or moving it to another transport, came to.
    public enum TurnOnOutcome: Sendable {
        /// On, over the new transport. `groupError`: the group a device that may lead starts couldn't be made (it's
        /// tried again at the next launch, join or turn-on).
        case on(groupError: Error?)
        /// iCloud's recovery key couldn't be turned off, so iCloud wasn't left: the mode is as it was.
        case stayed
        /// The state couldn't be loaded (damaged, another role's, or locked until an unlock): the mode is as it was.
        case notReady
    }

    /// Sync on, or moved to another transport, with the gate held and the new transport checked (iCloud: signed in).
    /// Leaving iCloud turns its recovery key off first, then this device's bundles come down. The listener stops, and
    /// the state is loaded (made if there's none). Turning on from off, an undo copy left from before (an undo that
    /// didn't finish) belongs to a sync that's over and goes. Then the mode is saved, the screen's notes go, the peer
    /// view is forgotten and the keyring read again; turning on from off, a device that may lead and has no group makes
    /// one. Leaving one transport for the other keeps the records and the group: switching needs no new join.
    public func turnOn(_ newMode: DeviceSyncMode) async -> TurnOnOutcome {
        let turningOn = mode == .off
        if mode == .iCloud {
            guard let transports, await transports.turnRecoveryOffToLeaveICloud() else { return .stayed }
            await transports.leaveICloud()
        }
        transports?.stopListener()
        guard loadState() != nil else { return .notReady }
        if turningOn { storage?.deleteUndoCopy(clockToo: false) }
        saveMode(newMode)
        screen?.syncWasTurnedOn()
        peerView = DeviceSyncPeerView()
        reloadKeyring()
        screen?.groupWasChanged()
        transports?.restartListener()
        guard turningOn else { return .on(groupError: nil) }
        do {
            try createGroupIfLeading()
        } catch {
            return .on(groupError: error)
        }
        return .on(groupError: nil)
    }
}
