import Foundation

/// The iCloud calls a cycle makes, over sealed copies only: the app's `ICloudTransport` (each call is described
/// there), or the two-device simulation's zone. The coordinator seals, opens and decides; nothing here sees a key.
@MainActor
public protocol DeviceSyncICloud: AnyObject {
    @discardableResult func fetchNow() async throws -> Bool
    func nextGeneration() -> UInt64?
    /// How big each piece of a bundle of `byteCount` bytes is cut (`BundleSeal.seal`).
    func chunkBytes(for byteCount: Int) -> Int
    func upload(_ sealed: SealedBundle) async
    func publish(epoch: Data, groupID: Data) async throws
    func publish(recovery: Data?, banks: Data?, groupID: Data) async throws
    func ready(group: Data) -> [ICloudReady]
    /// The recovery seals of every group in the inbox (for a restore, before this device has a group).
    func recoverySeals() -> [Data]
    func mark(for header: BundleHeader) -> SyncMark?
    /// The mark rises: only after the bundle opened and was merged.
    func accept(_ header: BundleHeader)
    /// A bundle's pieces leave the inbox: it was merged, or refused for good.
    func consume(_ header: BundleHeader)
    func prune(keeping group: Data, members: Set<SyncDeviceID>)
    func epochRecordPresence(groupID: Data) -> EpochRecordPresence
    /// What was heard of the group's epoch record since the last fetch began or the last upload: true there, false
    /// deleted, nil nothing (`ICloudBooks.epochHeard`).
    func epochRecordHeard(groupID: Data) -> Bool?
    func lookUpEpochRecord(groupID: Data) async throws -> Bool
    func newerFormat(group: Data) -> Int?
    func recoverySealsFound(groupID: Data) async throws -> Bool
    @discardableResult func removeBundles(device: String) async throws -> Int
    /// The signed-in account, opaque, or nil if it can't be had now. Never logged.
    static func accountName() async -> String?
}

extension DeviceSyncICloud {
    /// As big as a CloudKit record leaves room for.
    public func chunkBytes(for byteCount: Int) -> Int { BundleSeal.chunkBytes }
}

extension ICloudTransport: DeviceSyncICloud {}
