import Foundation
import MoneyCore
import os
#if os(iOS)
import UIKit
#else
import AppKit
#endif

private let log = Logger(subsystem: "com.example.money", category: "devicesync")

/// iCloud: CloudKit's private database through `ICloudTransport`, every byte in `encryptedValues`: end-to-end encrypted only with Advanced Data Protection on; otherwise Apple holds the keys.
extension DeviceSyncController {
    /// Uploads this device's bundle if the other device lacks something in it; on an exchange, fetches too. A fetch
    /// isn't a sync: "last synced" moves only when a merge from the bound device is saved.
    func sendThroughICloud(_ work: DeviceSyncWork) async {
        guard let transport = ensureTransport(), let (snapshot, seq) = takeSnapshot() else { return }
        guard let built = await build(snapshot, seq: seq) else { return }
        if peerView.needsSend(built.bundle) {
            await transport.upload(built.data)
            peerView.sent(built.bundle)
        }
        guard work.anyExchange, !Task.isCancelled else { return }
        do {
            try await transport.fetchNow()
            if work.userStarted { clearProblem() }
        } catch {
            // Stopped by a background deadline: not a failure.
            if Task.isCancelled { return }
            failed(error, in: .fetch)
            if work.userStarted { setProblem("iCloud couldn't be reached. Try again later.") }
        }
    }

    func ensureTransport() -> ICloudTransport? {
        if let transport { return transport }
        // CloudKit only with iCloud chosen, never in a demo or the sync test profile.
        guard mode == .iCloud, !AppProfile.isSyncTest, let app, !app.isDemo, let files, let state else { return nil }
        let t = ICloudTransport(deviceID: state.deviceID, role: role, stateURL: files.iCloudState,
                                onAccountChange: { [weak self] change in
                                    Task { @MainActor in await self?.accountChanged(change) }
                                },
                                onRemoteBundle: { [weak self] data, handover in
                                    await self?.receiveFromICloud(data, handover: handover)
                                })
        transport = t
        return t
    }

    func accountChanged(_ change: ICloudTransport.AccountChange) async {
        switch change {
        case .signIn:
            iCloudSignedOut = false
            setProblem(nil)
            request { $0.exchange = true }
        case .signOut:
            iCloudSignedOut = true
            setProblem("Sign in to iCloud to sync.")
        case .switchAccounts:
            // Another Apple ID: its data is never merged into this one. Sync goes through Off (the group closes on the
            // main, a member leaves; the records and the undo copy start over), then iCloud comes back on as a fresh
            // first sync: a device that may lead makes a new group, and the other joins it with one scan.
            iCloudSignedOut = false
            guard await gate.enter() else { return }
            await turnOffHoldingGate(removeSyncedBanks: false, keepUndo: false)
            if loadState() != nil {
                saveMode(.iCloud)
                reloadGroup()
                do { try createGroupIfLeading() } catch { failed(error, in: .group) }
                registerForPushIfNeeded()
                publish()
            }
            gate.leave()
            request { $0.exchange = true }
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

    /// Removes this device's iCloud records and stops the transport. If iCloud can't be reached, the transport's
    /// local files are deleted instead, so turning iCloud on again starts clean (carry 18).
    func leaveICloud() async {
        loadState()
        guard let t = transport ?? ensureTransport() else {
            if let files { ICloudTransport.deleteLocalFiles(stateURL: files.iCloudState) }
            return
        }
        do {
            try await t.removeMyRecords()
            transport = nil
        } catch {
            let code = Self.code(error)
            log.error("icloud records not removed, code \(code, privacy: .public)")
            transport = nil
            if let files { ICloudTransport.deleteLocalFiles(stateURL: files.iCloudState) }
        }
    }
}
