import Foundation
import MoneyCore
import os

private let log = Logger(subsystem: AppIdentity.main.baseID, category: "devicesync")

/// Sync's records on this device: the state file, its saves, and what Settings shows from it. The state itself is
/// read and kept by `core` (`DeviceSyncCoordinator.loadState`).
extension DeviceSyncController: DeviceSyncStorage, DeviceSyncScreen {
    func readStateFile() -> DeviceSyncStateRead? {
        files.map { DeviceSyncState.read(from: $0.state) }
    }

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

    /// Undo first sync's copy, or a restore's values. Ask's are added to what's here, never put in its place: nothing
    /// said since is lost, and nothing here is taken for deleted.
    func putBackExtras(_ extras: SyncExtras) async throws {
        guard let app else { throw ControllerError.notReady }
        try await writeExtras(extras, app: app, puttingBack: true)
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

    func strayDeviceIsForgotten() { strayDeviceSeen = false }

    func strayBundleIgnored() {
        strayDeviceSeen = true
        setProblem(strayMessage)
    }

    func bundleNeedsNewerVersion(_ error: Error) { setProblem(Self.sentence(for: error, during: .syncing)) }

    func newerFormatGone() { clearProblem() }

    func syncIsTurningOff() {
        oldCopyPrompt = nil
        offerNewRecoveryKey = false
    }

    /// Off: what the screen showed goes, and so do the listener's failures and another device seen syncing.
    func syncWasTurnedOff() {
        listenerPolicy.resetFailures()
        strayDeviceSeen = false
        setFirstSyncMessage(nil)
        setProblem(nil)
        unreadableFolders = []
        refreshGroup()
        publish()
    }

    func joinWentThrough() { setProblem(nil) }

    func iCloudFetched(_ error: Error?, userStarted: Bool) {
        guard userStarted else { return }
        if error != nil { setProblem("iCloud couldn't be reached. Try again later.") } else { clearProblem() }
    }

    func syncWasTurnedOn() {
        setProblem(nil)
        strayDeviceSeen = false
        unreadableFolders = []
    }

    /// Saves in order, off the main actor. `DeviceSyncState.save` writes with the store's protection class.
    @discardableResult
    func saveStateFile(_ s: DeviceSyncState) -> Task<Void, Error> {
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
