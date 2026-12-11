import CryptoKit
import Foundation
import Security
import Testing
@testable import MoneyCore

/// The recovery key (design §8): a 32-byte X-Wing seed written down as 13 groups of 4 Crockford characters and a
/// 2-character checksum, and the two seals made to its public key: the group's sync key and main key (`SyncRecovery`),
/// and each bank's login (`SyncRecoveryBanks`). Each seal carries a MAC under a key derived from the recovery seed, which
/// only the recovery key and the main device (which keeps that MAC key) can make. Every token here is made up.
@Suite struct DeviceSyncRecoveryTests {
    let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    /// The known-answer key: the seed 00 01 … 1f.
    static let knownText = "000G-40R4-0M30-E209-185G-R38E-1W81-24GK-2GAH-C5RR-34D1-P70X-3RFG-CC"
    static let alphabet = Array("0123456789ABCDEFGHJKMNPQRSTVWXYZ")

    // MARK: Fixtures

    struct Device {
        let identity: DeviceIdentity
        let member: SyncMember
        var id: SyncDeviceID { identity.deviceID }
    }

    static func device(_ name: String, _ role: DeviceRole) throws -> Device {
        let identity = try DeviceIdentity.make()
        let member = SyncMember(deviceID: identity.deviceID, engineID: UUID().uuidString, name: name, role: role,
                                publicKey: identity.publicKey, joinedAt: Date(timeIntervalSince1970: 1_800_000_000))
        return Device(identity: identity, member: member)
    }

    /// A main (`a`, the iPhone) and a member (`b`, the Mac) in a group at epoch 2, without a recovery key.
    struct Fixture {
        let a: Device, b: Device
        let signer: MainSigner
        let g2: SyncGroup
    }

    func fixture() throws -> Fixture {
        let a = try Self.device("Jordan's iPhone", .phone), b = try Self.device("Jordan's MacBook Pro", .mac)
        let signer = try MainSigner.make()
        let (g1, _) = try SyncGroup.create(me: a.member, signer: signer, now: t0)
        let (g2, _) = try g1.adding(b.member, signer: signer, now: t0 + 60)
        return Fixture(a: a, b: b, signer: signer, g2: g2)
    }

    /// Three made-up logins, two of them with cursors.
    static let logins = [
        BankLogin(itemID: "item-test-a", accessToken: "access-sandbox-test-token-aaaa", cursor: "cursor-test-a-0001"),
        BankLogin(itemID: "item-test-b", accessToken: "access-sandbox-test-token-bbbb", cursor: nil),
        BankLogin(itemID: "item-test-c", accessToken: "access-sandbox-test-token-cccc",
                  cursor: String(repeating: "c", count: 300)),
    ]

    static func indexed(_ chunks: [Data]) -> [UInt32: Data] {
        Dictionary(uniqueKeysWithValues: chunks.enumerated().map { (UInt32($0.offset), $0.element) })
    }

    /// A recovery key whose seed is the sync key's bytes: what "opening with the sync key" would mean.
    static func recoveryKey(fromSyncKey key: SymmetricKey) throws -> RecoveryKey {
        try RecoveryKey(seed: key.withUnsafeBytes { Data($0) })
    }

    /// A recovery seal's 25-byte header, written by hand: magic ‖ 02 ‖ groupID ‖ epoch.
    static func header(_ magic: String, groupID: Data, epoch: UInt32) -> Data {
        var w = SyncWireWriter()
        w.fixed(Data(magic.utf8), count: 4)
        w.u8(2)
        w.fixed(groupID, count: 16)
        w.u32(epoch)
        return w.data
    }

    /// A `SyncRecoveryBanks` payload, written by hand: header ‖ enc ‖ `long(ct)` ‖ the MAC field.
    static func banksLayout(header: Data, sealed: HPKESealed, mac: Data) -> Data {
        var w = SyncWireWriter()
        w.fixed(header, count: 25)
        w.fixed(sealed.enc, count: 1120)
        w.long(sealed.ciphertext, max: 1 << 20)
        return w.data + mac
    }

    /// A `SyncRecoveryBanks` payload around any plaintext, sealed properly with the key's MAC: for checking what's read
    /// after the seal.
    static func banksPayload(plaintext: Data, groupID: Data, epoch: UInt32, to key: RecoveryKey) throws -> Data {
        let header = Self.header("FSRB", groupID: groupID, epoch: epoch)
        let sealed = try SyncCrypto.seal(plaintext, to: key.privateKey().publicKey,
                                         info: SyncCrypto.Label.recovery.info + header, macKey: key.macKey())
        return banksLayout(header: header, sealed: sealed, mac: try #require(sealed.mac))
    }

    /// A `SyncRecovery` payload's parts, read by hand: header[25] ‖ enc[1120] ‖ ct[2048] ‖ mac[32].
    static func recoveryParts(_ payload: Data) -> (info: Data, sealed: HPKESealed) {
        let header = Data(payload.prefix(25))
        return (SyncCrypto.Label.recovery.info + header,
                HPKESealed(enc: Data(payload[25..<1145]), ciphertext: Data(payload[1145..<3193]),
                           mac: Data(payload.suffix(32))))
    }

    /// A `SyncRecoveryBanks` payload's parts, read by hand: header[25] ‖ enc[1120] ‖ u32 length ‖ ct ‖ mac[32].
    static func banksParts(_ payload: Data) -> (info: Data, sealed: HPKESealed) {
        let header = Data(payload.prefix(25))
        return (SyncCrypto.Label.recovery.info + header,
                HPKESealed(enc: Data(payload[25..<1145]), ciphertext: Data(payload[1149..<(payload.count - 32)]),
                           mac: Data(payload.suffix(32))))
    }

    /// The bytes a logins payload's seal opens to, its MAC checked.
    static func banksPlaintext(_ payload: Data, key: RecoveryKey) throws -> Data {
        let parts = banksParts(payload)
        return try SyncCrypto.open(parts.sealed, with: key.privateKey(), info: parts.info, macKey: key.macKey())
    }

    static func u16(_ n: Int) -> Data { Data([UInt8(n >> 8), UInt8(n & 0xFF)]) }

    // MARK: The key

    @Test func recoveryKeyKnownAnswer() throws {
        let k = try RecoveryKey(seed: Data(0..<32))   // internal init for tests
        #expect(k.displayText == "000G-40R4-0M30-E209-185G-R38E-1W81-24GK-2GAH-C5RR-34D1-P70X-3RFG-CC")
        #expect(k.lastGroup == "3RFG")
        #expect(try RecoveryKey(typed: "000g 40r4 0m30 e209 185g r38e 1w81 24gk 2gah c5rr 34d1 p70x 3rfg cc").displayText == k.displayText)
        // The seed is the X-Wing seed: the public key is the one that seed makes.
        let expected = try XWingMLKEM768X25519.PrivateKey(seedRepresentation: Data(0..<32), publicKey: nil)
        #expect(try k.publicKey() == Data(expected.publicKey.rawRepresentation))
        #expect(try k.publicKey().count == 1216)
        #expect(try k.privateKey().seedRepresentation == Data(0..<32))
        // The MAC key: HKDF-SHA256 of the seed under `finsync/v2/recovery-mac`.
        #expect(k.macKey().hex == "847f8fce11b7970db662f1cbaa23b46308e6ec9026b862e2dae34b75647e9b51")
        #expect(k.macKey() == SyncCrypto.derive(SymmetricKey(data: Data(0..<32)), .recoveryMAC))
        #expect(try RecoveryKey(typed: k.displayText).macKey() == k.macKey())
    }

    @Test func recoveryKeyLooseTypingAliases() throws {
        let k = try RecoveryKey(seed: Data(0..<32))
        let text = k.displayText
        #expect(text.contains("0") && text.contains("1"))
        let typed = [
            text.replacingOccurrences(of: "0", with: "O"),
            text.replacingOccurrences(of: "0", with: "o"),
            text.replacingOccurrences(of: "1", with: "l"),
            text.replacingOccurrences(of: "1", with: "L"),
            text.replacingOccurrences(of: "1", with: "I"),
            text.replacingOccurrences(of: "1", with: "i"),
            text.lowercased().replacingOccurrences(of: "0", with: "O").replacingOccurrences(of: "1", with: "l"),
            text.replacingOccurrences(of: "-", with: ""),
            text.replacingOccurrences(of: "-", with: " "),
            "  " + text.replacingOccurrences(of: "-", with: " - ") + " ",
        ]
        for t in typed {
            #expect(try RecoveryKey(typed: t).displayText == text)
        }
        #expect(try RecoveryKey(typed: text).privateKey().seedRepresentation == Data(0..<32))
    }

    @Test func recoveryKeyTypingIsStrictOnContent() throws {
        let compact = Self.knownText.replacingOccurrences(of: "-", with: "")
        #expect(compact.count == 54)
        let malformed = [
            "",
            String(compact.dropLast()),                     // 53
            compact + "0",                                  // 55
            String(compact.dropFirst()),                    // 53, shifted
            "U" + compact.dropFirst(),                      // U is no alias
            "*" + compact.dropFirst(),
            "\u{FF2F}" + compact.dropFirst(),               // a full-width O
            "\t" + compact,                                 // only spaces and - are dropped
            compact + "\n",
            String(repeating: " ", count: 300) + compact,   // over the typed cap
        ]
        for t in malformed {
            #expect(throws: DeviceSyncError.malformed) { try RecoveryKey(typed: t) }
        }
        // The checksum is checked: a wrong one is a different key, not a typo of this one.
        #expect(throws: DeviceSyncError.forged) { try RecoveryKey(typed: String(compact.dropLast(2)) + "CD") }
        // A seed of the wrong length is no key.
        #expect(throws: DeviceSyncError.malformed) { try RecoveryKey(seed: Data(0..<31)) }
        #expect(throws: DeviceSyncError.malformed) { try RecoveryKey(seed: Data(0..<33)) }
    }

    @Test func recoveryKeyChecksumCatchesTypos() throws {
        let compact = Array(Self.knownText.replacingOccurrences(of: "-", with: ""))
        let body = Array(compact.prefix(52)), checksum = String(compact.suffix(2))
        var malformed = 0, forged = 0, tried = 0
        var parsed: [(position: Int, character: Character)] = []
        for i in 0..<52 {
            for c in Self.alphabet where c != body[i] {
                var changed = body
                changed[i] = c
                tried += 1
                do {
                    _ = try RecoveryKey(typed: String(changed) + checksum)
                    parsed.append((i, c))
                } catch DeviceSyncError.malformed {
                    malformed += 1
                } catch DeviceSyncError.forged {
                    forged += 1
                }
            }
        }
        #expect(tried == 1_612)
        // The last character carries one bit of the seed and the 4 pad bits.
        #expect(malformed == 30)
        // A 10-bit checksum misses about 1 typo in 1,024.
        #expect(parsed.count == 1)
        #expect(parsed.first?.position == 34)
        #expect(parsed.first?.character == "K")
        #expect(forged == 1_581)
    }

    @Test func recoveryKeyConfirmsLastGroup() throws {
        let k = try RecoveryKey(seed: Data(0..<32))
        #expect(k.confirms("3rfg"))
        #expect(!k.confirms("3RFH"))
        #expect(k.confirms("3RFG"))
        #expect(k.confirms(" 3r-fg "))
        #expect(!k.confirms("3RF"))
        #expect(!k.confirms("3RFGG"))
        #expect(!k.confirms("CC"))
        #expect(!k.confirms("P70X"))
        #expect(!k.confirms(""))
        #expect(!k.confirms("3RU G"))
        // A fresh key's display text has 13 groups of 4 and the checksum, and confirms its own last group.
        let fresh = try RecoveryKey.make()
        let groups = fresh.displayText.split(separator: "-").map(String.init)
        #expect(groups.count == 14)
        #expect(groups.prefix(13).allSatisfy { $0.count == 4 } && groups[13].count == 2)
        #expect(groups[12] == fresh.lastGroup)
        #expect(fresh.confirms(fresh.lastGroup.lowercased()))
        #expect(try RecoveryKey(typed: fresh.displayText).displayText == fresh.displayText)
    }

    // MARK: The sync key's seal

    @Test func recoverySealOpensOnlyWithRecoveryKey() throws {
        let f = try fixture()
        let r = try RecoveryKey.make()
        let (g, _) = try f.g2.rekeyed(recoveryKey: r.publicKey(), signer: f.signer, now: t0 + 120)
        let payload = try SyncRecoverySeal.seal(g, macKey: r.macKey())
        #expect(payload.count == 25 + 1120 + 2048 + 32)

        let opened = try SyncRecoverySeal.open(payload, key: r)
        #expect(opened.groupID == g.groupID)
        #expect(opened.epoch == g.epoch)
        #expect(opened.syncKey == g.syncKey)
        #expect(opened.mainID == g.mainID)
        #expect(opened.mainKey == g.mainKey)
        // The same key, typed back in.
        #expect(try SyncRecoverySeal.open(payload, key: RecoveryKey(typed: r.displayText)).syncKey == g.syncKey)

        // No member's identity key opens it, and nor does another recovery key.
        for member in [f.a, f.b] {
            let asKey = try RecoveryKey(seed: member.identity.seed)
            #expect(throws: DeviceSyncError.forged) { try SyncRecoverySeal.open(payload, key: asKey) }
        }
        #expect(throws: DeviceSyncError.forged) { try SyncRecoverySeal.open(payload, key: RecoveryKey.make()) }
        // Nor the sync key itself, taken as a seed.
        let syncKeyAsSeed = try Self.recoveryKey(fromSyncKey: g.syncKey)
        #expect(throws: DeviceSyncError.forged) { try SyncRecoverySeal.open(payload, key: syncKeyAsSeed) }
        // The main keeps the MAC key, which makes seals but opens none: with it, a member's own key still can't.
        let parts = Self.recoveryParts(payload)
        #expect(try SyncCrypto.open(parts.sealed, with: r.privateKey(), info: parts.info, macKey: r.macKey())
                == g.syncKey.withUnsafeBytes { Data($0) } + g.mainID.bytes + g.mainKey.mldsa + g.mainKey.ed25519)
        for member in [f.a, f.b] {
            #expect(throws: DeviceSyncError.forged) {
                try SyncCrypto.open(parts.sealed, with: member.identity.privateKey(), info: parts.info, macKey: r.macKey())
            }
        }
        // The plaintext isn't in the clear.
        let keyBytes = g.syncKey.withUnsafeBytes { Data($0) }
        #expect(payload.range(of: keyBytes) == nil)
        // A changed header byte (the epoch) is part of the seal's info: it no longer opens.
        var bytes = [UInt8](payload)
        bytes[24] ^= 1
        #expect(throws: DeviceSyncError.forged) { try SyncRecoverySeal.open(Data(bytes), key: r) }
    }

    @Test func recoveryOnOffAndNewRekey() throws {
        let f = try fixture()
        let r1 = try RecoveryKey.make(), r2 = try RecoveryKey.make()
        let public1 = try r1.publicKey(), public2 = try r2.publicKey()

        // On: a full rekey.
        let (on, _) = try f.g2.rekeyed(recoveryKey: public1, signer: f.signer, now: t0 + 120)
        #expect(on.epoch == f.g2.epoch + 1)
        #expect(on.syncKey != f.g2.syncKey)
        #expect(on.recoveryKey == public1)
        let previous = try SyncRecoverySeal.seal(on, macKey: r1.macKey())

        // A new recovery key: epoch + 1 and a new sync key.
        let (renewed, _) = try on.rekeyed(recoveryKey: public2, signer: f.signer, now: t0 + 180)
        #expect(renewed.epoch == on.epoch + 1)
        #expect(renewed.syncKey != on.syncKey)
        #expect(renewed.recoveryKey == public2)

        // The previous seal (one Apple might have kept) opens only to the old key, and only with the old recovery key.
        let recovered = try SyncRecoverySeal.open(previous, key: r1)
        #expect(recovered.epoch == on.epoch)
        #expect(recovered.syncKey == on.syncKey)
        #expect(recovered.syncKey != renewed.syncKey)
        #expect(throws: DeviceSyncError.forged) { try SyncRecoverySeal.open(previous, key: r2) }

        // That old key can't open a bundle sealed at the new epoch, even claiming the new epoch.
        let plaintext = Data("sealed at the new epoch".utf8)
        let bundle = try BundleSeal.seal(plaintext, group: renewed, me: f.a.id, role: .phone, generation: 1)
        let withOldKey = SyncGroup(groupID: renewed.groupID, syncKey: recovered.syncKey, epoch: renewed.epoch,
                                   members: renewed.members, mainID: renewed.mainID, mainKey: renewed.mainKey,
                                   recoveryKey: renewed.recoveryKey, serviceName: renewed.serviceName)
        #expect(throws: DeviceSyncError.forged) {
            try BundleSeal.open(manifest: bundle.manifest, chunks: Self.indexed(bundle.chunks), group: withOldKey,
                                after: nil)
        }
        #expect(throws: DeviceSyncError.stale) {
            try BundleSeal.open(manifest: bundle.manifest, chunks: Self.indexed(bundle.chunks), group: on, after: nil)
        }
        #expect(try BundleSeal.open(manifest: bundle.manifest, chunks: Self.indexed(bundle.chunks), group: renewed,
                                    after: nil).plaintext == plaintext)
        // The new seal opens with the new recovery key, to the new sync key.
        #expect(try SyncRecoverySeal.open(SyncRecoverySeal.seal(renewed, macKey: r2.macKey()), key: r2).syncKey
                == renewed.syncKey)

        // Off: a full rekey that clears it, and there's nothing to seal.
        let (off, _) = try renewed.rekeyed(recoveryKey: nil, signer: f.signer, now: t0 + 240)
        #expect(off.recoveryKey == nil)
        #expect(off.epoch == renewed.epoch + 1)
        #expect(off.syncKey != renewed.syncKey)
        #expect(throws: DeviceSyncError.malformed) { try SyncRecoverySeal.seal(off, macKey: r2.macKey()) }
    }

    // MARK: The bank logins' seal

    @Test func recoveryLoginsOpenOnlyWithRecoveryKey() throws {
        let f = try fixture()
        let r = try RecoveryKey.make()
        let (g, _) = try f.g2.rekeyed(recoveryKey: r.publicKey(), signer: f.signer, now: t0 + 120)
        let payload = try RecoveryBankLogins.seal(Self.logins, groupID: g.groupID, epoch: g.epoch, to: r.publicKey(),
                                                  macKey: r.macKey())
        #expect(Self.logins.filter { $0.cursor != nil }.count == 2)

        // Round trip, with the key as made and as typed back in. The header's epoch comes back with the logins.
        let opened = try RecoveryBankLogins.open(payload, groupID: g.groupID, with: r)
        #expect(opened.logins == Self.logins)
        #expect(opened.epoch == g.epoch)
        #expect(try RecoveryBankLogins.open(payload, groupID: g.groupID, with: RecoveryKey(typed: r.displayText)).logins
                == Self.logins)
        let none = try RecoveryBankLogins.seal([], groupID: g.groupID, epoch: g.epoch, to: r.publicKey(),
                                               macKey: r.macKey())
        #expect(try RecoveryBankLogins.open(none, groupID: g.groupID, with: r).logins == [])

        // Neither the sync key nor any member's key opens them, nor another recovery key.
        #expect(throws: DeviceSyncError.forged) {
            try RecoveryBankLogins.open(payload, groupID: g.groupID, with: Self.recoveryKey(fromSyncKey: g.syncKey))
        }
        for member in [f.a, f.b] {
            #expect(throws: DeviceSyncError.forged) {
                try RecoveryBankLogins.open(payload, groupID: g.groupID, with: RecoveryKey(seed: member.identity.seed))
            }
        }
        #expect(throws: DeviceSyncError.forged) {
            try RecoveryBankLogins.open(payload, groupID: g.groupID, with: RecoveryKey.make())
        }
        // The MAC key the main keeps opens nothing: with it, neither the sync key nor a member's key gets past HPKE.
        let parts = Self.banksParts(payload)
        let wrongKeys = [try XWingMLKEM768X25519.PrivateKey(seedRepresentation: g.syncKey.withUnsafeBytes { Data($0) },
                                                            publicKey: nil),
                         try f.a.identity.privateKey(), try f.b.identity.privateKey()]
        for wrong in wrongKeys {
            #expect(throws: DeviceSyncError.forged) {
                try SyncCrypto.open(parts.sealed, with: wrong, info: parts.info, macKey: r.macKey())
            }
        }
        // Another group's ID.
        #expect(throws: DeviceSyncError.forged) {
            try RecoveryBankLogins.open(payload, groupID: Data(repeating: 0x42, count: 16), with: r)
        }
        // No token or cursor is in the clear.
        for login in Self.logins {
            #expect(payload.range(of: Data(login.accessToken.utf8)) == nil)
            if let cursor = login.cursor { #expect(payload.range(of: Data(cursor.utf8)) == nil) }
        }
        // The two seals are kept apart: a sync-key seal isn't read as logins, nor the other way round.
        let recovery = try SyncRecoverySeal.seal(g, macKey: r.macKey())
        #expect(throws: DeviceSyncError.malformed) {
            try RecoveryBankLogins.open(recovery, groupID: g.groupID, with: r)
        }
        #expect(throws: DeviceSyncError.malformed) { try SyncRecoverySeal.open(payload, key: r) }
    }

    @Test func recoveryLoginsHoldNoPlaidKeys() throws {
        let login = BankLogin(itemID: "item-test-a", accessToken: "access-sandbox-test-token-aaaa", cursor: "cursor-a")
        #expect(Mirror(reflecting: login).children.map(\.label) == ["itemID", "accessToken", "cursor"])

        // The sealed plaintext is exactly the three fields of each login, in the layout, and nothing else.
        let r = try RecoveryKey.make()
        let logins = [login, BankLogin(itemID: "item-test-b", accessToken: "access-sandbox-test-token-bbbb", cursor: nil)]
        let payload = try RecoveryBankLogins.seal(logins, groupID: Data(repeating: 7, count: 16), epoch: 3,
                                                  to: r.publicKey(), macKey: r.macKey())
        var expected = Self.u16(2)
        expected += Data([11]) + Data("item-test-a".utf8)
        expected += Self.u16(30) + Data("access-sandbox-test-token-aaaa".utf8)
        expected += Data([1]) + Self.u16(8) + Data("cursor-a".utf8)
        expected += Data([11]) + Data("item-test-b".utf8)
        expected += Self.u16(30) + Data("access-sandbox-test-token-bbbb".utf8)
        expected += Data([0])
        #expect(try Self.banksPlaintext(payload, key: r) == expected)
        // The rest of the payload is the header, the encapsulated key, the ciphertext's length, HPKE's tag and the MAC.
        #expect(payload.count == 25 + 1120 + 4 + expected.count + 16 + 32)

        // From a vault that also holds the app's Plaid keys, neither key reaches the payload or its plaintext.
        let vault = InMemoryVault()
        let clientID = "test-client-id-5f2a9c", secret = "test-secret-81d4e7b0"
        try vault.setPlaidCredentials(PlaidCredentials(clientID: clientID, secret: secret, environment: .sandbox))
        try vault.setAccessToken("access-sandbox-test-token-aaaa", itemID: "item-test-a")
        let current = try RecoveryBankLogins.current(vault: vault, items: [Item(id: "item-test-a", institutionName: "Test")])
        let sealed = try RecoveryBankLogins.seal(current, groupID: Data(repeating: 7, count: 16), epoch: 3,
                                                 to: r.publicKey(), macKey: r.macKey())
        let plain = try Self.banksPlaintext(sealed, key: r)
        for needle in [clientID, secret] {
            #expect(plain.range(of: Data(needle.utf8)) == nil)
            #expect(sealed.range(of: Data(needle.utf8)) == nil)
        }
    }

    @Test func currentLoginsReadVaultAndCursors() throws {
        let vault = InMemoryVault()
        let clientID = "test-client-id-0c11e7", secret = "test-secret-9a3b5d21"
        try vault.setPlaidCredentials(PlaidCredentials(clientID: clientID, secret: secret, environment: .sandbox))
        try vault.setPlaidCredentials(PlaidCredentials(clientID: clientID + "-prod", secret: secret + "-prod",
                                                       environment: .production))
        try vault.setAccessToken("access-sandbox-test-token-plaid-1", itemID: "item-plaid-1")
        try vault.setAccessToken("access-sandbox-test-token-plaid-2", itemID: "item-plaid-2")
        let imported = Item.importPrefix + "statement-1"
        try vault.setAccessToken("access-sandbox-test-token-imported", itemID: imported)
        let items = [
            Item(id: "item-plaid-1", institutionName: "Test Bank One", transactionsCursor: "cursor-plaid-1"),
            Item(id: imported, institutionName: "A statement", transactionsCursor: "cursor-imported"),
            Item(id: "item-plaid-2", institutionName: "Test Bank Two", transactionsCursor: "cursor-plaid-2"),
            // Linked once, with no token now: nothing to seal.
            Item(id: "item-no-token", institutionName: "Test Bank Three", transactionsCursor: "cursor-none"),
        ]
        let logins = try RecoveryBankLogins.current(vault: vault, items: items)
        #expect(logins == [
            BankLogin(itemID: "item-plaid-1", accessToken: "access-sandbox-test-token-plaid-1", cursor: "cursor-plaid-1"),
            BankLogin(itemID: "item-plaid-2", accessToken: "access-sandbox-test-token-plaid-2", cursor: "cursor-plaid-2"),
        ])
        #expect(!logins.contains(where: { $0.itemID == imported }))
        let values = logins.flatMap { [$0.itemID, $0.accessToken, $0.cursor].compactMap { $0 } }
        for key in [clientID, secret, clientID + "-prod", secret + "-prod"] {
            #expect(!values.contains(key))
            #expect(!values.contains(where: { $0.contains(key) }))
        }
        // An item without a cursor yet has none in its login.
        let fresh = try RecoveryBankLogins.current(vault: vault, items: [Item(id: "item-plaid-1", institutionName: "T")])
        #expect(fresh == [BankLogin(itemID: "item-plaid-1", accessToken: "access-sandbox-test-token-plaid-1", cursor: nil)])
        #expect(try RecoveryBankLogins.current(vault: vault, items: []) == [])
    }

    /// A keychain that can't be read yet (an iPhone not unlocked since it started).
    struct LockedVault: SecretVault {
        static let locked = VaultError.keychain(errSecInteractionNotAllowed)
        func plaidCredentials(for environment: PlaidEnvironment) throws -> PlaidCredentials? { throw Self.locked }
        func setPlaidCredentials(_ credentials: PlaidCredentials) throws { throw Self.locked }
        func accessToken(itemID: String) throws -> String? { throw Self.locked }
        func setAccessToken(_ token: String, itemID: String) throws { throw Self.locked }
        func removeAccessToken(itemID: String) throws { throw Self.locked }
        func clientUserID() throws -> String { throw Self.locked }
        func alphaVantageKey() throws -> String? { throw Self.locked }
        func setAlphaVantageKey(_ key: String?) throws { throw Self.locked }
        func removeAll() throws { throw Self.locked }
    }

    @Test func currentLoginsPropagateVaultErrors() throws {
        // A locked keychain is never "no bank links".
        let items = [Item(id: "item-plaid-1", institutionName: "Test Bank One")]
        #expect(throws: LockedVault.locked) { try RecoveryBankLogins.current(vault: LockedVault(), items: items) }
        // With only imported items, the vault isn't asked.
        let imported = [Item(id: Item.importPrefix + "statement-1", institutionName: "A statement")]
        #expect(try RecoveryBankLogins.current(vault: LockedVault(), items: imported) == [])
    }

    @Test func recoveryLoginsOverCapsThrowOnSeal() throws {
        let r = try RecoveryKey.make()
        let groupID = Data(repeating: 1, count: 16), recoveryPublic = try r.publicKey(), recoveryMAC = r.macKey()
        func seal(_ logins: [BankLogin], groupID other: Data? = nil, epoch: UInt32 = 1, to key: Data? = nil,
                  macKey: SymmetricKey? = nil) throws -> Data {
            try RecoveryBankLogins.seal(logins, groupID: other ?? groupID, epoch: epoch, to: key ?? recoveryPublic,
                                        macKey: macKey ?? recoveryMAC)
        }
        let ok = BankLogin(itemID: String(repeating: "i", count: 128), accessToken: String(repeating: "t", count: 512),
                           cursor: String(repeating: "c", count: 4096))
        let many = (0..<64).map { BankLogin(itemID: String(ok.itemID.dropLast(2)) + String(format: "%02d", $0),
                                            accessToken: ok.accessToken, cursor: ok.cursor) }
        // At every cap, it seals and opens.
        let full = try seal(many)
        #expect(full.count <= 1 << 20)
        #expect(try RecoveryBankLogins.open(full, groupID: groupID, with: r).logins == many)

        // Over any cap, it throws rather than trapping.
        let over = [
            [BankLogin(itemID: ok.itemID + "i", accessToken: ok.accessToken, cursor: nil)],
            [BankLogin(itemID: "item", accessToken: ok.accessToken + "t", cursor: nil)],
            [BankLogin(itemID: "item", accessToken: "token", cursor: ok.cursor! + "c")],
            many + [BankLogin(itemID: "one-more", accessToken: "token", cursor: nil)],
            [BankLogin(itemID: "same", accessToken: "token-1", cursor: nil),
             BankLogin(itemID: "same", accessToken: "token-2", cursor: nil)],
        ]
        for logins in over {
            #expect(throws: DeviceSyncError.malformed) { try seal(logins) }
        }
        // So does a group ID, epoch or recovery key that isn't one.
        #expect(throws: DeviceSyncError.malformed) { try seal([ok], groupID: Data(count: 15)) }
        #expect(throws: DeviceSyncError.malformed) { try seal([ok], epoch: 0) }
        #expect(throws: DeviceSyncError.malformed) { try seal([ok], to: Data(count: 1216)) }
        #expect(throws: DeviceSyncError.malformed) { try seal([ok], to: recoveryPublic.dropLast()) }
        // And a MAC key that isn't 256 bits.
        #expect(throws: DeviceSyncError.malformed) { try seal([ok], macKey: SymmetricKey(size: .bits128)) }
    }

    @Test func recoveryLoginsCapsOnRead() throws {
        let r = try RecoveryKey.make()
        let groupID = Data(repeating: 1, count: 16)
        func open(_ plain: Data) throws -> [BankLogin] {
            try RecoveryBankLogins.open(Self.banksPayload(plaintext: plain, groupID: groupID, epoch: 1, to: r),
                                        groupID: groupID, with: r).logins
        }
        func login(_ id: String, _ token: String, cursor: Data? = nil) -> Data {
            var d = Data([UInt8(id.utf8.count)]) + Data(id.utf8) + Self.u16(token.utf8.count) + Data(token.utf8)
            if let cursor { d += Data([1]) + Self.u16(cursor.count) + cursor } else { d += Data([0]) }
            return d
        }
        // Well formed, by hand.
        #expect(try open(Self.u16(1) + login("item", "token", cursor: Data("c".utf8)))
                == [BankLogin(itemID: "item", accessToken: "token", cursor: "c")])
        #expect(try open(Self.u16(0)) == [])

        let bad: [Data] = [
            Data(),                                                                         // no count
            Self.u16(65),                                                                   // over 64 logins
            Self.u16(2) + login("item", "token"),                                           // one short
            Self.u16(1) + login("item", "token") + Data([0]),                               // trailing
            Self.u16(1) + login(String(repeating: "i", count: 129), "token"),               // itemID over 128
            Self.u16(1) + login("item", String(repeating: "t", count: 513)),                // token over 512
            Self.u16(1) + login("item", "token", cursor: Data(repeating: 0x63, count: 4097)),  // cursor over 4096
            Self.u16(1) + Data([4]) + Data("item".utf8) + Self.u16(5) + Data("token".utf8) + Data([2]),  // flag 2
            Self.u16(1) + login("item", "token", cursor: Data([0xFF, 0xFE])),               // not UTF-8
            Self.u16(2) + login("same", "token-1") + login("same", "token-2"),              // the same item twice
        ]
        for (i, plain) in bad.enumerated() {
            #expect(throws: DeviceSyncError.malformed, "case \(i)") { try open(plain) }
        }
    }

    // MARK: Forgery by someone with only the public key

    /// Every member that has seen a roster knows the recovery public key, a removed one included. Sealing to it is
    /// easy; what it can't make is the MAC, whose key comes from the recovery seed. Only the recovery key, and the main
    /// that keeps that MAC key, can.
    @Test func recoverySealRefusesForgeryByPublicKeyHolder() throws {
        let f = try fixture()
        let r = try RecoveryKey.make()
        let recoveryPublic = try r.publicKey()
        let (g, _) = try f.g2.rekeyed(recoveryKey: recoveryPublic, signer: f.signer, now: t0 + 120)
        let real = try SyncRecoverySeal.seal(g, macKey: r.macKey())
        #expect(try SyncRecoverySeal.open(real, key: r).syncKey == g.syncKey)

        // The forger's own sync key and main key, under the real group's header.
        let forger = try MainSigner.make()
        var plain = SyncWireWriter()
        plain.fixed(SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }, count: 32)
        plain.fixed(SyncDeviceID.random().bytes, count: 16)
        plain.fixed(forger.publicKey.mldsa, count: 1952)
        plain.fixed(forger.publicKey.ed25519, count: 32)
        let header = Self.header("FSR2", groupID: g.groupID, epoch: g.epoch)
        let info = SyncCrypto.Label.recovery.info + header
        let recipient = try XWingMLKEM768X25519.PublicKey(rawRepresentation: recoveryPublic)

        // Sealed with no MAC. The HPKE part alone is sound: the recovery key would open it. But with the MAC field
        // empty it's forged, and without the field it isn't this layout at all.
        let bare = try SyncCrypto.seal(plain.data, to: recipient, info: info, macKey: nil)
        #expect(try SyncCrypto.open(bare, with: r.privateKey(), info: info, macKey: nil) == plain.data)
        let unsigned = header + bare.enc + bare.ciphertext
        #expect(unsigned.count + 32 == real.count)
        #expect(throws: DeviceSyncError.forged) { try SyncRecoverySeal.open(unsigned + Data(count: 32), key: r) }
        #expect(throws: DeviceSyncError.malformed) { try SyncRecoverySeal.open(unsigned, key: r) }
        // The real seal's MAC, moved onto the forgery: forged, since it covers the header, enc and ciphertext.
        #expect(throws: DeviceSyncError.forged) { try SyncRecoverySeal.open(unsigned + real.suffix(32), key: r) }

        // Sealed with a MAC under a key of its own making.
        let guessed = try SyncCrypto.seal(plain.data, to: recipient, info: info, macKey: SymmetricKey(size: .bits256))
        let guessedMAC = try #require(guessed.mac)
        #expect(throws: DeviceSyncError.forged) {
            try SyncRecoverySeal.open(header + guessed.enc + guessed.ciphertext + guessedMAC, key: r)
        }
        // Or through the API: a group of its own that names the recovery public key, sealed with its own MAC key.
        let me = try Self.device("Jordan's iPhone", .phone)
        let (own1, _) = try SyncGroup.create(me: me.member, signer: forger, now: t0)
        let (own, _) = try own1.rekeyed(recoveryKey: recoveryPublic, signer: forger, now: t0 + 60)
        let throughAPI = try SyncRecoverySeal.seal(own, macKey: SymmetricKey(size: .bits256))
        #expect(throws: DeviceSyncError.forged) { try SyncRecoverySeal.open(throughAPI, key: r) }
        // With the MAC key from the recovery seed (the recovery key's holder, or the main), the same seal opens.
        #expect(try SyncRecoverySeal.open(SyncRecoverySeal.seal(own, macKey: r.macKey()), key: r).syncKey == own.syncKey)
    }

    @Test func recoveryLoginsRefuseForgeryByPublicKeyHolder() throws {
        let r = try RecoveryKey.make()
        let recoveryPublic = try r.publicKey()
        let groupID = Data(repeating: 0x33, count: 16)
        let real = try RecoveryBankLogins.seal(Self.logins, groupID: groupID, epoch: 5, to: recoveryPublic,
                                               macKey: r.macKey())
        let opened = try RecoveryBankLogins.open(real, groupID: groupID, with: r)
        #expect(opened.logins == Self.logins && opened.epoch == 5)

        // The forger's logins: tokens of its own, for the real group and a newer epoch.
        let planted = [BankLogin(itemID: "item-test-a", accessToken: "access-sandbox-test-token-planted", cursor: nil)]

        // Through the API, with a MAC key of its own making: forged.
        let throughAPI = try RecoveryBankLogins.seal(planted, groupID: groupID, epoch: 6, to: recoveryPublic,
                                                     macKey: SymmetricKey(size: .bits256))
        #expect(throws: DeviceSyncError.forged) { try RecoveryBankLogins.open(throughAPI, groupID: groupID, with: r) }

        // Sealed with no MAC. HPKE alone would open it, but an empty MAC field is forged, and no field isn't the layout.
        let header = Self.header("FSRB", groupID: groupID, epoch: 6)
        let info = SyncCrypto.Label.recovery.info + header
        let plain = try RecoveryBankLogins.plaintext(planted)
        let bare = try SyncCrypto.seal(plain, to: XWingMLKEM768X25519.PublicKey(rawRepresentation: recoveryPublic),
                                       info: info, macKey: nil)
        #expect(try SyncCrypto.open(bare, with: r.privateKey(), info: info, macKey: nil) == plain)
        let unsigned = Self.banksLayout(header: header, sealed: bare, mac: Data())
        #expect(throws: DeviceSyncError.forged) {
            try RecoveryBankLogins.open(unsigned + Data(count: 32), groupID: groupID, with: r)
        }
        #expect(throws: DeviceSyncError.malformed) { try RecoveryBankLogins.open(unsigned, groupID: groupID, with: r) }
        // The real seal's MAC, moved onto the forgery: forged.
        #expect(throws: DeviceSyncError.forged) {
            try RecoveryBankLogins.open(unsigned + real.suffix(32), groupID: groupID, with: r)
        }
        // With a MAC under a key of its own making, written by hand: forged.
        let guessed = try SyncCrypto.seal(plain, to: XWingMLKEM768X25519.PublicKey(rawRepresentation: recoveryPublic),
                                          info: info, macKey: SymmetricKey(size: .bits256))
        let forged = Self.banksLayout(header: header, sealed: guessed, mac: try #require(guessed.mac))
        #expect(throws: DeviceSyncError.forged) { try RecoveryBankLogins.open(forged, groupID: groupID, with: r) }
        // The sync-key seal's MAC can't be reused for the logins either: each covers its own magic.
        let f = try fixture()
        let (g, _) = try f.g2.rekeyed(recoveryKey: recoveryPublic, signer: f.signer, now: t0 + 120)
        let recovery = try SyncRecoverySeal.seal(g, macKey: r.macKey())
        #expect(throws: DeviceSyncError.forged) {
            try RecoveryBankLogins.open(unsigned + recovery.suffix(32), groupID: groupID, with: r)
        }
    }

    // MARK: Layouts and parsing

    @Test func recoveryHeadersKnownAnswer() throws {
        let a = try Self.device("Jordan's iPhone", .phone)
        let signer = try MainSigner.make()
        let r = try RecoveryKey.make()
        let groupID = Data(repeating: 0x10, count: 16)
        let recoveryPublic = try r.publicKey()
        let g = SyncGroup(groupID: groupID, syncKey: SymmetricKey(size: .bits256), epoch: 7, members: [a.member],
                          mainID: a.id, mainKey: signer.publicKey, recoveryKey: recoveryPublic,
                          serviceName: "0123456789AB")
        let recovery = try SyncRecoverySeal.seal(g, macKey: r.macKey())
        #expect(recovery.prefix(25).hex == "4653523202" + String(repeating: "10", count: 16) + "00000007")
        // header 25 ‖ enc 1120 ‖ ct 2048 ‖ mac 32.
        #expect(recovery.count == 3225)
        let banks = try RecoveryBankLogins.seal(Self.logins, groupID: groupID, epoch: 7, to: recoveryPublic,
                                                macKey: r.macKey())
        #expect(banks.prefix(25).hex == "4653524202" + String(repeating: "10", count: 16) + "00000007")

        let opened = try SyncRecoverySeal.open(recovery, key: r)
        #expect(opened.groupID == groupID && opened.epoch == 7 && opened.syncKey == g.syncKey)
        #expect(opened.mainID == a.id && opened.mainKey == signer.publicKey)
        let openedBanks = try RecoveryBankLogins.open(banks, groupID: groupID, with: r)
        #expect(openedBanks.logins == Self.logins && openedBanks.epoch == 7)
    }

    @Test func recoveryParsersAreStrict() throws {
        let f = try fixture()
        let r = try RecoveryKey.make()
        let (g, _) = try f.g2.rekeyed(recoveryKey: r.publicKey(), signer: f.signer, now: t0 + 120)
        let recovery = try SyncRecoverySeal.seal(g, macKey: r.macKey())
        let banks = try RecoveryBankLogins.seal(Self.logins, groupID: g.groupID, epoch: g.epoch, to: r.publicKey(),
                                                macKey: r.macKey())
        let openRecovery = { (d: Data) in _ = try SyncRecoverySeal.open(d, key: r) }
        let openBanks = { (d: Data) in _ = try RecoveryBankLogins.open(d, groupID: g.groupID, with: r) }

        for (payload, open) in [(recovery, openRecovery), (banks, openBanks)] {
            func changed(_ at: Int, _ value: UInt8) -> Data {
                var bytes = [UInt8](payload)
                bytes[at] = value
                return Data(bytes)
            }
            // The magic is read first, then the version.
            #expect(throws: DeviceSyncError.malformed) { try open(changed(0, 0x58)) }
            #expect(throws: DeviceSyncError.malformed) { try open(changed(0, 0x58).prefix(4) + Data([3])) }
            #expect(throws: DeviceSyncError.unsupportedVersion(3)) { try open(changed(4, 3)) }
            #expect(throws: DeviceSyncError.unsupportedVersion(1)) { try open(changed(4, 1)) }
            #expect(throws: DeviceSyncError.unsupportedVersion(3)) { try open(changed(4, 3).prefix(5)) }
            // Epoch 0 is never written.
            var zeroEpoch = [UInt8](payload)
            zeroEpoch.replaceSubrange(21..<25, with: [0, 0, 0, 0])
            #expect(throws: DeviceSyncError.malformed) { try open(Data(zeroEpoch)) }
            // Short, long, or with anything after it.
            #expect(throws: DeviceSyncError.malformed) { try open(Data()) }
            #expect(throws: DeviceSyncError.malformed) { try open(payload.prefix(25)) }
            #expect(throws: DeviceSyncError.malformed) { try open(payload.dropLast()) }
            #expect(throws: DeviceSyncError.malformed) { try open(payload + Data([0])) }
            // A flipped MAC byte, or ciphertext byte, doesn't authenticate.
            #expect(throws: DeviceSyncError.forged) { try open(changed(payload.count - 1, payload.last! ^ 0x80)) }
            #expect(throws: DeviceSyncError.forged) { try open(changed(1150, payload[1150] ^ 0x01)) }
            #expect(throws: DeviceSyncError.forged) { try open(payload.dropLast(32) + Data(count: 32)) }
        }
        // The logins' ciphertext length must match what's there.
        var longer = [UInt8](banks)
        longer[25 + 1120 + 3] &+= 1
        #expect(throws: DeviceSyncError.malformed) { try openBanks(Data(longer)) }
        // Over 1 MiB is refused before a byte is read.
        #expect(throws: DeviceSyncError.malformed) { try openBanks(banks + Data(count: (1 << 20) - banks.count + 1)) }
    }

    @Test func recoveryTypesPrintNothingSecret() throws {
        let f = try fixture()
        let r = try RecoveryKey(seed: Data(0..<32))
        let (g, _) = try f.g2.rekeyed(recoveryKey: r.publicKey(), signer: f.signer, now: t0 + 120)
        let recovered = try SyncRecoverySeal.open(SyncRecoverySeal.seal(g, macKey: r.macKey()), key: r)
        let login = Self.logins[0]

        let seed = Data(0..<32), keyBytes = g.syncKey.withUnsafeBytes { Data($0) }
        let needles = [seed.hex, seed.hex.uppercased(), seed.base64EncodedString(), keyBytes.hex,
                       keyBytes.hex.uppercased(), keyBytes.base64EncodedString(), Self.knownText, "3RFG",
                       login.accessToken, login.cursor!, r.macKey().hex, r.macKey().hex.uppercased()]
        let values: [Any] = [r, recovered, login]
        for value in values {
            #expect("\(value)" == "‹redacted›")
            #expect(String(reflecting: value) == "‹redacted›")
        }
        var texts = values.flatMap { ["\($0)", String(reflecting: $0), String(describing: $0)] }
        texts += ["\(Self.logins)", String(reflecting: Self.logins), String(describing: Optional(r)), "\([recovered])"]
        // The key and the recovered group reflect nothing; a login's mirror keeps its three labels (checked above).
        for value in [r, recovered] as [Any] {
            var dumped = ""
            dump(value, to: &dumped)
            texts.append(dumped)
            #expect(Mirror(reflecting: value).children.isEmpty)
        }
        for text in texts {
            for needle in needles { #expect(!text.contains(needle)) }
        }
    }

    // MARK: Fuzzing

    @Test func fuzzRecoveryParsers() throws {
        let f = try fixture()
        let r = try RecoveryKey.make()
        let (g, _) = try f.g2.rekeyed(recoveryKey: r.publicKey(), signer: f.signer, now: t0 + 120)
        let typed = Data(r.displayText.utf8)
        let recovery = try SyncRecoverySeal.seal(g, macKey: r.macKey())
        let banks = try RecoveryBankLogins.seal(Self.logins, groupID: g.groupID, epoch: g.epoch, to: r.publicKey(),
                                                macKey: r.macKey())

        var parsed = 0, refused = 0
        func check(_ i: Int, _ body: () throws -> Void) {
            do {
                try body()
                parsed += 1
            } catch let error as DeviceSyncError {
                switch error {
                case .malformed, .forged, .unsupportedVersion: refused += 1
                default: Issue.record("mutation \(i): unexpected error")
                }
            } catch {
                Issue.record("mutation \(i): not a sync error")
            }
        }
        for (i, bytes) in SyncFuzz.mutations(of: typed, seed: 0x7E_C0_4E_11, count: 3_000).enumerated() {
            check(i) {
                // Whatever parses is a key whose own text parses back to it.
                let k = try RecoveryKey(typed: String(decoding: bytes, as: UTF8.self))
                #expect(try RecoveryKey(typed: k.displayText).displayText == k.displayText, "mutation \(i)")
            }
        }
        for (i, bytes) in SyncFuzz.mutations(of: recovery, seed: 0x7E_C0_4E_12, count: 3_000).enumerated() {
            check(i) {
                let opened = try SyncRecoverySeal.open(bytes, key: r)
                #expect(opened.syncKey == g.syncKey, "mutation \(i)")
            }
        }
        for (i, bytes) in SyncFuzz.mutations(of: banks, seed: 0x7E_C0_4E_13, count: 3_000).enumerated() {
            check(i) {
                let opened = try RecoveryBankLogins.open(bytes, groupID: g.groupID, with: r)
                #expect(opened.logins == Self.logins && opened.epoch == g.epoch, "mutation \(i)")
            }
        }
        #expect(parsed + refused == 9_000)
        #expect(refused > 8_900)
    }
}
