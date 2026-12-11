import Foundation
import MoneyCore
import os

private let log = Logger(subsystem: "com.example.money", category: "devicesync")

/// The iCloud deletes this device still owes (`DeviceSyncState.iCloudOwed`, Task 16 fix round 1): a group's recovery
/// seals (the bank logins sealed to a recovery key) once its recovery key is off or the group closed, this engine's
/// records from before the update once it leaves iCloud or uploads in the new format, and this device's own bundles when
/// leaving iCloud couldn't delete them. Each is saved as owed, with the
/// iCloud account it's owed in, before it's tried; tried in its own do/catch (so nothing else failing skips it); and
/// kept until that account confirms it: on later launches, activations and cycles, after this device left iCloud too,
/// with a transport made just for them. Another account never tries or confirms it (Q2). The person is told at once
/// when it waits in another account, else after a few failed tries.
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

    /// The records from before the update under `engineID` must go: owed (saved) first, then tried now. If sync's
    /// records can't be read, so it can't be kept owed, it's tried once now instead.
    func oweLegacyRecords(of engineID: String) async {
        if await owe(.legacyRecords, engineID) {
            await settleICloudDeletes()
        } else if let t = transport ?? ensureTransport() {
            do {
                try await t.removeLegacyRecords(engineID: engineID)
            } catch {
                let code = Self.code(error)
                log.error("icloud old records not deleted, and not kept owed, code \(code, privacy: .public)")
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
        guard let s = loadState() else {
            log.error("icloud delete couldn't be saved as owed: sync's records can't be read")
            return false
        }
        var account = switchedFromAccount ?? (iCloudSignedOut ? signedOutFrom : nil) ?? s.iCloudOwed.lastAccount
        if account == nil { account = await ICloudTransport.accountName() }
        guard state != nil else { return false }
        changeOutside { $0.iCloudOwed.owe(kind, id, in: account) }
        return true
    }

    /// The account this device syncs in, as the transport reports it (a sign-in, a switch once its Off is done), or
    /// as first learned with iCloud on. Kept opaque in the state file; never logged.
    func usedICloudAccount(_ account: String) {
        guard loadState() != nil, state?.iCloudOwed.lastAccount != account else { return }
        changeOutside { $0.iCloudOwed.usedAccount(account) }
    }

    /// With iCloud on and no account learned yet (a device updated from before this was kept): the one signed in.
    /// An account already learned changes only through the transport's sign-in or switch, never here, so a switch not
    /// yet reported can't move it.
    func learnICloudAccount() async {
        guard mode == .iCloud, !iCloudSignedOut, loadState()?.iCloudOwed.lastAccount == nil,
              let account = await ICloudTransport.accountName(), mode == .iCloud, !iCloudSignedOut,
              state?.iCloudOwed.lastAccount == nil else { return }
        usedICloudAccount(account)
    }

    /// Tries every delete still owed: `now` at once (just owed, a launch, a sign-in), otherwise (an activation, a
    /// cycle) at most once a minute. One asked for while a try runs follows it, so a delete owed meanwhile (Off during
    /// a launch's try) is tried too. Without an iCloud account, or in another account than the one they're owed in,
    /// nothing is tried and they wait. Logs op names and counts or codes only, never a group or engine ID.
    func settleICloudDeletes(now: Bool = true) async {
        guard let app, !app.isDemo, !AppProfile.isSyncTest, owedDeletes()?.isEmpty == false else { return }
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

    /// One try of every delete owed in the account signed in (and of those owed in no known account), each in its own
    /// do/catch: one that fails never skips another. What's owed in another account is left, and the person told.
    private func tryOwedDeletes() async {
        guard owedDeletes()?.isEmpty == false else { return }
        guard await ICloudTransport.accountStatus() == .available, let account = await ICloudTransport.accountName() else {
            changeOutside { $0.iCloudOwed.tryFailed() }
            log.notice("icloud deletes still owed: no iCloud account can be reached now")
            return
        }
        var items: [ICloudOwedDeletes.Item] = []
        changeOutside { items = $0.iCloudOwed.toTry(in: account) }
        if let left = state?.iCloudOwed.items.count, left > items.count {
            let leftCount = left - items.count
            log.notice("icloud deletes owed in another iCloud account: \(leftCount) left")
        }
        guard !items.isEmpty else { return }
        let made = transport == nil
        guard let t = transport ?? ensureTransport(outsideICloudMode: true) else { return }
        var failures = 0
        for item in items {
            // Withdrawn meanwhile (the key on again, an upload again): its records are new ones now.
            guard state?.iCloudOwed.items.contains(item) == true else { continue }
            // This device's own bundle goes only while it's out of iCloud: in iCloud, its next upload replaces it.
            if item.kind == .ownBundles, mode == .iCloud, item.id == keyring?.identity.deviceID.hex { continue }
            do {
                let found = try await delete(item, with: t)
                // The account read again (final review, I2): a switch while the delete ran ran it in the new account,
                // where "done" says nothing about the one it's owed in. The same transport too.
                let accountAfter = await ICloudTransport.accountName()
                if transport === t,
                   ICloudOwedDeletes.confirms(item, in: account, found: found, accountAfter: accountAfter) {
                    changeOutside { $0.iCloudOwed.confirmed(item, in: account) }
                } else {
                    failures += 1
                    log.notice("icloud delete not confirmed (the account changed, or nothing found for one owed in no known account): still owed")
                }
            } catch {
                failures += 1
                let code = Self.code(error)
                switch item.kind {
                case .recoverySeals: log.error("icloud recovery seals not deleted yet, code \(code, privacy: .public)")
                case .legacyRecords: log.error("icloud old records not deleted yet, code \(code, privacy: .public)")
                case .ownBundles: log.error("icloud old bundles not deleted yet, code \(code, privacy: .public)")
                }
            }
        }
        if failures > 0 {
            changeOutside { $0.iCloudOwed.tryFailed() }
            let leftCount = failures
            log.notice("icloud deletes still owed: \(leftCount) not confirmed")
        }
        // A transport made for these outside iCloud mode stops, unless something holding the gate (a restore, a turn
        // on) took it meanwhile.
        if made, mode != .iCloud, !gate.isBusy, transport === t { transport = nil }
    }

    /// Deletes `item`'s records in the account signed in. True if records were there: for one owed in no known
    /// account, the seals are looked up first (a delete of a record that isn't there succeeds too), and deleted only if
    /// found.
    private func delete(_ item: ICloudOwedDeletes.Item, with t: ICloudTransport) async throws -> Bool {
        switch item.kind {
        case .recoverySeals:
            // A name that isn't a group ID names no record in any account: nothing to delete anywhere, so it's done.
            guard let id = Self.groupID(hex: item.id) else { return true }
            if item.account == nil, !(try await t.recoverySealsFound(groupID: id)) { return false }
            try await t.publish(recovery: nil, banks: nil, groupID: id)
            return true
        case .legacyRecords:
            return try await t.removeLegacyRecords(engineID: item.id) > 0
        case .ownBundles:
            return try await t.removeBundles(device: item.id) > 0
        }
    }

    /// At most this often on an activation or a cycle, in seconds.
    static let settleInterval: TimeInterval = 60

    /// The deletes owed, from the state as loaded; with sync off, as saved (a device never set up makes none).
    private func owedDeletes() -> ICloudOwedDeletes? {
        (isOn ? loadState() : savedStateWhileOff())?.iCloudOwed
    }

    /// The plain line about deletes still owed after a few tries (`ICloudOwedDeletes.line`), as of the state loaded
    /// (`publish` calls it after every change).
    func refreshCleanupLine() {
        let line = state?.iCloudOwed.line
        if iCloudCleanupLine != line { iCloudCleanupLine = line }
    }

    /// A group ID from its 32 lowercase hex characters, or nil if it isn't one.
    nonisolated static func groupID(hex: String) -> Data? {
        guard hex.count == 32 else { return nil }
        var bytes: [UInt8] = []
        var index = hex.startIndex
        while index < hex.endIndex {
            let next = hex.index(index, offsetBy: 2)
            guard let byte = UInt8(hex[index..<next], radix: 16) else { return nil }
            bytes.append(byte)
            index = next
        }
        return Data(bytes)
    }
}
