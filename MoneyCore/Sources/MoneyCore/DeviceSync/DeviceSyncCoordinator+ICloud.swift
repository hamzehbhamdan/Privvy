import Foundation
import os

private let log = Logger(subsystem: "com.example.money", category: "devicesync")

/// iCloud, version 2 (design §6), over `DeviceSyncICloud`, which carries only sealed copies: the coordinator seals,
/// opens and decides; the transport never sees a key.
extension DeviceSyncCoordinator {
    /// Before anything goes into the group in iCloud (an epoch record, the recovery seals, a bundle): its epoch record
    /// must still be there. CKSyncEngine refetches the zone from the start on its own when its change token expires,
    /// and that fetch reports no deletions, so a group deleted meanwhile ("Delete old copy" after a restore elsewhere)
    /// would only go unreported. A record this device knows of, or one it put there or saw while the transport doesn't
    /// know yet, that no fetch, save or look-up reported since the last fetch began or its last upload is looked up by
    /// ID: gone closes the group, with nothing written; any other error writes nothing this time. Only a confirmed
    /// absence closes (a tombstone, a finished full fetch, the look-up). A record never put there nor seen has nothing
    /// to have been deleted.
    public func groupStillInICloud(_ t: any DeviceSyncICloud) async -> Bool {
        guard let g = keyring?.group, let state, state.groupNotice == nil else { return false }
        switch SyncGroupRules.beforeWriting(heard: t.epochRecordHeard(groupID: g.groupID),
                                            record: t.epochRecordPresence(groupID: g.groupID),
                                            seenIn: state.epochSeenIn, groupHex: ICloudRecords2.hex(g.groupID)) {
        case .write:
            return true
        case .closed:
            log.notice("icloud epoch record gone: the group was deleted")
        case .lookUp:
            do {
                guard try await t.lookUpEpochRecord(groupID: g.groupID) else {
                    log.notice("icloud epoch record gone on look-up: the group was deleted")
                    break
                }
                return true
            } catch {
                let code = (error as NSError).code
                log.error("icloud epoch look-up failed, code \(code, privacy: .public)")
                return false
            }
        }
        // Still this group (the keyring didn't move on meanwhile): sync stops as closed.
        if keyring?.group?.groupID == g.groupID { saveNotice(.closed) }
        return false
    }
}
