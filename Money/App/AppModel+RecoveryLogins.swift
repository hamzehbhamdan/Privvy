import CryptoKit
import Foundation
import MoneyCore

/// The bank logins the recovery key seals, and the restore that opens them (design §8). They're kept here, outside
/// device sync: the sync controller gets only sealed bytes and a restore's plan, never an access token.
extension AppModel {
    /// This device's bank logins (each linked bank's access token and cursor, read from the vault), sealed to the
    /// group's recovery public key with the MAC key the main keeps: a `SyncRecoveryBanks` payload. Never the Plaid
    /// client ID or secret.
    func sealedBankLogins(groupID: Data, epoch: UInt32, recoveryPublicKey: Data, macKey: SymmetricKey) async throws -> Data {
        let items = try await syncedStore.exportPayload().items
        let logins = try RecoveryBankLogins.current(vault: vault, items: items)
        return try RecoveryBankLogins.seal(logins, groupID: groupID, epoch: epoch, to: recoveryPublicKey, macKey: macKey)
    }

    /// A restore with the recovery key: the old main's sealed logins are opened with the key and their tokens written to
    /// this device's vault, then the plan's payload replaces the store (`RecoveryRestore.apply`). `progress` hears the
    /// import's share done, from 0 to 1.
    func applyRestore(banksPayload: Data?, groupID: Data, key: RecoveryKey,
                      progress: (@Sendable (Double) -> Void)? = nil,
                      plan: @escaping @Sendable (Set<String>) -> RestorePlan) async throws -> RestorePlan {
        try await RecoveryRestore.apply(banksPayload: banksPayload, groupID: groupID, key: key, vault: vault,
                                        store: syncedStore, progress: progress, plan: plan)
    }
}
