import CloudKit
import Foundation
import MoneyCore
import os
#if os(iOS)
import UIKit
#else
import AppKit
#endif

private let log = Logger(subsystem: AppIdentity.main.baseID, category: "devicesync")

/// iCloud, version 2 (design §6): CloudKit's private database through `ICloudTransport`, which carries only sealed
/// copies. The coordinator runs the cycle (`DeviceSyncCoordinator.sendThroughICloud`); here are the transport, the
/// account it's signed in to, and leaving it.
extension DeviceSyncController {
    // MARK: The transport

    /// The running transport, made if there's none. `outsideICloudMode`: a restore runs from Off too (and turns iCloud
    /// on), and deletes still owed in iCloud are made after this device left it.
    func ensureTransport(outsideICloudMode: Bool = false) -> ICloudTransport? {
        if let transport { return transport }
        // CloudKit only with iCloud chosen (or for a restore or owed deletes), never in a demo or the sync test profile.
        guard mode == .iCloud || outsideICloudMode, !AppProfile.isSyncTest, let app, !app.isDemo,
              let files else { return nil }
        let t = ICloudTransport(stateURL: files.iCloudState,
                                onAccountChange: { [weak self] change in
                                    Task { @MainActor in await self?.accountChanged(change) }
                                },
                                onArrival: { [weak self] in
                                    Task { @MainActor in self?.cycles.request { $0.exchange = true } }
                                })
        transport = t
        core.iCloudRun = ICloudRun()
        if mode == .iCloud { Task { await core.learnICloudAccount() } }
        return t
    }

    func iCloud(evenIfOff: Bool) -> (any DeviceSyncICloud)? { ensureTransport(outsideICloudMode: evenIfOff) }

    var iCloudRunning: (any DeviceSyncICloud)? { transport }

    func stopICloud(_ t: any DeviceSyncICloud) { if transport === t { transport = nil } }

    func iCloudForRestore() async throws -> any DeviceSyncICloud {
        if mode == .off {
            await checkICloud()
            if iCloudAvailable != true {
                if await ICloudTransport.accountStatus() == .noAccount { throw DeviceSyncCoordinator.RestoreFailure.signedOut }
                throw DeviceSyncError.connectionFailed
            }
        }
        guard let t = ensureTransport(outsideICloudMode: true) else { throw DeviceSyncError.connectionFailed }
        return t
    }

    func accountChanged(_ change: ICloudTransport.AccountChange) async {
        // A transport running outside iCloud mode is only there for owed deletes: an account change touches nothing
        // else (the deletes stay owed in their own account), but the account this device would sync in is now the one
        // signed in, so a delete owed later (iCloud on, then off) is owed there, not in the one before (final review, I3).
        guard mode == .iCloud else {
            switch change {
            case .signIn(let current):
                core.signedOutFrom = nil
                core.usedICloudAccount(current.recordName)
                await core.settleICloudDeletes(now: true)
            case .signOut(let previous):
                core.signedOutFrom = previous.recordName
            case .switchAccounts(_, let current):
                core.signedOutFrom = nil
                core.usedICloudAccount(current.recordName)
            @unknown default:
                break
            }
            return
        }
        switch change {
        case .signIn(let current):
            core.iCloudSignedOut = false
            core.signedOutFrom = nil
            core.usedICloudAccount(current.recordName)
            setProblem(nil)
            cycles.request { $0.exchange = true }
            await core.settleICloudDeletes(now: true)
        case .signOut(let previous):
            core.iCloudSignedOut = true
            core.signedOutFrom = previous.recordName
            setProblem("Sign in to iCloud to sync.")
        case .switchAccounts:
            // Another Apple ID: its data is never merged into this one. CloudKit already writes to the new account, so
            // the main's close can't reach the old one any more: it isn't published (into the new account, the old
            // members could never see it). Sync goes through Off (the group closes on the main, a member leaves; the
            // records and the undo copy start over), then iCloud comes back on as a fresh first sync: a device that may
            // lead makes a new group, and the other waits to be added with one scan.
            core.iCloudSignedOut = false
            log.notice("icloud account switched: the close isn't published into the new account")
            guard await gate.enter() else { return }
            // What Off owes in iCloud (the recovery seals, this device's own bundles) is the old account's.
            if case .switchAccounts(let previous, _) = change { core.switchedFromAccount = previous.recordName }
            await core.turnOff(removeSyncedBanks: false, keepUndo: false, publishClose: false)
            core.switchedFromAccount = nil
            if core.loadState() != nil {
                // From here on this device syncs in the new account.
                if case .switchAccounts(_, let current) = change { core.usedICloudAccount(current.recordName) }
                core.saveMode(.iCloud)
                reloadGroup()
                do { try core.createGroupIfLeading() } catch { failed(error, in: .group) }
                registerForPushIfNeeded()
                publish()
            }
            gate.leave()
            cycles.request { $0.exchange = true }
        @unknown default:
            break
        }
    }

    func registerForPushIfNeeded() {
        guard mode == .iCloud, let app, !app.isDemo else { return }
        #if os(iOS)
        UIApplication.shared.registerForRemoteNotifications()
        #else
        NSApplication.shared.registerForRemoteNotifications()
        #endif
    }

    /// Leaving iCloud: this device's own bundles come down (never the group's epoch record or seals, so the "seen"
    /// memory stays and coming back checks it), and the transport stops. If iCloud can't be reached, its local files are
    /// deleted instead, so turning iCloud on again starts with a full fetch; the bundles stay owed.
    func leaveICloud() async {
        guard let t = transport ?? ensureTransport() else {
            if let files { ICloudTransport.deleteLocalFiles(stateURL: files.iCloudState) }
            return
        }
        transport = nil
        let devices = t.ownDevices()
        do {
            try await t.removeMyBundles()
        } catch {
            let code = Self.code(error)
            log.error("icloud bundles not removed, code \(code, privacy: .public)")
            if let files { ICloudTransport.deleteLocalFiles(stateURL: files.iCloudState) }
            // Owed, so they're never left behind: tried on the next launch, activation or cycle (final review, minor 1).
            await core.oweOwnBundles(of: devices)
        }
    }

    nonisolated static func hex(_ data: Data) -> String { data.map { String(format: "%02x", $0) }.joined() }
}
