import Foundation
import MoneyCore
import os

private let log = Logger(subsystem: "com.example.money", category: "devicesync")

/// The iCloud deletes this device still owes (`DeviceSyncState.iCloudOwed`, Task 16 fix round 1): a group's recovery
/// seals (the bank logins sealed to a recovery key) once its recovery key is off or the group closed, and this device's
/// own bundles when leaving iCloud couldn't delete them. Each is saved as owed, with the iCloud account it's owed in,
/// before it's tried; tried in its own do/catch (so nothing else failing skips it); and kept until that account confirms
/// it: on later launches, activations and cycles, after this device left iCloud too, with a transport made just for
/// them. Another account never tries or confirms it (Q2). The person is told at once when it waits in another account,
/// else after a few failed tries.
extension DeviceSyncController {
    typealias OwedKind = ICloudOwedDeletes.Item.Kind

    /// The recovery seals of `groupID` must go: owed (saved) first, then tried now. If sync's records can't be read,
    /// so it can't be kept owed, it's tried once now instead.
    func oweRecoverySeals(of groupID: Data) async {
        if await owe(.recoverySeals, Self.hex(groupID)) {
            await settleICloudDeletes()
        } else if let t = transport ?? ensureTransport() {
            do {
                try await t.publish(recovery: nil, banks: nil, groupID: groupID)
            } catch {
                let code = Self.code(error)
                log.error("icloud recovery seals not deleted, and not kept owed, code \(code, privacy: .public)")
            }
        }
    }

    /// This device's own bundles that leaving iCloud couldn't delete (final review, minor 1): owed (saved), and tried on
    /// the next launch, activation or cycle, with a transport made for them (the one that failed is gone, its files
    /// deleted).
    func oweOwnBundles(of devices: Set<String>) async {
        for device in devices.sorted() { _ = await owe(.ownBundles, device) }
    }

    /// Saves a delete as owed, without trying it yet; false if sync's records can't be read. It's owed in the account
    /// it's in: the one switched from during an account switch, the one signed out of while signed out, else the one
    /// this device last synced in (`ICloudOwedDeletes.lastAccount`), else the one signed in now. The account synced in
    /// comes before the one signed in: after a switch not yet reported, the one signed in is the new one, which never
    /// held the records. If none is known, it's owed in no known account (and only found records confirm it).
    private func owe(_ kind: OwedKind, _ id: String) async -> Bool {
        guard let s = core.loadState() else {
            log.error("icloud delete couldn't be saved as owed: sync's records can't be read")
            return false
        }
        var account = switchedFromAccount ?? (iCloudSignedOut ? signedOutFrom : nil) ?? s.iCloudOwed.lastAccount
        if account == nil { account = await ICloudTransport.accountName() }
        guard state != nil else { return false }
        core.changeOutside { $0.iCloudOwed.owe(kind, id, in: account) }
        return true
    }

    /// The account this device syncs in, as the transport reports it (a sign-in, a switch once its Off is done), or
    /// as first learned with iCloud on. Kept opaque in the state file; never logged.
    func usedICloudAccount(_ account: String) {
        guard core.loadState() != nil, state?.iCloudOwed.lastAccount != account else { return }
        core.changeOutside { $0.iCloudOwed.usedAccount(account) }
    }

    /// With iCloud on and no account learned yet (a device updated from before this was kept): the one signed in.
    /// An account already learned changes only through the transport's sign-in or switch, never here, so a switch not
    /// yet reported can't move it.
    func learnICloudAccount() async {
        guard mode == .iCloud, !iCloudSignedOut, core.loadState()?.iCloudOwed.lastAccount == nil,
              let account = await ICloudTransport.accountName(), mode == .iCloud, !iCloudSignedOut,
              state?.iCloudOwed.lastAccount == nil else { return }
        usedICloudAccount(account)
    }

    /// Tries every delete still owed: `now` at once (just owed, a launch, a sign-in), otherwise (an activation, a
    /// cycle) at most once a minute. One asked for while a try runs follows it, so a delete owed meanwhile (Off during
    /// a launch's try) is tried too. Without an iCloud account, or in another account than the one they're owed in,
    /// nothing is tried and they wait. Logs op names and counts or codes only, never a group or engine ID.
    func settleICloudDeletes(now: Bool = true) async {
        guard let app, !app.isDemo, !AppProfile.isSyncTest, core.owedICloudDeletes()?.isEmpty == false else { return }
        guard !settlingDeletes else {
            settleAgain = true
            return
        }
        if !now, let tried = settleTriedAt, Date().timeIntervalSince(tried) < Self.settleInterval { return }
        settlingDeletes = true
        defer {
            settlingDeletes = false
            refreshCleanupLine()
        }
        repeat {
            settleAgain = false
            settleTriedAt = Date()
            await tryOwedDeletes()
        } while settleAgain
    }

    /// One try of the deletes owed in the account signed in (`DeviceSyncCoordinator.tryOwedDeletes`), with the running
    /// transport or one made for them. Without an account that can be reached, nothing is tried and the try counts.
    private func tryOwedDeletes() async {
        guard core.owedICloudDeletes()?.isEmpty == false else { return }
        guard await ICloudTransport.accountStatus() == .available, let account = await ICloudTransport.accountName() else {
            core.changeOutside { $0.iCloudOwed.tryFailed() }
            log.notice("icloud deletes still owed: no iCloud account can be reached now")
            return
        }
        let made = transport == nil
        var used: ICloudTransport?
        await core.tryOwedDeletes(in: account, transport: {
            used = transport ?? ensureTransport(outsideICloudMode: true)
            return used
        }, isRunning: { $0 === transport })
        // A transport made for these outside iCloud mode stops, unless something holding the gate (a restore, a turn
        // on) took it meanwhile.
        if made, let used, mode != .iCloud, !gate.isBusy, transport === used { transport = nil }
    }

    /// At most this often on an activation or a cycle, in seconds.
    static let settleInterval: TimeInterval = 60

    /// The plain line about deletes still owed after a few tries (`ICloudOwedDeletes.line`), as of the state loaded
    /// (`publish` calls it after every change).
    func refreshCleanupLine() {
        let line = state?.iCloudOwed.line
        if iCloudCleanupLine != line { iCloudCleanupLine = line }
    }
}
