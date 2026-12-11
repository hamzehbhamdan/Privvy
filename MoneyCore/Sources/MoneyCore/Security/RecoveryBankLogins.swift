import CryptoKit
import Foundation

/// One bank's login, as the recovery seal keeps it: the item, its access token and its transactions cursor, and
/// nothing else. The app's own Plaid keys are never in it: after a restore the person enters them, as on any new phone.
///
/// Its description is "‹redacted›", so printing or interpolating it shows no token. Its mirror is left as it is, so a
/// test can check it has exactly these three fields: `dump` would show them.
public struct BankLogin: Equatable, Sendable {
    public let itemID: String
    public let accessToken: String
    public let cursor: String?

    public init(itemID: String, accessToken: String, cursor: String?) {
        self.itemID = itemID
        self.accessToken = accessToken
        self.cursor = cursor
    }
}

/// The bank logins' recovery seal (design §8): while the recovery key is on, the main device seals each bank's token
/// and cursor to the recovery public key only, so neither Apple nor any member device can open them. After a restore
/// with the recovery key, the banks carry on as the same Items, with no relinking.
///
/// This is the only code that puts tokens in a sync payload, and it lives outside `DeviceSync` so the sync guard keeps
/// tokens and cursors out of all sync code. Sync code only ever passes the payload along as opaque `Data`.
///
/// Layout, big-endian, at most 1 MiB: the header `"FSRB"` ‖ `02` ‖ groupID[16] ‖ epoch u32 (25 bytes), then enc[1120]
/// ‖ `long(ct)` ‖ mac[32]. The plaintext is a count u16 (at most 64), then for each login `string(itemID)` (at most 128
/// bytes, a u8 length) ‖ the token with a u16 length (at most 512 bytes) ‖ a cursor flag u8 (0 or 1) ‖ when it's 1, the
/// cursor with a u16 length (at most 4096 bytes). HPKE's `info` is `finsync/v2/recovery` ‖ the header. The MAC is
/// HMAC-SHA256 over `info ‖ enc ‖ ct` under `RecoveryKey.macKey()`, as on the sync key's seal: knowing the recovery
/// public key isn't enough to plant logins that a restore would take.
public enum RecoveryBankLogins {
    static let magic = Data("FSRB".utf8)
    static let maxBytes = 1 << 20
    static let encBytes = 1120
    static let macBytes = 32
    static let maxLogins = 64
    static let maxItemIDBytes = 128
    static let maxTokenBytes = 512
    static let maxCursorBytes = 4096
    /// The count and 64 logins at every cap.
    static let maxPlaintextBytes = 2 + maxLogins * (1 + maxItemIDBytes + 2 + maxTokenBytes + 1 + 2 + maxCursorBytes)
    /// What's left of 1 MiB after the header, the encapsulated key, the ciphertext's length and the MAC.
    static let maxCiphertextBytes = maxBytes - RecoveryHeader.byteCount - encBytes - 4 - macBytes

    /// The login of every bank this device holds: each item that isn't a statement import and has a token in `vault`,
    /// with the item's cursor, in `items` order. An item without a token (or with an empty one) has nothing to seal.
    /// A vault that can't be read throws: a locked keychain is never "no bank links".
    public static func current(vault: any SecretVault, items: [Item]) throws -> [BankLogin] {
        var logins: [BankLogin] = []
        for item in items where !item.isImported {
            guard let token = try vault.accessToken(itemID: item.id), !token.isEmpty else { continue }
            logins.append(BankLogin(itemID: item.id, accessToken: token, cursor: item.transactionsCursor))
        }
        return logins
    }

    /// The logins sealed to the recovery public key, for this group and epoch, with a MAC under `macKey` (the recovery
    /// key's `macKey()`, which the main keeps). Over 64 logins, a field over its cap, the same item twice, a group ID
    /// that isn't 16 bytes, epoch 0, a key that isn't an X-Wing public key, or a MAC key that isn't 256 bits is
    /// `.malformed`, thrown before anything is sealed: tokens and cursors come from outside the app.
    public static func seal(_ logins: [BankLogin], groupID: Data, epoch: UInt32, to recoveryPublicKey: Data,
                            macKey: SymmetricKey) throws -> Data {
        let header = try RecoveryHeader(magic: magic, groupID: groupID, epoch: epoch)
        let recipient = try SyncGroup.recipient(recoveryPublicKey)
        guard macKey.bitCount == macBytes * 8 else { throw DeviceSyncError.malformed }
        let sealed: HPKESealed
        do {
            sealed = try SyncCrypto.seal(try plaintext(logins), to: recipient, info: header.info, macKey: macKey)
        } catch let error as DeviceSyncError {
            throw error
        } catch {
            throw DeviceSyncError.malformed
        }
        guard let mac = sealed.mac else { throw DeviceSyncError.malformed }
        var w = SyncWireWriter()
        w.fixed(header.encoded, count: RecoveryHeader.byteCount)
        w.fixed(sealed.enc, count: encBytes)
        w.long(sealed.ciphertext, max: maxCiphertextBytes)
        w.fixed(mac, count: macBytes)
        return w.data
    }

    /// Opens a payload with the recovery key, and gives back the logins with the epoch its header names (so a restore
    /// can tell an older seal from the newest). It's parsed strictly first: over 1 MiB is refused before a byte is read;
    /// another magic, a short or long field, epoch 0 or anything after the MAC is `.malformed`; and a version other
    /// than 2 is `.unsupportedVersion` as soon as it's read. A header for another group than `groupID` is `.forged`.
    /// Then the MAC, before HPKE is touched: one the recovery key's MAC key didn't make is `.forged`, and so is another
    /// key or any changed byte. The plaintext is read within its caps, strictly: anything off the layout, or the same
    /// item twice, is `.malformed`.
    public static func open(_ payload: Data, groupID: Data,
                            with key: RecoveryKey) throws -> (logins: [BankLogin], epoch: UInt32) {
        var r = try SyncWireReader(payload, maxBytes: maxBytes)
        let header = try RecoveryHeader.read(from: &r, magic: magic)
        let enc = try r.fixed(count: encBytes)
        let ciphertext = try r.long(max: maxCiphertextBytes)
        let mac = try r.fixed(count: macBytes)
        try r.finish()
        guard header.groupID == groupID else { throw DeviceSyncError.forged }
        let plain = try SyncCrypto.open(HPKESealed(enc: enc, ciphertext: ciphertext, mac: mac), with: key.privateKey(),
                                        info: header.info, macKey: key.macKey())
        return (try logins(decoding: plain), header.epoch)
    }

    // MARK: The plaintext

    /// The plaintext of `logins`, with every cap checked first, so the writer never meets a field over its cap.
    static func plaintext(_ logins: [BankLogin]) throws -> Data {
        guard logins.count <= maxLogins, Set(logins.map(\.itemID)).count == logins.count,
              logins.allSatisfy({ fits($0) })
        else { throw DeviceSyncError.malformed }
        var w = SyncWireWriter()
        w.u16(UInt16(logins.count))
        for login in logins {
            w.string(login.itemID, maxBytes: maxItemIDBytes)
            w.string(login.accessToken, maxBytes: maxTokenBytes)
            if let cursor = login.cursor {
                w.u8(1)
                w.string(cursor, maxBytes: maxCursorBytes)
            } else {
                w.u8(0)
            }
        }
        return w.data
    }

    private static func fits(_ login: BankLogin) -> Bool {
        login.itemID.utf8.count <= maxItemIDBytes && login.accessToken.utf8.count <= maxTokenBytes
            && (login.cursor?.utf8.count ?? 0) <= maxCursorBytes
    }

    /// The logins in a plaintext, read strictly within the caps.
    static func logins(decoding plain: Data) throws -> [BankLogin] {
        var r = try SyncWireReader(plain, maxBytes: maxPlaintextBytes)
        let count = Int(try r.u16())
        guard count <= maxLogins else { throw DeviceSyncError.malformed }
        var logins: [BankLogin] = []
        var seen = Set<String>()
        for _ in 0..<count {
            let itemID = try r.string(maxBytes: maxItemIDBytes)
            let token = try r.string(maxBytes: maxTokenBytes)
            let cursor: String?
            switch try r.u8() {
            case 0: cursor = nil
            case 1: cursor = try r.string(maxBytes: maxCursorBytes)
            default: throw DeviceSyncError.malformed
            }
            guard seen.insert(itemID).inserted else { throw DeviceSyncError.malformed }
            logins.append(BankLogin(itemID: itemID, accessToken: token, cursor: cursor))
        }
        try r.finish()
        return logins
    }
}

// MARK: Redaction

extension BankLogin: CustomStringConvertible, CustomDebugStringConvertible {
    public var description: String { "‹redacted›" }
    public var debugDescription: String { "‹redacted›" }
}
