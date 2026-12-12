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
        // With the state read, where this device stands is worked out again (`SyncGroupRules.needsSettingUpAgain`
        // reads it).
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

    /// With sync off: the state as saved, read without making one (sync was never on here) and without calling a
    /// damaged one out (that's for when sync runs). Nil if there's none to use, and in a demo until it's read.
    public func savedStateWhileOff() -> DeviceSyncState? {
        if state == nil, host?.isDemo != false { return nil }
        return stateAsSaved()
    }

    /// `savedStateWhileOff` without asking about the demo: for the removals the app records, which it decided were
    /// its own data's when they began.
    private func stateAsSaved() -> DeviceSyncState? {
        if let state { return state }
        guard let s = storage?.readStateFile()?.state, s.role == role else { return nil }
        state = s
        return s
    }

    // MARK: A cycle's state

    /// The state a cycle works from, and how many changes were made outside one so far: a change made after it goes back
    /// on top of what the cycle commits. Nil while the state can't be loaded.
    public func takeSnapshot() -> (DeviceSyncState, Int)? {
        guard let state = loadState() else { return nil }
        outside = []
        return (state, outsideSeq)
    }

    /// Takes a state a cycle worked out, with any change made outside it meanwhile put back on top, and saves it in
    /// the background.
    public func commit(_ s: DeviceSyncState, since seq: Int) {
        state = withOutsideChanges(s, since: seq)
        saveState()
        screen?.stateWasChanged()
    }

    /// The same, returning once the state is on disk (or throwing if it couldn't be saved).
    public func commitNow(_ s: DeviceSyncState, since seq: Int) async throws {
        let s = withOutsideChanges(s, since: seq)
        state = s
        screen?.stateWasChanged()
        try await storage?.saveStateFile(s).value
    }

    private func withOutsideChanges(_ s: DeviceSyncState, since seq: Int) -> DeviceSyncState {
        var s = s
        for entry in outside where entry.seq > seq { entry.change(&s) }
        return s
    }

    // MARK: Removals made here

    /// A bank or imported statement was removed here: the other device removes it too. With sync off, only what this
    /// device owns (its banks on the iPhone, the statements it imported), delivered once sync is on
    /// again: only the owner can say an item is gone. Its removal of the other device's data isn't kept while off: each
    /// keeps what it has. Nothing is recorded where sync was never on, nor with sync on before the state is loaded.
    /// The app calls it only for a removal of its own data, never a demo's, as it decided when the removal began: a
    /// demo on screen by now doesn't stop it.
    public func recordRemoval(itemID: String) {
        let now = environment.now()
        if isOn {
            guard state != nil else { return }
            changeOutside { $0.recordRemoval(itemID: itemID, now: now) }
        } else {
            guard stateAsSaved() != nil else { return }
            changeOutside { $0.recordRemovalWhileOff(itemID: itemID, now: now) }
        }
    }

    /// Delete all data ran (sync was turned off first; `DeviceSyncDeleteAll`). Done: the records keep only this
    /// device's ID and an owner's removal of each item it held and owned, so the other device lets its copies go once
    /// they sync again. Stopped by a bank that couldn't be removed: an owner's removal of each bank already removed.
    /// Nothing is recorded where sync was never on. Like `recordRemoval`, never asked of a demo.
    public func deletedAllData(_ outcome: DeviceSyncDeleteAll) {
        guard (isOn ? state : stateAsSaved()) != nil else { return }
        let now = environment.now()
        changeOutside { $0 = outcome.syncState(from: $0, now: now) }
    }

    /// A backup replaced the store's items (`before`, then `after`): each item this device owned that's gone gets an
    /// owner's removal, on or off, so the other device lets its copy go. Nothing is recorded where sync was never on.
    /// Like `recordRemoval`, never asked of a demo.
    public func restoredBackup(before: [Item], after: [Item]) {
        guard (isOn ? state : stateAsSaved()) != nil else { return }
        let now = environment.now()
        changeOutside { $0.recordRemovalsOfOwnedItemsGone(before: before, after: after, now: now) }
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
