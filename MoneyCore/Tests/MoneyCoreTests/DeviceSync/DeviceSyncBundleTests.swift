import Foundation
import Testing
@testable import MoneyCore

@Suite struct DeviceSyncBundleTests {
    let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    func payload(cursor: String? = nil) -> BackupPayload {
        BackupPayload(
            exportedAt: t0,
            items: [Item(id: "i1", institutionName: "Test Bank", transactionsCursor: cursor),
                    Item(id: "import:1", institutionName: "Test Import")],
            accounts: [Account(id: "a1", itemID: "i1", name: "Checking", kind: .depository),
                       Account(id: "a2", itemID: "import:1", name: "Card", kind: .credit)],
            transactions: [Transaction(id: "t1", accountID: "a1", day: DayKey(2026, 12, 1), amountCents: 450,
                                       name: "Coffee Shop", note: "latte"),
                           Transaction(id: "t2", accountID: "a2", day: DayKey(2026, 12, 2), amountCents: 900, name: "Test Store")],
            securities: [Security(id: "s1", ticker: "TEST", name: "Test Fund"), Security(id: "s2", name: "Unused")],
            holdings: [Holding(accountID: "a1", securityID: "s1", quantity: 2, price: 10, valueCents: 2000)])
    }

    func state(role: DeviceRole = .phone) -> DeviceSyncState {
        var s = DeviceSyncState(deviceID: "phone-1", role: role)
        s.ownedImports["import:1"] = t0
        s.stamps.observe(EditKeys.extract(payload()), parents: EditKeys.parents(payload()), deviceID: "phone-1", now: t0, baseline: true)
        return s
    }

    func bundle() -> DeviceSyncBundle {
        DeviceSyncBundle.make(payload: payload(), state: state(), extras: [:], now: t0)
    }

    func decompressedJSON(_ data: Data) throws -> String {
        let body = Data(data.dropFirst(6))
        let json = try (body as NSData).decompressed(using: .lzfse) as Data
        return String(decoding: json, as: UTF8.self)
    }

    @Test func roundTrip() throws {
        let b = bundle()
        let decoded = try DeviceSyncCodec.decode(try DeviceSyncCodec.encode(b))
        #expect(decoded.bank == b.bank)
        #expect(decoded.edits == b.edits)
        #expect(decoded.owned == b.owned)
        #expect(decoded.deviceID == b.deviceID)
        #expect(decoded.createdAt == b.createdAt)
        #expect(!b.edits.isEmpty)
        #expect(b.bank.securities.map(\.id) == ["s1"])
    }

    /// The bundle carries this device's sync session. One without it (from before sessions were kept) still reads.
    @Test func bundleCarriesItsSessionAndOneWithoutStillReads() throws {
        let s = state()
        let b = DeviceSyncBundle.make(payload: payload(), state: s, extras: [:], now: t0)
        #expect(b.sessionID != nil)
        #expect(b.sessionID == s.sessionID)
        #expect(try DeviceSyncCodec.decode(try DeviceSyncCodec.encode(b)).sessionID == s.sessionID)

        var older = b
        older.sessionID = nil
        let data = try DeviceSyncCodec.encode(older)
        #expect(!(try decompressedJSON(data)).contains("sessionID"))
        #expect(try DeviceSyncCodec.decode(data).sessionID == nil)

        for bad in ["", String(repeating: "x", count: 65)] {
            var odd = b
            odd.sessionID = bad
            #expect(throws: DeviceSyncError.malformed) { try DeviceSyncCodec.decode(try DeviceSyncCodec.encode(odd)) }
        }
    }

    @Test func bundleNeverContainsSecrets() throws {
        let b = DeviceSyncBundle.make(payload: payload(cursor: "cursor-secret-123"), state: state(), extras: [:], now: t0)
        #expect(b.bank.items.allSatisfy { $0.transactionsCursor == nil })
        let json = try decompressedJSON(try DeviceSyncCodec.encode(b))
        #expect(!json.contains("cursor-secret-123"))
        #expect(!json.contains("transactionsCursor"))
        #expect(!json.contains("clientID"))
        #expect(!json.contains("secret"))
    }

    @Test func malformedBundleIsRejectedWhole() throws {
        let good = try DeviceSyncCodec.encode(bundle())

        var flipped = good
        flipped[flipped.count / 2] ^= 0xFF
        #expect(throws: DeviceSyncError.self) { try DeviceSyncCodec.decode(flipped) }

        #expect(throws: DeviceSyncError.self) { try DeviceSyncCodec.decode(good.prefix(good.count / 2)) }

        var v2 = good
        v2[5] = 2
        #expect(throws: DeviceSyncError.unsupportedVersion(2)) { try DeviceSyncCodec.decode(v2) }

        var badMagic = good
        badMagic[0] = 0
        #expect(throws: DeviceSyncError.malformed) { try DeviceSyncCodec.decode(badMagic) }

        var stray = bundle()
        stray.bank.transactions.append(Transaction(id: "t9", accountID: "elsewhere", day: DayKey(2026, 12, 3),
                                                   amountCents: 1, name: "Test Store"))
        #expect(throws: DeviceSyncError.malformed) { try DeviceSyncCodec.decode(try DeviceSyncCodec.encode(stray)) }

        var foreignAccount = bundle()
        foreignAccount.bank.accounts.append(Account(id: "a9", itemID: "not-owned", name: "X", kind: .depository))
        #expect(throws: DeviceSyncError.malformed) { try DeviceSyncCodec.decode(try DeviceSyncCodec.encode(foreignAccount)) }

        var emptyDevice = bundle()
        emptyDevice.deviceID = ""
        #expect(throws: DeviceSyncError.malformed) { try DeviceSyncCodec.decode(try DeviceSyncCodec.encode(emptyDevice)) }

        var badEdit = bundle()
        badEdit.edits.append(EditRecord(key: "txn/t1/note", value: nil,
                                        stamp: SyncStamp(editedAt: t0, deviceID: "phone-1", deleted: false, valueHash: "x")))
        #expect(throws: DeviceSyncError.malformed) { try DeviceSyncCodec.decode(try DeviceSyncCodec.encode(badEdit)) }
    }

    @Test func bundleHoldsAskChatsOnlyWhileOnAndNoDeviceSettings() {
        var s = state()
        for key in ["ask.history", "setting/lock.enabled", "setting/notify.kinds", "setting/ollama.model", "placelist/coffee"] {
            s.stamps.adopt(key, SyncStamp(editedAt: t0, deviceID: "phone-1", valueHash: "h"))
        }
        let extras = ["ask.history": Data("x".utf8), "setting/lock.enabled": Data("true".utf8),
                      "setting/notify.kinds": Data("[]".utf8), "setting/ollama.model": Data("m".utf8),
                      "placelist/coffee": Data("[]".utf8)]
        let b = DeviceSyncBundle.make(payload: payload(), state: s, extras: extras, now: t0)
        let keys = Set(b.edits.map(\.key))
        #expect(keys.contains("placelist/coffee"))
        #expect(!keys.contains("ask.history"))
        #expect(!keys.contains("setting/lock.enabled"))
        #expect(!keys.contains("setting/notify.kinds"))
        #expect(!keys.contains("setting/ollama.model"))

        // Ask conversations, learned wordings and rejections: carried while this device's switch is on.
        var ask = AskConversations()
        let cid = UUID(uuidString: "00000000-0000-4000-8000-000000000001")!
        ask.append(AskChatMessage(from: .person, at: t0, text: "How much did I spend at Greenleaf?", turn: "person"), to: cid)
        ask.learned.learn("greenleaf since halloween", kind: QuestionKind.named("spendOn")!, at: t0)
        ask.learned.reject("coffee last month", kind: QuestionKind.named("spendTotal")!, at: t0)
        var withAsk = extras
        withAsk.merge(DeviceSyncExtrasCodec.encode(.init(ask: ask))) { _, new in new }
        var on = s
        DeviceSyncApply.observe(&on, payload: payload(), extras: withAsk, now: t0.addingTimeInterval(10))
        let onBundle = DeviceSyncBundle.make(payload: payload(), state: on, extras: withAsk, now: t0.addingTimeInterval(10))
        let askOn = onBundle.edits.filter { $0.key.hasPrefix(DeviceSyncExtrasCodec.askPrefix) }
        #expect(askOn.count == 4)
        #expect(askOn.allSatisfy { $0.value != nil })

        // Switched off on this device, the folder is unknown: none of it goes, not even a deletion, and the person's
        // words aren't in the bundle at all. The device settings still never go.
        var off = on
        let offExtras = extras
        DeviceSyncApply.observe(&off, payload: payload(), extras: offExtras,
                                unknownFolders: [DeviceSyncExtrasCodec.askPrefix], now: t0.addingTimeInterval(20))
        let offBundle = DeviceSyncBundle.make(payload: payload(), state: off, extras: offExtras, now: t0.addingTimeInterval(20))
        #expect(!offBundle.edits.contains { $0.key.hasPrefix(DeviceSyncExtrasCodec.askPrefix) })
        #expect(!off.stamps.stamps.keys.contains { $0.hasPrefix(DeviceSyncExtrasCodec.askPrefix) })
        let offJSON = String(decoding: try! JSONEncoder().encode(offBundle), as: UTF8.self)
        #expect(!offJSON.contains("Greenleaf"))
        #expect(!offJSON.contains("greenleaf"))
        #expect(!offJSON.contains("coffee last month"))
        #expect(Set(offBundle.edits.map(\.key)).isDisjoint(with: ["setting/lock.enabled", "setting/notify.kinds",
                                                                  "setting/ollama.model", "ask.history"]))
        #expect(offBundle.edits.contains { $0.key == "placelist/coffee" })

        // On again: carried again.
        var again = off
        DeviceSyncApply.observe(&again, payload: payload(), extras: withAsk, now: t0.addingTimeInterval(30))
        let againBundle = DeviceSyncBundle.make(payload: payload(), state: again, extras: withAsk,
                                                now: t0.addingTimeInterval(30))
        #expect(againBundle.edits.filter { $0.key.hasPrefix(DeviceSyncExtrasCodec.askPrefix) }.count == 4)
    }

    @Test func macBundleCarriesNoPlaidItems() {
        let b = DeviceSyncBundle.make(payload: payload(), state: state(role: .mac), extras: [:], now: t0)
        #expect(Set(b.owned.keys) == ["import:1"])
        #expect(b.bank.items.map(\.id) == ["import:1"])
        #expect(b.bank.accounts.map(\.id) == ["a2"])
        #expect(b.bank.transactions.map(\.id) == ["t2"])
        #expect(b.bank.holdings.isEmpty)
    }

    @Test func phoneOwnsPlaidItemsAtBaseline() {
        let b = bundle()
        #expect(b.owned["i1"] == SyncStamp.baselineDate)
        #expect(b.owned["import:1"] == t0)
    }

    @Test func claimAndRemoveImports() {
        var s = DeviceSyncState(deviceID: "mac-1", role: .mac)
        let imp = Item(id: "import:7", institutionName: "Test Import")
        s.receivedItemIDs = ["import:8"]
        s.claimNewImports([imp, Item(id: "import:8", institutionName: "Other"), Item(id: "i1", institutionName: "Test Bank")], now: t0)
        #expect(s.ownedImports == ["import:7": t0])
        s.recordRemoval(itemID: "import:7", now: t0.addingTimeInterval(5))
        s.recordRemoval(itemID: "import:8", now: t0.addingTimeInterval(5))
        #expect(s.ownedImports.isEmpty)
        // A received copy stays marked as one after its removal: should it come back (a backup restored), it's still
        // the other device's, never claimed here.
        #expect(s.receivedItemIDs == ["import:8"])
        #expect(s.removals["import:8"]?.byOwner == false)
        s.claimNewImports([Item(id: "import:8", institutionName: "Other")], now: t0.addingTimeInterval(9))
        #expect(s.ownedImports.isEmpty)
        #expect(s.removals["import:7"]?.removedAt == t0.addingTimeInterval(5))
        #expect(s.removals["import:7"]?.deviceID == "mac-1")
    }

    /// A removal records whether this device owned the item: the iPhone owns its banks, each device the imports it
    /// claimed, and an import it holds without having received it (one imported since the last sync, or a copy kept
    /// once sync started over) is its own. A copy received from the other device isn't. The mark travels in the bundle;
    /// a removal without it (from before it was kept) counts as the owner's only for a bank.
    @Test func removalRecordsWhetherThisDeviceOwnedTheItem() throws {
        var mac = DeviceSyncState(deviceID: "mac-1", role: .mac)
        mac.ownedImports["import:own"] = t0
        mac.receivedItemIDs = ["import:theirs"]
        for id in ["import:own", "import:theirs", "import:unclaimed"] { mac.recordRemoval(itemID: id, now: t0) }
        #expect(mac.removals["import:own"]?.byOwner == true)
        #expect(mac.removals["import:theirs"]?.byOwner == false)
        #expect(mac.removals["import:unclaimed"]?.byOwner == true)

        var phone = DeviceSyncState(deviceID: "phone-1", role: .phone)
        phone.receivedItemIDs = ["import:macs"]
        phone.recordRemoval(itemID: "plaid-x", now: t0)
        phone.recordRemoval(itemID: "import:macs", now: t0)
        #expect(phone.removals["plaid-x"]?.byOwner == true)
        #expect(phone.removals["import:macs"]?.byOwner == false)

        var b = bundle()
        b.removals = [phone.removals["plaid-x"]!, phone.removals["import:macs"]!]
        let decoded = try DeviceSyncCodec.decode(try DeviceSyncCodec.encode(b))
        #expect(Set(decoded.removals) == Set(b.removals))

        // From before the mark was kept.
        let olderBank = ItemRemoval(itemID: "plaid-x", removedAt: t0, deviceID: "phone-1")
        let olderImport = ItemRemoval(itemID: "import:macs", removedAt: t0, deviceID: "phone-1")
        #expect(olderBank.byOwner == nil)
        #expect(olderBank.isByOwner)
        #expect(!olderImport.isByOwner)
        b.removals = [olderBank]
        let json = try decompressedJSON(try DeviceSyncCodec.encode(b))
        #expect(!json.contains("byOwner"))
        #expect(try DeviceSyncCodec.decode(try DeviceSyncCodec.encode(b)).removals == [olderBank])
    }

    @Test func deletedStampGivesNilValueAndVanishedValueIsSkipped() {
        var s = state()
        s.stamps.adopt("txn/t1/gone", SyncStamp(editedAt: t0, deviceID: "phone-1", deleted: true, valueHash: ""))
        s.stamps.adopt("txn/t1/category", SyncStamp(editedAt: t0, deviceID: "phone-1", valueHash: "h"))
        let b = DeviceSyncBundle.make(payload: payload(), state: s, extras: [:], now: t0)
        #expect(b.edits.first { $0.key == "txn/t1/gone" }?.value == nil)
        #expect(!b.edits.contains { $0.key == "txn/t1/category" })
    }

    @Test func bankRowsForForeignAccountsAreRejected() {
        func rejects(_ mutate: (inout DeviceSyncBundle) -> Void) -> Bool {
            var b = bundle()
            mutate(&b)
            guard let data = try? DeviceSyncCodec.encode(b) else { return false }
            do { _ = try DeviceSyncCodec.decode(data); return false } catch { return error as? DeviceSyncError == .malformed }
        }
        #expect(rejects { $0.bank.holdings.append(Holding(accountID: "x", securityID: "s1", quantity: 1, price: 1, valueCents: 100)) })
        #expect(rejects { $0.bank.investmentTxns.append(InvestmentTxn(id: "n1", accountID: "x", day: DayKey(2026, 12, 1), type: "buy", quantity: 1, price: 1, amountCents: 100)) })
        #expect(rejects { $0.bank.liabilities.append(Liability(accountID: "x")) })
        #expect(rejects { $0.bank.snapshots.append(BalanceSnapshot(accountID: "x", day: DayKey(2026, 12, 1), balanceCents: 5, source: .live)) })
        #expect(rejects { $0.bank.recurring.append(BackupRecurring(itemID: "not-owned", stream: RecurringStream(id: "r", accountID: nil, merchant: "Test", cadence: .monthly, typicalCents: 100, lastDay: DayKey(2026, 12, 1), source: .local))) })
    }

    @Test func disallowedKeysNeverTravelEvenAsDeletions() {
        var s = state()
        s.stamps.adopt("setting/lock.enabled", SyncStamp(editedAt: t0, deviceID: "phone-1", deleted: true, valueHash: ""))
        s.stamps.adopt("ask.history", SyncStamp(editedAt: t0, deviceID: "phone-1", deleted: true, valueHash: ""))
        s.stamps.adopt("setting/compare.monthsBack", SyncStamp(editedAt: t0, deviceID: "phone-1", deleted: true, valueHash: ""))
        let keys = Set(DeviceSyncBundle.make(payload: payload(), state: s, extras: [:], now: t0).edits.map(\.key))
        #expect(!keys.contains("setting/lock.enabled"))
        #expect(!keys.contains("ask.history"))
        #expect(keys.contains("setting/compare.monthsBack"))
    }

    @Test func receivedItemsNeverCarryACursor() throws {
        var b = bundle()
        b.bank.items[0].transactionsCursor = "cursor-secret-123"
        let e = JSONEncoder()
        e.dateEncodingStrategy = .secondsSince1970
        let json = try e.encode(b)
        #expect(String(decoding: json, as: UTF8.self).contains("cursor-secret-123"))
        var data = Data("FSYNC".utf8)
        data.append(1)
        data.append(try (json as NSData).compressed(using: .lzfse) as Data)
        let decoded = try DeviceSyncCodec.decode(data)
        #expect(decoded.bank.items.count == b.bank.items.count)
        #expect(decoded.bank.items.allSatisfy { $0.transactionsCursor == nil })
    }

    @Test func bundleOf25kTransactionsIsSmallAndQuick() throws {
        let merchants = ["Coffee Shop", "Test Grocer", "Fuel Stop", "Corner Diner", "Book Barn", "Metro Pass", "Pharmacy Plus",
                         "Hardware Hub", "Pizza Place", "Streaming Co", "Gym Club", "Pet Supply"]
        var txns: [Transaction] = []
        txns.reserveCapacity(25_000)
        var seed: UInt64 = 42
        func next() -> Int { seed = seed &* 6364136223846793005 &+ 1442695040888963407; return Int(seed >> 33) }
        for i in 0..<25_000 {
            let m = merchants[next() % merchants.count]
            txns.append(Transaction(id: "txn-\(i)-\(next() % 1_000_000)-test", accountID: "a1",
                                    day: DayKey(2022 + i % 4, 1 + next() % 12, 1 + next() % 28),
                                    amountCents: Cents(100 + next() % 25_000), name: "\(m) #\(next() % 900)",
                                    merchantName: m, pfcPrimary: "FOOD_AND_DRINK", pfcDetailed: "FOOD_AND_DRINK_RESTAURANT",
                                    pending: i % 50 == 0))
        }
        let big = BackupPayload(exportedAt: t0, items: [Item(id: "i1", institutionName: "Test Bank")],
                                accounts: [Account(id: "a1", itemID: "i1", name: "Checking", kind: .depository)],
                                transactions: txns)
        let clock = ContinuousClock()
        var data = Data()
        var decoded: DeviceSyncBundle?
        let elapsed = try clock.measure {
            let b = DeviceSyncBundle.make(payload: big, state: state(), extras: [:], now: t0)
            data = try DeviceSyncCodec.encode(b)
            decoded = try DeviceSyncCodec.decode(data)
        }
        print("DEVICESYNC25K size=\(data.count) elapsed=\(elapsed)")
        #expect(data.count < 4_000_000)
        #expect(elapsed < .seconds(5))
        #expect(decoded?.bank.transactions.count == 25_000)
    }
}
