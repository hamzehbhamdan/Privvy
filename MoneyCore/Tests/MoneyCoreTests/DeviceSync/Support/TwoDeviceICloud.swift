import Foundation
@testable import MoneyCore

/// A device's iCloud transport in the simulation: the world's zone (`SimCloud`) under the transport's own bookkeeping
/// (`ICloudBooks`: the ledger and the inbox, which are files, and what's known of each group's epoch record, which is
/// memory). What CKSyncEngine does in between is done here: a fetch reports what changed after its change token (from
/// none, the whole zone and no deletions), an upload may land late, and after every fetch each v1 record the zone is
/// known to hold is deleted (`ICloudUploadLedger.v1Names`), unless deletes fail (`SimCloud.failingDeletes`).
@MainActor
final class SimICloud: DeviceSyncICloud {
    let label: String
    /// The world whose zone this is. Nil for a device on its own: then nothing reaches iCloud.
    weak var world: SimWorld?
    private(set) var books = ICloudBooks()
    /// The change token CKSyncEngine's state holds (a file). 0 is none: the next fetch reads the whole zone.
    private(set) var token = 0
    /// The bundle last accepted: consumed next, it was merged.
    private var accepted: BundleHeader?
    /// The records this device saved (its epoch record and seals), as it saved them: CKSyncEngine doesn't fetch its
    /// own saves back, except in a fetch from scratch; another device's save of the same record comes down. Part of the
    /// engine's state (a file), so a relaunch keeps it.
    private var ownSaves: [String: ICloudPiece2] = [:]
    /// The device's clock, for the generation (milliseconds since 1970, or one more than the last).
    private let now: @MainActor () -> Date

    init(label: String, now: @escaping @MainActor () -> Date) {
        self.label = label
        self.now = now
        books.engineStarted(fresh: true)
    }

    // MARK: DeviceSyncICloud

    func fetchNow() async throws -> Bool {
        try fetch(after: token)
        return books.deliveryOpen && books.takeFullFetch()
    }

    func nextGeneration() -> UInt64? {
        books.ledger.generation = books.ledger.nextGeneration(now: now())
        return books.ledger.generation
    }

    /// Cut small (while a bundle fits in 64 such chunks), so even the simulation's bundles take a few chunks.
    func chunkBytes(for byteCount: Int) -> Int { byteCount <= 64 * 4096 ? 4096 : BundleSeal.chunkBytes }

    /// The bundle goes up at once, or lands on the world's next flush (CloudKit retrying it), maybe after a newer one.
    func upload(_ sealed: SealedBundle) async {
        guard let world else { return }
        books.uploading()
        books.ledger.ownDevices.insert(sealed.header.deviceID.hex)
        let delayed = world.rng.chance(world.faults.delayUpload)
        world.cloud.upload(sealed, delayed: delayed)
        world.note("\(label) uploads\(delayed ? " (late)" : "") at epoch \(sealed.header.epoch)")
    }

    func publish(epoch: Data, groupID: Data) async throws {
        guard let world else { throw SimDropped() }
        let piece = ICloudPiece2.epoch(group: ICloudRecords2.hex(groupID), payload: epoch)
        world.cloud.publish(epoch: epoch, group: groupID)
        books.saw(piece.recordName)
        ownSaves[piece.recordName] = piece
    }

    /// While deletes fail, one asked for throws and nothing changes.
    func publish(recovery: Data?, banks: Data?, groupID: Data) async throws {
        guard let world else { throw SimDropped() }
        let hex = ICloudRecords2.hex(groupID)
        let records: [(name: String, piece: ICloudPiece2?)] = [
            (ICloudRecords2.recoveryPrefix + hex, recovery.map { .recovery(group: hex, payload: $0) }),
            (ICloudRecords2.recoveryBanksPrefix + hex, banks.map { .recoveryBanks(group: hex, payload: $0) }),
        ]
        if world.cloud.failingDeletes, records.contains(where: { $0.piece == nil }) {
            world.note("\(label)'s iCloud deletes fail")
            throw DeviceSyncError.connectionFailed
        }
        for r in records {
            if let piece = r.piece {
                world.cloud.put(piece)
                books.saw(r.name)
                ownSaves[r.name] = piece
            } else {
                world.cloud.delete(r.name)
                books.gone(r.name)
                ownSaves[r.name] = nil
            }
        }
    }

    func ready(group: Data) -> [ICloudReady] {
        books.deliveryOpen ? books.inbox.ready(group: ICloudRecords2.hex(group)) : []
    }

    func recoverySeals() -> [Data] { books.recoverySeals() }

    func mark(for header: BundleHeader) -> SyncMark? { books.inbox.mark(for: header) }

    func accept(_ header: BundleHeader) {
        books.inbox.accept(header)
        accepted = header
    }

    /// A bundle consumed without being accepted first was refused when it was opened: the world counts it.
    func consume(_ header: BundleHeader) {
        if accepted != header {
            world?.refused += 1
            world?.note("\(label) refuses a bundle from iCloud")
        }
        accepted = nil
        books.inbox.consume(group: ICloudRecords2.hex(header.groupID), device: header.deviceID.hex,
                            chunkCount: header.chunkCount)
    }

    func prune(keeping group: Data, members: Set<SyncDeviceID>) { books.inbox.prune(keeping: group, members: members) }

    func epochRecordPresence(groupID: Data) -> EpochRecordPresence {
        books.epochPresence(ofGroup: ICloudRecords2.hex(groupID))
    }

    func epochRecordHeard(groupID: Data) -> Bool? { books.epochHeard[ICloudRecords2.hex(groupID)] }

    func lookUpEpochRecord(groupID: Data) async throws -> Bool {
        guard let world else { throw SimDropped() }
        let name = ICloudRecords2.epochPrefix + ICloudRecords2.hex(groupID)
        let found = world.cloud.epochRecord(of: groupID) != nil
        if found { books.saw(name) } else { books.gone(name) }
        return found
    }

    func newerFormat(group: Data) -> Int? { books.inbox.newerFormat(group: ICloudRecords2.hex(group)) }

    func recoverySealsFound(groupID: Data) async throws -> Bool {
        guard let world else { throw SimDropped() }
        return world.cloud.recovery(of: groupID) != nil || world.cloud.recoveryBanks(of: groupID) != nil
    }

    /// While deletes fail, throws and nothing changes.
    func removeBundles(device: String) async throws -> Int {
        guard let world else { throw SimDropped() }
        if world.cloud.failingDeletes { throw DeviceSyncError.connectionFailed }
        return world.cloud.removeBundles(of: device)
    }

    /// The one iCloud account both devices are signed in to.
    static func accountName() async -> String? { SimWorld.account }

    // MARK: What CKSyncEngine and the transport's files do

    /// CKSyncEngine's own refetch after its change token expired: the zone from the start and no deletions, in a fetch
    /// this device can't tell from any other.
    func refetchFromScratch() throws { try fetch(after: 0) }

    /// Each record changed after `token` is known from now on, but this device's own saves (outside a full fetch);
    /// this device's own bundles' records stay out of the inbox, a v1 record is only a name; then the deletions after
    /// it. A full fetch drops whatever it didn't see.
    private func fetch(after token: Int) throws {
        guard let world else { throw SimDropped() }
        books.fetchStarting()
        let changes = world.cloud.changes(since: token)
        for piece in changes.pieces {
            if token != 0, ownSaves[piece.recordName] == piece { continue }
            books.saw(piece.recordName)
            switch piece {
            case .legacy: continue
            case .manifest(_, let device, _), .chunk(_, let device, _, _):
                if books.ledger.ownDevices.contains(device) { continue }
            case .epoch, .recovery, .recoveryBanks: break
            }
            _ = books.inbox.receive(piece)
        }
        for name in changes.deleted { books.gone(name) }
        self.token = changes.token
        books.fetchFinished()
        deleteV1(in: world)
    }

    private func deleteV1(in world: SimWorld) {
        let names = books.ledger.v1Names()
        guard !names.isEmpty else { return }
        guard !world.cloud.failingDeletes else {
            world.note("\(label)'s deletes of the v1 records fail: they stay")
            return
        }
        for name in names.sorted() {
            world.cloud.delete(name)
            books.gone(name)
        }
        world.note("\(label) deletes the v1 records")
    }

    /// Leaving iCloud (`ICloudTransport.removeMyBundles`): this device's bundles, under every device ID it uploaded as,
    /// landed or not, come down, then everything is forgotten.
    func removeMyBundles() {
        for device in books.ledger.ownDevices { world?.cloud.removeBundles(of: device) }
        forgetAll()
    }

    /// Everything goes but the generation and the marks (a sign-out, a reset): the next fetch reads the whole zone.
    func forgetAll() {
        books.forgetAll()
        token = 0
        ownSaves = [:]
        books.engineStarted(fresh: true)
    }

    /// The app quits and opens again: the ledger and the inbox are read back from their files, the token stays with
    /// the engine's state, and what was in memory goes.
    func relaunch() throws {
        let d = JSONDecoder()
        var fresh = ICloudBooks()
        fresh.ledger = try d.decode(ICloudUploadLedger.self, from: JSONEncoder().encode(books.ledger))
        fresh.inbox = try d.decode(ICloudInbox2.self, from: JSONEncoder().encode(books.inbox))
        books = fresh
        books.engineStarted(fresh: token == 0)
    }

    /// The same files and memory as `other` (a copy of its device).
    func restore(from other: SimICloud) {
        books = other.books
        token = other.token
        ownSaves = other.ownSaves
    }
}
