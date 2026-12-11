import CryptoKit
import Foundation

/// A device's ID in a sync group: 16 random bytes, made with its identity. It's opaque: it never reveals the engine ID,
/// the name or the model. It isn't secret; record names carry it as hex.
public struct SyncDeviceID: Hashable, Comparable, Sendable {
    static let byteCount = 16

    public let bytes: Data

    /// Exactly 16 bytes, else `.malformed`.
    public init(bytes: Data) throws {
        guard bytes.count == Self.byteCount else { throw DeviceSyncError.malformed }
        self.bytes = Data(bytes)
    }

    private init(random bytes: Data) {
        self.bytes = bytes
    }

    public static func random() -> SyncDeviceID {
        SyncDeviceID(random: SyncCrypto.randomBytes(byteCount))
    }

    /// Lowercase hex: 32 characters.
    public var hex: String {
        bytes.map { String(format: "%02x", $0) }.joined()
    }

    /// Byte by byte, the order a group lists its members in.
    public static func < (a: SyncDeviceID, b: SyncDeviceID) -> Bool {
        a.bytes.lexicographicallyPrecedes(b.bytes)
    }
}

/// This device's identity: its device ID and its X-Wing key pair, kept as the key's 32-byte seed. What's sealed to this
/// device (an epoch's sync key, a join welcome) opens only with it. Kept only in the keyring; prints as "‹redacted›".
public struct DeviceIdentity: Sendable {
    static let publicKeyBytes = 1216
    static let seedBytes = 32

    public let deviceID: SyncDeviceID
    /// The X-Wing public key: 1216 bytes.
    public let publicKey: Data
    /// The X-Wing seed: 32 bytes.
    let seed: Data

    /// The identity kept as `seed`; its public key is derived from the seed. A seed of the wrong length is `.malformed`.
    init(deviceID: SyncDeviceID, seed: Data) throws {
        guard seed.count == Self.seedBytes,
              let key = try? XWingMLKEM768X25519.PrivateKey(seedRepresentation: seed, publicKey: nil)
        else { throw DeviceSyncError.malformed }
        self.deviceID = deviceID
        self.seed = Data(seed)
        publicKey = Data(key.publicKey.rawRepresentation)
    }

    /// A new identity: a random device ID and a fresh X-Wing key.
    public static func make() throws -> DeviceIdentity {
        try DeviceIdentity(deviceID: .random(), seed: XWingMLKEM768X25519.PrivateKey.generate().seedRepresentation)
    }

    /// The private key, rebuilt from the stored seed.
    public func privateKey() throws -> XWingMLKEM768X25519.PrivateKey {
        try XWingMLKEM768X25519.PrivateKey(seedRepresentation: seed, publicKey: nil)
    }
}

/// The main device's signing key, made only on the main: ML-DSA-65 and Ed25519, kept as a 32-byte seed and a 32-byte
/// raw key. Every epoch record is signed with both. Kept only in the keyring; prints as "‹redacted›".
public struct MainSigner: Sendable {
    static let seedBytes = 32

    let mldsaSeed: Data
    let ed25519Key: Data
    public let publicKey: MainPublicKey

    /// The signer kept as these two keys; the public key is derived from them. A key of the wrong length is `.malformed`.
    init(mldsaSeed: Data, ed25519Key: Data) throws {
        guard mldsaSeed.count == Self.seedBytes, ed25519Key.count == Self.seedBytes,
              let mldsa = try? MLDSA65.PrivateKey(seedRepresentation: mldsaSeed, publicKey: nil),
              let ed25519 = try? Curve25519.Signing.PrivateKey(rawRepresentation: ed25519Key)
        else { throw DeviceSyncError.malformed }
        self.mldsaSeed = Data(mldsaSeed)
        self.ed25519Key = Data(ed25519Key)
        publicKey = MainPublicKey(mldsa: Data(mldsa.publicKey.rawRepresentation),
                                  ed25519: Data(ed25519.publicKey.rawRepresentation))
    }

    /// A new signer with fresh keys.
    public static func make() throws -> MainSigner {
        try MainSigner(mldsaSeed: MLDSA65.PrivateKey().seedRepresentation,
                       ed25519Key: Curve25519.Signing.PrivateKey().rawRepresentation)
    }

    /// Both signatures over the same bytes.
    public func sign(_ message: Data) throws -> HybridSignature {
        let mldsa = try MLDSA65.PrivateKey(seedRepresentation: mldsaSeed, publicKey: nil)
        let ed25519 = try Curve25519.Signing.PrivateKey(rawRepresentation: ed25519Key)
        return HybridSignature(mldsa: Data(try mldsa.signature(for: message)),
                               ed25519: Data(try ed25519.signature(for: message)))
    }
}

/// The main device's public signing key, which every member learns when it joins. Not secret.
public struct MainPublicKey: Equatable, Sendable {
    static let mldsaBytes = 1952
    static let ed25519Bytes = 32

    /// ML-DSA-65: 1952 bytes.
    public let mldsa: Data
    /// Ed25519: 32 bytes.
    public let ed25519: Data

    /// True only if **both** signatures verify over `message`. A key or signature of the wrong length is invalid.
    public func isValid(_ s: HybridSignature, for message: Data) -> Bool {
        guard mldsa.count == Self.mldsaBytes, ed25519.count == Self.ed25519Bytes,
              s.mldsa.count == HybridSignature.mldsaBytes, s.ed25519.count == HybridSignature.ed25519Bytes,
              let mldsaKey = try? MLDSA65.PublicKey(rawRepresentation: mldsa),
              let ed25519Key = try? Curve25519.Signing.PublicKey(rawRepresentation: ed25519)
        else { return false }
        let mldsaValid = mldsaKey.isValidSignature(s.mldsa, for: message)
        let ed25519Valid = ed25519Key.isValidSignature(s.ed25519, for: message)
        return mldsaValid && ed25519Valid
    }
}

/// A hybrid signature: ML-DSA-65 and Ed25519 over the same bytes.
public struct HybridSignature: Equatable, Sendable {
    static let mldsaBytes = 3309
    static let ed25519Bytes = 64
    /// Both, as the formats write them: mldsa ‖ ed25519.
    static let byteCount = mldsaBytes + ed25519Bytes

    /// ML-DSA-65: 3309 bytes.
    public let mldsa: Data
    /// Ed25519: 64 bytes.
    public let ed25519: Data
}

// MARK: Redaction

extension DeviceIdentity: CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    public var description: String { "‹redacted›" }
    public var debugDescription: String { "‹redacted›" }
    /// No children, so `dump` and debuggers that reflect show nothing of the seed.
    public var customMirror: Mirror { Mirror(self, children: [:]) }
}

extension MainSigner: CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    public var description: String { "‹redacted›" }
    public var debugDescription: String { "‹redacted›" }
    public var customMirror: Mirror { Mirror(self, children: [:]) }
}
