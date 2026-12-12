import Foundation
import Testing
@testable import MoneyCore

/// A saved-layout library that couldn't be decoded and was set aside (`ImportLibraryFile.load`): the import screens
/// start from an empty library, but sync must never read that as "no layouts". Until no stamp of a saved layout is
/// left on this device, the folder is unknown: nothing in it is sent or taken, and none is stamped deleted, so the
/// other device keeps every layout. Then the layouts read again, and the other device's come back. A library that
/// can't be opened is locked only on a locked iPhone; anywhere else no unlock will open it, so it's unknown too, and a
/// merge isn't held for it.
extension DeviceSyncApplyTests {
    static let layouts = DeviceSyncExtrasCodec.importFormatPrefix

    /// The app's library file, as `ImportLibrary` keeps it: the saved layouts and the fingerprints of imported files.
    struct TestLibrary: Codable, Equatable, Sendable {
        var templates: [StatementTemplate] = []
        var valueLayouts: [ValueLayout] = []
        var importedFiles: [String] = []
    }

    static func uuid(_ suffix: String) -> UUID { UUID(uuidString: "00000000-0000-4000-8000-0000000000\(suffix)")! }

    static func template(_ suffix: String, _ name: String) -> StatementTemplate {
        StatementTemplate(id: uuid(suffix), name: name, kind: .csv, markers: [name.lowercased()], dateFormat: "MM/dd/yyyy",
                          amountStyle: .minusIsOut,
                          csv: .init(headers: ["date", "details", "amount"], date: 0, description: [1], amount: 2),
                          createdAt: t0)
    }

    /// Two statement templates and an investment layout, as both devices hold them after syncing.
    static let synced = TestLibrary(
        templates: [template("01", "Test Bank Checking"), template("02", "Test Card")],
        valueLayouts: [ValueLayout(id: uuid("03"), name: "Test Retirement", markers: ["test plan"],
                                   closingKey: "ending balance", openingKey: nil, accountID: nil, createdAt: t0)],
        importedFiles: ["fingerprint-1"])

    static func extras(_ library: TestLibrary) -> [String: Data] {
        DeviceSyncExtrasCodec.encode(.init(templates: library.templates, layouts: library.valueLayouts))
    }

    static func libraryFile() throws -> ImportLibraryFile {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("import-library-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return ImportLibraryFile(url: dir.appendingPathComponent(ImportLibraryFile.name))
    }

    /// What the app's `DeviceSyncExtras.collect` makes of the library: the saved layouts as extras, or the folder named
    /// locked or unknown.
    static func collect(_ file: ImportLibraryFile, deviceLocked: Bool = false) -> SyncExtras {
        switch file.readForSync(TestLibrary.self, empty: TestLibrary(), deviceLocked: deviceLocked) {
        case .read(let library): SyncExtras(extras(library))
        case .locked: SyncExtras(lockedFolders: [layouts])
        case .unknown: SyncExtras(unknownFolders: [layouts])
        }
    }

    /// What the app's `DeviceSyncExtras.apply` does with the saved layouts: an unknown folder is left as it is.
    static func apply(_ written: SyncExtras, to file: ImportLibraryFile) throws {
        guard !written.unknownFolders.contains(layouts) else { return }
        guard case .read(var library) = file.readForSync(TestLibrary.self, empty: TestLibrary(), deviceLocked: false)
        else { throw DeviceSyncError.filesUnavailable }
        let v = DeviceSyncExtrasCodec.decode(written.values)
        library.templates = v.templates.sorted { $0.name < $1.name }
        library.valueLayouts = v.layouts.sorted { $0.name < $1.name }
        try file.save(library)
    }

    /// A device whose saved layouts live in `file`, everything else as `device` keeps it.
    static func io(_ device: FakeDevice, _ file: ImportLibraryFile, deviceLocked: Bool = false) -> DeviceSyncIO {
        var io = device.io
        io.readExtras = { collect(file, deviceLocked: deviceLocked) }
        io.writeExtras = { try apply($0, to: file) }
        return io
    }

    /// The Mac after its first sync with the iPhone.
    func syncedMac(extras: [String: Data]) -> DeviceSyncState {
        var mac = DeviceSyncState(deviceID: "mac-1", role: .mac)
        DeviceSyncApply.observe(&mac, payload: phonePayload(note: "n"), extras: extras, now: Self.t0)
        mac.firstSyncAt = Self.t0
        mac.lastSyncAt = Self.t0
        mac.peerDeviceID = "phone-1"
        return mac
    }

    func merged(_ result: DeviceSyncApplyResult) throws -> DeviceSyncMerged {
        guard case .merged(let merged) = result else { throw DeviceSyncError.malformed }
        return merged
    }

    @Test func aSetAsideLibraryLeavesEveryLayoutOnTheOtherDevice() async throws {
        let file = try Self.libraryFile()
        defer { try? FileManager.default.removeItem(at: file.url.deletingLastPathComponent()) }
        try file.save(Self.synced)
        let both = Self.extras(Self.synced)
        #expect(both.count == 3)
        let phone = FakeDevice(store: phonePayload(note: "n"), extras: [:], state: syncedPhone(extras: both))
        let mac = FakeDevice(store: phonePayload(note: "n"), extras: both, state: syncedMac(extras: both))

        // The iPhone's library is damaged; the import screen sets it aside and starts from an empty one.
        try Data("{\"templates\": [".utf8).write(to: file.url)
        #expect(file.load(TestLibrary.self) == nil)
        #expect(!FileManager.default.fileExists(atPath: file.url.path))

        // The iPhone syncs: nothing of the layouts goes out, and none is stamped deleted.
        let sent = try await DeviceSyncApply.prepare(await phone.savedState, io: Self.io(phone, file), now: t1)
        #expect(!sent.state.stamps.stamps.contains { $0.key.hasPrefix(Self.layouts) && $0.value.deleted })
        #expect(!sent.bundle.edits.contains { $0.key.hasPrefix(Self.layouts) })

        // The Mac merges it and keeps every layout, with its stamps.
        let macStamps = await mac.savedState.stamps.stamps.filter { $0.key.hasPrefix(Self.layouts) }
        _ = try merged(try await DeviceSyncApply.mergeAndApply(sent.bundle, state: await mac.savedState, io: mac.io, now: t2))
        #expect(await mac.extras == both)
        #expect(await mac.savedState.stamps.stamps.filter { $0.key.hasPrefix(Self.layouts) } == macStamps)
    }

    /// A layout saved right after the set-aside (an import) doesn't end it: the iPhone's state still holds the stamps
    /// of the layouts it lost, which reading a library without them would mark deleted. Once a saved state holds none,
    /// the set-aside ends: the new layout goes to the Mac, and the Mac's come back.
    @Test func theSetAsideEndsOnceNoLayoutStampIsLeftAndTheLayoutsComeBack() async throws {
        let file = try Self.libraryFile()
        defer { try? FileManager.default.removeItem(at: file.url.deletingLastPathComponent()) }
        try file.save(Self.synced)
        let both = Self.extras(Self.synced)
        let phone = FakeDevice(store: phonePayload(note: "n"), extras: [:], state: syncedPhone(extras: both))
        let mac = FakeDevice(store: phonePayload(note: "n"), extras: both, state: syncedMac(extras: both))

        try Data("{\"templates\": [".utf8).write(to: file.url)
        var library = file.load(TestLibrary.self) ?? TestLibrary()
        library.templates.append(Self.template("04", "Test Savings"))
        try file.save(library)
        #expect(file.isSetAside)
        #expect(!SyncExtras.mayLetGo(DeviceSyncExtrasCodec.importFormatPrefix, after: await phone.savedState))
        let onlyNew = Self.extras(TestLibrary(templates: [Self.template("04", "Test Savings")]))

        // Still set aside: nothing of the layouts goes out, the new one included, and none is stamped deleted.
        let first = try await DeviceSyncApply.prepare(await phone.savedState, io: Self.io(phone, file), now: t1)
        #expect(!first.bundle.edits.contains { $0.key.hasPrefix(Self.layouts) })

        // A merge while set aside takes nothing of the Mac's layouts, and its saved state lets the set-aside end.
        let fromMac = try await DeviceSyncApply.prepare(await mac.savedState, io: mac.io, now: t2)
        try await mac.saveState(fromMac.state)
        _ = try merged(try await DeviceSyncApply.mergeAndApply(fromMac.bundle, state: first.state,
                                                               io: Self.io(phone, file), now: t2))
        #expect(Self.extras(try #require(file.load(TestLibrary.self))) == onlyNew)
        #expect(SyncExtras.mayLetGo(DeviceSyncExtrasCodec.importFormatPrefix, after: await phone.savedState))
        file.endSetAside()
        #expect(!file.isSetAside)

        // The Mac's layouts come back to the iPhone, which keeps the one it saved.
        _ = try merged(try await DeviceSyncApply.mergeAndApply(fromMac.bundle, state: await phone.savedState,
                                                               io: Self.io(phone, file), now: t3))
        let all = TestLibrary(templates: Self.synced.templates + [Self.template("04", "Test Savings")],
                              valueLayouts: Self.synced.valueLayouts)
        #expect(Self.extras(try #require(file.load(TestLibrary.self))) == Self.extras(all))

        // And the new one reaches the Mac, which still has all of its own.
        let fromPhone = try await DeviceSyncApply.prepare(await phone.savedState, io: Self.io(phone, file), now: t4)
        _ = try merged(try await DeviceSyncApply.mergeAndApply(fromPhone.bundle, state: await mac.savedState, io: mac.io,
                                                               now: t4.addingTimeInterval(10)))
        #expect(await mac.extras == Self.extras(all))
    }

    /// Only a locked iPhone waits for an unlock. A library that can't be opened anywhere else (any Mac, an unlocked
    /// iPhone), or that's there but can't be decoded, is unknown: the merge isn't held for it, and nothing in it is
    /// stamped deleted.
    @Test func aLibraryThatCantBeReadIsLockedOnlyOnALockedDevice() async throws {
        let file = try Self.libraryFile()
        defer { try? FileManager.default.removeItem(at: file.url.deletingLastPathComponent()) }
        let empty = TestLibrary()

        // Damaged, not set aside yet.
        try Data("{\"templates\": [".utf8).write(to: file.url)
        #expect(file.readForSync(TestLibrary.self, empty: empty, deviceLocked: false) == .unknown)
        #expect(file.readForSync(TestLibrary.self, empty: empty, deviceLocked: true) == .locked)

        // There, but it can't be opened.
        try FileManager.default.removeItem(at: file.url)
        try FileManager.default.createDirectory(at: file.url, withIntermediateDirectories: false)
        #expect(file.readForSync(TestLibrary.self, empty: empty, deviceLocked: false) == .unknown)
        #expect(file.readForSync(TestLibrary.self, empty: empty, deviceLocked: true) == .locked)

        // On the Mac (never locked): the iPhone's bundle merges and is done with, and the Mac's layouts aren't touched.
        let both = Self.extras(Self.synced)
        let mac = FakeDevice(store: phonePayload(note: "n"), extras: [:], state: syncedMac(extras: both))
        var phone = syncedPhone(extras: both)
        let bundle = phoneBundle(phonePayload(note: "n"), state: &phone, extras: both, now: t1)
        let result = try merged(try await DeviceSyncApply.mergeAndApply(bundle, state: await mac.savedState,
                                                                        io: Self.io(mac, file), now: t2))
        #expect(result.lockedFolders.isEmpty)
        #expect(!(await mac.savedState.stamps.stamps.contains { $0.key.hasPrefix(Self.layouts) && $0.value.deleted }))
    }
}
