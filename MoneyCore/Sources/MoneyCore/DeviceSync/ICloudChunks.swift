import CloudKit
import Foundation

/// Where the iCloud copy lives: the private database of the app's container (`AppIdentity.iCloudContainer`), zone
/// `DeviceSync`. The records are version 2 (`ICloudRecords2`), every one sealed before it's built. The v1 format is
/// gone: its records are never read, only found by name (`ICloudPiece2.legacy`) so they can be deleted.
public enum ICloudChunks {
    public static let containerID = AppIdentity.main.iCloudContainer
    public static let zoneName = "DeviceSync"

    public static func zoneID() -> CKRecordZone.ID {
        CKRecordZone.ID(zoneName: zoneName, ownerName: CKCurrentUserDefaultName)
    }

    /// The v1 names: `manifest-<engine ID>` and `chunk-<engine ID>-<index>`.
    static let legacyManifestPrefix = "manifest-"
    static let legacyChunkPrefix = "chunk-"

    /// The engine ID a v1 record name belongs to, or nil for any other name. Engine IDs may contain dashes: a chunk's
    /// index is whatever follows the last one.
    static func legacyOwner(ofRecordName name: String) -> String? {
        if name.hasPrefix(legacyManifestPrefix) {
            let device = String(name.dropFirst(legacyManifestPrefix.count))
            return device.isEmpty ? nil : device
        }
        guard name.hasPrefix(legacyChunkPrefix) else { return nil }
        let rest = name.dropFirst(legacyChunkPrefix.count)
        guard let dash = rest.lastIndex(of: "-") else { return nil }
        let device = rest[..<dash]
        let digits = rest[rest.index(after: dash)...]
        guard !device.isEmpty, let index = Int(digits), index >= 0, String(index) == digits else { return nil }
        return String(device)
    }

    /// Sort key for sending: v2 chunk saves first, then deletions, then manifests, epoch and recovery records last, so
    /// a reader never sees a manifest before the chunks it names.
    static func sendOrder(_ recordName: String, isSave: Bool) -> (Int, Int) {
        guard isSave else { return (1, 0) }
        switch ICloudRecords2.parse(name: recordName) {
        case .chunk(_, _, let index)?: return (0, Int(index))
        case .manifest?: return (2, 0)
        case .epoch?, .recovery?, .recoveryBanks?: return (3, 0)
        case nil: return (4, 0)
        }
    }
}
