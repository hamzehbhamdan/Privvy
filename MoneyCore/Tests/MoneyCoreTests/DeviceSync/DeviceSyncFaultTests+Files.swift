import CloudKit
import Foundation
import Testing
@testable import MoneyCore

/// Damaged sync files (Task 10b): each of the state file, the apply journal, the undo copy, the iCloud inbox, the
/// iCloud ledger and a bundle's manifest, cut short, filled with garbage, in a form this version doesn't read, or
/// empty. Each is noticed, none crashes, and each takes the path the design gives it.
extension DeviceSyncFaultTests {
    enum SyncFile: String, CaseIterable, Sendable, CustomStringConvertible {
        case state, journal, undoCopy, iCloudInbox, iCloudLedger, manifest
        var description: String { rawValue }
    }

    enum Damage: String, CaseIterable, Sendable, CustomStringConvertible {
        case truncated, garbage, wrongVersion, empty
        var description: String { rawValue }
    }

    static let t0 = DeviceSyncApplyTests.t0

    /// A folder for one test's files (the test removes it when done).
    static func scratch() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("devicesync-fault-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    /// Bytes that aren't any of sync's formats, the same for a seed.
    static func garbage(count: Int = 96) -> Data {
        var rng = SplitMix64(seed: 20_261_209)
        return Data((0..<count).map { _ in UInt8(truncatingIfNeeded: rng.next()) })
    }

    /// A different form: valid for the format's container but not this version's shape.
    static func otherJSON() -> Data { Data(#"{"version":99,"deviceID":12345,"stamps":"later"}"#.utf8) }

    static func otherPlist() throws -> Data {
        let e = PropertyListEncoder()
        e.outputFormat = .binary
        return try e.encode(["version": "99", "pieces": "none", "generation": "later"])
    }

    static func goodState() -> DeviceSyncState {
        var s = DeviceSyncState(deviceID: "mac-1", role: .mac)
        DeviceSyncApply.observe(&s, payload: DeviceSyncApplyTests().macPayload(), extras: [:], now: t0)
        return s
    }

    static func goodJournal() -> DeviceSyncJournal {
        let s = goodState()
        return DeviceSyncJournal(before: s, after: s, extrasBefore: [:], extrasAfter: [:], addedItems: [], removedItems: [])
    }

    static func goodUndo() -> UndoCopy {
        UndoCopy(payload: DeviceSyncApplyTests().macPayload(), extras: [:], state: goodState(), savedAt: t0)
    }

    /// The damaged form of `good` for a file whose container is JSON, lzfse-packed JSON or a property list.
    static func damaged(_ good: Data, _ d: Damage, other: Data) -> Data {
        switch d {
        case .truncated: good.prefix(good.count / 2)
        case .garbage: garbage()
        case .wrongVersion: other
        case .empty: Data()
        }
    }

    // MARK: The files

    /// What each damaged file does, by the path the design gives it:
    /// - state: damaged, so sync stops with a sentence until it's turned off and on (never a silent fresh start);
    /// - journal: the same (`DeviceSyncJournal.Damaged`), and the cycle writes nothing;
    /// - undo copy: nothing to restore, so Undo says the copy is gone;
    /// - iCloud inbox and ledger: unreadable ones start the transport over from nothing (the ledger's generation
    ///   number is kept only when the ledger itself decoded);
    /// - manifest: no whole bundle (wait for the next), and a bundle in another version is refused with its sentence.
    @Test(arguments: SyncFile.allCases, Damage.allCases)
    func corruptSyncFilesAreDetectedAndHandled(_ file: SyncFile, _ damage: Damage) async throws {
        let dir = try Self.scratch()
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("file.bin")
        let label = Comment(rawValue: "\(file), \(damage)")
        switch file {
        case .state:
            try Self.goodState().save(to: url)
            try Self.write(Self.damaged(Data(contentsOf: url), damage, other: Self.otherJSON()), to: url)
            let read = DeviceSyncState.read(from: url)
            #expect(read.isDamaged, label)
            #expect(read.state == nil && !read.isMissing && !read.isUnavailable, label)

        case .journal:
            try Self.goodJournal().save(to: url)
            try Self.write(Self.damaged(Data(contentsOf: url), damage, other: Self.otherJSON()), to: url)
            #expect(throws: DeviceSyncJournal.Damaged.self) { try DeviceSyncJournal.read(from: url) }
            // A cycle that meets it stops before touching anything.
            let mac = FakeDevice(store: DeviceSyncApplyTests().macPayload(), extras: [:], state: Self.goodState())
            let io = Self.io(of: mac, readingJournalFrom: url)
            let before = await Snap(mac)
            await #expect(throws: DeviceSyncJournal.Damaged.self) {
                _ = try await DeviceSyncApply.prepare(await mac.savedState, io: io, now: Self.t0)
            }
            await #expect(throws: DeviceSyncJournal.Damaged.self) {
                _ = try await DeviceSyncApply.recover(await mac.savedState, io: io)
            }
            #expect(await Snap(mac) == before, label)
            #expect(await mac.storeWrites == 0, label)

        case .undoCopy:
            try DeviceSyncUndo.save(Self.goodUndo(), to: url)
            let good = try Data(contentsOf: url)
            let packedOther = try (Self.otherJSON() as NSData).compressed(using: .lzfse) as Data
            try Self.write(Self.damaged(good, damage, other: packedOther), to: url)
            #expect(DeviceSyncUndo.load(from: url) == nil, label)

        case .iCloudInbox:
            var inbox = ICloudInbox2()
            inbox.receive(.epoch(group: String(repeating: "a", count: 32), payload: Data([1, 2, 3])))
            try ICloudFiles.save(inbox, to: url)
            try Self.write(Self.damaged(Data(contentsOf: url), damage, other: Self.otherPlist()), to: url)
            let read = ICloudFiles.read(ICloudInbox2.self, from: url)
            #expect(read.isCorrupt, label)
            let started = ICloudBooks.startup(ledger: .loaded(ICloudUploadLedger(generation: 41)), inbox: read,
                                              engineState: ICloudFileRead<Int>.loaded(7))
            guard case .start(let books, let engine, let startedOver) = started else {
                Issue.record(label)
                return
            }
            // Start over with a full fetch; the ledger decoded, so its generation number stays (it only grows).
            #expect(startedOver && engine == nil && books.inbox.pieces.isEmpty && books.ledger.generation == 41, label)

        case .iCloudLedger:
            var ledger = ICloudUploadLedger(generation: 41)
            ledger.zoneReady = true
            ledger.serverNames = ["e2-" + String(repeating: "a", count: 32)]
            try ICloudFiles.save(ledger, to: url)
            try Self.write(Self.damaged(Data(contentsOf: url), damage, other: Self.otherPlist()), to: url)
            let read = ICloudFiles.read(ICloudUploadLedger.self, from: url)
            #expect(read.isCorrupt, label)
            let started = ICloudBooks.startup(ledger: read, inbox: .loaded(ICloudInbox2()),
                                              engineState: ICloudFileRead<Int>.loaded(7))
            guard case .start(let books, let engine, let startedOver) = started else {
                Issue.record(label)
                return
            }
            // Nothing decoded: the names are gone (a full fetch brings them back), and the generation number starts again
            // (the next one is at least the time in milliseconds).
            #expect(startedOver && engine == nil && books.ledger.generation == 0 && !books.ledger.zoneReady, label)
            #expect(books.ledger.serverNames.isEmpty, label)
            #expect(books.ledger.nextGeneration(now: Self.t0) == UInt64(Self.t0.timeIntervalSince1970 * 1000), label)

        case .manifest:
            try Self.checkManifest(damage, label)
        }
    }

    static func write(_ data: Data, to url: URL) throws { try data.write(to: url, options: .atomic) }

    /// The apply's reads through a journal file instead of the fake's memory.
    static func io(of mac: FakeDevice, readingJournalFrom url: URL) -> DeviceSyncIO {
        var io = mac.io
        io.readJournal = { try DeviceSyncJournal.read(from: url) }
        return io
    }

    // MARK: A bundle's manifest

    static func checkManifest(_ damage: Damage, _ label: Comment) throws {
        let w = try DeviceSyncICloudV2Tests.world()
        var phone = DeviceSyncState(deviceID: "phone-1", role: .phone)
        let fx = DeviceSyncApplyTests()
        let bundle = fx.phoneBundle(fx.phonePayload(note: "phone note"), state: &phone, extras: [:], now: t0)
        var data = try DeviceSyncCodec.encode(bundle)
        switch damage {
        case .truncated:
            data = data.prefix(data.count / 2)
        case .garbage:
            data = garbage()
        case .wrongVersion:
            data[data.startIndex + DeviceSyncCodec.magic.count] = 99
        case .empty:
            data = Data()
        }
        // Sealed from the damaged bytes, so the seal's own checks pass: it's the bundle inside that's bad.
        let sealed = try BundleSeal.seal(data, group: w.group, me: w.b.id, role: .mac, generation: 5, chunkBytes: 4096)
        let chunks = Dictionary(uniqueKeysWithValues: sealed.chunks.enumerated().map { (UInt32($0.offset), $0.element) })
        let opened = try BundleSeal.open(manifest: sealed.manifest, chunks: chunks, group: w.group, after: nil)
        #expect(opened.plaintext == data, label)
        // The bundle is refused, never half-read.
        let refusal = DeviceSyncError.refusal { try DeviceSyncCodec.decode(opened.plaintext) }
        switch damage {
        case .wrongVersion: #expect(refusal == .unsupportedVersion(99), label)
        default: #expect(refusal == .malformed, label)
        }

        // A manifest that's damaged itself: cut short, garbage, a newer version, or empty. Nothing opens.
        let good = try BundleSeal.seal(try DeviceSyncCodec.encode(bundle), group: w.group, me: w.b.id, role: .mac,
                                       generation: 6, chunkBytes: 4096)
        var manifest = good.manifest
        switch damage {
        case .truncated: manifest = manifest.prefix(manifest.count / 2)
        case .garbage: manifest = garbage()
        case .wrongVersion: manifest[manifest.startIndex + BundleHeader.magic.count] = 99
        case .empty: manifest = Data()
        }
        let goodChunks = Dictionary(uniqueKeysWithValues: good.chunks.enumerated().map { (UInt32($0.offset), $0.element) })
        let headerRefusal = DeviceSyncError.refusal { try BundleSeal.header(ofManifest: manifest) }
        let openRefusal = DeviceSyncError.refusal {
            try BundleSeal.open(manifest: manifest, chunks: goodChunks, group: w.group, after: nil)
        }
        switch damage {
        case .wrongVersion:
            #expect(headerRefusal == .unsupportedVersion(99) && openRefusal == .unsupportedVersion(99), label)
        default:
            #expect(headerRefusal != nil && openRefusal != nil, label)
        }
    }
}

extension DeviceSyncError {
    /// The error a throwing decode gives, or nil when it doesn't throw.
    static func refusal(_ work: () throws -> Any) -> DeviceSyncError? {
        do { _ = try work() } catch { return error as? DeviceSyncError }
        return nil
    }
}

extension DeviceSyncFaultTests {
    // MARK: Files that can't be read yet

    /// A file that's there but can't be opened (an iPhone not unlocked since it started) is told from a missing one in
    /// every reader: sync waits rather than starting from nothing. (A folder in the file's place can't be opened.)
    @Test func filesThatCantBeOpenedYetAreNeverTakenForMissing() async throws {
        let dir = try Self.scratch()
        defer { try? FileManager.default.removeItem(at: dir) }
        let blocked = dir.appendingPathComponent("blocked")
        try FileManager.default.createDirectory(at: blocked, withIntermediateDirectories: false)
        let missing = dir.appendingPathComponent("missing")

        #expect(DeviceSyncState.read(from: blocked).isUnavailable)
        #expect(DeviceSyncState.read(from: missing).isMissing)
        #expect(throws: DeviceSyncError.filesUnavailable) { try DeviceSyncJournal.read(from: blocked) }
        #expect(try DeviceSyncJournal.read(from: missing) == nil)

        let ledger = ICloudFiles.read(ICloudUploadLedger.self, from: blocked)
        #expect(ledger.isUnavailable)
        let startup = ICloudBooks.startup(ledger: ledger, inbox: .missing, engineState: ICloudFileRead<Int>.missing)
        guard case .wait = startup else {
            Issue.record("a file that can't be opened yet must make the transport wait")
            return
        }
        // Waiting wins over a damaged file next to it: nothing is deleted while a file might still be readable.
        let mixed = ICloudBooks.startup(ledger: ledger, inbox: .corrupt(code: 1), engineState: ICloudFileRead<Int>.missing)
        guard case .wait = mixed else {
            Issue.record("a locked file must make the transport wait even when another is damaged")
            return
        }
    }
}
