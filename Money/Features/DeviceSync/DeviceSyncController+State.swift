import Foundation
import MoneyCore
import os

private let log = Logger(subsystem: "com.example.money", category: "devicesync")

/// Sync's records on this device: the state file, its saves, and what Settings shows from it.
extension DeviceSyncController {
    /// Reads the state file once. Missing: a fresh state with a new random ID. Locked: nil, tried again later, never
    /// replaced. Damaged: sync stops until it's turned off and on.
    @discardableResult
    func loadState() -> DeviceSyncState? {
        if let state { return state }
        guard let app, !app.isDemo, let files else { return nil }
        switch DeviceSyncState.read(from: files.state) {
        case .loaded(let s) where s.role == role:
            state = s
            stateDamaged = false
        case .loaded, .damaged:
            stateDamaged = true
            setProblem(Self.damagedMessage)
            log.error("sync state damaged")
            return nil
        case .missing:
            state = DeviceSyncState(deviceID: UUID().uuidString, role: role)
            saveState()
        case .unavailable:
            return nil
        }
        // The upgrade: with the state read, whether this device is still on today's pairing
        // (`DeviceSyncUpgrade.isLegacy`, with the real `hasGroup`) and so where it stands.
        refreshGroup()
        publish()
        return state
    }

    /// With sync off: the state as saved, read without making one (sync was never on here) and without calling a
    /// damaged one out (that's for when sync runs). Nil if there's none to use.
    func savedStateWhileOff() -> DeviceSyncState? {
        if let state { return state }
        guard let app, !app.isDemo, let files, let s = DeviceSyncState.read(from: files.state).state, s.role == role else {
            return nil
        }
        state = s
        return s
    }

    /// Back to a fresh state (a new sync session), keeping this device's ID, who owns what, and its own removals of
    /// what it owns, which are still delivered once sync is on again (`DeviceSyncState.startingOver`); the journal of
    /// an apply cut short goes with the old one. Never set up (no file): nothing to reset, nothing written.
    func resetState() {
        outside = []
        if let files { try? DeviceSyncJournal.delete(at: files.journal) }
        let saved = state == nil ? files.map { DeviceSyncState.read(from: $0.state) } : nil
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
            fresh = DeviceSyncState(deviceID: UUID().uuidString, role: role)
        } else {
            return
        }
        state = fresh
        stateDamaged = false
        saveState()
    }

    func takeSnapshot() -> (DeviceSyncState, Int)? {
        guard let state = loadState() else { return nil }
        outside = []
        return (state, outsideSeq)
    }

    /// Takes a state a cycle worked out, with any change made outside it meanwhile put back on top, and saves it in
    /// the background.
    func commit(_ s: DeviceSyncState, since seq: Int) {
        state = withOutsideChanges(s, since: seq)
        saveState()
        publish()
    }

    /// The same, returning once the state is on disk (or throwing if it couldn't be saved).
    func commitNow(_ s: DeviceSyncState, since seq: Int) async throws {
        let s = withOutsideChanges(s, since: seq)
        state = s
        publish()
        try await enqueueSave(s).value
    }

    private func withOutsideChanges(_ s: DeviceSyncState, since seq: Int) -> DeviceSyncState {
        var s = s
        for entry in outside where entry.seq > seq { entry.change(&s) }
        return s
    }

    func changeOutside(_ change: @escaping (inout DeviceSyncState) -> Void) {
        guard var s = state else { return }
        change(&s)
        state = s
        outsideSeq += 1
        if gate.isBusy { outside.append((outsideSeq, change)) }
        saveState()
        publish()
    }

    /// Saves the current state in the background, in order with every other save.
    func saveState() {
        guard let state else { return }
        enqueueSave(state)
    }

    /// Saves in order, off the main actor. `DeviceSyncState.save` writes with the store's protection class.
    @discardableResult
    private func enqueueSave(_ s: DeviceSyncState) -> Task<Void, Error> {
        guard let url = files?.state else { return Task<Void, Error> {} }
        let previous = saveChain
        let task = Task.detached(priority: .utility) {
            _ = await previous?.result
            do {
                try s.save(to: url)
            } catch {
                let code = Self.code(error)
                log.error("sync state not saved, code \(code, privacy: .public)")
                throw error
            }
        }
        saveChain = task
        return task
    }
}
