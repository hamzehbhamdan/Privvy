import CryptoKit
import Foundation
import Security

/// The crypto every format-2 sync format is built from: one version byte, one HKDF label per use, and HPKE with X-Wing
/// (ML-KEM-768 with X25519, post-quantum). Nothing negotiates: one version is one set of algorithms, and an unknown
/// version is refused whole. No key or secret is ever turned into text here.
public enum SyncCrypto {
    /// The version byte of every format-2 format: the QR code, headers, epoch records and frames.
    static let formatVersion: UInt8 = 2

    /// The one HPKE suite: X-Wing, HKDF-SHA256 and AES-256-GCM.
    static let hpkeSuite = HPKE.Ciphersuite.XWingMLKEM768X25519_SHA256_AES_GCM_256

    /// HKDF-SHA256 labels, each used for exactly one thing. `join-hpke` is reserved and unused: CryptoKit's HPKE PSK mode
    /// takes only Diffie-Hellman keys, not X-Wing's, so a join is base mode with a MAC under `join-mac` instead.
    /// `recovery` is the one label used as an HPKE `info` prefix rather than in HKDF; `recovery-mac` keys the MAC on the
    /// recovery seals, derived from the recovery seed.
    enum Label: String, CaseIterable {
        case joinTLS = "join-tls", joinMAC = "join-mac", bundle, commit, nearbyPSK = "nearby-psk", nearbyID = "nearby-id",
             nearbyInner = "nearby-inner", rekey, recovery, recoveryMAC = "recovery-mac"

        /// The UTF-8 of `finsync/v2/` followed by the label.
        var info: Data { Data(("finsync/v2/" + rawValue).utf8) }
    }

    /// HKDF-SHA256 of `key`, with `info` = the label's info followed by `context`. The salt is empty unless given.
    static func derive(_ key: SymmetricKey, _ label: Label, context: Data = Data(), salt: Data = Data(),
                       byteCount: Int = 32) -> SymmetricKey {
        HKDF<SHA256>.deriveKey(inputKeyMaterial: key, salt: salt, info: label.info + context, outputByteCount: byteCount)
    }

    /// `count` bytes from the system's secure random generator. A failure there is unrecoverable.
    static func randomBytes(_ count: Int) -> Data {
        var bytes = Data(count: count)
        let status = bytes.withUnsafeMutableBytes { buffer in
            guard let base = buffer.baseAddress else { return errSecSuccess }
            return SecRandomCopyBytes(kSecRandomDefault, buffer.count, base)
        }
        precondition(status == errSecSuccess, "The system's secure random generator failed")
        return bytes
    }

    /// HPKE base mode to `recipient`. With a MAC key, also HMAC-SHA256 over `info ‖ enc ‖ ciphertext`, which `open`
    /// checks before it touches HPKE.
    static func seal(_ plaintext: Data, to recipient: XWingMLKEM768X25519.PublicKey, info: Data,
                     macKey: SymmetricKey?) throws -> HPKESealed {
        var sender = try HPKE.Sender(recipientKey: recipient, ciphersuite: hpkeSuite, info: info)
        // CryptoKit hands back slices (the ciphertext starts at 12): re-based, so every index starts at 0.
        let ciphertext = Data(try sender.seal(plaintext))
        let enc = Data(sender.encapsulatedKey)
        let mac = macKey.map { Data(HMAC<SHA256>.authenticationCode(for: macInput(info, enc, ciphertext), using: $0)) }
        return HPKESealed(enc: enc, ciphertext: ciphertext, mac: mac)
    }

    /// Opens a seal made by `seal` with the same `info` and MAC key.
    /// - With a MAC key, the MAC is checked first (in constant time); a missing or wrong one is `.forged`, and HPKE is
    ///   never reached. Without one, a seal that carries a MAC isn't this format: `.malformed`.
    /// - HPKE's `authenticationFailure` (a wrong key, info or byte) is `.forged`; any other HPKE error is `.malformed`.
    static func open(_ sealed: HPKESealed, with key: XWingMLKEM768X25519.PrivateKey, info: Data,
                     macKey: SymmetricKey?) throws -> Data {
        if let macKey {
            guard let mac = sealed.mac,
                  HMAC<SHA256>.isValidAuthenticationCode(mac, authenticating: macInput(info, sealed.enc, sealed.ciphertext),
                                                         using: macKey)
            else { throw DeviceSyncError.forged }
        } else if sealed.mac != nil {
            throw DeviceSyncError.malformed
        }
        do {
            var recipient = try HPKE.Recipient(privateKey: key, ciphersuite: hpkeSuite, info: info,
                                               encapsulatedKey: sealed.enc)
            return Data(try recipient.open(sealed.ciphertext))
        } catch CryptoKitError.authenticationFailure {
            throw DeviceSyncError.forged
        } catch {
            throw DeviceSyncError.malformed
        }
    }

    private static func macInput(_ info: Data, _ enc: Data, _ ciphertext: Data) -> Data {
        var input = Data(info)
        input.append(enc)
        input.append(ciphertext)
        return input
    }
}

/// An HPKE seal: the encapsulated key (1120 bytes with X-Wing), the ciphertext, and, when sealed with a MAC key, the
/// 32-byte HMAC-SHA256 over `info ‖ enc ‖ ciphertext` (nil without one). Holds nothing secret.
public struct HPKESealed: Equatable, Sendable {
    public var enc: Data
    public var ciphertext: Data
    public var mac: Data?
}
