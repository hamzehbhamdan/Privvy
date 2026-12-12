import Foundation
import Testing
@testable import MoneyCore

/// A place-list file that couldn't be decoded (`MerchantMatchFile`): the lists in memory aren't the person's, so sync
/// reads the place lists as unknown. Nothing in them is sent or taken, and none is stamped deleted, so the other
/// device keeps every list. A list the person reviews before any sync doesn't end that: the state still holds the
/// stamps of the lists the file lost, and reading the lists without them would mark them deleted.
extension DeviceSyncApplyTests {
    static let places = DeviceSyncExtrasCodec.placeListPrefix
    typealias PlaceList = DeviceSyncExtrasCodec.PlaceList

    /// Two reviewed lists, as both devices hold them after syncing. Merchant keys are made up.
    static let syncedLists: [String: PlaceList] = [
        "coffee": PlaceList(title: "Coffee", decisions: ["test cafe": true, "test bakery": false]),
        "gas": PlaceList(title: "Gas", decisions: ["test fuel": true]),
    ]

    static func listExtras(_ lists: [String: PlaceList]) -> [String: Data] {
        DeviceSyncExtrasCodec.encode(.init(placeLists: lists))
    }

    static func placeListURL() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("place-lists-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent(MerchantMatchFile.name)
    }

    /// The iPhone's place-list file as it was after syncing, then damaged.
    static func damagedPlaceListFile() throws -> URL {
        let url = try placeListURL()
        var file = MerchantMatchFile(url: url)
        for (key, list) in syncedLists { file.review(key, title: list.title, list.decisions) }
        #expect(TestMatcher.lists(of: file) == syncedLists)
        try damagedBytes.write(to: url)
        return url
    }

    static let damagedBytes = Data("{\"lists\": {".utf8)

    /// What a relaunch reads from the file.
    static func relaunch(_ url: URL) -> (readiness: MerchantMatchFile.SyncReadiness, lists: [String: PlaceList]) {
        var file = MerchantMatchFile(url: url)
        return (file.syncReadiness(), TestMatcher.lists(of: file))
    }

    /// The app's `MerchantMatcher`, as Ask and sync use it: the lists in a `MerchantMatchFile`.
    actor TestMatcher {
        private var file: MerchantMatchFile

        init(_ url: URL) { file = MerchantMatchFile(url: url) }

        static func lists(of file: MerchantMatchFile) -> [String: PlaceList] {
            Dictionary(uniqueKeysWithValues: file.cache.reviewedPhrases.map {
                ($0.key, PlaceList(title: $0.title, decisions: file.cache.list($0.key) ?? [:]))
            })
        }

        var lists: [String: PlaceList] { Self.lists(of: file) }

        func readiness() -> MerchantMatchFile.SyncReadiness { file.syncReadiness() }

        /// The person saves a list in Ask.
        func review(_ phrase: String, title: String, _ decisions: [String: Bool]) {
            file.review(phrase, title: title, decisions)
        }

        /// What the app's `DeviceSyncController.letGoOfUnreadableFolders` does for the lists once a state is saved.
        func endDamage(after saved: DeviceSyncState) -> Bool {
            SyncExtras.mayLetGo(DeviceSyncExtrasCodec.placeListPrefix, after: saved) && file.endDamage()
        }

        /// What the app's `DeviceSyncExtras.collect` makes of the place lists on a device that isn't locked.
        func collect() -> SyncExtras {
            guard file.syncReadiness() == .ready else { return SyncExtras(unknownFolders: [places]) }
            return SyncExtras(listExtras(lists))
        }

        /// What the app's `DeviceSyncExtras.apply` does with them: an unknown folder, or one damaged since it was
        /// read, is left as it is.
        func apply(_ written: SyncExtras) throws {
            guard !written.unknownFolders.contains(places) else { return }
            switch file.syncReadiness() {
            case .notYet: throw DeviceSyncError.filesUnavailable
            case .damaged: return
            case .ready: break
            }
            let incoming = DeviceSyncExtrasCodec.decode(written.values).placeLists
            for (key, _) in file.cache.reviewedPhrases where incoming[key] == nil { file.removeList(key) }
            for (key, list) in incoming where lists[key] != list {
                file.removeList(key)
                file.review(key, title: list.title, list.decisions)
            }
        }
    }

    /// A device whose place lists are in `matcher`, everything else as `device` keeps it.
    static func io(_ device: FakeDevice, _ matcher: TestMatcher) -> DeviceSyncIO {
        var io = device.io
        io.readExtras = { await matcher.collect() }
        io.writeExtras = { try await matcher.apply($0) }
        return io
    }

    @Test func aListReviewedBeforeAnySyncLeavesEveryListOnTheOtherDevice() async throws {
        let url = try Self.damagedPlaceListFile()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let both = Self.listExtras(Self.syncedLists)
        #expect(both.count == 2)
        let phone = FakeDevice(store: phonePayload(note: "n"), extras: [:], state: syncedPhone(extras: both))
        let mac = FakeDevice(store: phonePayload(note: "n"), extras: both, state: syncedMac(extras: both))

        // Ask reads the damaged file, and the person reviews a new list before any sync.
        let matcher = TestMatcher(url)
        #expect(await matcher.readiness() == .damaged)
        await matcher.review("groceries", title: "Groceries", ["test market": true])

        // The iPhone syncs: nothing of the lists goes out, and none is stamped deleted.
        let sent = try await DeviceSyncApply.prepare(await phone.savedState, io: Self.io(phone, matcher), now: t1)
        #expect(!sent.state.stamps.stamps.contains { $0.key.hasPrefix(Self.places) && $0.value.deleted })
        #expect(!sent.bundle.edits.contains { $0.key.hasPrefix(Self.places) })

        // The Mac merges it and keeps every list.
        _ = try merged(try await DeviceSyncApply.mergeAndApply(sent.bundle, state: await mac.savedState, io: mac.io, now: t2))
        #expect(DeviceSyncExtrasCodec.decode(await mac.extras).placeLists == Self.syncedLists)
    }

    /// Once a saved state holds no place-list stamp, sync ends the damage: the list reviewed meanwhile goes to the Mac,
    /// and the Mac's lists come back.
    @Test func theDamageEndsOnceNoListStampIsLeftAndTheListsComeBack() async throws {
        let url = try Self.damagedPlaceListFile()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let both = Self.listExtras(Self.syncedLists)
        let phone = FakeDevice(store: phonePayload(note: "n"), extras: [:], state: syncedPhone(extras: both))
        let mac = FakeDevice(store: phonePayload(note: "n"), extras: both, state: syncedMac(extras: both))

        let matcher = TestMatcher(url)
        await matcher.review("groceries", title: "Groceries", ["test market": true])
        let onlyNew = ["grocery": PlaceList(title: "Groceries", decisions: ["test market": true])]
        #expect(await matcher.lists == onlyNew)
        #expect(await matcher.readiness() == .damaged)
        #expect(!(await matcher.endDamage(after: await phone.savedState)))

        // Still damaged: nothing of the lists goes out, the new one included.
        let first = try await DeviceSyncApply.prepare(await phone.savedState, io: Self.io(phone, matcher), now: t1)
        #expect(!first.bundle.edits.contains { $0.key.hasPrefix(Self.places) })

        // A merge while damaged takes nothing of the Mac's lists, and its saved state lets the damage end.
        let fromMac = try await DeviceSyncApply.prepare(await mac.savedState, io: mac.io, now: t2)
        try await mac.saveState(fromMac.state)
        _ = try merged(try await DeviceSyncApply.mergeAndApply(fromMac.bundle, state: first.state,
                                                               io: Self.io(phone, matcher), now: t2))
        #expect(await matcher.lists == onlyNew)
        #expect(await matcher.endDamage(after: await phone.savedState))
        #expect(await matcher.readiness() == .ready)

        // The Mac's lists come back to the iPhone, which keeps the one reviewed meanwhile, and a relaunch reads them all.
        _ = try merged(try await DeviceSyncApply.mergeAndApply(fromMac.bundle, state: await phone.savedState,
                                                               io: Self.io(phone, matcher), now: t3))
        let all = Self.syncedLists.merging(onlyNew) { a, _ in a }
        #expect(await matcher.lists == all)
        let reread = Self.relaunch(url)
        #expect(reread.readiness == .ready)
        #expect(reread.lists == all)

        // And the new one reaches the Mac, which still has all of its own.
        let fromPhone = try await DeviceSyncApply.prepare(await phone.savedState, io: Self.io(phone, matcher), now: t4)
        _ = try merged(try await DeviceSyncApply.mergeAndApply(fromPhone.bundle, state: await mac.savedState, io: mac.io,
                                                               now: t4.addingTimeInterval(10)))
        #expect(DeviceSyncExtrasCodec.decode(await mac.extras).placeLists == all)
    }

    /// When the damage can't be noted beside the file, the damaged file is its only record: a list the person saves
    /// isn't written over it (a relaunch would read only that list, with nothing to say it isn't all of them), and is
    /// written once sync ends the damage.
    @Test func damageThatCantBeNotedKeepsTheDamagedFileUntilSyncEndsIt() throws {
        let url = try Self.damagedPlaceListFile()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        var file = MerchantMatchFile(url: url)
        // A folder where the note goes, so it can't be written.
        try FileManager.default.createDirectory(at: try #require(file.damagedURL), withIntermediateDirectories: false)

        file.review("groceries", title: "Groceries", ["test market": true])
        let readiness = file.syncReadiness()
        #expect(readiness == .damaged)
        #expect(try Data(contentsOf: url) == Self.damagedBytes)

        let ended = file.endDamage()
        #expect(ended)
        let reread = Self.relaunch(url)
        #expect(reread.readiness == .ready)
        #expect(reread.lists == ["grocery": PlaceList(title: "Groceries", decisions: ["test market": true])])
    }
}
