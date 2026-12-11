import CryptoKit
import Foundation

/// The recovery key (design §8): the 32-byte seed of an X-Wing key pair, made on the main device and shown once for the
/// person to write down. Devices keep only its public key, in the group state, and the main keeps the seals' MAC key
/// (`macKey()`); nothing keeps the key itself. It opens the sync key's seal (`SyncRecoverySeal`) and the bank logins'
/// seal.
///
/// Written as Crockford's base32 (`0123456789ABCDEFGHJKMNPQRSTVWXYZ`), most significant bit first: the seed and 4 zero
/// pad bits are 52 characters, shown as 13 groups of 4, then a 2-character checksum (the first 10 bits of the seed's
/// SHA-256), all joined by `-`. Typing it back is forgiving about form and strict about content:
/// - case doesn't matter, spaces and `-` are dropped, `O` reads as `0`, and `I` and `L` read as `1`;
/// - what's left must be 54 characters of the alphabet with zero pad bits, else `.malformed`;
/// - and the checksum must match, else `.forged`.
///
/// Prints as "‹redacted›".
public struct RecoveryKey: Sendable {
    static let seedBytes = 32
    /// The seed's 256 bits and 4 zero pad bits.
    static let seedCharacters = 52
    static let checksumCharacters = 2
    static let groupCharacters = 4
    /// The most UTF-8 a typed key may be before it's read: room for any spacing a person types around 54 characters.
    static let maxTypedBytes = 256

    /// The X-Wing seed: 32 bytes.
    let seed: Data

    /// The key whose seed is `seed`. A seed of the wrong length is `.malformed`.
    init(seed: Data) throws {
        guard seed.count == Self.seedBytes,
              (try? XWingMLKEM768X25519.PrivateKey(seedRepresentation: seed, publicKey: nil)) != nil
        else { throw DeviceSyncError.malformed }
        self.seed = Data(seed)
    }

    /// A new key, from a fresh X-Wing key pair.
    public static func make() throws -> RecoveryKey {
        try RecoveryKey(seed: XWingMLKEM768X25519.PrivateKey.generate().seedRepresentation)
    }

    /// The key as the person typed it. Anything but 54 characters of the alphabet once spaces and `-` are dropped
    /// (counting the aliases), or nonzero pad bits, is `.malformed`. A checksum that doesn't match is `.forged`.
    public init(typed: String) throws {
        let symbols = try Self.symbols(typed: typed)
        guard symbols.count == Self.seedCharacters + Self.checksumCharacters else { throw DeviceSyncError.malformed }
        var bytes: [UInt8] = []
        bytes.reserveCapacity(Self.seedBytes)
        var buffer: UInt32 = 0, bits = 0
        for symbol in symbols.prefix(Self.seedCharacters) {
            buffer = buffer << 5 | UInt32(symbol)
            bits += 5
            if bits >= 8 {
                bits -= 8
                bytes.append(UInt8(truncatingIfNeeded: buffer >> UInt32(bits)))
                buffer &= (1 << UInt32(bits)) - 1
            }
        }
        // 52 characters are 260 bits: the seed's 256 and 4 pad bits, which are always zero.
        guard bytes.count == Self.seedBytes, bits == 4, buffer == 0 else { throw DeviceSyncError.malformed }
        let seed = Data(bytes)
        let checksum = UInt16(symbols[Self.seedCharacters]) << 5 | UInt16(symbols[Self.seedCharacters + 1])
        guard checksum == Self.checksum(of: seed) else { throw DeviceSyncError.forged }
        try self.init(seed: seed)
    }

    /// 13 groups of 4 characters and the 2-character checksum, joined by `-`: the one time it's shown.
    public var displayText: String {
        let text = characters
        var groups = stride(from: 0, to: Self.seedCharacters, by: Self.groupCharacters).map {
            String(decoding: text[$0..<$0 + Self.groupCharacters], as: UTF8.self)
        }
        groups.append(String(decoding: text[Self.seedCharacters...], as: UTF8.self))
        return groups.joined(separator: "-")
    }

    /// The 13th group of 4, which the person types back to confirm they wrote it down.
    public var lastGroup: String {
        let end = Self.seedCharacters
        return String(decoding: characters[(end - Self.groupCharacters)..<end], as: UTF8.self)
    }

    /// True if `typed` is the last group, read as `init(typed:)` reads (any case, spaces and `-` dropped, the aliases).
    public func confirms(_ typed: String) -> Bool {
        guard let symbols = try? Self.symbols(typed: typed), symbols.count == Self.groupCharacters else { return false }
        let end = Self.seedCharacters
        let expected = Self.symbols(of: seed)[(end - Self.groupCharacters)..<end]
        // Every symbol is compared, whatever the first difference.
        return zip(symbols, expected).reduce(UInt8(0)) { $0 | ($1.0 ^ $1.1) } == 0
    }

    /// The X-Wing public key: 1216 bytes. Devices keep this, in the group state.
    public func publicKey() throws -> Data {
        Data(try privateKey().publicKey.rawRepresentation)
    }

    /// The X-Wing private key, rebuilt from the seed.
    public func privateKey() throws -> XWingMLKEM768X25519.PrivateKey {
        try XWingMLKEM768X25519.PrivateKey(seedRepresentation: seed, publicKey: nil)
    }

    /// The key of the MAC on both recovery seals: HKDF-SHA256 of the seed under `finsync/v2/recovery-mac`. Knowing the
    /// public key is enough to seal to it, but not to make this MAC, so only the recovery key and the main device, which
    /// keeps this key in its keyring to seal again every epoch, can make a seal that opens. It opens nothing itself.
    public func macKey() -> SymmetricKey {
        SyncCrypto.derive(SymmetricKey(data: seed), .recoveryMAC)
    }

    // MARK: Encoding

    /// The 54 characters, as ASCII: the seed's 52, then the checksum's 2.
    private var characters: [UInt8] {
        Self.symbols(of: seed).map { SyncGroup.crockford[Int($0)] }
    }

    /// The seed's 52 symbols (each 0…31, most significant bit first, with 4 zero pad bits) and the checksum's 2.
    static func symbols(of seed: Data) -> [UInt8] {
        var symbols: [UInt8] = []
        symbols.reserveCapacity(seedCharacters + checksumCharacters)
        var buffer: UInt32 = 0, bits = 0
        for byte in seed {
            buffer = buffer << 8 | UInt32(byte)
            bits += 8
            while bits >= 5 {
                bits -= 5
                symbols.append(UInt8(truncatingIfNeeded: buffer >> UInt32(bits)) & 0x1F)
            }
            buffer &= (1 << UInt32(bits)) - 1
        }
        if bits > 0 {
            symbols.append(UInt8(truncatingIfNeeded: buffer << UInt32(5 - bits)) & 0x1F)
        }
        let checksum = Self.checksum(of: seed)
        symbols.append(UInt8(checksum >> 5))
        symbols.append(UInt8(checksum & 0x1F))
        return symbols
    }

    /// The first 10 bits of SHA-256(seed).
    static func checksum(of seed: Data) -> UInt16 {
        let digest = Array(SHA256.hash(data: seed))
        return UInt16(digest[0]) << 2 | UInt16(digest[1] >> 6)
    }

    /// The symbols of typed text: ASCII only, any case, with spaces and `-` dropped and the aliases read. Over 256 UTF-8
    /// bytes, or any other character, is `.malformed`.
    static func symbols(typed: String) throws -> [UInt8] {
        guard typed.utf8.count <= maxTypedBytes else { throw DeviceSyncError.malformed }
        var symbols: [UInt8] = []
        for byte in typed.utf8 where byte != UInt8(ascii: " ") && byte != UInt8(ascii: "-") {
            let symbol = symbolOf[Int(byte)]
            guard symbol != noSymbol else { throw DeviceSyncError.malformed }
            symbols.append(symbol)
        }
        return symbols
    }

    private static let noSymbol: UInt8 = 0xFF

    /// For each byte, its symbol, or `noSymbol`: the alphabet in either case, and `O`, `I` and `L` in either case.
    private static let symbolOf: [UInt8] = {
        var table = [UInt8](repeating: noSymbol, count: 256)
        for (value, character) in SyncGroup.crockford.enumerated() {
            table[Int(character)] = UInt8(value)
            table[Int(character | 0x20)] = UInt8(value)
        }
        for (alias, value) in [(UInt8(ascii: "O"), 0), (UInt8(ascii: "I"), 1), (UInt8(ascii: "L"), 1)] {
            table[Int(alias)] = UInt8(value)
            table[Int(alias | 0x20)] = UInt8(value)
        }
        return table
    }()
}

// MARK: Redaction

extension RecoveryKey: CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    public var description: String { "‹redacted›" }
    public var debugDescription: String { "‹redacted›" }
    /// No children, so `dump` and debuggers that reflect show nothing of the seed.
    public var customMirror: Mirror { Mirror(self, children: [:]) }
}
