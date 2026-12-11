import Foundation
import MoneyCore
import os

private let log = Logger(subsystem: "com.example.money", category: "devicesync")

/// The iCloud deletes this device still owes (`DeviceSyncState.iCloudOwed`, Task 16 fix round 1): a group's recovery
/// seals (the bank logins sealed to a recovery key) once its recovery key is off or the group closed, and this engine's
/// records from before the update once it leaves iCloud or uploads in the new format. Each is saved as owed before it's
/// tried, tried in its own do/catch (so nothing else failing skips it), and kept until iCloud confirms it: on later
/// launches, activations and cycles, after this device left iCloud too, with a transport made just for them. They're
/// only ever tried in the iCloud account they were owed in. After a few failed tries the person is told.
extension DeviceSyncController {
    /// The recovery seals of `groupID` must go: owed (saved) first, then tried now. If sync's records can't be read,
    /// so it can't be kept owed, it's tried once now instead.
    func oweRecoverySeals(of groupID: Data) async {
        if owe({ $0.owe(sealsOf: Self.hex(groupID)) }) {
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
        if owe({ $0.owe(legacyOf: engineID) }) {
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

    /// Saves a delete as owed, without trying it yet; false if sync's records can't be read. During an account switch
    /// it's owed in the account switched from, and while signed out, in the account signed out of (another one signed
    /// in later would answer "not there" for records it never held).
    private func owe(_ change: @escaping (inout ICloudOwedDeletes) -> Void) -> Bool {
        guard loadState() != nil else {
            log.error("icloud delete couldn't be saved as owed: sync's records can't be read")
            return false
        }
        let account = switchedFromAccount ?? (iCloudSignedOut ? signedOutFrom : nil)
        changeOutside { s in
            change(&s.iCloudOwed)
            if let account { s.iCloudOwed.owed(in: account) }
        }
        return true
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

    /// One try of every delete owed, each in its own do/catch: one that fails never skips another.
    private func tryOwedDeletes() async {
        guard var owed = owedDeletes(), !owed.isEmpty else { return }
        guard await ICloudTransport.accountStatus() == .available, let account = await ICloudTransport.accountName() else {
            changeOutside { $0.iCloudOwed.tryFailed() }
            log.notice("icloud deletes still owed: no iCloud account can be reached now")
            return
        }
        guard owed.mayTry(in: account) else {
            changeOutside { $0.iCloudOwed.tryFailed() }
            log.notice("icloud deletes still owed in another iCloud account")
            return
        }
        changeOutside { _ = $0.iCloudOwed.mayTry(in: account) }
        let made = transport == nil
        guard let t = transport ?? ensureTransport(outsideICloudMode: true) else { return }
        var failures = 0
        for group in owed.recoverySeals.sorted() {
            do {
                // A name that isn't a group ID names no record: nothing to delete.
                if let id = Self.groupID(hex: group) { try await t.publish(recovery: nil, banks: nil, groupID: id) }
                changeOutside { $0.iCloudOwed.deleted(sealsOf: group) }
            } catch {
                failures += 1
                let code = Self.code(error)
                log.error("icloud recovery seals not deleted yet, code \(code, privacy: .public)")
            }
        }
        for engine in owed.legacyEngines.sorted() {
            do {
                try await t.removeLegacyRecords(engineID: engine)
                changeOutside { $0.iCloudOwed.deleted(legacyOf: engine) }
            } catch {
                failures += 1
                let code = Self.code(error)
                log.error("icloud records from before the update not deleted yet, code \(code, privacy: .public)")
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
