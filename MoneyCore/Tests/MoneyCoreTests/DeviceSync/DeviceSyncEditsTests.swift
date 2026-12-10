import Foundation
import Testing
@testable import MoneyCore

@Suite struct DeviceSyncEditsTests {
    let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    func payload(note: String? = nil, mapping: MerchantMapping? = nil) -> BackupPayload {
        BackupPayload(
            exportedAt: t0,
            items: [Item(id: "i1", institutionName: "Test Bank")],
            accounts: [Account(id: "a1", itemID: "i1", name: "Checking", kind: .depository)],
            transactions: [Transaction(id: "t1", accountID: "a1", day: DayKey(2026, 12, 1), amountCents: 450,
                                       name: "Coffee Shop", note: note)],
            merchantMap: mapping.map { [$0] } ?? [])
    }

    @Test func firstObserveIsBaseline() {
        var book = StampBook()
        let current = EditKeys.extract(payload(note: "latte"))
        #expect(!current.isEmpty)
        book.observe(current, parents: EditKeys.parents(payload(note: "latte")), deviceID: "phone-1", now: t0, baseline: true)
        #expect(book.stamps.count == current.count)
        #expect(book.stamps.values.allSatisfy { $0.isBaseline })
    }

    @Test func editAfterBaselineGetsNow() throws {
        var book = StampBook()
        book.observe(EditKeys.extract(payload(note: "latte")), parents: EditKeys.parents(payload(note: "latte")), deviceID: "phone-1", now: t0, baseline: true)
        let later = t0.addingTimeInterval(60)
        book.observe(EditKeys.extract(payload(note: "mocha")), parents: EditKeys.parents(payload(note: "mocha")), deviceID: "phone-1", now: later, baseline: false)
        let stamp = try #require(book.stamps[EditKeys.txnNote("t1")])
        #expect(stamp.editedAt == later)
        #expect(stamp.deviceID == "phone-1")
        #expect(!stamp.deleted)
    }

    @Test func clearingAFieldLeavesATombstone() throws {
        var book = StampBook()
        book.observe(EditKeys.extract(payload(note: "latte")), parents: EditKeys.parents(payload(note: "latte")), deviceID: "phone-1", now: t0, baseline: true)
        book.observe(EditKeys.extract(payload(note: nil)), parents: EditKeys.parents(payload(note: nil)), deviceID: "phone-1", now: t0.addingTimeInterval(60), baseline: false)
        let stamp = try #require(book.stamps[EditKeys.txnNote("t1")])
        #expect(stamp.deleted)
        #expect(stamp.editedAt == t0.addingTimeInterval(60))
        #expect(stamp.deviceID == "phone-1")
    }

    @Test func fieldOfVanishedTransactionIsForgottenNotDeleted() {
        var book = StampBook()
        book.observe(EditKeys.extract(payload(note: "latte")), parents: EditKeys.parents(payload(note: "latte")),
                     deviceID: "phone-1", now: t0, baseline: true)
        #expect(book.stamps[EditKeys.txnNote("t1")] != nil)
        let gone = BackupPayload(exportedAt: t0, items: [Item(id: "i1", institutionName: "Test Bank")],
                                 accounts: [Account(id: "a1", itemID: "i1", name: "Checking", kind: .depository)])
        book.observe(EditKeys.extract(gone), parents: EditKeys.parents(gone), deviceID: "phone-1",
                     now: t0.addingTimeInterval(60), baseline: false)
        #expect(book.stamps[EditKeys.txnNote("t1")] == nil)
    }

    @Test func editAfterSyncBeatsRemoteEvenWithSlowClock() throws {
        var book = StampBook()
        book.observe(EditKeys.extract(payload(note: "latte")), parents: EditKeys.parents(payload(note: "latte")), deviceID: "phone-1", now: t0, baseline: true)
        let remote = SyncStamp(editedAt: t0.addingTimeInterval(3600), deviceID: "mac-1", valueHash: "abc")
        book.adopt("txn/other/note", remote)
        book.observe(EditKeys.extract(payload(note: "mocha")), parents: EditKeys.parents(payload(note: "mocha")), deviceID: "phone-1", now: t0, baseline: false)
        let stamp = try #require(book.stamps[EditKeys.txnNote("t1")])
        #expect(stamp.editedAt > remote.editedAt)
    }

    @Test func extractOmitsDefaultsAndAIMappings() {
        let ai = MerchantMapping(normalizedMerchant: "coffee shop", categoryID: .dining, source: .model,
                                 confidence: .low, updatedAt: t0)
        #expect(EditKeys.extract(payload(mapping: ai)).isEmpty)
        let user = MerchantMapping(normalizedMerchant: "coffee shop", categoryID: .dining, source: .user,
                                   confidence: nil, updatedAt: t0)
        let keys = EditKeys.extract(payload(mapping: user))
        #expect(keys.keys.contains(EditKeys.merchant("coffee shop")))
        #expect(keys == EditKeys.extract(payload(mapping: user)))
    }

    @Test func lookalikeSettingKeysAreNotSyncable() {
        for key in ["setting/investments.backfillPrices", "setting/investments.compareSP500", "setting/compare.monthsBack",
                    "dismissed/rule-1", "placelist/coffee", "importformat/test-bank", "txn/t1/note"] {
            #expect(EditKeys.isSyncable(key), "\(key)")
        }
        for key in ["setting/compare.monthsBackX", "setting/investments.compareSP500Extra", "setting/investments.backfillPrices/x",
                    "setting/lock.enabled", "dismissed", "ask.history"] {
            #expect(!EditKeys.isSyncable(key), "\(key)")
        }
        // Settings match exactly and folders as prefixes, so neither list can hold the other's kind of entry.
        #expect(EditKeys.sharedSettingKeys == ["setting/investments.backfillPrices", "setting/investments.compareSP500", "setting/compare.monthsBack"])
        #expect(EditKeys.extraFolders == ["dismissed/", "placelist/", "importformat/"])
        for key in EditKeys.sharedSettingKeys {
            #expect(!key.hasSuffix("/") && EditKeys.isAllowedExtra(key) && !EditKeys.isAllowedExtra(key + "X"), "\(key)")
        }
        for folder in EditKeys.extraFolders {
            #expect(EditKeys.isAllowedExtra(folder + "x") && !EditKeys.isAllowedExtra(String(folder.dropLast())), "\(folder)")
        }

        // Nor does a lookalike leave in a bundle, even with a stamp.
        var state = DeviceSyncState(deviceID: "phone-1", role: .phone)
        for key in ["setting/compare.monthsBack", "setting/compare.monthsBackX"] {
            state.stamps.adopt(key, SyncStamp(editedAt: t0, deviceID: "phone-1", valueHash: "h"))
        }
        let extras = ["setting/compare.monthsBack": Data("6".utf8), "setting/compare.monthsBackX": Data("7".utf8)]
        let b = DeviceSyncBundle.make(payload: BackupPayload(exportedAt: t0), state: state, extras: extras, now: t0)
        #expect(b.edits.map(\.key) == ["setting/compare.monthsBack"])
    }

    @Test func pruneDropsOnlyOldTombstones() {
        let old = SyncStamp(editedAt: t0, deviceID: "d", deleted: true, valueHash: "")
        let fresh = SyncStamp(editedAt: t0.addingTimeInterval(1000), deviceID: "d", deleted: true, valueHash: "")
        let live = SyncStamp(editedAt: t0, deviceID: "d", valueHash: "h")
        var book = StampBook(stamps: ["old": old, "fresh": fresh, "live": live])
        book.prune(tombstonesBefore: t0.addingTimeInterval(500))
        #expect(Set(book.stamps.keys) == ["fresh", "live"])
    }

    @Test func stateRoundTripsAndIsPrivate() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("devicesync-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: url) }
        var state = DeviceSyncState(deviceID: "phone-1", role: .phone)
        state.stamps.adopt("k", SyncStamp(editedAt: t0, deviceID: "mac-1", valueHash: "h"))
        try state.save(to: url)
        let loaded = try #require(DeviceSyncState.load(from: url))
        #expect(loaded.deviceID == "phone-1")
        #expect(loaded.stamps.stamps["k"]?.editedAt == t0)
        #expect(loaded.stamps.maxSeen == t0)
        let excluded = try url.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup
        #expect(excluded == true)
    }
}
