import CloudKit
import Foundation
import Testing
@testable import MoneyCore

/// The v2 iCloud path under adversarial input (Task 16), without CloudKit's servers: sealed records are built and read
/// locally, and the transport's own pieces (`ICloudRecords2`, `ICloudInbox2`, `ICloudBooks`, `ICloudFiles`) are driven
/// the way `ICloudTransport` drives them, with `BundleSeal` opening what the controller opens. Seeded where random.
@Suite struct DeviceSyncICloudAdversarialTests {
    let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    func receive(_ sealed: SealedBundle, into books: inout ICloudBooks) throws {
        for r in ICloudRecords2.records(for: sealed, zoneID: ICloudChunks.zoneID()) {
            books.saw(r.recordID.recordName)
            books.inbox.receive(try #require(ICloudRecords2.piece(from: r)))
        }
    }

    func onlyBundle(_ books: ICloudBooks, _ group: SyncGroup) -> (manifest: Data, chunks: [UInt32: Data])? {
        for case .bundle(let manifest, let chunks) in books.inbox.ready(group: ICloudRecords2.hex(group.groupID)) {
            return (manifest, chunks)
        }
        return nil
    }

    // MARK: Crashes and replays

    @Test func replayAfterACrashMergesTheSameBundleTwiceHarmlesslyAndTheMarkStopsAThird() async throws {
        let now = t0
        let w = try DeviceSyncICloudV2Tests.world()
        let phone = FakeDevice(store: Self.statementPayload("phone", rows: 3, now: now), extras: [:],
                               state: DeviceSyncState(deviceID: "phone-1", role: .phone))
        let mac = FakeDevice(store: Self.statementPayload("mac", rows: 2, now: now), extras: [:],
                             state: DeviceSyncState(deviceID: "mac-1", role: .mac))
        // Enough rows that the bundle needs several chunks.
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
        let sealed = try BundleSeal.seal(prepared.data, group: w.group, me: w.a.id, role: .phone, generation: 1_000,
                                         chunkBytes: 64 * 1024)
        #expect(sealed.chunks.count > 2, "the bundle should span several chunks")

        // Fetched and held; nothing is listed until the first fetch finished.
        var books = ICloudBooks()
        books.engineStarted(fresh: true)
        try receive(sealed, into: &books)
        #expect(books.deliveryOpen == false)
        books.fetchFinished()
        let first = try #require(onlyBundle(books, w.group))
        let opened = try BundleSeal.open(manifest: first.manifest, chunks: first.chunks, group: w.group,
                                         after: books.inbox.mark(for: sealed.header))
        #expect(opened.plaintext == prepared.data)

        // The inbox is on disk; the app merges, then dies before `accept` and `consume`.
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("icloud-crash-\(UUID().uuidString).bin")
        defer { try? FileManager.default.removeItem(at: url) }
        try ICloudFiles.save(books.inbox, to: url)
        let firstMerge = try await Self.merge(opened.plaintext, on: mac, now: now)
        #expect(firstMerge.changed)
        let afterFirst = await mac.store

        // Relaunch: the same bundle is listed again, opens (no mark yet), and merging it again changes nothing.
        var relaunched = ICloudBooks()
        relaunched.inbox = try #require(ICloudFiles.read(ICloudInbox2.self, from: url).value)
        relaunched.engineStarted(fresh: false)
        relaunched.fetchFinished()
        let again = try #require(onlyBundle(relaunched, w.group), "the bundle was lost with the crash")
        let reopened = try BundleSeal.open(manifest: again.manifest, chunks: again.chunks, group: w.group,
                                           after: relaunched.inbox.mark(for: sealed.header))
        let secondMerge = try await Self.merge(reopened.plaintext, on: mac, now: now.addingTimeInterval(5))
        #expect(!secondMerge.changed, "merging the same bundle again changed the store")
        let afterSecond = await mac.store
        #expect(Set(afterSecond.transactions.map(\.id)) == Set(afterFirst.transactions.map(\.id)))

        // This time the merge is acknowledged: the mark rises and the pieces go. A refetch of the same records (a full
        // fetch after a reset) lists the bundle again, but it never opens past the mark.
        relaunched.inbox.accept(reopened.header)
        relaunched.inbox.consume(group: ICloudRecords2.hex(w.group.groupID), device: reopened.header.deviceID.hex,
                                 chunkCount: reopened.header.chunkCount)
        #expect(onlyBundle(relaunched, w.group) == nil)
        try receive(sealed, into: &relaunched)
        let third = try #require(onlyBundle(relaunched, w.group))
        #expect(throws: DeviceSyncError.self) {
            try BundleSeal.open(manifest: third.manifest, chunks: third.chunks, group: w.group,
                                after: relaunched.inbox.mark(for: sealed.header))
        }
    }

    @Test func anOlderBundleUploadedAgainNeverOpensPastANewerOne() throws {
        let w = try DeviceSyncICloudV2Tests.world()
        let older = try BundleSeal.seal(Data("older".utf8), group: w.group, me: w.b.id, role: .mac, generation: 20)
        let newer = try BundleSeal.seal(Data("newer".utf8), group: w.group, me: w.b.id, role: .mac, generation: 21)
        var books = ICloudBooks()
        books.fetchFinished()
        try receive(newer, into: &books)
        let n = try #require(onlyBundle(books, w.group))
        let opened = try BundleSeal.open(manifest: n.manifest, chunks: n.chunks, group: w.group, after: nil)
        books.inbox.accept(opened.header)
        // The server puts the older copy back under the same names (a replay): it replaces the pieces, never the mark.
        try receive(older, into: &books)
        let o = try #require(onlyBundle(books, w.group))
        #expect(throws: DeviceSyncError.self) {
            try BundleSeal.open(manifest: o.manifest, chunks: o.chunks, group: w.group, after: books.inbox.mark(for: older.header))
        }
    }

    @Test func accountChangeAndZoneResetForgetTheOldAccountButKeepTheCounterAndMarks() throws {
        let w = try DeviceSyncICloudV2Tests.world()
        let sealed = try BundleSeal.seal(Data("theirs".utf8), group: w.group, me: w.b.id, role: .mac, generation: 30)
        var books = ICloudBooks()
        books.ledger.generation = 99
        books.ledger.serverNames = [ICloudRecords2.epochPrefix + ICloudRecords2.hex(w.group.groupID)]
        books.ledger.ownDevices = [w.a.id.hex]
        books.ledger.systemFields = ["x": Data([1])]
        books.fetchFinished()
        try receive(sealed, into: &books)
        books.inbox.accept(sealed.header)
        books.forgetAll()
        #expect(books.ledger.generation == 99)
        #expect(books.ledger.serverNames.isEmpty && books.ledger.ownDevices.isEmpty && books.ledger.systemFields.isEmpty)
        #expect(books.inbox.pieces.isEmpty && books.inbox.mark(for: sealed.header) == sealed.header.mark)
        #expect(!books.deliveryOpen)
    }

    @Test func seededDamageToAnyPieceNeverOpens() throws {
        let w = try DeviceSyncICloudV2Tests.world()
        var rng = SplitMix64(seed: 4_242)
        let plaintext = Data((0..<5_000).map { _ in UInt8(truncatingIfNeeded: rng.next()) })
        let sealed = try BundleSeal.seal(plaintext, group: w.group, me: w.b.id, role: .mac, generation: 7, chunkBytes: 1_000)
        for round in 0..<40 {
            var chunks = Dictionary(uniqueKeysWithValues: sealed.chunks.enumerated().map { (UInt32($0.offset), $0.element) })
            var manifest = sealed.manifest
            let pick = Int(rng.next() % UInt64(chunks.count + 1))
            if pick == chunks.count {
                let at = Int(rng.next() % UInt64(manifest.count))
                manifest[manifest.startIndex + at] ^= UInt8(1 + rng.next() % 255)
            } else {
                var c = chunks[UInt32(pick)]!
                let at = Int(rng.next() % UInt64(c.count))
                c[c.startIndex + at] ^= UInt8(1 + rng.next() % 255)
                chunks[UInt32(pick)] = c
            }
            #expect(throws: DeviceSyncError.self, "round \(round)") {
                try BundleSeal.open(manifest: manifest, chunks: chunks, group: w.group, after: nil)
            }
        }
    }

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
