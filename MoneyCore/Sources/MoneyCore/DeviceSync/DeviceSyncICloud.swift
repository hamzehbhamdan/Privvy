import Foundation

/// The iCloud calls a cycle makes, over sealed copies only: the app's `ICloudTransport`, or the two-device
/// simulation's zone. The coordinator seals, opens and decides; nothing here sees a key.
@MainActor
public protocol DeviceSyncICloud: AnyObject {
    /// Fetches what changed now. True if a full fetch (one that read the whole zone) finished since the last call.
    @discardableResult func fetchNow() async throws -> Bool
    /// The generation for this device's next bundle (it only grows), or nil while it can't be had.
    func nextGeneration() -> UInt64?
    /// How big each piece of a bundle of `byteCount` bytes is cut (`BundleSeal.seal`).
    func chunkBytes(for byteCount: Int) -> Int
    func upload(_ sealed: SealedBundle) async
    /// The group's epoch record up, confirmed by the server, or a throw.
    func publish(epoch: Data, groupID: Data) async throws
    /// The group's recovery seals up, or each one given as nil deleted, confirmed by the server, or a throw.
    func publish(recovery: Data?, banks: Data?, groupID: Data) async throws
    /// What's whole in the inbox for one group: its epoch record first, then bundles, then the recovery seals.
    func ready(group: Data) -> [ICloudReady]
    /// The rollback mark held for the device and group a bundle's header names.
    func mark(for header: BundleHeader) -> SyncMark?
    /// The mark rises: only after the bundle opened and was merged.
    func accept(_ header: BundleHeader)
    /// A bundle's pieces leave the inbox: it was merged, or refused for good.
    func consume(_ header: BundleHeader)
    /// Every piece that isn't of `group` (and, for bundles, one of `members`) leaves the inbox. Marks stay.
    func prune(keeping group: Data, members: Set<SyncDeviceID>)
    /// Whether the zone holds the group's epoch record, as last fetched (`ICloudBooks.epochPresence`).
    func epochRecordPresence(groupID: Data) -> EpochRecordPresence
    /// What was heard of the group's epoch record since the last fetch began or the last upload: true there, false
    /// deleted, nil nothing (`ICloudBooks.epochHeard`).
    func epochRecordHeard(groupID: Data) -> Bool?
    /// The group's epoch record looked up by ID: true if it's there. Gone counts as deleted from then on.
    func lookUpEpochRecord(groupID: Data) async throws -> Bool
    /// The format of a manifest of the group in the inbox that this version can't read, if there's one.
    func newerFormat(group: Data) -> Int?
    /// Whether the signed-in account holds either of the group's recovery seals, looked up by ID.
    func recoverySealsFound(groupID: Data) async throws -> Bool
    /// Deletes a device's bundles (its ID in lowercase hex), in any group: how many records were found and deleted.
    @discardableResult func removeBundles(device: String) async throws -> Int
    /// The signed-in account, opaque, to tell one account from another (`ICloudOwedDeletes`), or nil if it can't be
    /// had now. Never logged.
    static func accountName() async -> String?
}

extension DeviceSyncICloud {
    /// As big as a CloudKit record leaves room for.
    public func chunkBytes(for byteCount: Int) -> Int { BundleSeal.chunkBytes }
}

extension ICloudTransport: DeviceSyncICloud {}
