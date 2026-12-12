import Foundation
import MoneyCore
import os

private let log = Logger(subsystem: "com.example.money", category: "devicesync")

/// The recovery key and the restore (design §8). Turning the key on or off and the restore are the coordinator's
/// (`DeviceSyncCoordinator.makeRecoveryKey`, `confirmRecovery`, `turnOffRecovery`, `restore(with:)`): only the main
/// turns the key on or off, only in iCloud mode, every change a full rekey. Here is what the screen shows of them.
extension DeviceSyncController {
    /// This device's group has a recovery key.
    var isRecoveryOn: Bool { keyring?.group?.recoveryKey != nil }

    /// "Restore with recovery key" is offered: on a device that can hold the bank links, with no group (a keyring that
    /// can't be read now is never "no group") and no bank linked here (the import replaces the store, and would leave a
    /// linked bank's token behind), with sync off or in iCloud mode. A device that may lead makes its group as soon as
    /// iCloud is on (carry 23), so in practice it runs from Off, as Task 13's simulation does, and turns iCloud on.
    /// Never in the sync test profile, which is barred from iCloud.
    var canRestore: Bool {
        guard core.canHoldBankLinks, mode != .nearby, !AppProfile.isSyncTest, let app, !app.isDemo,
              !app.hasBanksLinkedHere else { return false }
        if case .failure? = core.keyringRead { return false }
        return keyring?.group == nil
    }

    // MARK: Confirming a new key

    /// `DeviceSyncCoordinator.confirmRecovery`: once it went through, the offer of a new key after a restore goes.
    @discardableResult
    func confirmRecovery(lastGroup typed: String) async throws -> Bool {
        guard try await core.confirmRecovery(lastGroup: typed) else { return false }
        offerNewRecoveryKey = false
        return true
    }

    // MARK: Restore

    /// The coordinator's `restore(with:)` from the key as typed; once it went through, the old group is offered for
    /// deletion (`oldCopyPrompt`) and a new recovery key is offered. A transport made for a restore from Off that
    /// didn't go through stops.
    func restore(withRecoveryKey typed: String) async throws {
        guard canRestore else { throw DeviceSyncError.notInGroup }
        let key = try RecoveryKey(typed: typed)
        let wasOff = mode == .off
        defer { if wasOff, mode == .off { transport = nil } }
        let (plan, oldGroup) = try await core.restore(with: key)
        let relinkCount = plan.relink.count
        log.notice("restored with the recovery key, relink count \(relinkCount, privacy: .public)")
        if wasOff { registerForPushIfNeeded() }
        oldCopyPrompt = .afterRestore(Self.hex(oldGroup))
        offerNewRecoveryKey = true
        publish()
        cycles.request { $0.exchange = true }
    }

    // MARK: The old copy

    /// After an exchange on the main: groups other than its own that hold bundles in iCloud are a copy it can't read (a
    /// fresh setup without the recovery key), offered for deletion, unless the person already kept them this run. An
    /// old group after a restore is offered as that instead.
    func offerOldCopies() {
        guard isMain, let g = keyring?.group, let t = transport else { return }
        if case .afterRestore? = oldCopyPrompt { return }
        let unreadable = t.unreadableGroups(current: g.groupID).subtracting(oldCopiesKept)
        let prompt: OldCopyPrompt? = unreadable.isEmpty ? nil : .unreadable(unreadable)
        if oldCopyPrompt != prompt { oldCopyPrompt = prompt }
    }

    /// The person chose to keep the old copy for now: not offered again this run.
    func keepOldCopy() {
        switch oldCopyPrompt {
        case .afterRestore(let g)?: oldCopiesKept.insert(g)
        case .unreadable(let gs)?: oldCopiesKept.formUnion(gs)
        case nil: break
        }
        oldCopyPrompt = nil
    }

    /// "Delete old copy": every record of the old group (or groups), by group ID only, never this device's own group.
    func deleteOldCopy() async {
        guard let prompt = oldCopyPrompt, let t = ensureTransport() else { return }
        let current = keyring?.group.map { Self.hex($0.groupID) }
        let groups: Set<String>
        switch prompt {
        case .afterRestore(let g): groups = [g]
        case .unreadable(let gs): groups = gs
        }
        do {
            for group in groups.sorted() where group != current {
                try await t.removeRecords(groupID: group)
            }
            oldCopyPrompt = nil
        } catch {
            failed(error, in: .group)
            setProblem("iCloud couldn't be reached. Try again later.")
        }
    }
}
