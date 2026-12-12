import CloudKit
import Foundation
import Testing
@testable import MoneyCore

/// The v2 iCloud records and inbox (design §6), built and read in memory: no CloudKit servers.
@Suite struct DeviceSyncICloudV2Tests {
    let zoneID = CKRecordZone.ID(zoneName: ICloudChunks.zoneName, ownerName: CKCurrentUserDefaultName)

    struct World {
        let group: SyncGroup
        let a: DeviceSyncSealTests.Device
        let b: DeviceSyncSealTests.Device
    }

    static func world() throws -> World {
        let a = try DeviceSyncSealTests.device("Jordan's iPhone", .phone)
        let b = try DeviceSyncSealTests.device("Jordan's MacBook Pro", .mac)
        let signer = try MainSigner.make()
        let t = Date(timeIntervalSince1970: 1_800_000_000)
        let (g1, _) = try SyncGroup.create(me: a.member, signer: signer, now: t)
        let (g2, _) = try g1.adding(b.member, signer: signer, now: t + 60)
        return World(group: g2, a: a, b: b)
    }

    func seal(_ w: World, _ plaintext: Data, generation: UInt64, chunkBytes: Int = 400) throws -> SealedBundle {
        try BundleSeal.seal(plaintext, group: w.group, me: w.b.id, role: .mac, generation: generation,
                            chunkBytes: chunkBytes)
    }

    func pieces(_ sealed: SealedBundle) -> [ICloudPiece2] {
        ICloudRecords2.records(for: sealed, zoneID: zoneID).compactMap { ICloudRecords2.piece(from: $0) }
    }

    // MARK: Records

    @Test func recordsCarryOnlySealedBytes() throws {
        let w = try Self.world()
        let marker = Data("PLAINTEXT-MARKER".utf8)
        let sealed = try seal(w, marker + Data(repeating: 7, count: 1000), generation: 1)
        var records = ICloudRecords2.records(for: sealed, zoneID: zoneID)
        records.append(ICloudRecords2.record(epoch: Data([1, 2, 3]), groupID: w.group.groupID, zoneID: zoneID))
        records.append(ICloudRecords2.record(recovery: Data([4]), groupID: w.group.groupID, zoneID: zoneID))
        records.append(ICloudRecords2.record(recoveryBanks: Data([5]), groupID: w.group.groupID, zoneID: zoneID))
        #expect(records.count == sealed.chunks.count + 4)
        #expect(Set(records.map(\.recordType)) == ["SyncManifest2", "SyncChunk2", "SyncEpoch", "SyncRecovery",
                                                    "SyncRecoveryBanks"])
        for r in records {
            // The record's only key, and it is the encrypted payload.
            #expect(r.allKeys() == ["payload"])
            let payload: Data? = r.encryptedValues["payload"]
            #expect(payload != nil)
            #expect(payload?.range(of: marker) == nil)
        }
        let manifest = try #require(records.first { $0.recordType == "SyncManifest2" })
        #expect((manifest.encryptedValues["payload"] as Data?) == sealed.manifest)
        let chunk = try #require(records.first { $0.recordType == "SyncChunk2" })
        #expect((chunk.encryptedValues["payload"] as Data?) == sealed.chunks[0])
    }

    @Test func recordNamesUseOpaqueIDs() throws {
        let w = try Self.world()
        let sealed = try seal(w, Data(repeating: 1, count: 1000), generation: 1)
        var records = ICloudRecords2.records(for: sealed, zoneID: zoneID)
        records.append(ICloudRecords2.record(epoch: Data([1]), groupID: w.group.groupID, zoneID: zoneID))
        records.append(ICloudRecords2.record(recovery: Data([1]), groupID: w.group.groupID, zoneID: zoneID))
        records.append(ICloudRecords2.record(recoveryBanks: Data([1]), groupID: w.group.groupID, zoneID: zoneID))
        let group = w.group.groupID.map { String(format: "%02x", $0) }.joined()
        let device = w.b.id.hex
        let engine = w.b.member.engineID
        for r in records {
            let n = r.recordID.recordName
            #expect(!n.contains(engine) && !n.contains("Finances-") && !n.contains("MacBook") && !n.contains("iPhone"))
            #expect(n.allSatisfy { $0.isHexDigit && !$0.isUppercase || $0 == "-" || "mcerb".contains($0) || $0 == "2" })
            #expect(ICloudRecords2.parse(name: n) != nil)
        }
        let names = records.map(\.recordID.recordName)
        #expect(names.first == "c2-\(group)-\(device)-0")
        #expect(names.contains("m2-\(group)-\(device)"))
        #expect(names.contains("e2-\(group)") && names.contains("r2-\(group)") && names.contains("rb2-\(group)"))
        #expect(records.allSatisfy { $0.recordID.zoneID == zoneID })
    }

    @Test func legacyFormatsAreRefused() throws {
        // A v1 record maps to .legacy by name, and its fields are never read: even a corrupt one maps.
        for (type, name) in [("SyncManifest", "manifest-phone-1"), ("SyncChunk", "chunk-phone-1-0"),
                             ("SyncManifest", "anything at all")] {
            let r = CKRecord(recordType: type, recordID: CKRecord.ID(recordName: name, zoneID: zoneID))
            r.encryptedValues["generation"] = "not even an int"
            #expect(ICloudRecords2.piece(from: r) == .legacy(recordName: name))
        }
        // A legacy piece is never kept by the inbox.
        var inbox = ICloudInbox2()
        inbox.receive(.legacy(recordName: "manifest-phone-1"))
        #expect(inbox.pieces.isEmpty)
        // The old join code is refused by version.
        #expect(throws: DeviceSyncError.unsupportedVersion(1)) { try JoinCode.parse("FINSYNC1:abcdef") }

        // An old pairing code (`FINSYNC1:` and the old pairing's JSON) is refused by version too.
        let pairing = DeviceSyncNearbyLegacyTests.OldPairing.make(macDeviceID: "mac-test")
        #expect(throws: DeviceSyncError.unsupportedVersion(1)) {
            try JoinCode.parse(try DeviceSyncNearbyLegacyTests.oldCode(pairing))
        }
        // A sealed manifest whose format byte is older than this one's is refused by version as soon as it's read,
        // before anything opens. (v1 never wrote sealed bundles: this is the format byte's own check.)
        let olderFormatManifest = Data([0x46, 0x53, 0x42, 0x32, 1]) + Data(count: 169)
        #expect(throws: DeviceSyncError.unsupportedVersion(1)) { try BundleSeal.header(ofManifest: olderFormatManifest) }
        // What the person reads: pairing with an old code, both devices to update; syncing, the same.
        func say(_ moment: DeviceSyncWording.Moment) -> String {
            DeviceSyncWording.problem(for: DeviceSyncError.unsupportedVersion(1), during: moment, thisDevice: "iPhone",
                                      otherDevice: "Mac")
        }
        #expect(say(.pairing) == DeviceSyncWording.Keys.olderVersionCode)
        #expect(say(.pairing) == "That code is from an older version of Finances. Update both devices.")
        #expect(say(.syncing) == "Update Finances on your iPhone and Mac so they can sync.")
    }

    /// v1 records the zone is known to hold are what the transport deletes after each fetch (`deleteV1`): every name a
    /// v1 manifest or chunk has, and nothing else. A confirmed delete forgets the name; until then it's deleted again
    /// after the next fetch.
    @Test func v1RecordsAreTheOnesDeleted() {
        let g = String(repeating: "a", count: 32), d = String(repeating: "d", count: 32)
        var books = ICloudBooks()
        let v2 = ["m2-\(g)-\(d)", "c2-\(g)-\(d)-0", "e2-\(g)", "r2-\(g)", "rb2-\(g)"]
        let v1 = ["manifest-phone-1", "chunk-phone-1-0", "chunk-11111111-2222-3333-4444-555555555555-12"]
        for name in v2 + v1 + ["chunk-phone-1-x", "manifest-"] { books.saw(name) }
        #expect(books.ledger.v1Names() == Set(v1))
        books.gone("manifest-phone-1")
        #expect(books.ledger.v1Names() == Set(v1.dropFirst()))
        // Not confirmed gone: still listed, so the next fetch deletes it again.
        books.fetchStarting()
        books.fetchFinished()
        #expect(books.ledger.v1Names() == Set(v1.dropFirst()))
    }

    @Test func pieceReadingIsStrict() throws {
        let w = try Self.world()
        let g = ICloudRecords2.hex(w.group.groupID), d = w.b.id.hex
        func rec(_ type: String, _ name: String, _ payload: Data?) -> CKRecord {
            let r = CKRecord(recordType: type, recordID: CKRecord.ID(recordName: name, zoneID: zoneID))
            if let payload { r.encryptedValues["payload"] = payload }
            return r
        }
        let ok = Data([1])
        #expect(ICloudRecords2.piece(from: rec("SyncEpoch", "e2-\(g)", ok)) == .epoch(group: g, payload: ok))
        #expect(ICloudRecords2.piece(from: rec("SyncChunk2", "c2-\(g)-\(d)-3", ok))
                == .chunk(group: g, device: d, index: 3, payload: ok))
        let bad: [CKRecord] = [
            rec("SyncEpoch", "e2-\(g)", nil), rec("SyncEpoch", "e2-\(g)", Data()),
            rec("Unknown", "e2-\(g)", ok), rec("SyncEpoch", "r2-\(g)", ok),
            rec("SyncEpoch", "e2-\(g.uppercased())", ok), rec("SyncEpoch", "e2-\(g.dropLast())", ok),
            rec("SyncEpoch", "e2-\(g)x", ok), rec("SyncEpoch", "e2-\(g)-\(d)", ok),
            rec("SyncChunk2", "c2-\(g)-\(d)-03", ok), rec("SyncChunk2", "c2-\(g)-\(d)-128", ok),
            rec("SyncChunk2", "c2-\(g)-\(d)--1", ok), rec("SyncChunk2", "c2-\(g)-\(d)", ok),
            rec("SyncManifest2", "m2-\(g)", ok), rec("SyncManifest2", "m2-\(g)-\(d)-0", ok),
            rec("SyncManifest2", "m2-\(g)-\(d)", Data(count: 64 * 1024 + 1)),
            rec("SyncChunk2", "c2-\(g)-\(d)-0", Data(count: 1_000_021)),
            rec("SyncEpoch", "e2-\(g)", Data(count: 256 * 1024 + 1)),
            rec("SyncRecovery", "r2-\(g)", Data(count: 4097)),
            rec("SyncRecoveryBanks", "rb2-\(g)", Data(count: 512 * 1024 + 1)),
        ]
        for r in bad { #expect(ICloudRecords2.piece(from: r) == nil, "\(r.recordType) \(r.recordID.recordName)") }
        #expect(ICloudRecords2.piece(from: rec("SyncManifest2", "m2-\(g)-\(d)", Data(count: 174))) != nil)
        // A longer manifest (a newer version's) is read, so `header(ofManifest:)` can say "update": 300 bytes of version 3.
        let v3 = Data([0x46, 0x53, 0x42, 0x32, 3]) + Data(count: 295)
        #expect(ICloudRecords2.piece(from: rec("SyncManifest2", "m2-\(g)-\(d)", v3))
                == .manifest(group: g, device: d, payload: v3))
        #expect(throws: DeviceSyncError.unsupportedVersion(3)) { try BundleSeal.header(ofManifest: v3) }
        #expect(ICloudRecords2.piece(from: rec("SyncChunk2", "c2-\(g)-\(d)-0", Data(count: 1_000_020))) != nil)
    }

    @Test func recordNamesOfGroupParseNotSubstring() throws {
        let a = String(repeating: "a", count: 32), b = String(repeating: "b", count: 32)
        let d = String(repeating: "d", count: 32)
        let names = ["m2-\(a)-\(d)", "c2-\(a)-\(d)-0", "e2-\(a)", "r2-\(a)", "rb2-\(a)",
                     "m2-\(b)-\(d)", "e2-\(b)",
                     "m2-\(b)-\(a)",          // a is a device here, not the group
                     "x-e2-\(a)", "e2-\(a)-", "e2-\(a.uppercased())", "manifest-\(a)", "e2-\(a)\(a)"]
        #expect(ICloudRecords2.recordNames(ofGroup: a, among: names)
                == ["m2-\(a)-\(d)", "c2-\(a)-\(d)-0", "e2-\(a)", "r2-\(a)", "rb2-\(a)"])
        #expect(ICloudRecords2.recordNames(ofGroup: b, among: names) == ["m2-\(b)-\(d)", "e2-\(b)", "m2-\(b)-\(a)"])
        #expect(ICloudRecords2.recordNames(ofGroup: "aa", among: names).isEmpty)
    }

    // MARK: Inbox

    @Test func inboxKeepsMarksWhenManifestDeleted() throws {
        let w = try Self.world()
        let sealed = try BundleSeal.seal(Data("x".utf8), group: w.group, me: w.b.id, role: .mac, generation: 7)
        // The header carries (epoch 2, generation 7); the brief's example is (3, 7): build that header directly.
        let header = BundleHeader(groupID: sealed.header.groupID, epoch: 3, deviceID: w.b.id, role: .mac, generation: 7,
                                  salt: sealed.header.salt, chunkCount: 1)
        var inbox = ICloudInbox2()
        for p in pieces(sealed) { inbox.receive(p) }
        inbox.accept(header)
        let manifestName = "m2-\(ICloudRecords2.hex(header.groupID))-\(w.b.id.hex)"
        #expect(inbox.pieces[manifestName] != nil)
        inbox.remove(recordName: manifestName)
        #expect(inbox.pieces[manifestName] == nil)
        #expect(inbox.accepted.count == 1)
        #expect(inbox.accepted["\(ICloudRecords2.hex(header.groupID))-\(w.b.id.hex)"]
                == SyncMark(epoch: 3, generation: 7))
        #expect(inbox.mark(for: header) == SyncMark(epoch: 3, generation: 7))
        // Removing every piece, or one never held, still leaves it.
        for name in Array(inbox.pieces.keys) + ["nothing"] { inbox.remove(recordName: name) }
        #expect(inbox.accepted.count == 1)
    }

    @Test func acceptNeverLowersAMark() throws {
        let w = try Self.world()
        let salt = Data(repeating: 1, count: 32)
        func header(_ epoch: UInt32, _ gen: UInt64, device: SyncDeviceID? = nil) -> BundleHeader {
            BundleHeader(groupID: w.group.groupID, epoch: epoch, deviceID: device ?? w.b.id, role: .mac,
                         generation: gen, salt: salt, chunkCount: 1)
        }
        var inbox = ICloudInbox2()
        #expect(inbox.mark(for: header(1, 1)) == nil)
        inbox.accept(header(3, 7))
        inbox.accept(header(3, 5))
        inbox.accept(header(2, 99))
        #expect(inbox.mark(for: header(1, 1)) == SyncMark(epoch: 3, generation: 7))
        inbox.accept(header(3, 8))
        #expect(inbox.mark(for: header(1, 1)) == SyncMark(epoch: 3, generation: 8))
        inbox.accept(header(4, 1))
        #expect(inbox.mark(for: header(1, 1)) == SyncMark(epoch: 4, generation: 1))
        // Another device in the same group has its own mark.
        #expect(inbox.mark(for: header(1, 1, device: w.a.id)) == nil)
    }

    struct V1Piece: Encodable { var kind = "manifest"; var deviceID: String; var generation: Int }
    struct V1Inbox: Encodable { var pieces: [String: V1Piece] = [:]; var delivered: [String: Int] = [:] }

    @Test func inboxV1FileReadsAsEmpty() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("inbox-v1-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent("device-sync-ckstate-inbox.bin")
        // The v1 inbox's shape (Task 16 removed its type): pieces by name, and the generation delivered per device.
        try ICloudFiles.save(Self.V1Inbox(pieces: ["manifest-mac-1": Self.V1Piece(deviceID: "mac-1", generation: 6)],
                                          delivered: ["mac-1": 5]), to: url)

        let loaded = ICloudFiles.read(ICloudInbox2.self, from: url)
        #expect(loaded.kind == "loaded")
        let inbox = try #require(loaded.value)
        #expect(inbox.pieces.isEmpty && inbox.accepted.isEmpty && inbox.ready().isEmpty)
        #expect(FileManager.default.fileExists(atPath: url.path))

        // A save over it replaces it, and the v2 file round-trips.
        var next = inbox
        next.receive(.epoch(group: String(repeating: "a", count: 32), payload: Data([1])))
        try ICloudFiles.save(next, to: url)
        let again = try #require(ICloudFiles.read(ICloudInbox2.self, from: url).value)
        #expect(again.pieces == next.pieces)
    }

    @Test func inboxMarksSurviveTheFile() throws {
        let w = try Self.world()
        let header = BundleHeader(groupID: w.group.groupID, epoch: 3, deviceID: w.b.id, role: .mac, generation: 7,
                                  salt: Data(repeating: 1, count: 32), chunkCount: 1)
        var inbox = ICloudInbox2()
        inbox.accept(header)
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("inbox-v2-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent("inbox.bin")
        try ICloudFiles.save(inbox, to: url)
        let back = try #require(ICloudFiles.read(ICloudInbox2.self, from: url).value)
        #expect(back.mark(for: header) == SyncMark(epoch: 3, generation: 7))
    }

    @Test func epochBeforeBundlesInOneFetch() throws {
        let w = try Self.world()
        let sealed = try seal(w, Data(repeating: 9, count: 1000), generation: 1)
        let all = pieces(sealed)
        let chunks = all.filter { if case .chunk = $0 { true } else { false } }
        let manifest = try #require(all.last)
        let epoch = ICloudRecords2.piece(from: ICloudRecords2.record(epoch: Data([9, 9]), groupID: w.group.groupID,
                                                                     zoneID: zoneID))!
        var inbox = ICloudInbox2()
        for p in [chunks[1], manifest, epoch] + chunks.filter({ $0 != chunks[1] }) { inbox.receive(p) }
        let ready = inbox.ready()
        #expect(ready.count == 2)
        #expect(ready.first == .epoch(Data([9, 9])))
        guard case .bundle(let m, let c) = ready[1] else { Issue.record("no bundle"); return }
        #expect(m == sealed.manifest)
        #expect(c == DeviceSyncSealTests.indexed(sealed.chunks))
        // Nothing listed moved a mark.
        #expect(inbox.accepted.isEmpty)
    }

    @Test func partialChunksAssembleNothing() throws {
        let w = try Self.world()
        let sealed = try seal(w, Data(repeating: 9, count: 1500), generation: 1, chunkBytes: 400)
        #expect(sealed.chunks.count == 4)
        let all = pieces(sealed)
        for missing in 0..<4 {
            var inbox = ICloudInbox2()
            for p in all {
                if case .chunk(_, _, let i, _) = p, Int(i) == missing { continue }
                inbox.receive(p)
            }
            #expect(inbox.ready().isEmpty)
            // The missing one arrives: now it's listed.
            inbox.receive(all[missing])
            #expect(inbox.ready().count == 1)
        }
        // A manifest alone, and chunks alone.
        var onlyManifest = ICloudInbox2()
        onlyManifest.receive(all.last!)
        #expect(onlyManifest.ready().isEmpty)
        var onlyChunks = ICloudInbox2()
        for p in all.dropLast() { onlyChunks.receive(p) }
        #expect(onlyChunks.ready().isEmpty)
    }

    @Test func leftoverHighChunksAreNotPassedToOpen() throws {
        let w = try Self.world()
        let long = try seal(w, Data(repeating: 1, count: 1500), generation: 1, chunkBytes: 400)
        let short = try seal(w, Data(repeating: 2, count: 700), generation: 2, chunkBytes: 400)
        #expect(long.chunks.count == 4 && short.chunks.count == 2)
        var inbox = ICloudInbox2()
        for p in pieces(long) { inbox.receive(p) }
        // The newer, shorter bundle overwrites chunks 0 and 1 and the manifest; chunks 2 and 3 are left over.
        for p in pieces(short) { inbox.receive(p) }
        guard case .bundle(let m, let c) = try #require(inbox.ready().first) else { Issue.record("no bundle"); return }
        #expect(Set(c.keys) == [0, 1])
        let opened = try BundleSeal.open(manifest: m, chunks: c, group: w.group, after: nil)
        #expect(opened.plaintext == Data(repeating: 2, count: 700))
    }

    @Test func manifestThatDoesNotParseIsNotListed() throws {
        let w = try Self.world()
        let sealed = try seal(w, Data(repeating: 1, count: 500), generation: 1)
        let g = ICloudRecords2.hex(w.group.groupID), d = w.b.id.hex
        var inbox = ICloudInbox2()
        for p in pieces(sealed) { inbox.receive(p) }
        inbox.receive(.manifest(group: g, device: d, payload: Data(repeating: 0, count: 174)))
        #expect(inbox.ready().isEmpty)
        // A manifest whose header names another group or device than its record name is not listed either.
        var other = ICloudInbox2()
        for p in pieces(sealed) { other.receive(p) }
        other.receive(.manifest(group: g, device: w.a.id.hex, payload: sealed.manifest))
        #expect(other.ready().count == 1)
    }

    @Test func recordsForAnotherGroupAreListedSeparately() throws {
        let w = try Self.world()
        // A second group with its own key and ID, the same device.
        let signer = try MainSigner.make()
        let (other, _) = try SyncGroup.create(me: w.b.member, signer: signer,
                                              now: Date(timeIntervalSince1970: 1_800_000_000))
        let sealedA = try seal(w, Data(repeating: 1, count: 1000), generation: 1)
        let sealedB = try BundleSeal.seal(Data(repeating: 2, count: 1000), group: other, me: w.b.id, role: .mac,
                                          generation: 1, chunkBytes: 400)
        let gA = ICloudRecords2.hex(w.group.groupID), gB = ICloudRecords2.hex(other.groupID)
        #expect(gA != gB)
        var inbox = ICloudInbox2()
        for p in pieces(sealedB) + pieces(sealedA) { inbox.receive(p) }
        #expect(inbox.ready().count == 2)
        guard case .bundle(let ma, let ca)? = inbox.ready(group: gA).first,
              case .bundle(let mb, let cb)? = inbox.ready(group: gB).first else { Issue.record("missing"); return }
        #expect(inbox.ready(group: gA).count == 1 && inbox.ready(group: gB).count == 1)
        #expect(ma == sealedA.manifest && ca == DeviceSyncSealTests.indexed(sealedA.chunks))
        #expect(mb == sealedB.manifest && cb == DeviceSyncSealTests.indexed(sealedB.chunks))
        // Group B's pieces never open under group A's key, and A's never complete with B's chunks.
        #expect(throws: DeviceSyncError.notInGroup) { try BundleSeal.open(manifest: mb, chunks: cb, group: w.group, after: nil) }
        // Deleting group A's pieces by name leaves B's.
        for name in ICloudRecords2.recordNames(ofGroup: gA, among: Array(inbox.pieces.keys)) { inbox.remove(recordName: name) }
        #expect(inbox.ready(group: gA).isEmpty && inbox.ready(group: gB).count == 1)
        // Marks are per group too.
        inbox.accept(sealedA.header)
        #expect(inbox.mark(for: sealedA.header) != nil && inbox.mark(for: sealedB.header) == nil)
    }

    @Test func epochsAreFirstEvenWithRecoveryRecords() throws {
        let w = try Self.world()
        let sealed = try seal(w, Data(repeating: 9, count: 500), generation: 1)
        var inbox = ICloudInbox2()
        let g = ICloudRecords2.hex(w.group.groupID)
        inbox.receive(.recoveryBanks(group: g, payload: Data([3])))
        for p in pieces(sealed) { inbox.receive(p) }
        inbox.receive(.recovery(group: g, payload: Data([2])))
        inbox.receive(.epoch(group: g, payload: Data([1])))
        let ready = inbox.ready()
        #expect(ready.count == 4)
        #expect(ready[0] == .epoch(Data([1])))
        if case .bundle = ready[1] {} else { Issue.record("bundle second") }
        #expect(ready[2] == .recovery(Data([2])) && ready[3] == .recoveryBanks(Data([3])))
    }

    // MARK: Fix round 1

    func tempURL() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("inbox-fix-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("inbox.bin")
    }

    @Test func oddInboxFilesNeverReadAsEmptyLoaded() throws {
        struct Versioned: Encodable { var version: Int; var pieces: [String: String] = [:]; var accepted: [String: String] = [:] }
        struct OnlyVersion: Encodable { var version: Int }
        struct NoAccepted: Encodable { var version = 2; var pieces: [String: String] = [:] }
        struct Empty: Encodable {}
        struct Other: Encodable { var hello = "x" }
        let url = try tempURL()
        func kind(_ value: some Encodable) throws -> String {
            try ICloudFiles.save(value, to: url)
            return ICloudFiles.read(ICloudInbox2.self, from: url).kind
        }
        #expect(try kind(Versioned(version: 3)) == "corrupt")
        #expect(try kind(Versioned(version: 1)) == "corrupt")
        #expect(try kind(Versioned(version: 0)) == "corrupt")
        #expect(try kind(OnlyVersion(version: 2)) == "corrupt")
        #expect(try kind(NoAccepted()) == "corrupt")
        #expect(try kind(Empty()) == "corrupt")
        #expect(try kind(Other()) == "corrupt")
        // Garbage and a truncated real file.
        try Data("not a plist at all".utf8).write(to: url)
        #expect(ICloudFiles.read(ICloudInbox2.self, from: url).kind == "corrupt")
        var good = ICloudInbox2()
        good.receive(.epoch(group: String(repeating: "a", count: 32), payload: Data([1, 2, 3])))
        try ICloudFiles.save(good, to: url)
        #expect(ICloudFiles.read(ICloudInbox2.self, from: url).kind == "loaded")
        let bytes = try Data(contentsOf: url)
        try bytes.prefix(bytes.count / 2).write(to: url)
        #expect(ICloudFiles.read(ICloudInbox2.self, from: url).kind == "corrupt")
        // Only the real v1 form reads as empty, and the file stays.
        try ICloudFiles.save(Self.V1Inbox(), to: url)
        #expect(ICloudFiles.read(ICloudInbox2.self, from: url).value?.pieces.isEmpty == true)
        #expect(FileManager.default.fileExists(atPath: url.path))
    }

    @Test func pruneDropsOtherGroupsAndNonMembersButKeepsMarks() throws {
        let w = try Self.world()
        let signer = try MainSigner.make()
        let (other, _) = try SyncGroup.create(me: w.b.member, signer: signer, now: Date(timeIntervalSince1970: 1_800_000_000))
        let mine = try seal(w, Data(repeating: 1, count: 1000), generation: 1)
        let theirs = try BundleSeal.seal(Data(repeating: 2, count: 1000), group: other, me: w.b.id, role: .mac,
                                         generation: 1, chunkBytes: 400)
        let stranger = try BundleSeal.seal(Data(repeating: 3, count: 1000), group: w.group, me: SyncDeviceID.random(),
                                           role: .mac, generation: 1, chunkBytes: 400)
        let g = ICloudRecords2.hex(w.group.groupID), go = ICloudRecords2.hex(other.groupID)
        var inbox = ICloudInbox2()
        for p in pieces(mine) + pieces(theirs) + pieces(stranger) { inbox.receive(p) }
        inbox.receive(.epoch(group: g, payload: Data([1])))
        inbox.receive(.epoch(group: go, payload: Data([2])))
        inbox.receive(.recovery(group: go, payload: Data([3])))
        inbox.receive(.recoveryBanks(group: go, payload: Data([4])))
        inbox.accept(mine.header)
        inbox.accept(theirs.header)
        inbox.accept(stranger.header)
        let marks = inbox.accepted
        #expect(inbox.ready().count == 7)   // 3 bundles, 2 epochs, recovery, recovery banks
        inbox.prune(keeping: w.group.groupID, members: [w.a.id, w.b.id])
        #expect(inbox.ready().count == 2)
        #expect(inbox.pieces.values.allSatisfy { $0.group == g })
        #expect(inbox.pieces.count == mine.chunks.count + 2)
        #expect(inbox.accepted == marks && marks.count == 3)
    }

    @Test func pieceOverTheCapIsRefusedAndNothingIsEvicted() throws {
        let g = String(repeating: "a", count: 32), d = String(repeating: "b", count: 32)
        let big = Data(count: ICloudRecords2.maxChunkBytes)
        var inbox = ICloudInbox2()
        var held: [String] = []
        for i in 0..<UInt32(256) {
            #expect(inbox.receive(.chunk(group: g, device: d, index: i % 128, payload: big)) || i >= 255)
            if i < 128 { held.append("c2-\(g)-\(d)-\(i)") }
        }
        // 255 distinct-or-replaced chunks fit; fill the second device's 128 to the cap.
        let d2 = String(repeating: "c", count: 32)
        var accepted = 0
        var refused = 0
        for i in 0..<UInt32(128) {
            if inbox.receive(.chunk(group: g, device: d2, index: i, payload: big)) { accepted += 1 } else { refused += 1 }
        }
        #expect(accepted == 128 && refused == 0)
        let before = inbox.pieces
        #expect(inbox.payloadBytes == ICloudInbox2.maxPayloadBytes)
        let d3 = String(repeating: "d", count: 32)
        #expect(inbox.receive(.chunk(group: g, device: d3, index: 0, payload: Data([1]))) == false)
        #expect(inbox.pieces == before)
        // A newer copy of a record held still replaces it, and small pieces of held records are fine.
        #expect(inbox.receive(.chunk(group: g, device: d, index: 0, payload: Data([1]))) == true)
        #expect(inbox.receive(.epoch(group: g, payload: Data([1]))) == true)
        // Marks are untouched by refusals.
        #expect(inbox.accepted.isEmpty)
    }
}
