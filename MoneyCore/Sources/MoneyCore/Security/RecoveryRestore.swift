import Foundation

/// The token half of a restore with the recovery key (design §8, "Bank logins stay linked"): it opens the sealed bank
/// logins, writes the tokens of the banks that stay linked into this device's vault, and puts the old main device's
/// data on this device with those banks linked, so they carry on as the same Items with no relinking. It lives outside
/// `DeviceSync`, as `RecoveryBankLogins` does, so sync code never touches a token or a cursor: it plans with item IDs
/// only (`DeviceSyncRestore.plan`).
public enum RecoveryRestore {
    /// In this order:
    /// 1. Opens the logins with the recovery key (`RecoveryBankLogins.open`): a seal of another group than `groupID`,
    ///    or one the recovery key's MAC key didn't make, is `.forged`. A seal of any epoch of this group is taken: its
    ///    MAC proves the main made it, and an older one only means an older cursor (the first refresh replays what the
    ///    restore holds, in place) or a bank it lacks (marked to relink). A nil payload means no logins. A login with an
    ///    empty token counts as none.
    /// 2. Asks `plan` what to restore, given the items that have a login.
    /// 3. Writes the token of each item in the plan's `keepLinked` into `vault`, before the import, so a failed import
    ///    never leaves a linked item without its token. A vault error is thrown as it is, and nothing is imported.
    /// 4. Imports the plan's payload, keeping those items linked with their sealed cursors
    ///    (`StoreActor.importPayload(_:keepingLinked:)`). If the import throws, the store is as it was and the vault
    ///    keeps the tokens: the next try writes the same ones again.
    ///
    /// Returns the plan. An item in its `keepLinked` without a login is marked to relink like any other.
    public static func apply(banksPayload: Data?, groupID: Data, key: RecoveryKey, vault: any SecretVault,
                             store: StoreActor, progress: (@Sendable (Double) -> Void)? = nil,
                             plan: (Set<String>) -> RestorePlan) async throws -> RestorePlan {
        let logins = try banksPayload.map { try RecoveryBankLogins.open($0, groupID: groupID, with: key).logins } ?? []
        let usable = logins.filter { !$0.accessToken.isEmpty }
        let restore = plan(Set(usable.map(\.itemID)))
        var cursors: [String: String?] = [:]
        for login in usable where restore.keepLinked.contains(login.itemID) {
            try vault.setAccessToken(login.accessToken, itemID: login.itemID)
            cursors.updateValue(login.cursor, forKey: login.itemID)
        }
        try await store.importPayload(restore.payload, keepingLinked: cursors, progress: progress, origin: .merge)
        return restore
    }
}
