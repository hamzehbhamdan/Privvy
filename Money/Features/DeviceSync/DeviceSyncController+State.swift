import Foundation
import MoneyCore
import os

private let log = Logger(subsystem: "com.example.money", category: "devicesync")

/// Sync's records on this device: the state file, its saves, and what Settings shows from it. The state itself is
/// read and kept by `core` (`DeviceSyncCoordinator.loadState`).
extension DeviceSyncController: DeviceSyncStorage, DeviceSyncScreen {
    /// The state, read once (`DeviceSyncCoordinator.loadState`).
    @discardableResult
    func loadState() -> DeviceSyncState? { core.loadState() }

    func readStateFile() -> DeviceSyncStateRead? {
        files.map { DeviceSyncState.read(from: $0.state) }
    }

    @discardableResult
    func saveStateFile(_ state: DeviceSyncState) -> Task<Void, Error> { enqueueSave(state) }

    func deleteJournalFile() throws {
        if let files { try DeviceSyncJournal.delete(at: files.journal) }
    }

    func stateWasLoaded() {
        refreshGroup()
        publish()
    }

    func stateFileWasFoundDamaged() {
        setProblem(Self.damagedMessage)
        log.error("sync state damaged")
    }

    func groupWasChanged() { refreshGroup() }

    func stateWasChanged() { publish() }

    /// With sync off: the state as saved, without making one or calling a damaged one out
    /// (`DeviceSyncCoordinator.savedStateWhileOff`).
    func savedStateWhileOff() -> DeviceSyncState? { core.savedStateWhileOff() }

    /// Back to a fresh state, the journal gone with the old one (`DeviceSyncCoordinator.resetState`).
    func resetState() { core.resetState() }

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

    /// A change made outside a cycle, saved now and kept for a running cycle's commit
    /// (`DeviceSyncCoordinator.changeOutside`).
    func changeOutside(_ change: @escaping (inout DeviceSyncState) -> Void) { core.changeOutside(change) }

    /// Saves the current state in the background, in order with every other save (`DeviceSyncCoordinator.saveState`).
    func saveState() { core.saveState() }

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
