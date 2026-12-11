import Foundation

/// Sync's records on this device: the state, read once and then kept in memory, each write saved in order.
extension DeviceSyncCoordinator {
    /// Reads the state file once. Missing: a fresh state with a new engine ID. Locked: nil, tried again later, never
    /// replaced. Damaged: sync stops until it's turned off and on.
    @discardableResult
    public func loadState() -> DeviceSyncState? {
        if let state { return state }
        guard let host, !host.isDemo, let device, let read = device.readStateFile() else { return nil }
        switch read {
        case .loaded(let s) where s.role == role:
            state = s
            stateDamaged = false
        case .loaded, .damaged:
            stateDamaged = true
            device.stateFileIsDamaged()
            return nil
        case .missing:
            state = DeviceSyncState(deviceID: environment.newEngineID(), role: role)
            saveState()
        case .unavailable:
            return nil
        }
        // The upgrade: with the state read, whether this device is still on today's pairing
        // (`DeviceSyncUpgrade.isLegacy`, with the real `hasGroup`) and so where it stands.
        device.stateWasLoaded()
        return state
    }

    /// Saves the current state in the background, in order with every other save.
    public func saveState() {
        guard let state else { return }
        device?.saveStateFile(state)
    }
}
