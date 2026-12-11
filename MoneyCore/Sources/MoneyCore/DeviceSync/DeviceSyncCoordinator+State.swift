import Foundation

/// Sync's records on this device: the state, read once and then kept in memory, each write saved in order.
extension DeviceSyncCoordinator {
    /// Reads the state file once. Missing: a fresh state with a new engine ID. Locked: nil, tried again later, never
    /// replaced. Damaged: sync stops until it's turned off and on.
    @discardableResult
    public func loadState() -> DeviceSyncState? {
        if let state { return state }
        guard let host, !host.isDemo, let storage, let read = storage.readStateFile() else { return nil }
        switch read {
        case .loaded(let s) where s.role == role:
            state = s
            stateDamaged = false
        case .loaded, .damaged:
            stateDamaged = true
            screen?.stateFileWasFoundDamaged()
            return nil
        case .missing:
            state = DeviceSyncState(deviceID: environment.newEngineID(), role: role)
            saveState()
        case .unavailable:
            return nil
        }
        // The upgrade: with the state read, whether this device is still on today's pairing
        // (`DeviceSyncUpgrade.isLegacy`, with the real `hasGroup`) and so where it stands.
        screen?.stateWasLoaded()
        return state
    }

    /// Back to a fresh state (a new sync session), keeping this device's ID, who owns what, and its own removals of
    /// what it owns, which are still delivered once sync is on again (`DeviceSyncState.startingOver`); the journal of
    /// an apply cut short goes with the old one. Never set up (no file): nothing to reset, nothing written.
    public func resetState() {
        outside = []
        try? storage?.deleteJournalFile()
        let saved = state == nil ? storage?.readStateFile() : nil
        let fresh: DeviceSyncState
        if let s = state ?? saved?.state {
            if s.role == role {
                fresh = s.startingOver()
            } else {
                // Another role's records: none kept but the iCloud deletes still owed.
                var other = DeviceSyncState(deviceID: s.deviceID, role: role)
                other.iCloudOwed = s.iCloudOwed
                fresh = other
            }
        } else if stateDamaged || saved?.isDamaged == true {
            fresh = DeviceSyncState(deviceID: environment.newEngineID(), role: role)
        } else {
            return
        }
        state = fresh
        stateDamaged = false
        saveState()
    }

    /// A change to the state made outside a cycle (a removal, the group's notice, a new pairing): made on the state in
    /// memory and saved now. While a cycle holds the gate it's also kept, so it goes back on top of the state that
    /// cycle commits (worked out from a snapshot taken before it). Nothing while the state isn't loaded.
    public func changeOutside(_ change: @escaping (inout DeviceSyncState) -> Void) {
        guard var s = state else { return }
        change(&s)
        state = s
        outsideSeq += 1
        if gate.isBusy { outside.append((outsideSeq, change)) }
        saveState()
        screen?.stateWasChanged()
    }

    /// Saves the current state in the background, in order with every other save.
    public func saveState() {
        guard let state else { return }
        storage?.saveStateFile(state)
    }
}
