import CloudKit
import CryptoKit
import Foundation
import Testing
@testable import MoneyCore

/// The iCloud chunk format and the transport's bookkeeping, without CloudKit's servers: `CKRecord`s are built and read
/// locally, so these tests need no account or entitlement.
@Suite struct DeviceSyncICloudTests {
    let zoneID = CKRecordZone.ID(zoneName: ICloudChunks.zoneName, ownerName: CKCurrentUserDefaultName)
    let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    static let manifestFields = ["generation", "chunkCount", "sha256", "role", "createdAt"]
    static let chunkFields = ["generation", "index", "data"]

    /// Synthetic bytes standing in for an encoded bundle.
    static func fakeBundle(_ tag: String, size: Int) -> Data {
        var d = Data("bundle-\(tag)|".utf8)
        d.append(Data((0..<size).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ 7) }))
        return d.prefix(size)
    }

    func records(_ bundle: Data, device: String = "phone-1", role: DeviceRole = .phone, generation: Int) -> [CKRecord] {
        ICloudChunks.records(for: bundle, deviceID: device, role: role, generation: generation, zoneID: zoneID, now: t0)
    }

    func name(_ r: CKRecord) -> String { r.recordID.recordName }

    // MARK: Chunks

    @Test func chunksRoundTrip() throws {
        let bundle = Self.fakeBundle("rt", size: 2_100_000)
        let recs = records(bundle, generation: 7)

        let chunks = recs.filter { $0.recordType == "SyncChunk" }
        let manifests = recs.filter { $0.recordType == "SyncManifest" }
        #expect(chunks.count == 3)
        #expect(manifests.count == 1)
        #expect(recs.count == 4)
        #expect(chunks.map(name) == ["chunk-phone-1-0", "chunk-phone-1-1", "chunk-phone-1-2"])
        #expect(manifests.map(name) == ["manifest-phone-1"])
        // Chunks come first and the manifest last, so a sender that keeps this order never shows a manifest early.
        #expect(recs.last?.recordType == "SyncManifest")
        #expect(recs.allSatisfy { $0.recordID.zoneID == zoneID })

        let assembled = try #require(ICloudChunks.assemble(recs.shuffled(), deviceID: "phone-1"))
        #expect(assembled.generation == 7)
        #expect(assembled.data == bundle)

        // A bundle of exactly one chunk, and one byte over it.
        let exact = Self.fakeBundle("exact", size: ICloudChunks.chunkBytes)
        #expect(records(exact, generation: 1).count == 2)
        #expect(ICloudChunks.assemble(records(exact, generation: 1), deviceID: "phone-1")?.data == exact)
        let over = Self.fakeBundle("over", size: ICloudChunks.chunkBytes + 1)
        #expect(records(over, generation: 1).count == 3)
        #expect(ICloudChunks.assemble(records(over, generation: 1), deviceID: "phone-1")?.data == over)
    }

    @Test func everyFieldIsEncrypted() throws {
        let recs = records(Self.fakeBundle("enc", size: 1_600_000), role: .mac, generation: 3)
        for r in recs {
            // allKeys() lists encrypted keys too: none of them may be readable as a plain field.
            for key in r.allKeys() {
                #expect(r[key] == nil, "\(key) is plain on \(name(r))")
                #expect(r.encryptedValues[key] != nil, "\(key) isn't encrypted on \(name(r))")
            }
            let fields = r.recordType == "SyncManifest" ? Self.manifestFields : Self.chunkFields
            #expect(Set(r.allKeys()) == Set(fields))
            for field in fields {
                #expect(r[field] == nil, "\(field) is plain on \(name(r))")
                #expect(r.encryptedValues[field] != nil, "\(field) missing on \(name(r))")
            }
            #expect(Set(r.encryptedValues.allKeys()) == Set(fields))
        }
        let manifest = try #require(recs.first { $0.recordType == "SyncManifest" })
        #expect(manifest.encryptedValues["role"] as? String == "mac")
        #expect(manifest.encryptedValues["createdAt"] as? Date == t0)
        #expect(manifest.encryptedValues["chunkCount"] as? Int == 3)
        #expect(manifest.encryptedValues["generation"] as? Int == 3)
        #expect((manifest.encryptedValues["sha256"] as? Data)?.count == 32)
    }

    @Test func partialChunksAssembleNothing() {
        let bundle = Self.fakeBundle("partial", size: 2_100_000)
        let recs = records(bundle, generation: 2)
        let chunks = recs.filter { $0.recordType == "SyncChunk" }
        let manifest = recs.filter { $0.recordType == "SyncManifest" }

        for missing in chunks {
            let some = recs.filter { $0 !== missing }
            #expect(ICloudChunks.assemble(some, deviceID: "phone-1") == nil, "assembled without \(name(missing))")
        }
        #expect(ICloudChunks.assemble(chunks, deviceID: "phone-1") == nil, "assembled without the manifest")
        #expect(ICloudChunks.assemble(manifest, deviceID: "phone-1") == nil, "assembled from the manifest alone")
        #expect(ICloudChunks.assemble([], deviceID: "phone-1") == nil)
        // Another device's records never assemble as this one's.
        #expect(ICloudChunks.assemble(recs, deviceID: "mac-1") == nil)
    }

    @Test func mismatchedGenerationOrHashAssemblesNothing() throws {
        let bundle = Self.fakeBundle("gen", size: 1_600_000)
        let gen1 = records(bundle, generation: 1)
        let gen2 = records(bundle, generation: 2)
        #expect(ICloudChunks.assemble(gen1, deviceID: "phone-1")?.generation == 1)

        // The manifest of one generation with the chunks of another.
        let gen2Manifest = gen2.filter { $0.recordType == "SyncManifest" }
        let gen1Chunks = gen1.filter { $0.recordType == "SyncChunk" }
        #expect(ICloudChunks.assemble(gen1Chunks + gen2Manifest, deviceID: "phone-1") == nil)

        // One chunk from another generation, the rest right.
        var mixed = gen2
        mixed[1] = gen1[1]
        #expect(ICloudChunks.assemble(mixed, deviceID: "phone-1") == nil)

        // A changed byte in a chunk.
        let tampered = records(bundle, generation: 4)
        var bytes = try #require(tampered[0].encryptedValues["data"] as? Data)
        bytes[bytes.startIndex + 10] ^= 0xFF
        tampered[0].encryptedValues["data"] = bytes
        #expect(ICloudChunks.assemble(tampered, deviceID: "phone-1") == nil)

        // A manifest whose SHA-256 doesn't match the chunks.
        let wrongHash = records(bundle, generation: 5)
        wrongHash[wrongHash.count - 1].encryptedValues["sha256"] = Data(SHA256.hash(data: Data("other".utf8)))
        #expect(ICloudChunks.assemble(wrongHash, deviceID: "phone-1") == nil)

        // A chunk whose encrypted index disagrees with its name.
        let swapped = records(bundle, generation: 6)
        swapped[0].encryptedValues["index"] = 1 as Int
        #expect(ICloudChunks.assemble(swapped, deviceID: "phone-1") == nil)

        // A manifest claiming an absurd number of chunks.
        let huge = records(bundle, generation: 8)
        huge[huge.count - 1].encryptedValues["chunkCount"] = Int.max
        #expect(ICloudChunks.assemble(huge, deviceID: "phone-1") == nil)
    }

    @Test func emptyManifestAssemblesNothing() {
        // A manifest of zero chunks would hand an empty bundle to the app: never assembled.
        let empty = records(Data(), generation: 3)
        #expect(empty.count == 1)
        #expect(empty.first?.encryptedValues["chunkCount"] as? Int == 0)
        #expect(ICloudChunks.assemble(empty, deviceID: "phone-1") == nil)
        let negative = records(Self.fakeBundle("neg", size: 10), generation: 4)
        negative[negative.count - 1].encryptedValues["chunkCount"] = -1 as Int
        #expect(ICloudChunks.assemble(negative, deviceID: "phone-1") == nil)
    }

    @Test func staleChunksFromALongerGenerationAreIgnored() throws {
        let long = Self.fakeBundle("long", size: 3_500_000)  // 5 chunks
        let short = Self.fakeBundle("short", size: 1_400_000)  // 2 chunks
        let gen1 = records(long, generation: 1)
        let gen2 = records(short, generation: 2)
        #expect(gen1.filter { $0.recordType == "SyncChunk" }.count == 5)
        #expect(gen2.filter { $0.recordType == "SyncChunk" }.count == 2)

        // What the zone holds if the leftover chunks 2...4 of generation 1 weren't deleted yet.
        let leftovers = gen1.filter { ["chunk-phone-1-2", "chunk-phone-1-3", "chunk-phone-1-4"].contains(name($0)) }
        let assembled = try #require(ICloudChunks.assemble(gen2 + leftovers, deviceID: "phone-1"))
        #expect(assembled.generation == 2)
        #expect(assembled.data == short)

        // An older copy of a chunk with the same name, next to the current one, is ignored too.
        let oldChunk0 = try #require(gen1.first { name($0) == "chunk-phone-1-0" })
        #expect(ICloudChunks.assemble([oldChunk0] + gen2 + leftovers, deviceID: "phone-1")?.data == short)
        #expect(ICloudChunks.assemble(gen2.reversed() + [oldChunk0], deviceID: "phone-1")?.data == short)
    }

    @Test func recordNamesParseWithDashesInTheDeviceID() throws {
        let device = "5A1F-22B0-mac"
        let recs = records(Self.fakeBundle("dash", size: 900_000), device: device, role: .mac, generation: 9)
        #expect(recs.map(name) == ["chunk-\(device)-0", "chunk-\(device)-1", "manifest-\(device)"])
        let pieces = recs.compactMap(ICloudChunks.piece(from:))
        #expect(pieces.count == 3)
        #expect(pieces.allSatisfy { $0.deviceID == device && $0.generation == 9 })
        #expect(pieces.map(\.recordName) == recs.map(name))
        #expect(ICloudChunks.owner(ofRecordName: "chunk-\(device)-12") == device)
        #expect(ICloudChunks.owner(ofRecordName: "manifest-\(device)") == device)
        #expect(ICloudChunks.owner(ofRecordName: "chunk-") == nil)
        #expect(ICloudChunks.owner(ofRecordName: "chunk-x-") == nil)
        #expect(ICloudChunks.owner(ofRecordName: "something-else") == nil)

        // A record of another type, or with a field missing, isn't a piece.
        let stranger = CKRecord(recordType: "Other", recordID: CKRecord.ID(recordName: "manifest-x", zoneID: zoneID))
        #expect(ICloudChunks.piece(from: stranger) == nil)
        let bare = CKRecord(recordType: "SyncChunk", recordID: CKRecord.ID(recordName: "chunk-x-0", zoneID: zoneID))
        #expect(ICloudChunks.piece(from: bare) == nil)
    }

    // MARK: Inbox

    func pieces(_ bundle: Data, device: String, generation: Int) -> [ICloudPiece] {
        records(bundle, device: device, role: .mac, generation: generation).compactMap(ICloudChunks.piece(from:))
    }

    @Test func inboxIgnoresOwnRecords() {
        var inbox = ICloudInbox()
        for p in pieces(Self.fakeBundle("own", size: 800_000), device: "phone-1", generation: 1) {
            inbox.receive(p, ownDeviceID: "phone-1")
        }
        #expect(inbox.pieces.isEmpty)
        #expect(inbox.nextReady(ownDeviceID: "phone-1") == nil)
    }

    @Test func inboxDeliversEachGenerationOnce() throws {
        var inbox = ICloudInbox()
        let first = Self.fakeBundle("first", size: 1_600_000)
        let gen1 = pieces(first, device: "mac-1", generation: 10)

        // Nothing until the last piece is in.
        for p in gen1.dropLast() { inbox.receive(p, ownDeviceID: "phone-1") }
        #expect(inbox.nextReady(ownDeviceID: "phone-1") == nil)
        inbox.receive(gen1.last!, ownDeviceID: "phone-1")
        let ready = try #require(inbox.nextReady(ownDeviceID: "phone-1"))
        #expect(ready.deviceID == "mac-1")
        #expect(ready.generation == 10)
        #expect(ready.data == first)

        inbox.markDelivered(deviceID: "mac-1", generation: 10)
        #expect(inbox.nextReady(ownDeviceID: "phone-1") == nil)
        #expect(inbox.pieces.isEmpty, "delivered pieces are dropped")
        #expect(inbox.delivered["mac-1"] == 10)

        // The same generation fetched again (a reset sync engine) is not delivered again.
        for p in gen1 { inbox.receive(p, ownDeviceID: "phone-1") }
        #expect(inbox.nextReady(ownDeviceID: "phone-1") == nil)
        #expect(inbox.pieces.isEmpty)

        // A newer generation is.
        let second = Self.fakeBundle("second", size: 700_000)
        for p in pieces(second, device: "mac-1", generation: 11) { inbox.receive(p, ownDeviceID: "phone-1") }
        #expect(inbox.nextReady(ownDeviceID: "phone-1")?.data == second)
    }

    @Test func inboxSurvivesARelaunch() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("icloud-inbox-\(UUID().uuidString).bin")
        defer { try? FileManager.default.removeItem(at: url) }
        let bundle = Self.fakeBundle("relaunch", size: 1_600_000)
        let gen = pieces(bundle, device: "mac-1", generation: 20)

        #expect(gen.count == 4)

        var before = ICloudInbox()
        before.markDelivered(deviceID: "mac-1", generation: 19)
        for p in gen.prefix(3) { before.receive(p, ownDeviceID: "phone-1") }
        #expect(before.nextReady(ownDeviceID: "phone-1") == nil)
        try ICloudFiles.save(before, to: url)
        #expect(try url.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup == true)

        // After a relaunch, CKSyncEngine sends only what it hadn't fetched yet: here, the manifest.
        var after = try #require(ICloudFiles.read(ICloudInbox.self, from: url).value)
        #expect(after.pieces.count == 3)
        #expect(after.delivered["mac-1"] == 19)
        after.receive(gen[3], ownDeviceID: "phone-1")
        #expect(after.nextReady(ownDeviceID: "phone-1")?.data == bundle)
    }

    @Test func deletedManifestForgetsTheDevice() {
        var inbox = ICloudInbox()
        let gen = pieces(Self.fakeBundle("gone", size: 800_000), device: "mac-1", generation: 5)
        for p in gen.dropLast() { inbox.receive(p, ownDeviceID: "phone-1") }
        inbox.markDelivered(deviceID: "mac-1", generation: 4)

        inbox.remove(recordName: "chunk-mac-1-0")
        #expect(inbox.pieces["chunk-mac-1-0"] == nil)
        #expect(inbox.delivered["mac-1"] == 4)

        inbox.remove(recordName: "manifest-mac-1")
        #expect(inbox.pieces.isEmpty)
        #expect(inbox.delivered["mac-1"] == nil)
    }

    // MARK: Upload ledger

    @Test func generationsOnlyGrow() {
        var ledger = ICloudUploadLedger()
        let g1 = ledger.nextGeneration(now: t0)
        ledger.generation = g1
        let g2 = ledger.nextGeneration(now: t0)
        #expect(g2 > g1)
        ledger.generation = g2
        // A clock that went back still moves forward.
        #expect(ledger.nextGeneration(now: t0.addingTimeInterval(-3_600)) > g2)
        // A fresh ledger (files lost) still starts above anything sent before now.
        #expect(ICloudUploadLedger().nextGeneration(now: t0.addingTimeInterval(1)) > g2)
    }

    @Test func leftoverChunksOfEveryLongerGenerationAreDeleted() {
        var ledger = ICloudUploadLedger()
        ledger.uploadedChunkCount = 4
        #expect(ledger.leftoverChunkIndices(deviceID: "phone-1", newCount: 2, inFlightCount: 0) == [2, 3])
        #expect(ledger.leftoverChunkIndices(deviceID: "phone-1", newCount: 5, inFlightCount: 0) == [])
        // A generation still being sent, longer than the last finished one.
        #expect(ledger.leftoverChunkIndices(deviceID: "phone-1", newCount: 2, inFlightCount: 6) == [2, 3, 4, 5])
        // Chunks known to be on the server from a generation that never finished.
        ledger.systemFields["chunk-phone-1-7"] = Data([1])
        ledger.systemFields["chunk-mac-1-9"] = Data([1])
        ledger.systemFields["manifest-phone-1"] = Data([1])
        #expect(ledger.leftoverChunkIndices(deviceID: "phone-1", newCount: 3, inFlightCount: 0) == [3, 4, 5, 6, 7])
    }

    @Test func sendOrderPutsChunksFirstAndTheManifestLast() {
        let names = ["manifest-phone-1", "chunk-phone-1-10", "chunk-phone-1-2", "chunk-phone-1-0"]
        let saves = names.map { (name: $0, isSave: true) }
        let deletes = [(name: "chunk-phone-1-11", isSave: false)]
        let sorted = (saves + deletes).sorted { ICloudChunks.sendOrder($0.name, isSave: $0.isSave) <
                                                 ICloudChunks.sendOrder($1.name, isSave: $1.isSave) }
        #expect(sorted.map(\.name) == ["chunk-phone-1-0", "chunk-phone-1-2", "chunk-phone-1-10", "chunk-phone-1-11",
                                       "manifest-phone-1"])
    }

    // MARK: Files (fix round 1, I1)

    @Test func fileReadsTellMissingFromUnreadable() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("icloud-files-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        // Missing: start fresh.
        let missing = ICloudFiles.read(ICloudUploadLedger.self, from: dir.appendingPathComponent("none.bin"))
        #expect(missing.kind == "missing")
        #expect(!missing.isUnavailable && !missing.isCorrupt)
        #expect(ICloudFiles.classify(ICloudUploadLedger.self) { throw CocoaError(.fileReadNoSuchFile) }.kind == "missing")

        // There but not readable: a locked iPhone (protected data not available yet), or anything else that fails the
        // read. Its code is kept for the log.
        let locked = ICloudFiles.classify(ICloudUploadLedger.self) { throw CocoaError(.fileReadNoPermission) }
        #expect(locked.kind == "unavailable")
        #expect(locked.code == CocoaError.fileReadNoPermission.rawValue)
        #expect(locked.isUnavailable && !locked.isCorrupt)
        let directory = dir.appendingPathComponent("a-directory.bin")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        #expect(ICloudFiles.read(ICloudUploadLedger.self, from: directory).kind == "unavailable")

        // Read but not decodable.
        let garbage = dir.appendingPathComponent("garbage.bin")
        try Data("not a property list".utf8).write(to: garbage)
        let corrupt = ICloudFiles.read(ICloudUploadLedger.self, from: garbage)
        #expect(corrupt.kind == "corrupt")
        #expect(corrupt.isCorrupt && !corrupt.isUnavailable)
        #expect(corrupt.value == nil)

        // Valid.
        var ledger = ICloudUploadLedger()
        ledger.generation = 42
        ledger.uploadedSHA = Data(repeating: 7, count: 32)
        let valid = dir.appendingPathComponent("ledger.bin")
        try ICloudFiles.save(ledger, to: valid)
        let loaded = ICloudFiles.read(ICloudUploadLedger.self, from: valid)
        #expect(loaded.kind == "loaded")
        #expect(!loaded.isUnavailable && !loaded.isCorrupt)
        #expect(loaded.value?.generation == 42)
        #expect(loaded.value?.uploadedSHA == ledger.uploadedSHA)
    }

    @Test func unavailableFilesStartNothing() throws {
        var ledger = ICloudUploadLedger()
        ledger.generation = 9
        var inbox = ICloudInbox()
        inbox.markDelivered(deviceID: "mac-1", generation: 8)
        let token: ICloudFileRead<[String: String]> = .loaded(["token": "t1"])

        let fresh = try #require(ICloudBooks.startup(ledger: .missing, inbox: .missing,
                                                     engineState: ICloudFileRead<[String: String]>.missing).started)
        #expect(fresh.books.ledger.generation == 0)
        #expect(fresh.books.inbox.delivered.isEmpty)
        #expect(fresh.engineState == nil)
        #expect(!fresh.startedOver)
        let kept = try #require(ICloudBooks.startup(ledger: .loaded(ledger), inbox: .loaded(inbox),
                                                    engineState: token).started)
        #expect(kept.books.ledger.generation == 9)
        #expect(kept.books.inbox.delivered["mac-1"] == 8)
        #expect(kept.engineState == ["token": "t1"])
        #expect(!kept.startedOver)
        #expect(ICloudBooks.startup(ledger: .loaded(ledger), inbox: .missing, engineState: token).started?
            .books.ledger.generation == 9)

        // Any file there but not readable yet (a locked iPhone): nothing starts, and a later call tries again, so a
        // locked phone never starts over from scratch. That holds even next to a damaged file.
        #expect(ICloudBooks.startup(ledger: .unavailable(code: 257), inbox: .loaded(inbox), engineState: token)
            .started == nil)
        #expect(ICloudBooks.startup(ledger: .loaded(ledger), inbox: .unavailable(code: 257), engineState: token)
            .started == nil)
        #expect(ICloudBooks.startup(ledger: .loaded(ledger), inbox: .loaded(inbox),
                                    engineState: ICloudFileRead<[String: String]>.unavailable(code: 257)).started == nil)
        #expect(ICloudBooks.startup(ledger: .corrupt(code: 4864), inbox: .unavailable(code: 257), engineState: token)
            .started == nil)
    }

    // MARK: Damaged and older files (fix round 2)

    @Test func corruptFilesStartFresh() throws {
        var ledger = ICloudUploadLedger()
        ledger.generation = 9
        ledger.uploadedSHA = Data(repeating: 1, count: 32)
        ledger.systemFields = ["manifest-phone-1": Data([1, 2])]
        var inbox = ICloudInbox()
        inbox.markDelivered(deviceID: "mac-1", generation: 8)
        let token: ICloudFileRead<[String: String]> = .loaded(["token": "t1"])

        // A file that was read but doesn't decode never will: start over from nothing, all three files at once, as if
        // none existed (a fresh inbox behind the old change token would never see the records fetched before). Only
        // the generation number survives, when the ledger itself decoded.
        let cases: [(ICloudFileRead<ICloudUploadLedger>, ICloudFileRead<ICloudInbox>, ICloudFileRead<[String: String]>,
                     Int)] = [
            (.loaded(ledger), .corrupt(code: 4864), token, 9),
            (.loaded(ledger), .loaded(inbox), .corrupt(code: 4864), 9),
            (.corrupt(code: 4865), .loaded(inbox), token, 0),
            (.corrupt(code: 4864), .missing, .missing, 0),
        ]
        for (ledgerRead, inboxRead, stateRead, generation) in cases {
            let start = try #require(ICloudBooks.startup(ledger: ledgerRead, inbox: inboxRead, engineState: stateRead)
                .started)
            #expect(start.startedOver)
            #expect(start.engineState == nil)
            #expect(start.books.inbox.pieces.isEmpty && start.books.inbox.delivered.isEmpty)
            #expect(start.books.ledger.generation == generation)
            #expect(start.books.ledger.uploadedSHA == nil && start.books.ledger.systemFields.isEmpty)
        }

        // On disk: a damaged inbox next to a good ledger and engine state. Starting over deletes all three, and the
        // next start finds nothing (not the old ledger and token behind an empty inbox).
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("icloud-corrupt-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let stateURL = dir.appendingPathComponent("device-sync-ckstate.bin")
        let ledgerURL = ICloudFiles.sibling(of: stateURL, "upload")
        let inboxURL = ICloudFiles.sibling(of: stateURL, "inbox")
        try ICloudFiles.save(["token": "t1"], to: stateURL)
        try ICloudFiles.save(ledger, to: ledgerURL)
        try Data("damaged".utf8).write(to: inboxURL)
        let opened = try #require(ICloudFiles.open(stateURL: stateURL, engineState: [String: String].self, books: nil)
            .startup.started)
        #expect(opened.startedOver)
        #expect(opened.books.ledger.generation == 9)
        for url in [stateURL, ledgerURL, inboxURL] { #expect(!FileManager.default.fileExists(atPath: url.path)) }
        let reopened = try #require(ICloudFiles.open(stateURL: stateURL, engineState: [String: String].self,
                                                     books: nil).startup.started)
        #expect(!reopened.startedOver)
        #expect(reopened.engineState == nil)
        #expect(reopened.books.ledger.generation == 0)

        // Books already in memory are used as they are; only the engine state is read again.
        try ICloudFiles.save(["token": "t2"], to: stateURL)
        var memory = ICloudBooks()
        memory.ledger = ledger
        let resumed = try #require(ICloudFiles.open(stateURL: stateURL, engineState: [String: String].self,
                                                    books: memory).startup.started)
        #expect(!resumed.startedOver)
        #expect(resumed.engineState == ["token": "t2"])
        #expect(resumed.books.ledger.uploadedSHA == ledger.uploadedSHA)
    }

    @Test func olderFilesDecodeAfterFieldsAreAdded() throws {
        // Files written by an older version, which lacked fields added since, still load, with defaults for the rest.
        struct LedgerV1: Encodable { var generation: Int }
        struct InboxV1: Encodable { var delivered: [String: Int] }
        struct Nothing: Encodable {}
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary

        let ledger = ICloudFiles.classify(ICloudUploadLedger.self) { try encoder.encode(LedgerV1(generation: 77)) }
        #expect(ledger.kind == "loaded")
        #expect(ledger.value?.generation == 77)
        #expect(ledger.value?.uploadedSHA == nil)
        #expect(ledger.value?.uploadedChunkCount == 0)
        #expect(ledger.value?.zoneReady == false)
        #expect(ledger.value?.systemFields.isEmpty == true)

        let inbox = ICloudFiles.classify(ICloudInbox.self) { try encoder.encode(InboxV1(delivered: ["mac-1": 5])) }
        #expect(inbox.kind == "loaded")
        #expect(inbox.value?.delivered == ["mac-1": 5])
        #expect(inbox.value?.pieces.isEmpty == true)

        #expect(ICloudFiles.classify(ICloudUploadLedger.self) { try encoder.encode(Nothing()) }.kind == "loaded")
        #expect(ICloudFiles.classify(ICloudInbox.self) { try encoder.encode(Nothing()) }.kind == "loaded")

        // And today's files still round-trip every field.
        var full = ICloudUploadLedger()
        full.generation = 3
        full.uploadedSHA = Data(repeating: 2, count: 32)
        full.uploadedChunkCount = 4
        full.zoneReady = true
        full.systemFields = ["chunk-phone-1-0": Data([9])]
        let again = try #require(ICloudFiles.classify(ICloudUploadLedger.self) { try encoder.encode(full) }.value)
        #expect(again.generation == 3 && again.uploadedSHA == full.uploadedSHA && again.uploadedChunkCount == 4
                && again.zoneReady && again.systemFields == full.systemFields)
    }

    @Test func wipedBooksLeaveNoOldFileBehind() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("icloud-wipe-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let ledgerURL = dir.appendingPathComponent("ledger.bin")
        let inboxURL = dir.appendingPathComponent("inbox.bin")
        func writeOldAccount() throws {
            var old = ICloudInbox()
            for p in pieces(Self.fakeBundle("old-account", size: 1_000), device: "mac-1", generation: 4) {
                old.receive(p, ownDeviceID: "phone-1")
            }
            var oldLedger = ICloudUploadLedger()
            oldLedger.generation = 12
            oldLedger.uploadedSHA = Data(repeating: 3, count: 32)
            try ICloudFiles.save(old, to: inboxURL)
            try ICloudFiles.save(oldLedger, to: ledgerURL)
        }
        var wiped = ICloudBooks()
        wiped.ledger.generation = 12

        // After a sign-out or an account switch the write of the emptied books fails: the old account's inbox and
        // ledger are gone anyway (a missing file reads as empty), so a relaunch can't deliver from them.
        try writeOldAccount()
        let failed = ICloudFiles.replaceBooks(with: wiped, ledgerURL: ledgerURL, inboxURL: inboxURL) { _, _ in
            throw CocoaError(.fileWriteNoPermission)
        }
        #expect(failed.ledgerError == CocoaError.fileWriteNoPermission.rawValue)
        #expect(failed.inboxError == CocoaError.fileWriteNoPermission.rawValue)
        #expect(ICloudFiles.read(ICloudInbox.self, from: inboxURL).kind == "missing")
        #expect(ICloudFiles.read(ICloudUploadLedger.self, from: ledgerURL).kind == "missing")

        // The write works: the emptied books are on disk, keeping only the generation number.
        try writeOldAccount()
        let written = ICloudFiles.replaceBooks(with: wiped, ledgerURL: ledgerURL, inboxURL: inboxURL)
        #expect(written.ledgerError == nil && written.inboxError == nil)
        #expect(ICloudFiles.read(ICloudInbox.self, from: inboxURL).value?.pieces.isEmpty == true)
        let ledgerAfter = ICloudFiles.read(ICloudUploadLedger.self, from: ledgerURL).value
        #expect(ledgerAfter?.generation == 12)
        #expect(ledgerAfter?.uploadedSHA == nil)
    }

    @Test func engineStateWaitsForTheInbox() {
        var books = ICloudBooks()
        #expect(books.engineStateMaySave)
        // An inbox write failed: saving the engine state now would move its change token past records only held in
        // memory, and a relaunch would never fetch them again.
        books.inboxWritten(false)
        #expect(!books.engineStateMaySave)
        books.inboxWritten(true)
        #expect(books.engineStateMaySave)
    }

    // MARK: Delivery gate (fix round 1, I3)

    @Test func accountSwitchWhileQuitDeliversNothingFromTheOldAccount() throws {
        let bundle = Self.fakeBundle("old-account", size: 900_000)
        var books = ICloudBooks()
        books.ledger.generation = 50
        for p in pieces(bundle, device: "mac-1", generation: 12) { books.inbox.receive(p, ownDeviceID: "phone-1") }
        #expect(books.inbox.nextReady(ownDeviceID: "phone-1")?.data == bundle)

        // Launch: the engine starts, and nothing is handed over until it finished a fetch.
        books.engineStarted()
        #expect(books.nextDelivery(ownDeviceID: "phone-1") == nil)

        // CKSyncEngine checks the account before fetching. Here it reports a switch: everything kept is forgotten
        // (but the generation number, which only grows), and a new engine starts.
        var switched = books
        switched.forgetAll()
        switched.engineStarted()
        #expect(switched.inbox.pieces.isEmpty)
        #expect(switched.ledger.generation == 50)
        switched.fetchFinished()
        #expect(switched.nextDelivery(ownDeviceID: "phone-1") == nil)

        // Same account: the bundle kept from before the quit goes out once the first fetch finished.
        books.fetchFinished()
        #expect(books.nextDelivery(ownDeviceID: "phone-1")?.data == bundle)
    }

    // MARK: Sending (fix round 1, I2)

    @Test func manifestWaitsForEveryChunkOfItsGeneration() {
        let unsaved: Set<String> = ["chunk-phone-1-0", "chunk-phone-1-1"]
        // (b) An upload of generation 2 landed while a batch was being built: chunk 0 is still generation 1's.
        let mixed: [(name: String, generation: Int?)] = [("chunk-phone-1-0", 1), ("chunk-phone-1-1", 2),
                                                          ("manifest-phone-1", 2)]
        #expect(!ICloudSending.manifestMayGo(manifestGeneration: 2, snapshotGeneration: 2, unsavedChunks: unsaved,
                                              batch: mixed))
        let whole: [(name: String, generation: Int?)] = [("chunk-phone-1-0", 2), ("chunk-phone-1-1", 2),
                                                          ("manifest-phone-1", 2)]
        #expect(ICloudSending.manifestMayGo(manifestGeneration: 2, snapshotGeneration: 2, unsavedChunks: unsaved,
                                             batch: whole))
        // A chunk missing from the batch, or one whose generation can't be read.
        #expect(!ICloudSending.manifestMayGo(manifestGeneration: 2, snapshotGeneration: 2, unsavedChunks: unsaved,
                                              batch: [("chunk-phone-1-1", 2), ("manifest-phone-1", 2)]))
        #expect(!ICloudSending.manifestMayGo(manifestGeneration: 2, snapshotGeneration: 2, unsavedChunks: unsaved,
                                              batch: [("chunk-phone-1-0", nil), ("chunk-phone-1-1", 2),
                                                      ("manifest-phone-1", 2)]))
        // Chunk 0 already confirmed saved for generation 2: the rest of the bundle may go.
        #expect(ICloudSending.manifestMayGo(manifestGeneration: 2, snapshotGeneration: 2,
                                             unsavedChunks: ["chunk-phone-1-1"],
                                             batch: [("chunk-phone-1-1", 2), ("manifest-phone-1", 2)]))
        // A manifest of another generation than the bundle being sent never goes.
        #expect(!ICloudSending.manifestMayGo(manifestGeneration: 1, snapshotGeneration: 2, unsavedChunks: [],
                                              batch: [("manifest-phone-1", 1)]))
        #expect(!ICloudSending.manifestMayGo(manifestGeneration: nil, snapshotGeneration: 2, unsavedChunks: [],
                                              batch: [("manifest-phone-1", nil)]))
    }

    @Test func droppedSavesAreQueuedAgain() {
        let bundleB: Set<String> = ["chunk-phone-1-0", "chunk-phone-1-1", "manifest-phone-1"]
        // (a) upload(B) while A was in flight: re-adding B's saves was a no-op, and A's successful save of chunk 0
        // removed the one pending change for that ID. B's chunk 0 is unsaved and no longer pending.
        #expect(ICloudSending.savesToRequeue(unsaved: bundleB, pendingSaves: ["chunk-phone-1-1", "manifest-phone-1"],
                                             failures: [:]) == ["chunk-phone-1-0"])
        // (c) A stale batch provider removed a save that upload(B) had just added.
        #expect(ICloudSending.savesToRequeue(unsaved: ["chunk-phone-1-0"], pendingSaves: [], failures: [:])
                == ["chunk-phone-1-0"])
        // Nothing to do when everything unsaved is pending.
        #expect(ICloudSending.savesToRequeue(unsaved: bundleB, pendingSaves: bundleB, failures: [:]).isEmpty)
        // A record that failed without CKSyncEngine retrying it is queued again a few times, then waits for the next
        // upload, so a failure that repeats (such as a full iCloud) can't loop.
        let failing: Set<String> = ["chunk-phone-1-0"]
        #expect(ICloudSending.savesToRequeue(unsaved: failing, pendingSaves: [],
                                             failures: ["chunk-phone-1-0": ICloudSending.maxFailures - 1]) == failing)
        #expect(ICloudSending.savesToRequeue(unsaved: failing, pendingSaves: [],
                                             failures: ["chunk-phone-1-0": ICloudSending.maxFailures]).isEmpty)
    }
}

private extension ICloudStartup {
    var started: (books: ICloudBooks, engineState: State?, startedOver: Bool)? {
        if case .start(let books, let engineState, let startedOver) = self { return (books, engineState, startedOver) }
        return nil
    }
}
