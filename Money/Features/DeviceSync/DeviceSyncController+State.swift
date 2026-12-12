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

    func journalFileExists() -> Bool {
        files.map { FileManager.default.fileExists(atPath: $0.journal.path) } ?? false
    }

    func readJournalFile() -> DeviceSyncJournal? {
        files.flatMap { try? DeviceSyncJournal.read(from: $0.journal) }
    }

    func keepModeForNextLaunch(_ mode: DeviceSyncMode) {
        AppProfile.defaults.set(mode.rawValue, forKey: Self.modeKey)
    }

    func deleteUndoCopy(clockToo: Bool) {
        if let files { DeviceSyncUndo.delete(at: files.undo) }
        AppProfile.defaults.removeObject(forKey: Self.undoStartedKey)
        if clockToo { AppProfile.defaults.removeObject(forKey: Self.undoClockKey) }
    }

    func undoCopyExists() -> Bool {
        files.map { FileManager.default.fileExists(atPath: $0.undo.path) } ?? false
    }

    func loadUndoCopy() async -> UndoCopy? {
        guard let url = files?.undo else { return nil }
        return await Task.detached(priority: .userInitiated) { DeviceSyncUndo.load(from: url) }.value
    }

    func saveUndoCopy(_ copy: UndoCopy) async throws {
        guard let url = files?.undo else { throw ControllerError.notReady }
        try await Task.detached(priority: .userInitiated) { try DeviceSyncUndo.save(copy, to: url) }.value
    }

    func undoStarted() -> Date? {
        AppProfile.defaults.object(forKey: Self.undoStartedKey) as? Date
    }

    func keepUndoStarted(_ since: Date?) {
        if let since {
            AppProfile.defaults.set(since, forKey: Self.undoStartedKey)
        } else {
            AppProfile.defaults.removeObject(forKey: Self.undoStartedKey)
        }
    }

    func putBackExtras(_ extras: SyncExtras) async throws {
        guard let app else { throw ControllerError.notReady }
        try await DeviceSyncExtras.apply(extras, app: app)
        settingsSeen = DeviceSyncExtras.sharedSettingsSnapshot()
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

    func undoCopyIsGone() {
        setProblem("The copy from before the first sync is gone.")
    }

    func undoDidNotFinish(savesKeptLanding: Bool) {
        if savesKeptLanding { log.notice("undo put off: saves kept landing") }
        setProblem("Couldn't put back the data from before the first sync. Try again.")
    }

    func undoWasChanged() { refreshUndo() }

    func addWasRefused(_ refusal: SyncGroupRules.AddRefusal, joining m: SyncMember) { refuseAdd(refusal, joining: m) }

    func strayDeviceIsForgotten() { strayDeviceSeen = false }

    func syncIsTurningOff() {
        oldCopyPrompt = nil
        offerNewRecoveryKey = false
        pendingRecoveryKey = nil
    }

    func syncWasTurnedOff() {
        setFirstSyncMessage(nil)
        setProblem(nil)
        listsUnreadable = false
        layoutsUnreadable = false
        refreshGroup()
        publish()
    }

    func syncWasTurnedOn() {
        setProblem(nil)
        strayDeviceSeen = false
        listsUnreadable = false
        layoutsUnreadable = false
    }

    /// With sync off: the state as saved, without making one or calling a damaged one out
    /// (`DeviceSyncCoordinator.savedStateWhileOff`).
    func savedStateWhileOff() -> DeviceSyncState? { core.savedStateWhileOff() }

    /// Back to a fresh state, the journal gone with the old one (`DeviceSyncCoordinator.resetState`).
    func resetState() { core.resetState() }

    /// The state a cycle works from, and how many changes were made outside one so far
    /// (`DeviceSyncCoordinator.takeSnapshot`).
    func takeSnapshot() -> (DeviceSyncState, Int)? { core.takeSnapshot() }

    /// Takes a state a cycle worked out, with any change made outside it meanwhile put back on top, and saves it in
    /// the background (`DeviceSyncCoordinator.commit`).
    func commit(_ s: DeviceSyncState, since seq: Int) { core.commit(s, since: seq) }

    /// The same, returning once the state is on disk, or throwing (`DeviceSyncCoordinator.commitNow`).
    func commitNow(_ s: DeviceSyncState, since seq: Int) async throws { try await core.commitNow(s, since: seq) }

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
