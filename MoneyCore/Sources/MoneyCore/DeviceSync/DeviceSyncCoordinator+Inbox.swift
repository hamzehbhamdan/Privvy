import Foundation
import os

private let log = Logger(subsystem: AppIdentity.main.baseID, category: "devicesync")

/// What arrived for the merge: queued oldest first, let go once a merge is done with it, or held for the unlock.
extension DeviceSyncCoordinator {
    /// A bundle that arrived. One opened from iCloud keeps its header: once the merge is done with it, its mark rises
    /// and its pieces go (`DeviceSyncICloud.accept`, `consume`); until then a relaunch lists it again. A delivery that
    /// waits for its merge (the Mac's Nearby session) is told once the bundle is merged, held or let go (`done`).
    public struct Arrival {
        public let bundle: DeviceSyncBundle
        let header: BundleHeader?
        var done: (@MainActor () -> Void)?
    }

    /// The bundles queued for the merge, oldest first.
    public var arrivedBundles: [DeviceSyncBundle] { inbox.map(\.bundle) }

    /// Queues a bundle for the merge: a member's opened from iCloud with its header, or one with none, of which
    /// nothing of iCloud's moves once it's merged (the Mac's reply over Nearby, the iPhone's bundle the Mac's listener
    /// took, or a restore's, opened under the old group).
    public func queue(_ bundle: DeviceSyncBundle, header: BundleHeader? = nil, done: (@MainActor () -> Void)? = nil) {
        inbox.append(Arrival(bundle: bundle, header: header, done: done))
    }

    /// A bundle with this header is queued for the merge or held for the unlock: it isn't opened again.
    func holdsICloudBundle(_ header: BundleHeader) -> Bool {
        (inbox + heldForUnlock).contains { $0.header == header }
    }

    /// The first `count` arrived bundles are done with (merged, or replaced by the one merged): let go. The marks rise
    /// only after a merge ran, so iCloud's `accepted` stays bounded by real members.
    func finishInbox(upTo count: Int) {
        let done = inbox.prefix(count)
        inbox.removeFirst(min(count, inbox.count))
        for item in done {
            if let header = item.header, let t = transports?.iCloudRunning {
                t.accept(header)
                t.consume(header)
            }
            item.done?()
        }
    }

    /// Merged while the iPhone was locked: the place lists and statement formats in it couldn't be taken. The bundles
    /// taken stay unacknowledged, held for a merge again once it's unlocked (`requeueHeldForUnlock`), so a newer edit
    /// of the other device's waiting in them isn't missed; their deliveries don't wait meanwhile. If the app stops
    /// first, iCloud delivers them again at the next launch.
    func holdForUnlock(upTo count: Int) {
        let taken = inbox.prefix(count)
        inbox.removeFirst(min(count, inbox.count))
        for var item in taken {
            item.done?()
            item.done = nil
            heldForUnlock.append(item)
        }
        let heldCount = heldForUnlock.count
        log.info("merged while locked, held count \(heldCount)")
    }

    /// At the start of a cycle: once the files can be read (`DeviceSyncHost.filesLocked`), the bundles held for the
    /// unlock go back to the front of the queue, to be merged again.
    func requeueHeldForUnlock() {
        guard !heldForUnlock.isEmpty, host?.filesLocked == false else { return }
        inbox.insert(contentsOf: heldForUnlock, at: 0)
        heldForUnlock = []
    }

    /// What's queued or held is let go unmerged (sync off, another iCloud account, a join), except bundles from the
    /// engines in `senders`: no mark moves and iCloud's pieces stay, to be read again if sync comes back in the same
    /// group; a delivery waiting stops.
    public func dropInbox(except senders: Set<String>) {
        let kept: (Arrival) -> Bool = { senders.contains($0.bundle.deviceID) }
        let dropped = (inbox + heldForUnlock).filter { !kept($0) }
        inbox = inbox.filter(kept)
        heldForUnlock = heldForUnlock.filter(kept)
        for item in dropped { item.done?() }
    }
}
