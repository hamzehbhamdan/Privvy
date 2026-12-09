import CloudKit
import CryptoKit
import Foundation
import Testing
@testable import MoneyCore

/// The iCloud transport's chunk format and bookkeeping under adversarial input, without CloudKit's servers: records are
/// built and read locally (no account, no entitlement, no network), and the transport's own pieces (`ICloudChunks`,
/// `ICloudInbox`, `ICloudBooks`, `ICloudFiles`) are driven the way `ICloudTransport` drives them. Seeded where random.
@Suite struct DeviceSyncICloudAdversarialTests {
    let zoneID = CKRecordZone.ID(zoneName: ICloudChunks.zoneName, ownerName: CKCurrentUserDefaultName)
    let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    static func fakeBundle(_ tag: String, size: Int) -> Data {
        DeviceSyncICloudTests.fakeBundle(tag, size: size)
    }

    func records(_ bundle: Data, device: String = "phone-1", role: DeviceRole = .phone, generation: Int) -> [CKRecord] {
        ICloudChunks.records(for: bundle, deviceID: device, role: role, generation: generation, zoneID: zoneID, now: t0)
    }

    func pieces(_ bundle: Data, device: String, generation: Int, role: DeviceRole = .mac) -> [ICloudPiece] {
        records(bundle, device: device, role: role, generation: generation).compactMap(ICloudChunks.piece(from:))
    }

    func name(_ r: CKRecord) -> String { r.recordID.recordName }

    func sha(_ data: Data) -> Data { Data(SHA256.hash(data: data)) }

    // MARK: Chunk sizes

    @Test func chunkBoundariesRoundTripExactly() throws {
        let size = ICloudChunks.chunkBytes
        #expect(size == 750_000)
        var generator = SplitMix64(seed: 750_000)
        let sizes = [0, 1, 2, 4_096, size - 1, size, size + 1, 2 * size - 1, 2 * size, 2 * size + 1, 3 * size, 7 * size + 3,
                     24 * size + 1]
        for count in sizes {
            let bundle = Self.fakeBundle("size-\(count)", size: count)
            let recs = records(bundle, generation: 3)
            let expectedChunks = (count + size - 1) / size
            let chunks = recs.filter { $0.recordType == "SyncChunk" }
            let manifests = recs.filter { $0.recordType == "SyncManifest" }
            #expect(chunks.count == expectedChunks, "\(count) bytes: \(chunks.count) chunks")
            #expect(manifests.count == 1, "\(count) bytes")
            #expect(recs.last?.recordType == "SyncManifest", "\(count) bytes: the manifest goes last")
            #expect(recs.allSatisfy { $0.recordID.zoneID == zoneID })

            // Every chunk but the last is exactly full; the last has what is left (never empty, never over).
            let lengths = chunks.compactMap { ICloudChunks.piece(from: $0)?.data.count }
            #expect(lengths.count == expectedChunks, "\(count) bytes: a chunk didn't read back")
            if let last = lengths.last {
                #expect(lengths.dropLast().allSatisfy { $0 == size }, "\(count) bytes: a middle chunk isn't full")
                #expect(last == count - (expectedChunks - 1) * size, "\(count) bytes: last chunk is \(last)")
                #expect(last > 0 && last <= size)
            }
            #expect(lengths.reduce(0, +) == count)
            let manifest = try #require(manifests.first.flatMap(ICloudChunks.piece(from:)))
            #expect(manifest.chunkCount == expectedChunks)
            #expect(manifest.sha256 == sha(bundle))

            let assembled = ICloudChunks.assemble(recs.shuffled(using: &generator), deviceID: "phone-1")
            if count == 0 {
                // A manifest naming no chunks is nothing to deliver (a real bundle is never empty).
                #expect(assembled == nil, "an empty bundle was delivered")
            } else {
                #expect(assembled?.data == bundle, "\(count) bytes didn't round trip")
                #expect(assembled?.generation == 3)
            }
        }

        // A slice of a larger `Data` (its indices don't start at 0) chunks the same way.
        let whole = Self.fakeBundle("slice", size: 3 * size + 500)
        let slice = whole[1_234..<(1_234 + 2 * size + 17)]
        #expect(slice.startIndex == 1_234)
        let sliced = records(slice, generation: 4)
        #expect(sliced.filter { $0.recordType == "SyncChunk" }.count == 3)
        #expect(ICloudChunks.assemble(sliced, deviceID: "phone-1")?.data == Data(slice))

        // The chunk and generation numbers have no gap or overlap in any record name.
        let named = records(Self.fakeBundle("names", size: 3 * size + 1), generation: 9).map(name)
        #expect(named == ["chunk-phone-1-0", "chunk-phone-1-1", "chunk-phone-1-2", "chunk-phone-1-3", "manifest-phone-1"])
    }

    // MARK: Chunks that must never be delivered

    @Test func incompleteOrMismatchedChunksAreNeverDelivered() throws {
        let size = ICloudChunks.chunkBytes
        let bundle = Self.fakeBundle("whole", size: 3 * size + 11)  // four chunks
        func fresh() -> [CKRecord] { records(bundle, generation: 8) }
        func chunk(_ recs: [CKRecord], _ i: Int) -> CKRecord { recs.first { name($0) == "chunk-phone-1-\(i)" }! }
        func manifest(_ recs: [CKRecord]) -> CKRecord { recs.first { name($0) == "manifest-phone-1" }! }
        func chunkData(_ r: CKRecord) -> Data { r.encryptedValues["data"] as! Data }

        #expect(ICloudChunks.assemble(fresh(), deviceID: "phone-1")?.data == bundle)

        var broken: [(String, [CKRecord])] = []
        func add(_ label: String, _ edit: (inout [CKRecord]) -> Void) {
            var recs = fresh()
            edit(&recs)
            broken.append((label, recs))
        }
        for i in 0..<4 { add("chunk \(i) missing") { $0.removeAll { name($0) == "chunk-phone-1-\(i)" } } }
        add("manifest missing") { $0.removeAll { name($0) == "manifest-phone-1" } }
        add("only the manifest") { $0 = [manifest($0)] }
        add("only chunks") { $0.removeAll { name($0) == "manifest-phone-1" } }
        for count in [0, 1, 3, 5, 6, -1, Int.max, ICloudChunks.maxChunkCount, ICloudChunks.maxChunkCount + 1] {
            add("chunkCount \(count)") { manifest($0).encryptedValues["chunkCount"] = count }
        }
        add("hash bit flipped") {
            var hash = manifest($0).encryptedValues["sha256"] as! Data
            hash[0] ^= 1
            manifest($0).encryptedValues["sha256"] = hash
        }
        add("hash too short") { manifest($0).encryptedValues["sha256"] = Data(repeating: 1, count: 31) }
        add("hash of nothing") { manifest($0).encryptedValues["sha256"] = Data() }
        add("role not a role") { manifest($0).encryptedValues["role"] = "toaster" }
        add("manifest without createdAt") { manifest($0).encryptedValues["createdAt"] = nil as Date? }
        for i in 0..<4 {
            add("chunk \(i) byte flipped") {
                var data = chunkData(chunk($0, i))
                data[data.startIndex + data.count / 2] ^= 0x80
                chunk($0, i).encryptedValues["data"] = data
            }
            add("chunk \(i) one byte short") {
                chunk($0, i).encryptedValues["data"] = Data(chunkData(chunk($0, i)).dropLast())
            }
            add("chunk \(i) one byte long") {
                chunk($0, i).encryptedValues["data"] = chunkData(chunk($0, i)) + Data([0])
            }
            add("chunk \(i) empty") { chunk($0, i).encryptedValues["data"] = Data() }
            add("chunk \(i) says another index") { chunk($0, i).encryptedValues["index"] = (i + 1) % 4 }
            add("chunk \(i) has no generation") { chunk($0, i).encryptedValues["generation"] = nil as Int? }
            add("chunk \(i) has no data") { chunk($0, i).encryptedValues["data"] = nil as Data? }
            add("chunk \(i) of an older generation") { chunk($0, i).encryptedValues["generation"] = 7 }
            add("chunk \(i) of a newer generation") { chunk($0, i).encryptedValues["generation"] = 9 }
        }
        add("chunks 0 and 1 swapped") {
            let a = chunkData(chunk($0, 0)), b = chunkData(chunk($0, 1))
            chunk($0, 0).encryptedValues["data"] = b
            chunk($0, 1).encryptedValues["data"] = a
        }
        add("a chunk is another device's") {
            let other = records(Self.fakeBundle("other", size: 3 * size + 11), device: "phone-2", generation: 8)
            $0.removeAll { name($0) == "chunk-phone-1-2" }
            $0.append(other.first { name($0) == "chunk-phone-2-2" }!)
        }
        add("a chunk record of the wrong type") {
            let id = CKRecord.ID(recordName: "chunk-phone-1-1", zoneID: zoneID)
            let wrong = CKRecord(recordType: "SyncManifest", recordID: id)
            wrong.encryptedValues["generation"] = 8
            $0.removeAll { name($0) == "chunk-phone-1-1" }
            $0.append(wrong)
        }
        add("manifest generation ahead of its chunks") { manifest($0).encryptedValues["generation"] = 9 }
        add("manifest generation behind its chunks") { manifest($0).encryptedValues["generation"] = 7 }

        for (label, recs) in broken {
            #expect(ICloudChunks.assemble(recs, deviceID: "phone-1") == nil, "\(label): a bundle was delivered")
            // The same through the transport's inbox: held, never handed over.
            var inbox = ICloudInbox()
            for p in recs.compactMap(ICloudChunks.piece(from:)) { inbox.receive(p, ownDeviceID: "mac-1") }
            #expect(inbox.nextReady(ownDeviceID: "mac-1") == nil, "\(label): the inbox handed over a bundle")
            // Only the real device's bundle is ever asked for.
            #expect(ICloudChunks.assemble(recs, deviceID: "phone-2") == nil)
        }

        // What must still deliver, exactly: every record twice, any order, extra chunks past the count, an older
        // generation's longer tail, and another device's records mixed in.
        var generator = SplitMix64(seed: 8)
        var tolerated: [(String, [CKRecord])] = []
        tolerated.append(("every record twice", fresh() + fresh()))
        tolerated.append(("reversed", Array(fresh().reversed())))
        tolerated.append(("shuffled", fresh().shuffled(using: &generator)))
        let longer = records(Self.fakeBundle("older-longer", size: 6 * size), generation: 7)
        tolerated.append(("an older generation's longer tail", fresh() + longer))
        let extraChunk = fresh().first { name($0) == "chunk-phone-1-3" }!
        let beyond = CKRecord(recordType: "SyncChunk", recordID: CKRecord.ID(recordName: "chunk-phone-1-4", zoneID: zoneID))
        beyond.encryptedValues["generation"] = 8
        beyond.encryptedValues["index"] = 4
        beyond.encryptedValues["data"] = chunkData(extraChunk)
        tolerated.append(("a chunk past the count", fresh() + [beyond]))
        tolerated.append(("another device's records", fresh() + records(Self.fakeBundle("other", size: 2 * size), device: "phone-2", generation: 99)))
        tolerated.append(("a stray record of another type", fresh() + [CKRecord(recordType: "Mystery", recordID: CKRecord.ID(recordName: "mystery-1", zoneID: zoneID))]))
        for (label, recs) in tolerated {
            let assembled = ICloudChunks.assemble(recs, deviceID: "phone-1")
            #expect(assembled?.data == bundle, "\(label): not delivered whole")
            #expect(assembled?.generation == 8, "\(label)")
        }

        // Through the inbox, a bundle that was incomplete is delivered once the last piece arrives, and only then.
        var inbox = ICloudInbox()
        let all = fresh().compactMap(ICloudChunks.piece(from:))
        for p in all.shuffled(using: &generator).dropLast() { inbox.receive(p, ownDeviceID: "mac-1") }
        #expect(inbox.nextReady(ownDeviceID: "mac-1") == nil)
    }

    // MARK: Generations

    /// Seeded: generations of different lengths arrive in random interleavings (each record's versions in order, as the
    /// server delivers them, but every record against every other in any order), with the transport's delivery drained
    /// at random moments. Whatever is delivered is a whole bundle of one generation, generations only go up, the newest
    /// is always delivered in the end, and replaying everything afterwards delivers nothing.
    @Test func replayedAndOutOfOrderGenerationsApplyOnce() throws {
        let sizes = [100, 900_000, 1_700_000, 400_000, 2_300_000, 800_000, 1]
        let bundles = sizes.enumerated().map { Self.fakeBundle("gen-\($0.offset)", size: $0.element) }
        let generations = bundles.indices.map { 100 + $0 * 3 }
        let perGeneration = bundles.indices.map { pieces(bundles[$0], device: "mac-1", generation: generations[$0]) }
        let allPieces = perGeneration.flatMap { $0 }

        let seeds = ProcessInfo.processInfo.environment["DEVICESYNC_SOAK"] == "1" ? 2_000 : 80
        for seed in 0..<UInt64(seeds) {
            var generator = SplitMix64(seed: 0xC10DD + seed)
            // Per record name, versions in generation order; then a random merge of those queues.
            var queues: [String: [ICloudPiece]] = [:]
            for p in perGeneration.flatMap({ $0 }) { queues[p.recordName, default: []].append(p) }
            var books = ICloudBooks()
            books.engineStarted()
            books.fetchFinished()
            var deliveredGenerations: [Int] = []
            func drain(_ at: String) {
                while let ready = books.nextDelivery(ownDeviceID: "phone-1") {
                    let index = generations.firstIndex(of: ready.generation)
                    #expect(index != nil, "seed \(seed), \(at): delivered an unknown generation \(ready.generation)")
                    if let index { #expect(ready.data == bundles[index], "seed \(seed), \(at): delivered a mixed bundle of generation \(ready.generation)") }
                    #expect(deliveredGenerations.last.map { $0 < ready.generation } ?? true,
                            "seed \(seed), \(at): generation \(ready.generation) after \(deliveredGenerations)")
                    deliveredGenerations.append(ready.generation)
                    books.inbox.markDelivered(deviceID: ready.deviceID, generation: ready.generation)
                }
            }
            var step = 0
            while let key = queues.filter({ !$0.value.isEmpty }).keys.sorted().randomElement(using: &generator) {
                let piece = queues[key]!.removeFirst()
                books.inbox.receive(piece, ownDeviceID: "phone-1")
                step += 1
                if Bool.random(using: &generator) { drain("step \(step)") }
            }
            drain("end")
            #expect(deliveredGenerations.last == generations.last, "seed \(seed): the newest generation wasn't delivered: \(deliveredGenerations)")
            #expect(books.inbox.pieces.isEmpty, "seed \(seed): pieces left after delivering the newest")

            // Replays, in any order: nothing again.
            for p in allPieces.shuffled(using: &generator) { books.inbox.receive(p, ownDeviceID: "phone-1") }
            #expect(books.nextDelivery(ownDeviceID: "phone-1") == nil, "seed \(seed): a replay was delivered")
            #expect(books.inbox.pieces.isEmpty, "seed \(seed): a replay was kept")
        }
    }

    /// An older version of a record arriving after a newer one must not take its place: the generation is the
    /// version, and only ever grows.
    @Test func olderRecordVersionNeverReplacesANewerOne() throws {
        let bundle = Self.fakeBundle("current", size: 1_700_000)
        let older = Self.fakeBundle("older", size: 1_700_000)
        var inbox = ICloudInbox()
        for p in pieces(bundle, device: "mac-1", generation: 50) { inbox.receive(p, ownDeviceID: "phone-1") }
        #expect(inbox.nextReady(ownDeviceID: "phone-1")?.data == bundle)

        // Every record of generation 49 turns up late, one at a time: the bundle of 50 stays whole and wins.
        for late in pieces(older, device: "mac-1", generation: 49) {
            inbox.receive(late, ownDeviceID: "phone-1")
            let ready = inbox.nextReady(ownDeviceID: "phone-1")
            #expect(ready?.generation == 50 && ready?.data == bundle, "\(late.recordName) of generation 49 displaced generation 50")
        }

        // The same on a different order: an older chunk first, then the newer bundle, never the other way round.
        var other = ICloudInbox()
        let late = pieces(older, device: "mac-1", generation: 49)
        for p in late.dropLast() { other.receive(p, ownDeviceID: "phone-1") }
        for p in pieces(bundle, device: "mac-1", generation: 50) { other.receive(p, ownDeviceID: "phone-1") }
        #expect(other.nextReady(ownDeviceID: "phone-1")?.data == bundle)
        other.receive(late.last!, ownDeviceID: "phone-1")
        #expect(other.nextReady(ownDeviceID: "phone-1")?.data == bundle)
    }

    /// The transport hands a bundle over, the app merges it, and the app is killed before the generation is marked
    /// delivered: after the relaunch the same bundle comes again (at least once). Merging it twice changes nothing.
    @Test func replayAfterACrashMergesTheSameBundleTwiceHarmlessly() async throws {
        let now = t0
        let phone = FakeDevice(store: Self.statementPayload("phone", rows: 3, now: now), extras: [:],
                               state: DeviceSyncState(deviceID: "phone-1", role: .phone))
        let mac = FakeDevice(store: Self.statementPayload("mac", rows: 2, now: now), extras: [:],
                             state: DeviceSyncState(deviceID: "mac-1", role: .mac))
        // Enough rows that the bundle needs more than one chunk.
        var big = await phone.store
        var generator = SplitMix64(seed: 77)
        big.transactions += (0..<60_000).map { i in
            Transaction(id: "txn-crash-\(i)", accountID: "acct-bank", day: DayKey(2026, 1 + i % 12, 1 + i % 28),
                        amountCents: Cents(100 + i % 5_000),
                        name: "Test Coffee \(String(generator.next(), radix: 36)) \(String(generator.next(), radix: 36))")
        }
        big.items.append(Item(id: "plaid-crash", institutionName: "Test Bank"))
        big.accounts.append(Account(id: "acct-bank", itemID: "plaid-crash", name: "Test Checking", kind: .depository))
        await phone.setStore(big)

        let prepared = try await DeviceSyncApply.prepare(await phone.savedState, io: phone.io, now: now)
        try await phone.io.saveState(prepared.state)
        let recs = records(prepared.data, device: "phone-1", role: .phone, generation: 1_000)
        #expect(recs.count > 2, "the bundle should span several chunks (\(prepared.data.count) bytes)")

        // Fetched, held, and handed over once the first fetch has finished.
        var books = ICloudBooks()
        books.engineStarted()
        for p in recs.compactMap(ICloudChunks.piece(from:)) { books.inbox.receive(p, ownDeviceID: "mac-1") }
        #expect(books.nextDelivery(ownDeviceID: "mac-1") == nil, "delivered before the first fetch finished")
        books.fetchFinished()
        let first = try #require(books.nextDelivery(ownDeviceID: "mac-1"))
        #expect(first.data == prepared.data)

        // The inbox is on disk (it is saved when records arrive); the app merges, then dies before `markDelivered`.
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("icloud-crash-\(UUID().uuidString).bin")
        defer { try? FileManager.default.removeItem(at: url) }
        try ICloudFiles.save(books.inbox, to: url)
        let firstMerge = try await Self.merge(first.data, on: mac, now: now)
        #expect(firstMerge.changed)
        let afterFirst = await mac.store

        // Relaunch: the inbox comes back from disk; the engine starts; after its first fetch, the same bundle arrives.
        var relaunched = ICloudBooks()
        relaunched.inbox = try #require(ICloudFiles.read(ICloudInbox.self, from: url).value)
        relaunched.engineStarted()
        #expect(relaunched.nextDelivery(ownDeviceID: "mac-1") == nil)
        relaunched.fetchFinished()
        let again = try #require(relaunched.nextDelivery(ownDeviceID: "mac-1"), "the bundle was lost with the crash")
        #expect(again.generation == first.generation && again.data == first.data)
        let secondMerge = try await Self.merge(again.data, on: mac, now: now.addingTimeInterval(5))
        #expect(!secondMerge.changed, "merging the same bundle again changed the store")
        let afterSecond = await mac.store
        #expect(afterSecond.transactions.count == afterFirst.transactions.count)
        #expect(Set(afterSecond.transactions.map(\.id)) == Set(afterFirst.transactions.map(\.id)))
        #expect(afterSecond.items.map(\.id).sorted() == afterFirst.items.map(\.id).sorted())

        // This time `markDelivered` happens: nothing comes again, now or after another relaunch.
        relaunched.inbox.markDelivered(deviceID: again.deviceID, generation: again.generation)
        #expect(relaunched.nextDelivery(ownDeviceID: "mac-1") == nil)
        try ICloudFiles.save(relaunched.inbox, to: url)
        var third = ICloudBooks()
        third.inbox = try #require(ICloudFiles.read(ICloudInbox.self, from: url).value)
        third.engineStarted()
        third.fetchFinished()
        for p in recs.compactMap(ICloudChunks.piece(from:)) { third.inbox.receive(p, ownDeviceID: "mac-1") }
        #expect(third.nextDelivery(ownDeviceID: "mac-1") == nil, "a delivered generation came again after a refetch")
    }

    // MARK: Another device

    /// A second iPhone syncing through the same iCloud: its bundle, read through the real chunk and inbox path, is
    /// recognised as not the bound one. The Mac merges nothing of it, binds to nothing, keeps its records exactly as
    /// they were, and goes on syncing with its own iPhone; this holds for every bundle the stray sends, however many.
    /// "Never rebinds" is checked at the two guards MoneyCore owns: `isFromAnotherDevice` (the receive path) and
    /// `pickBundle` (the merge path). Showing the problem (`setProblem`) is app-side and isn't tested here.
    @Test func strayDeviceBundleSetsProblemAndNeverRebinds() async throws {
        let now = t0
        let phone1 = FakeDevice(store: Self.statementPayload("phone-1", rows: 2, now: now, bank: "plaid-one"), extras: [:],
                                state: DeviceSyncState(deviceID: "phone-1", role: .phone))
        let mac = FakeDevice(store: Self.statementPayload("mac", rows: 2, now: now), extras: [:],
                             state: DeviceSyncState(deviceID: "mac-1", role: .mac))
        // "aaa-phone" sorts before "phone-1", so the inbox offers the stray first.
        let stray = FakeDevice(store: Self.statementPayload("aaa-phone", rows: 4, now: now, bank: "plaid-stray"), extras: [:],
                               state: DeviceSyncState(deviceID: "aaa-phone", role: .phone))

        // The Mac syncs with its iPhone: bound.
        try await Self.sync(from: phone1, to: mac, now: now)
        let bound = await mac.savedState
        #expect(bound.peerDeviceID == "phone-1")
        let storeBound = await mac.store
        let stateBound = try Self.encoded(bound)

        var books = ICloudBooks()
        books.engineStarted()
        books.fetchFinished()
        var ledger: [String: Int] = [:]
        var strays = 0
        var merges = 0
        for round in 1...6 {
            let at = now.addingTimeInterval(TimeInterval(round * 60))
            let sent = try await DeviceSyncApply.prepare(await stray.savedState, io: stray.io, now: at)
            try await stray.io.saveState(sent.state)
            for p in records(sent.data, device: "aaa-phone", role: .phone, generation: 10 * round).compactMap(ICloudChunks.piece(from:)) {
                books.inbox.receive(p, ownDeviceID: "mac-1")
            }
            while let ready = books.nextDelivery(ownDeviceID: "mac-1") {
                let bundle = try DeviceSyncCodec.decode(ready.data)
                let state = await mac.savedState
                if DeviceSyncPolicy.isFromAnotherDevice(bundle, state: state) {
                    // The controller's branch: a problem is shown, nothing is merged, nothing is bound.
                    strays += 1
                    ledger[ready.deviceID] = ready.generation
                } else {
                    merges += 1
                }
                books.inbox.markDelivered(deviceID: ready.deviceID, generation: ready.generation)
            }
            #expect(strays == round, "round \(round): the stray's bundle wasn't recognised")
            #expect(try Self.encoded(await mac.savedState) == stateBound, "round \(round): the stray changed the Mac's records")
            #expect(await mac.store.transactions.map(\.id) == storeBound.transactions.map(\.id), "round \(round): the store changed")
            // The controller's second guard (`mergeArrived`, DeviceSyncController+Merge.swift): even if the first one let
            // the bundle through, the bundle picked to merge never comes from a device the Mac isn't bound to. This one
            // can fail: an unbound Mac does pick the stray (checked below).
            #expect(DeviceSyncPolicy.pickBundle([try DeviceSyncCodec.decode(sent.data)], state: await mac.savedState,
                                                newestWhenUnbound: true) == nil, "round \(round): the stray would be merged")
        }
        #expect(merges == 0)
        #expect(await mac.savedState.peerDeviceID == "phone-1")
        #expect(ledger["aaa-phone"] == 60)

        // The real iPhone's next bundle still arrives and merges, with the stray's pieces long delivered.
        var edited = await phone1.store
        edited.transactions.append(Transaction(id: "txn-phone-1-late", accountID: "acct-bank-plaid-one", day: DayKey(2026, 12, 3),
                                               amountCents: 999, name: "Test Coffee"))
        await phone1.setStore(edited)
        let real = try await DeviceSyncApply.prepare(await phone1.savedState, io: phone1.io, now: now.addingTimeInterval(1_000))
        try await phone1.io.saveState(real.state)
        for p in records(real.data, device: "phone-1", role: .phone, generation: 5_000).compactMap(ICloudChunks.piece(from:)) {
            books.inbox.receive(p, ownDeviceID: "mac-1")
        }
        let ready = try #require(books.nextDelivery(ownDeviceID: "mac-1"))
        #expect(ready.deviceID == "phone-1")
        let bundle = try DeviceSyncCodec.decode(ready.data)
        #expect(!DeviceSyncPolicy.isFromAnotherDevice(bundle, state: await mac.savedState))
        let merged = try await Self.merge(ready.data, on: mac, now: now.addingTimeInterval(1_001))
        #expect(merged.changed)
        #expect(await mac.store.transactions.contains { $0.id == "txn-phone-1-late" })
        #expect(await mac.savedState.peerDeviceID == "phone-1")

        // The control for the "never merged" check above: with no binding, the same stray bundle is picked.
        var noBinding = await mac.savedState
        noBinding.peerDeviceID = nil
        let strayLast = try await DeviceSyncApply.prepare(await stray.savedState, io: stray.io, now: now.addingTimeInterval(900))
        #expect(DeviceSyncPolicy.pickBundle([try DeviceSyncCodec.decode(strayLast.data)], state: noBinding, newestWhenUnbound: true) != nil)

        // Policy edges: a device that is not bound yet binds the first it sees (nothing to be a stray of); a bundle
        // from a device of the same kind is never merged at all.
        let unbound = DeviceSyncState(deviceID: "mac-2", role: .mac)
        #expect(!DeviceSyncPolicy.isFromAnotherDevice(bundle, state: unbound))
        let otherMac = FakeDevice(store: Self.statementPayload("x", rows: 1, now: now), extras: [:],
                                  state: DeviceSyncState(deviceID: "mac-9", role: .mac))
        let sameKind = try DeviceSyncCodec.decode(try await DeviceSyncApply.prepare(await otherMac.savedState, io: otherMac.io,
                                                                                    now: now).data)
        #expect(!DeviceSyncPolicy.isFromAnotherDevice(sameKind, state: await mac.savedState))
        #expect(DeviceSyncPolicy.pickBundle([sameKind], state: await mac.savedState, newestWhenUnbound: true) == nil)
    }

    // MARK: Account and zone changes, and the delivery gate

    /// The account changes (or the zone is deleted or reset) while a bundle is half in and another is delivered:
    /// everything held is forgotten but the generation counter, nothing of it can be delivered, and what the new
    /// account sends is handled as new, whatever generation it carries.
    @Test func accountChangeAndZoneResetForgetTheOldAccountAndKeepTheCounter() throws {
        let oldBundle = Self.fakeBundle("old-account", size: 1_600_000)
        let half = pieces(Self.fakeBundle("half", size: 1_600_000), device: "mac-1", generation: 21).dropLast()
        var books = ICloudBooks()
        books.engineStarted()
        books.fetchFinished()
        books.ledger.generation = 400
        books.ledger.uploadedSHA = Data(repeating: 7, count: 32)
        books.ledger.uploadedChunkCount = 3
        books.ledger.zoneReady = true
        books.ledger.systemFields["chunk-phone-1-0"] = Data([1, 2, 3])
        for p in pieces(oldBundle, device: "mac-1", generation: 20) { books.inbox.receive(p, ownDeviceID: "phone-1") }
        books.inbox.markDelivered(deviceID: "mac-1", generation: 20)
        for p in half { books.inbox.receive(p, ownDeviceID: "phone-1") }
        #expect(!books.inbox.pieces.isEmpty)

        for event in ["account switch", "zone deleted"] {
            var wiped = books
            wiped.forgetAll()
            #expect(wiped.inbox.pieces.isEmpty, "\(event)")
            #expect(wiped.inbox.delivered.isEmpty, "\(event)")
            #expect(wiped.ledger.generation == 400, "\(event): the generation counter must only grow")
            #expect(wiped.ledger.uploadedSHA == nil && wiped.ledger.systemFields.isEmpty && !wiped.ledger.zoneReady, "\(event)")
            #expect(wiped.ledger.uploadedChunkCount == 0, "\(event)")
            // The gate is closed again until the engine has fetched from the new account (or recreated zone).
            for p in pieces(oldBundle, device: "mac-1", generation: 20) { wiped.inbox.receive(p, ownDeviceID: "phone-1") }
            #expect(wiped.nextDelivery(ownDeviceID: "phone-1") == nil, "\(event): delivered before a fetch finished")
            wiped.engineStarted()
            wiped.fetchFinished()
            // What was already delivered under the old account isn't remembered, so the same generation counts as new.
            #expect(wiped.nextDelivery(ownDeviceID: "phone-1")?.data == oldBundle, "\(event)")
        }

        // On disk too: a wipe leaves the counter and nothing else, and a restart from those files delivers nothing.
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("icloud-wipe-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let stateURL = dir.appendingPathComponent("device-sync-ckstate.bin")
        let ledgerURL = ICloudFiles.sibling(of: stateURL, "upload"), inboxURL = ICloudFiles.sibling(of: stateURL, "inbox")
        try ICloudFiles.save(books.ledger, to: ledgerURL)
        try ICloudFiles.save(books.inbox, to: inboxURL)
        var wiped = books
        wiped.forgetAll()
        let failed = ICloudFiles.replaceBooks(with: wiped, ledgerURL: ledgerURL, inboxURL: inboxURL)
        #expect(failed.ledgerError == nil && failed.inboxError == nil)
        let reopened = ICloudFiles.open(stateURL: stateURL, engineState: String.self, books: nil)
        guard case .start(let restarted, _, let startedOver) = reopened.startup else {
            Issue.record("the transport should start from the wiped files")
            return
        }
        #expect(!startedOver)
        #expect(restarted.ledger.generation == 400)
        #expect(restarted.inbox.pieces.isEmpty && restarted.inbox.delivered.isEmpty)
        #expect(restarted.nextDelivery(ownDeviceID: "phone-1") == nil)
    }

    /// Nothing is handed over until the engine has finished its first fetch of this launch, however complete the
    /// inbox is; a restarted engine closes the gate again; one finished fetch opens it.
    @Test func deliveryWaitsForTheFirstFetchOfEveryEngine() {
        let bundle = Self.fakeBundle("gated", size: 900_000)
        var books = ICloudBooks()
        for p in pieces(bundle, device: "mac-1", generation: 5) { books.inbox.receive(p, ownDeviceID: "phone-1") }
        #expect(books.inbox.nextReady(ownDeviceID: "phone-1")?.data == bundle)
        #expect(books.nextDelivery(ownDeviceID: "phone-1") == nil, "a fresh set of books starts closed")
        books.engineStarted()
        #expect(books.nextDelivery(ownDeviceID: "phone-1") == nil)
        books.fetchFinished()
        #expect(books.nextDelivery(ownDeviceID: "phone-1")?.data == bundle)
        books.engineStarted()
        #expect(books.nextDelivery(ownDeviceID: "phone-1") == nil, "a restarted engine must close the gate again")
        books.fetchFinished()
        #expect(books.nextDelivery(ownDeviceID: "phone-1")?.generation == 5)
        // The gate is about delivery only: holding pieces and deleting them work while it is closed.
        books.engineStarted()
        books.inbox.remove(recordName: "manifest-mac-1")
        #expect(books.inbox.pieces.isEmpty)
        books.fetchFinished()
        #expect(books.nextDelivery(ownDeviceID: "phone-1") == nil)
    }

    // MARK: Helpers

    /// A store with one imported statement of `rows` transactions, plus (for an iPhone) a bank.
    static func statementPayload(_ id: String, rows: Int, now: Date, bank: String? = nil) -> BackupPayload {
        let item = Item(id: "import:\(id)", institutionName: "Test Import \(id)")
        let account = Account(id: "imported:\(id)", itemID: item.id, name: "Imported \(id)", kind: .depository)
        var payload = BackupPayload(exportedAt: now, items: [item], accounts: [account],
                                    transactions: (0..<rows).map {
                                        Transaction(id: "txn-\(id)-\($0)", accountID: account.id, day: DayKey(2026, 12, 1),
                                                    amountCents: 1_250, name: "Test Grocer")
                                    })
        if let bank {
            let bankItem = Item(id: bank, institutionName: "Test Bank")
            let bankAccount = Account(id: "acct-bank-\(bank)", itemID: bank, name: "Test Checking", kind: .depository)
            payload.items.append(bankItem)
            payload.accounts.append(bankAccount)
            payload.transactions += (0..<rows).map {
                Transaction(id: "txn-\(bank)-\($0)", accountID: bankAccount.id, day: DayKey(2026, 12, 2), amountCents: 450, name: "Test Coffee")
            }
        }
        payload.categories = Category.seed
        return payload
    }

    struct NotMerged: Error {}

    static func merge(_ data: Data, on device: FakeDevice, now: Date) async throws -> DeviceSyncMerged {
        let bundle = try DeviceSyncCodec.decode(data)
        guard case .merged(let merged) = try await DeviceSyncApply.mergeAndApply(bundle, state: await device.savedState,
                                                                                io: device.io, now: now) else { throw NotMerged() }
        return merged
    }

    /// One way, as a cycle runs it: `from` makes its bundle and saves its state, `to` merges it.
    static func sync(from: FakeDevice, to: FakeDevice, now: Date) async throws {
        let prepared = try await DeviceSyncApply.prepare(await from.savedState, io: from.io, now: now)
        try await from.io.saveState(prepared.state)
        _ = try await merge(prepared.data, on: to, now: now)
    }

    static func encoded(_ state: DeviceSyncState) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        encoder.dateEncodingStrategy = .secondsSince1970
        return try encoder.encode(state)
    }
}
