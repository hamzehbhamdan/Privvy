import CloudKit
import Foundation
import OSLog
import Testing
@testable import MoneyCore

/// Task 10e: the security and privacy sweep. Planted fake secrets and a full account number sit on the iPhone side of
/// the two-device harness (10a); every byte that leaves a device (bundles, iCloud record fields, Nearby frames) and
/// every file sync writes is scanned for them. The log lines sync emits hold only counts, sizes, durations and status
/// words, and every file sync writes carries the store's protection class and stays out of backups.
///
/// Everything is fake and obviously so: tokens say "test", the account number is 000123456789. Network is loopback only.
///
/// Where a full account or routing number could come from: nowhere in the app. Plaid's `/accounts/get` gives a mask (the last
/// four digits) and the app never calls `/auth/get`; no model (`Account`, `Item`, `Transaction`, `BackupPayload`), import
/// parser, extras codec or Keychain key holds one (grep of MoneyCore/Sources, Money and MoneyMac for account number, routing,
/// IBAN, "numbers" and auth finds only the mask and comments saying there are none). So these tests plant them where a
/// future bug would have to read them from: the Keychain vault and the extras the device reads (under unknown keys), and
/// scan every outgoing byte path by value.
@Suite struct DeviceSyncPrivacyTests {
    // MARK: What is planted

    /// A value to look for, as bytes: text, or a key.
    struct Needle {
        var name: String
        var bytes: Data
        init(_ name: String, _ text: String) { self.name = name; bytes = Data(text.utf8) }
        init(_ name: String, bytes: Data) { self.name = name; self.bytes = bytes }
    }

    /// Plaid-shaped secrets that must never leave the iPhone. The access token, client ID and secret live only in the
    /// Keychain (here an `InMemoryVault`) and, as a regression would have it, in extras the device reads; the cursor is the
    /// one secret that sits in the store; the full account number and routing number have no home in the app (see above)
    /// and are planted in the extras and the vault.
    enum Planted {
        static let accessToken = "access-sandbox-00000000-0000-4000-8000-0000000000a1"
        static let clientID = "test-client-id-0000000000000001"
        static let plaidSecret = "test-secret-000000000000000000000001"
        static let cursor = "access-sandbox-00000000-test-cursor-0001"
        static let fullAccountNumber = "000123456789"
        static let routingNumber = "011000015"
        /// What the person sees and sync may carry: the last four digits.
        static let mask = "6789"
        static let note = "Test note zq-8841"

        static var needles: [Needle] {
            [Needle("access token", accessToken), Needle("client ID", clientID), Needle("Plaid secret", plaidSecret),
             Needle("sync cursor", cursor), Needle("cursor marker", SimSecrets.cursorMarker),
             Needle("full account number", fullAccountNumber), Needle("routing number", routingNumber)]
        }

        /// The planted values as text (for the log scan).
        static var texts: [String] { needles.map { String(decoding: $0.bytes, as: UTF8.self) } }

        /// Device-only values: never part of a bundle. The keys are the ones the app keeps beside the store, plus keys the
        /// sync doesn't know, plus two synced keys holding a value of the wrong type (an account number), which the codec
        /// leaves out and the bundle builder must too.
        static let deviceOnly: [String: Data] = [
            "ask.history": Data("Test question about Test Coffee zq-5521".utf8),
            "setting/lock.enabled": Data("true".utf8),
            "setting/notify.kinds": Data("zq-notify-kinds".utf8),
            "setting/ollama.model": Data("zq-model-name".utf8),
            "plaid.credentials": Data(#"{"client_id":"\#(clientID)","secret":"\#(plaidSecret)","access_token":"\#(accessToken)"}"#.utf8),
            "plaid.token.plaid-iphone-a-privacy-1": Data(accessToken.utf8),
            "account.fullNumber": Data(fullAccountNumber.utf8),
            "account.routingNumber": Data(#""\#(routingNumber)""#.utf8),
            "account.auth": Data(#"{"account":"\#(fullAccountNumber)","routing":"\#(routingNumber)"}"#.utf8),
            DeviceSyncExtrasCodec.backfillPricesKey: Data(#""\#(fullAccountNumber)""#.utf8),
            DeviceSyncExtrasCodec.monthsBackKey: Data(fullAccountNumber.utf8),
            "setting/investments.accountNote": Data("acct \(fullAccountNumber) routing \(routingNumber)".utf8),
        ]
        static let deviceOnlyMarkers = ["zq-5521", "zq-notify-kinds", "zq-model-name", "Test question"]
    }

    /// A world whose iPhone holds the planted values. `mode`: both devices on it and paired. `deviceOnly`: the iPhone's
    /// extras hold the device-only values from the start.
    static func plantedWorld(seed: UInt64, mode: DeviceSyncMode, deviceOnly: Bool = false,
                             seededRun: Bool = false) async throws -> (SimWorld, InMemoryVault) {
        let world = try await SimWorld(seed: seed, faults: seededRun ? SimWorld.Faults() : .none)
        let phone = world.phone
        let vault = InMemoryVault()
        try vault.setPlaidCredentials(PlaidCredentials(clientID: Planted.clientID, secret: Planted.plaidSecret, environment: .sandbox))

        // Named as the harness names the iPhone's banks (`plaid-<device>-n`), so its checks know whose bank this is.
        let item = Item(id: "plaid-\(world.tag(phone))-privacy-1", institutionID: "ins_test", institutionName: "Test Bank", status: .ok,
                        lastSyncAt: world.clock, historyComplete: true)
        try vault.setAccessToken(Planted.accessToken, itemID: item.id)
        try await phone.store.upsertItem(item)
        let account = Account(id: "acct-privacy-1", itemID: item.id, name: "Test Checking", officialName: "Test Checking Account",
                              mask: Planted.mask, kind: .depository, subtype: "checking", currentCents: 123_456,
                              balanceAsOf: world.clock)
        try await phone.store.upsertAccounts([account])
        let rows = [Transaction(id: "txn-privacy-1", accountID: account.id, day: DayKey(2026, 12, 3), amountCents: 475,
                                name: "Test Coffee", merchantName: "Test Coffee"),
                    Transaction(id: "txn-privacy-2", accountID: account.id, day: DayKey(2026, 12, 4), amountCents: 6_420,
                                name: "Test Grocer", merchantName: "Test Grocer")]
        try await phone.store.applyTransactionSync(itemID: item.id, added: rows, modified: [], removedIDs: [],
                                                   nextCursor: Planted.cursor)
        try await phone.store.setTransactionNote(id: "txn-privacy-1", note: Planted.note)
        if deviceOnly { await phone.setExtras(Planted.deviceOnly) }
        // A seeded run (`world.run`) starts the devices and pairs them itself, with the harness's faults on.
        if !seededRun { try await world.pairBoth(mode) }
        return (world, vault)
    }

    /// Rounds of sync with edits on both sides in between, so bundles go both ways and carry changes. `deviceOnly`: the
    /// device-only values are put back in the iPhone's extras before each round (a merge rewrites the extras from what
    /// sync knows), starting after the first sync, so the undo copy that sync takes then holds only what the app's own
    /// `collect` could hand it.
    static func drive(_ world: SimWorld, deviceOnly: Bool = false) async throws {
        func plant() async { if deviceOnly { await world.phone.setExtras(Planted.deviceOnly) } }
        try await world.roundTrip()
        await plant()
        try await world.phone.store.setTransactionNote(id: "txn-privacy-2", note: "Test second note")
        try await world.roundTrip()
        await plant()
        if let t = try await world.mac.export().transactions.sorted(by: { $0.id < $1.id }).first {
            try await world.mac.store.setTransactionNote(id: t.id, note: "Test Mac note")
        }
        try await world.roundTrip()
        await plant()
        try await world.quiesce()
    }

    // MARK: Scanning

    /// The bytes a needle can show up as: as written, base64 at each of the three alignments it can start on inside a longer
    /// string (without the padding and the characters that depend on the neighbours), and hex in both cases.
    static func variants(of needle: Data) -> [(how: String, bytes: Data)] {
        var out: [(String, Data)] = [("as text", needle)]
        for shift in 0..<3 {
            let encoded = Array((Data(count: shift) + needle).base64EncodedString().utf8)
            let from = [0, 2, 3][shift]
            let core = encoded.dropFirst(from).filter { $0 != UInt8(ascii: "=") }.dropLast(2)
            if core.count >= 8 { out.append(("as base64 (alignment \(shift))", Data(core))) }
        }
        let hex = needle.map { String(format: "%02x", $0) }.joined()
        out.append(("as hex", Data(hex.utf8)))
        out.append(("as upper-case hex", Data(hex.uppercased().utf8)))
        return out
    }

    /// Base64 with or without padding.
    static func decodeBase64(_ text: String) -> Data? {
        guard text.count >= 8, text.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || "+/=-_".contains($0)) }) else { return nil }
        var t = text.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while t.count % 4 != 0 { t += "=" }
        guard let d = Data(base64Encoded: t), !d.isEmpty else { return nil }
        return d
    }

    static func decodeHex(_ text: String) -> Data? {
        guard text.count >= 16, text.count % 2 == 0, text.allSatisfy(\.isHexDigit) else { return nil }
        var out = Data()
        var index = text.startIndex
        while index < text.endIndex {
            let next = text.index(index, offsetBy: 2)
            guard let byte = UInt8(text[index..<next], radix: 16) else { return nil }
            out.append(byte)
            index = next
        }
        return out
    }

    /// `data` as it is, and everything it unpacks to: decompressed (a bundle or an undo copy is LZFSE-compressed), a bundle
    /// decoded by the real codec (its edit values, which are `Data`), every string of any JSON or property list inside it as
    /// text, decoded from base64 or hex, and each of those unpacked again, to a depth of 6.
    static func views(of data: Data) -> [(how: String, bytes: Data)] {
        var out: [(String, Data)] = []
        var seen = Set<Data>()
        func visit(_ d: Data, _ how: String, _ depth: Int) {
            guard depth <= 6, !d.isEmpty, seen.insert(d).inserted else { return }
            out.append((how, d))
            if let inflated = try? (d as NSData).decompressed(using: .lzfse) as Data { visit(inflated, how + " > decompressed", depth + 1) }
            if d.starts(with: DeviceSyncCodec.magic) {
                visit(SimSecrets.bundleJSON(d), how + " > bundle JSON", depth + 1)
                if let bundle = try? DeviceSyncCodec.decode(d) {
                    for edit in bundle.edits { if let v = edit.value { visit(v, how + " > edit value \(edit.key)", depth + 1) } }
                }
            }
            if let text = String(data: d, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) {
                if let b = decodeBase64(text) { visit(b, how + " > base64", depth + 1) }
                if let h = decodeHex(text) { visit(h, how + " > hex", depth + 1) }
            }
            func walk(_ node: Any) {
                switch node {
                case let text as String:
                    visit(Data(text.utf8), how + " > text", depth + 1)
                    if let b = decodeBase64(text) { visit(b, how + " > base64", depth + 1) }
                    if let h = decodeHex(text) { visit(h, how + " > hex", depth + 1) }
                case let blob as Data: visit(blob, how + " > data", depth + 1)
                case let list as [Any]: list.forEach(walk)
                case let map as [String: Any]: for (k, v) in map { walk(k); walk(v) }
                default: break
                }
            }
            if let json = try? JSONSerialization.jsonObject(with: d, options: [.fragmentsAllowed]) { walk(json) }
            if let plist = try? PropertyListSerialization.propertyList(from: d, options: [], format: nil) { walk(plist) }
        }
        visit(data, "raw", 0)
        return out
    }

    /// Everything found: where, which secret, how it showed. `allowing`: names of planted values the file may hold (see the
    /// iPhone's undo copy). `extra`: more things to look for (the Nearby key).
    static func leaks(in data: Data, label: String, allowing: Set<String> = [], extra: [Needle] = []) -> [String] {
        var found: [String] = []
        let needles = (Planted.needles + extra).filter { !allowing.contains($0.name) }
        for view in views(of: data) {
            for needle in needles {
                for variant in variants(of: needle.bytes) where view.bytes.range(of: variant.bytes) != nil {
                    found.append("\(label) (\(view.how)) holds the \(needle.name) \(variant.how)")
                }
            }
            if let text = String(data: view.bytes, encoding: .utf8), looksLikeAccountNumber(text) {
                found.append("\(label) (\(view.how)) holds a quoted run of 9 or more digits, shaped like an account number")
            }
        }
        return found
    }

    /// A JSON string made only of 9 to 19 digits. (Timestamps and amounts are JSON numbers, never quoted.)
    static func looksLikeAccountNumber(_ text: String) -> Bool {
        text.range(of: #""\d{9,19}""#, options: .regularExpression) != nil
    }

    /// One record's fields as bytes: its name, type, and every encrypted field's value.
    static func bytes(of record: CKRecord) -> Data {
        var d = Data(record.recordID.recordName.utf8)
        d.append(Data(record.recordType.utf8))
        for key in record.allKeys().sorted() { d.append(Data(key.utf8)) }
        for key in record.encryptedValues.allKeys().sorted() {
            switch record.encryptedValues[key] {
            case let data as Data: d.append(data)
            case let text as String: d.append(Data(text.utf8))
            case let other?: d.append(Data("\(other)".utf8))
            case nil: break
            }
        }
        return d
    }

    /// Everything one device wrote to its sync files, through the code that writes them, read back as bytes.
    static func syncFiles(of device: SimDevice, in directory: URL) async throws -> [(label: String, data: Data)] {
        let files = DeviceSyncFiles(directory: directory)
        var out: [(String, Data)] = []
        if let state = await device.saved {
            try state.save(to: files.state)
            out.append(("\(device.label) state file", try Data(contentsOf: files.state)))
        }
        if let undo = await device.undo {
            try DeviceSyncUndo.save(undo, to: files.undo)
            out.append(("\(device.label) undo copy", try Data(contentsOf: files.undo)))
        }
        if let journal = await device.journal {
            try journal.save(to: files.journal)
            out.append(("\(device.label) journal", try Data(contentsOf: files.journal)))
        }
        return out
    }

    static func temporaryFolder(_ name: String) throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("DeviceSyncPrivacyTests-\(ProcessInfo.processInfo.processIdentifier)-\(name)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    /// Every outgoing byte path of a world, and the Mac's side, scanned by value: each bundle either device built, the iCloud
    /// records each would be sent as (every field, and the bundle assembled back from them), the files each device's sync
    /// wrote, the Mac's store and the Mac's extras. `phoneFiles: false` leaves the iPhone's own local files out (the harness
    /// hands the iPhone's raw extras to its undo copy, which the app's `collect` would not).
    static func scanWorld(_ world: SimWorld, mode: DeviceSyncMode, extra: [Needle], phoneFiles: Bool = true,
                          folder: URL) async throws -> (found: [String], scanned: Int) {
        var found: [String] = []
        var scanned = 0
        let tag = mode.rawValue
        func scan(_ data: Data, _ label: String, allowing: Set<String> = []) {
            found += leaks(in: data, label: "\(tag) \(label)", allowing: allowing, extra: extra)
            scanned += 1
        }
        let zone = ICloudChunks.zoneID()
        // The records each bundle would go up as: sealed for a group (a test one here; the keys never matter to what's
        // scanned), every byte in the one encrypted field, and the bundle opened back from them.
        let w = try DeviceSyncICloudV2Tests.world()
        for device in [world.phone, world.mac] {
            let bundles = world.built[device.deviceID] ?? []
            if bundles.isEmpty { found.append("\(tag) \(device.label) built no bundle") }
            let me = device.role == .phone ? w.a.id : w.b.id
            for (i, data) in bundles.enumerated() {
                scan(data, "\(device.label) bundle \(i)")
                let sealed = try BundleSeal.seal(data, group: w.group, me: me, role: device.role, generation: UInt64(i + 1))
                let records = ICloudRecords2.records(for: sealed, zoneID: zone)
                for r in records {
                    scan(bytes(of: r), "\(device.label) iCloud record \(r.recordID.recordName)")
                    // Every field is an encrypted one: nothing readable on the server (also pinned by DeviceSyncICloudV2Tests).
                    if !r.allKeys().allSatisfy({ r[$0] == nil }) { found.append("\(tag) \(r.recordID.recordName) has a plain field") }
                }
                let pieces = records.compactMap(ICloudRecords2.piece(from:))
                var inbox = ICloudInbox2()
                for p in pieces { inbox.receive(p) }
                if case .bundle(let manifest, let chunks)? = inbox.ready().first,
                   let opened = try? BundleSeal.open(manifest: manifest, chunks: chunks, group: w.group, after: nil),
                   opened.plaintext == data {
                    scan(opened.plaintext, "\(device.label) bundle \(i) opened from its iCloud records")
                } else {
                    found.append("\(tag) \(device.label) bundle \(i) doesn't open back from its iCloud records")
                }
            }
        }
        for (i, device) in [world.phone, world.mac].enumerated() where phoneFiles || device.role == .mac {
            let sub = folder.appendingPathComponent("\(i)", isDirectory: true)
            try FileManager.default.createDirectory(at: sub, withIntermediateDirectories: true)
            for file in try await syncFiles(of: device, in: sub) {
                // The iPhone's undo copy is a copy of its own store as it was before the first sync, and so holds the
                // iPhone's own cursors, in a file that stays on the iPhone with the store's protection class and out of
                // backups. Nothing else may be in it, and no file of the Mac's may hold even that.
                let ownCopy = device.role == .phone && file.label.hasSuffix("undo copy")
                scan(file.data, file.label, allowing: ownCopy ? ["sync cursor", "cursor marker"] : [])
            }
        }
        scan(SimSecrets.json(try await world.mac.export()), "Mac store")
        let macExtras = await world.mac.extras
        scan(SimSecrets.json(macExtras), "Mac extras")
        return (found, scanned)
    }

    // MARK: Secrets never leave the iPhone

    /// The harness (both transports) with secrets planted on the iPhone: the cursor in the store; the access token, client
    /// ID and secret in the vault and in the extras the device reads; the full account and routing number in the extras
    /// under unknown keys; a mask and notes that are meant to travel. Scanned by
    /// value (as text, base64 at each alignment, hex; through compression, the bundle's edit values and every JSON or
    /// property-list string, decoded again and again), together with the Nearby pairing key: every bundle either device
    /// built; the iCloud records each would be and the bundle assembled back from them; the files sync wrote on both
    /// devices; the iCloud inbox file; the Mac's store and extras; and, over a real loopback exchange, the hello and bundle
    /// each side received, and the encrypted wire.
    @Test func noSecretOrFullAccountNumberEverLeavesTheiPhone() async throws {
        await SimSlots.shared.enter()
        defer { Task { await SimSlots.shared.leave() } }
        var found: [String] = []
        var scanned = 0

        for (n, mode) in [DeviceSyncMode.nearby, .iCloud].enumerated() {
            let (world, _) = try await Self.plantedWorld(seed: 1_001 + UInt64(n), mode: mode)
            try await Self.drive(world, deviceOnly: true)
            let duo = NearbyDuo.make()
            let keyNeedle = [Needle("Nearby session key", bytes: duo.keys.psk.withUnsafeBytes { Data($0) }),
                             Needle("Nearby sync key", bytes: duo.group.syncKey.withUnsafeBytes { Data($0) }),
                             Needle("Nearby inner key", bytes: duo.keys.innerKey.withUnsafeBytes { Data($0) })]
            let folder = try Self.temporaryFolder("secrets-\(n)")
            defer { try? FileManager.default.removeItem(at: folder) }

            if mode == .nearby {
                // A real exchange over loopback with the bundles the devices would swap, behind a tap that writes down the
                // wire. What each side received is the real frame payload (hello, then bundle), taken at the receiving end
                // of the real code on both sides: the listener's `onReceive` and the client's return. (Recording at the
                // sending end would need a hook in `NearbyChannel.sendFrame`, a source change; the sequence is fixed at one
                // hello and one bundle each way, which the counts below check.)
                let phoneBundle = try await world.build(world.phone).data
                let macBundle = try await world.build(world.mac).data
                let phoneHello = duo.phoneHello
                let macHello = duo.macHello
                let rig = try await DeviceSyncNearbyTests.Rig.start(duo.keys, hello: macHello, outgoing: macBundle)
                defer { rig.listener.stop() }
                let tap = try await TapProxy.start(upstream: rig.endpoint)
                defer { tap.stop() }
                let (gotHello, gotBundle) = try await NearbyClient.exchange(keys: duo.keys, endpoint: tap.endpoint, hello: phoneHello,
                                                                           outgoing: phoneBundle, timeout: .seconds(10))
                #expect(await rig.outcomes.wait(for: 1) == [.delivered])
                #expect(rig.inbox.all.count == 1 && rig.outgoingCalls.value == 1, "more than one bundle each way")
                let received = try #require(rig.inbox.all.first)
                #expect(gotHello == macHello && gotBundle == macBundle && received.data == phoneBundle && received.hello == phoneHello)
                let frames: [(String, Data)] = [
                    ("Nearby hello as the Mac received it", received.hello.encoded()),
                    ("Nearby bundle as the Mac received it", received.data),
                    ("Nearby hello as the phone received it", gotHello.encoded()),
                    ("Nearby bundle as the phone received it", gotBundle),
                ]
                for frame in frames {
                    found += Self.leaks(in: frame.1, label: frame.0, extra: keyNeedle)
                    scanned += 1
                }
                found += Self.leaks(in: tap.clientToServer, label: "Nearby wire, phone to Mac", extra: keyNeedle)
                found += Self.leaks(in: tap.serverToClient, label: "Nearby wire, Mac to phone", extra: keyNeedle)
                // The wire is encrypted: the bundle's own bytes never cross it.
                #expect(tap.clientToServer.range(of: phoneBundle.prefix(64)) == nil, "the phone's bundle crossed the wire unencrypted")
                #expect(!tap.clientToServer.isEmpty && !tap.serverToClient.isEmpty)
                scanned += 2
            } else {
                // The iCloud inbox file on the Mac holds the iPhone's sealed bundle pieces as the transport saves it. It
                // is read back as a property list and the bundle opened from it, both scanned.
                let w = try DeviceSyncICloudV2Tests.world()
                var books = ICloudBooks()
                books.engineStarted(fresh: true)
                books.fetchFinished()
                let latest = try #require(world.built[world.phone.deviceID]?.last)
                let sealed = try BundleSeal.seal(latest, group: w.group, me: w.a.id, role: .phone, generation: 1)
                for r in ICloudRecords2.records(for: sealed, zoneID: ICloudChunks.zoneID()) {
                    if let piece = ICloudRecords2.piece(from: r) { books.inbox.receive(piece) }
                }
                let inboxFile = folder.appendingPathComponent("inbox.plist")
                try ICloudFiles.save(books.inbox, to: inboxFile)
                found += Self.leaks(in: try Data(contentsOf: inboxFile), label: "Mac iCloud inbox file", extra: keyNeedle)
                let read = try #require(ICloudFiles.read(ICloudInbox2.self, from: inboxFile).value)
                if case .bundle(let manifest, let chunks)? = read.ready(group: ICloudRecords2.hex(w.group.groupID)).first {
                    let opened = try BundleSeal.open(manifest: manifest, chunks: chunks, group: w.group, after: nil)
                    #expect(opened.plaintext == latest)
                    found += Self.leaks(in: opened.plaintext, label: "Mac iCloud inbox, opened bundle", extra: keyNeedle)
                } else {
                    found.append("the Mac's inbox file listed no bundle")
                }
                scanned += 2
            }

            let result = try await Self.scanWorld(world, mode: mode, extra: keyNeedle, folder: folder)
            found += result.found
            scanned += result.scanned

            // The Mac did get what is meant to travel: the bank, its mask and the person's notes.
            let macData = try await world.mac.export()
            #expect(macData.accounts.contains { $0.mask == Planted.mask }, "the mask didn't reach the Mac in \(mode.rawValue)")
            #expect(macData.transactions.contains { $0.id == "txn-privacy-2" && $0.note == "Test second note" }, "the note didn't reach the Mac in \(mode.rawValue)")
            // The phone's own cursor never reached the Mac's items.
            #expect(macData.items.allSatisfy { ($0.transactionsCursor ?? "").isEmpty }, "the Mac holds a cursor in \(mode.rawValue)")
        }

        #expect(scanned > 80, "only \(scanned) things were scanned")
        #expect(found.isEmpty, "\(found.joined(separator: "\n"))")
    }

    /// The scan itself works: each planted value, in each form, is found where it is hidden, and the mask isn't one.
    @Test func theScanFindsWhatItLooksFor() throws {
        let key = Needle("Nearby pairing key", bytes: NearbyPairing.generate(macDeviceID: "mac-test").key)
        for needle in Planted.needles + [key] {
            for variant in Self.variants(of: needle.bytes) {
                let hidden = Data("x".utf8) + variant.bytes + Data("y".utf8)
                #expect(!Self.leaks(in: hidden, label: "t", extra: [key]).isEmpty, "\(needle.name) \(variant.how) wasn't found")
                // Compressed, as a bundle or an undo copy is.
                let packed = try (hidden as NSData).compressed(using: .lzfse) as Data
                #expect(!Self.leaks(in: packed, label: "t", extra: [key]).isEmpty, "\(needle.name) \(variant.how) wasn't found in compressed bytes")
            }
        }
        #expect(Self.leaks(in: Data(#"{"mask":"6789","cents":475}"#.utf8), label: "t").isEmpty)
        #expect(!Self.leaks(in: Data(#"{"number":"4111222233"}"#.utf8), label: "t").isEmpty)
        #expect(Self.leaks(in: Data(#"{"at":1800000000.0}"#.utf8), label: "t").isEmpty)
    }

    /// The scan sees through every encoding a bundle uses: the only copy of a secret sits inside an edit's `Data` value
    /// (base64 in the bundle's JSON, and not on a 3-byte boundary), inside a hex string, or inside base64 that is inside
    /// base64. The bundle is a real one, re-encoded by the real codec, so these are the bytes that would be sent.
    @Test func theScanSeesSecretsInsideEncodedValues() async throws {
        await SimSlots.shared.enter()
        defer { Task { await SimSlots.shared.leave() } }
        let (world, _) = try await Self.plantedWorld(seed: 1_006, mode: .nearby)
        var bundle = try await world.build(world.phone).bundle
        #expect(Self.leaks(in: try DeviceSyncCodec.encode(bundle), label: "clean").isEmpty, "the planted world's own bundle isn't clean")
        let stamp = SyncStamp(editedAt: world.clock, deviceID: world.phone.deviceID, valueHash: "h")
        func hidden(_ value: Data) throws -> Data {
            var copy = bundle
            copy.edits.append(EditRecord(key: "txn/txn-privacy-1/note", value: value, stamp: stamp))
            return try DeviceSyncCodec.encode(copy)
        }
        let json = { (text: String) in try JSONEncoder().encode(text) }
        let cases: [(String, Data)] = [
            ("cursor, as the JSON string it is", try json(Planted.cursor)),
            ("account number inside a sentence", try json("Test note \(Planted.fullAccountNumber)")),
            ("routing number in a quoted number", Data(#"{"routing":"\#(Planted.routingNumber)"}"#.utf8)),
            ("token inside base64", Data(Data(Planted.accessToken.utf8).base64EncodedString().utf8)),
            ("token inside base64 inside base64", Data(Data(Data(Planted.accessToken.utf8).base64EncodedString().utf8).base64EncodedString().utf8)),
            ("client ID as hex, upper case", Data(Data(Planted.clientID.utf8).map { String(format: "%02X", $0) }.joined().utf8)),
            ("secret inside compressed bytes", try (Data(Planted.plaidSecret.utf8) as NSData).compressed(using: .lzfse) as Data),
        ]
        for (name, value) in cases {
            #expect(!Self.leaks(in: try hidden(value), label: name).isEmpty, "\(name): not found in an edit value of a real bundle")
        }
        bundle.edits = []
    }

    /// Device-only values (Ask's history, the lock and notification settings, the model name, credentials, a full account and
    /// routing number under keys sync doesn't know) never appear in anything
    /// either device sends, by key or by value, even when they sit in the extras the device reads: scanned in every bundle
    /// either device built from the very first one, the iCloud records of each, and the Mac's files, store and extras.
    @Test func deviceOnlySettingsAndAskHistoryNeverAppearInABundle() async throws {
        await SimSlots.shared.enter()
        defer { Task { await SimSlots.shared.leave() } }
        let (world, _) = try await Self.plantedWorld(seed: 1_005, mode: .nearby, deviceOnly: true)
        let prepared = try await world.build(world.phone)
        let bundle = try DeviceSyncCodec.decode(prepared.data)
        let json = SimSecrets.bundleJSON(prepared.data)
        for marker in Planted.deviceOnlyMarkers {
            #expect(json.range(of: Data(marker.utf8)) == nil, "\(marker) is in the bundle")
        }
        let keys = Set(bundle.edits.map(\.key))
        #expect(keys.isDisjoint(with: Planted.deviceOnly.keys), "device-only edits in the bundle: \(keys.intersection(Planted.deviceOnly.keys))")
        // Of the settings, only the three shared ones go.
        let sharedSettings: Set = [DeviceSyncExtrasCodec.backfillPricesKey, DeviceSyncExtrasCodec.compareSP500Key,
                                   DeviceSyncExtrasCodec.monthsBackKey]
        for key in keys where key.hasPrefix("setting/") { #expect(sharedSettings.contains(key), "\(key) isn't a shared setting") }
        // The values, by scan, across the whole run in both directions (what the iPhone's own undo copy keeps is the
        // harness's raw extras, so the iPhone's local files stay out of this one).
        try await Self.drive(world, deviceOnly: true)
        for data in world.built[world.mac.deviceID] ?? [] {
            for marker in Planted.deviceOnlyMarkers { #expect(SimSecrets.bundleJSON(data).range(of: Data(marker.utf8)) == nil) }
        }
        #expect(await world.mac.extras.keys.allSatisfy { !Planted.deviceOnly.keys.contains($0) })
        let folder = try Self.temporaryFolder("device-only")
        defer { try? FileManager.default.removeItem(at: folder) }
        let result = try await Self.scanWorld(world, mode: .nearby, extra: [], phoneFiles: false, folder: folder)
        #expect(result.found.isEmpty, "\(result.found.joined(separator: "\n"))")
        #expect(result.scanned > 15)
        var markerHits: [String] = []
        for device in [world.phone, world.mac] {
            for data in world.built[device.deviceID] ?? [] {
                for view in Self.views(of: data) {
                    for marker in Planted.deviceOnlyMarkers where view.bytes.range(of: Data(marker.utf8)) != nil {
                        markerHits.append("\(device.label): \(marker) (\(view.how))")
                    }
                }
            }
        }
        #expect(markerHits.isEmpty, "\(markerHits)")
    }

    /// Demo data never syncs, in any mode (the controller asks this before every cycle), and the sync test profile
    /// never resolves to a real path: its store, sync files, support folder, pairing item and settings suite all differ
    /// from the real ones, for any base folder, and a release build or a missing argument never enters it.
    @Test func demoNeverSyncsAndTheTestProfileNeverTouchesRealPaths() {
        for mode in [DeviceSyncMode.off, .iCloud, .nearby] {
            #expect(!DeviceSyncPolicy.mayExchange(isDemo: true, mode: mode), "a demo may exchange in \(mode.rawValue)")
        }
        let real = DeviceSyncTestProfile.real
        let test = DeviceSyncTestProfile(arguments: [DeviceSyncTestProfile.storeArgument, DeviceSyncTestProfile.seedArgument], debugBuild: true)
        #expect(test.isActive)
        for base in ["/tmp/AppSupport", "/Users/test/Library/Application Support", "/"].map({ URL(fileURLWithPath: $0, isDirectory: true) }) {
            let realStore = real.storeURL(base: base), testStore = test.storeURL(base: base)
            #expect(testStore != realStore)
            #expect(!testStore.path.hasPrefix(realStore.deletingLastPathComponent().path + "/"))
            let realFiles = real.syncFiles(base: base), testFiles = test.syncFiles(base: base)
            #expect(testFiles.directory != realFiles.directory)
            for (a, b) in [(testFiles.state, realFiles.state), (testFiles.undo, realFiles.undo),
                           (testFiles.iCloudState, realFiles.iCloudState), (testFiles.journal, realFiles.journal)] {
                #expect(a != b)
                #expect(a.path.contains("/\(DeviceSyncTestProfile.directoryName)/"))
            }
            #expect(test.supportDirectory(base: base) != real.supportDirectory(base: base))
        }
        #expect(test.pairingStore().service != real.pairingStore().service)
        #expect(test.defaultsSuiteName != nil && test.defaultsSuiteName != real.defaultsSuiteName)
        // Not entered by a release build, nor without the argument.
        for profile in [DeviceSyncTestProfile(arguments: [DeviceSyncTestProfile.storeArgument], debugBuild: false),
                        DeviceSyncTestProfile(arguments: [DeviceSyncTestProfile.seedArgument], debugBuild: true)] {
            #expect(!profile.isActive)
        }
    }
}
