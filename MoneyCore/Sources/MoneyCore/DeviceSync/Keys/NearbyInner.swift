import CryptoKit
import Foundation
import Synchronization

/// Nearby's post-quantum inner layer (design §7), inside the TLS of a session keyed by the group. Network.framework can
/// key TLS with a pre-shared key only in TLS 1.2, whose ECDHE isn't post-quantum, so right after the handshake:
/// 1. the listener sends an offer: a fresh X-Wing public key, made for this connection alone and never stored;
/// 2. the connector encapsulates to it (HPKE base mode, X-Wing) and replies with the encapsulation and an HMAC-SHA256
///    under the epoch's `innerKey`, which the listener checks before it decapsulates anything;
/// 3. both export one key per direction from the HPKE context, and every later frame is sealed (`NearbyInnerChannel`).
///
/// CryptoKit has no HPKE PSK mode for X-Wing, so the MAC under `innerKey` stands in for one: only a member of this
/// epoch can make a reply the listener accepts. The HPKE `info` binds this TLS session (its exporter), both device IDs
/// and the epoch, so a reply can't be moved to another session, between other devices or into another epoch.
///
/// Layouts, big-endian and exact, version byte 2:
/// - offer: `02` ‖ listener deviceID[16] ‖ X-Wing public key[1216];
/// - reply: `02` ‖ connector deviceID[16] ‖ enc[1120] ‖ HMAC-SHA256(innerKey, info ‖ listener public key ‖ enc)[32];
/// - info: TLS exporter[32] ‖ listener deviceID[16] ‖ connector deviceID[16] ‖ epoch u32.
public enum NearbyInner {
    /// What a sealed frame carries.
    public enum Kind {
        public static let hello: UInt8 = 1
        public static let bundle: UInt8 = 2
        public static let epochRecord: UInt8 = 3
    }

    static let publicKeyBytes = 1216
    static let encBytes = 1120
    static let macBytes = 32
    static let offerBytes = 1 + SyncDeviceID.byteCount + publicKeyBytes
    /// The most read before the version is known: a newer layout may be longer.
    static let maxReadBytes = 64 * 1024
    static let replyBytes = 1 + SyncDeviceID.byteCount + encBytes + macBytes
    /// The largest body one frame can carry: the frame cap less the kind byte and the tag.
    static let maxBodyBytes = NearbyFrame.maxPayloadBytes - NearbyInnerChannel.overhead

    /// The HPKE export contexts: the connector's direction, and the listener's.
    static let connectorToListener = Data("c2s".utf8)
    static let listenerToConnector = Data("s2c".utf8)
    static let directionKeyBytes = 32

    /// The listener's half: a fresh X-Wing key pair for one connection, and the offer that carries its public key. An
    /// offer is accepted at most once. Prints as "‹redacted›".
    public struct Offer {
        private let keyPair: XWingMLKEM768X25519.PrivateKey
        private let listenerPublicKey: Data
        private let me: SyncDeviceID
        /// Set once a reply got past the MAC: the key pair has decapsulated, and decapsulates nothing else.
        private let spent = Spent()

        /// A new key pair, never stored: it lives as long as this offer.
        public init(me: SyncDeviceID) throws {
            keyPair = try XWingMLKEM768X25519.PrivateKey.generate()
            listenerPublicKey = Data(keyPair.publicKey.rawRepresentation)
            precondition(listenerPublicKey.count == NearbyInner.publicKeyBytes, "An X-Wing public key of another size")
            self.me = me
        }

        /// `02` ‖ this device's ID ‖ the public key: 1233 bytes.
        public var message: Data {
            var w = SyncWireWriter()
            w.u8(SyncCrypto.formatVersion)
            w.fixed(me.bytes, count: SyncDeviceID.byteCount)
            w.fixed(listenerPublicKey, count: NearbyInner.publicKeyBytes)
            return w.data
        }

        /// Checks the connector's reply and keys the channel, in this order:
        /// 1. the layout: a first byte other than 2 is `.unsupportedVersion`, anything else off it (or an exporter that
        ///    isn't 32 bytes) `.malformed`;
        /// 2. the connector isn't this device: else `.forged`;
        /// 3. the MAC under `keys.innerKey`, in constant time, over info ‖ this offer's public key ‖ enc: else
        ///    `.forged`, and nothing was decapsulated, so the offer can still take the right reply;
        /// 4. this offer wasn't spent by an earlier reply, then HPKE: else `.forged`.
        public func accept(_ reply: Data, keys: NearbySessionKeys, exporter: Data) throws -> NearbyInnerChannel {
            guard exporter.count == NearbyTLS.exporterByteCount else { throw DeviceSyncError.malformed }
            let (connector, enc, mac) = try NearbyInner.parseReply(reply)
            guard connector != me else { throw DeviceSyncError.forged }
            let info = NearbyInner.info(exporter: exporter, listener: me, connector: connector, epoch: keys.epoch)
            let covered = NearbyInner.macInput(info, listenerPublicKey, enc)
            guard HMAC<SHA256>.isValidAuthenticationCode(mac, authenticating: covered, using: keys.innerKey) else {
                throw DeviceSyncError.forged
            }
            guard spent.take() else { throw DeviceSyncError.forged }
            do {
                let recipient = try HPKE.Recipient(privateKey: keyPair, ciphersuite: SyncCrypto.hpkeSuite, info: info,
                                                   encapsulatedKey: enc)
                let opening = try recipient.exportSecret(context: NearbyInner.connectorToListener,
                                                         outputByteCount: NearbyInner.directionKeyBytes)
                let sealing = try recipient.exportSecret(context: NearbyInner.listenerToConnector,
                                                         outputByteCount: NearbyInner.directionKeyBytes)
                return NearbyInnerChannel(peer: connector, sealKey: sealing, openKey: opening)
            } catch {
                throw DeviceSyncError.forged
            }
        }
    }

    /// The connector's half: reads the listener's offer, encapsulates to its key, and returns the reply to send and the
    /// keyed channel. An offer off its layout is `.unsupportedVersion` (another first byte) or `.malformed` (anything
    /// else, a public key X-Wing won't take, or an exporter that isn't 32 bytes); one naming this device is `.forged`.
    public static func connect(offer: Data, me: SyncDeviceID, keys: NearbySessionKeys,
                               exporter: Data) throws -> (reply: Data, channel: NearbyInnerChannel) {
        guard exporter.count == NearbyTLS.exporterByteCount else { throw DeviceSyncError.malformed }
        let (listener, listenerPublicKey) = try parseOffer(offer)
        guard listener != me else { throw DeviceSyncError.forged }
        let recipientKey: XWingMLKEM768X25519.PublicKey
        do {
            recipientKey = try XWingMLKEM768X25519.PublicKey(rawRepresentation: listenerPublicKey)
        } catch {
            throw DeviceSyncError.malformed
        }
        let info = info(exporter: exporter, listener: listener, connector: me, epoch: keys.epoch)
        let enc: Data, sealing: SymmetricKey, opening: SymmetricKey
        do {
            let sender = try HPKE.Sender(recipientKey: recipientKey, ciphersuite: SyncCrypto.hpkeSuite, info: info)
            enc = Data(sender.encapsulatedKey)
            sealing = try sender.exportSecret(context: connectorToListener, outputByteCount: directionKeyBytes)
            opening = try sender.exportSecret(context: listenerToConnector, outputByteCount: directionKeyBytes)
        } catch {
            throw DeviceSyncError.malformed
        }
        let covered = macInput(info, listenerPublicKey, enc)
        let mac = Data(HMAC<SHA256>.authenticationCode(for: covered, using: keys.innerKey))

        var w = SyncWireWriter()
        w.u8(SyncCrypto.formatVersion)
        w.fixed(me.bytes, count: SyncDeviceID.byteCount)
        w.fixed(enc, count: encBytes)
        w.fixed(mac, count: macBytes)
        return (w.data, NearbyInnerChannel(peer: listener, sealKey: sealing, openKey: opening))
    }

    /// The HPKE `info`: exporter[32] ‖ listener ID[16] ‖ connector ID[16] ‖ epoch u32, 68 bytes. An exporter of another
    /// length is a programming error.
    public static func info(exporter: Data, listener: SyncDeviceID, connector: SyncDeviceID, epoch: UInt32) -> Data {
        var w = SyncWireWriter()
        w.fixed(exporter, count: NearbyTLS.exporterByteCount)
        w.fixed(listener.bytes, count: SyncDeviceID.byteCount)
        w.fixed(connector.bytes, count: SyncDeviceID.byteCount)
        w.u32(epoch)
        return w.data
    }

    // MARK: Parsing

    /// A first byte other than 2 is `.unsupportedVersion`, whatever follows (so a longer newer layout says so); nothing
    /// at all, or over 64 KiB, is `.malformed`.
    private static func checkVersion(_ data: Data) throws {
        guard data.count <= maxReadBytes else { throw DeviceSyncError.malformed }
        guard let version = data.first else { throw DeviceSyncError.malformed }
        guard version == SyncCrypto.formatVersion else { throw DeviceSyncError.unsupportedVersion(Int(version)) }
    }

    private static func parseOffer(_ data: Data) throws -> (listener: SyncDeviceID, publicKey: Data) {
        try checkVersion(data)
        var r = try SyncWireReader(data, maxBytes: offerBytes)
        _ = try r.u8()
        let listener = try SyncDeviceID(bytes: try r.fixed(count: SyncDeviceID.byteCount))
        let publicKey = try r.fixed(count: publicKeyBytes)
        try r.finish()
        return (listener, publicKey)
    }

    private static func parseReply(_ data: Data) throws -> (connector: SyncDeviceID, enc: Data, mac: Data) {
        try checkVersion(data)
        var r = try SyncWireReader(data, maxBytes: replyBytes)
        _ = try r.u8()
        let connector = try SyncDeviceID(bytes: try r.fixed(count: SyncDeviceID.byteCount))
        let enc = try r.fixed(count: encBytes)
        let mac = try r.fixed(count: macBytes)
        try r.finish()
        return (connector, enc, mac)
    }

    /// What the reply's MAC covers: info ‖ the listener's public key ‖ enc.
    private static func macInput(_ info: Data, _ listenerPublicKey: Data, _ enc: Data) -> Data {
        var input = Data(info)
        input.append(listenerPublicKey)
        input.append(enc)
        return input
    }

    /// Whether an offer was spent, shared by its copies.
    private final class Spent: Sendable {
        private let taken = Mutex(false)

        /// True the first time only.
        func take() -> Bool {
            taken.withLock { taken in
                defer { taken = true }
                return !taken
            }
        }
    }
}

/// One connection's sealed frames after the inner layer: AES-256-GCM under one key per direction, exported from the
/// HPKE context. A frame is kind u8 ‖ ciphertext ‖ tag[16], sealed under the nonce `00000000` ‖ counter u64 with the
/// kind byte as its only associated data. Each direction counts from 0 on its own, and a frame opens only at exactly
/// the next count, so a repeat, a gap or a swap fails like any changed byte. Any failure, and reaching `UInt64.max`
/// either way, throws `.forged` and leaves the channel refusing everything after: the connection drops.
///
/// Prints as "‹redacted›". A copy carries the same counters: never seal on two copies, or nonces repeat.
public struct NearbyInnerChannel: Sendable {
    static let tagBytes = 16
    /// What sealing adds to a body: the kind byte and the tag.
    static let overhead = 1 + tagBytes

    /// The device ID the other end put in its offer or reply. Its hello must name the same device.
    public let peer: SyncDeviceID
    private let sealKey: SymmetricKey
    private let openKey: SymmetricKey
    private var sealCount: UInt64
    private var openCount: UInt64
    private var broken = false

    init(peer: SyncDeviceID, sealKey: SymmetricKey, openKey: SymmetricKey, sealCount: UInt64 = 0,
         openCount: UInt64 = 0) {
        self.peer = peer
        self.sealKey = sealKey
        self.openKey = openKey
        self.sealCount = sealCount
        self.openCount = openCount
    }

    /// `body` sealed as `kind` at the next count. At `UInt64.max`, or once the channel failed, `.forged`.
    public mutating func seal(kind: UInt8, _ body: Data) throws -> Data {
        guard !broken, sealCount < .max else { return try fail() }
        let box: AES.GCM.SealedBox
        do {
            box = try AES.GCM.seal(body, using: sealKey, nonce: try Self.nonce(sealCount), authenticating: Data([kind]))
        } catch {
            return try fail()
        }
        sealCount += 1
        var frame = Data(capacity: body.count + Self.overhead)
        frame.append(kind)
        frame.append(box.ciphertext)
        frame.append(box.tag)
        return frame
    }

    /// The next frame, opened: its kind and body. A frame that doesn't open at exactly the next count (or is shorter
    /// than a kind and a tag), a count at `UInt64.max`, or a channel that already failed is `.forged`.
    public mutating func open(_ frame: Data) throws -> (kind: UInt8, body: Data) {
        guard !broken, openCount < .max, frame.count >= Self.overhead else { return try fail() }
        let kind = frame[frame.startIndex]
        let tagStart = frame.endIndex - Self.tagBytes
        let body: Data
        do {
            let box = try AES.GCM.SealedBox(nonce: try Self.nonce(openCount),
                                            ciphertext: frame[(frame.startIndex + 1)..<tagStart],
                                            tag: frame[tagStart...])
            body = try AES.GCM.open(box, using: openKey, authenticating: Data([kind]))
        } catch {
            return try fail()
        }
        openCount += 1
        return (kind, Data(body))
    }

    /// Marks the channel failed for good, and throws.
    private mutating func fail<T>() throws -> T {
        broken = true
        throw DeviceSyncError.forged
    }

    /// `00000000` ‖ counter u64, big-endian.
    private static func nonce(_ counter: UInt64) throws -> AES.GCM.Nonce {
        var w = SyncWireWriter()
        w.u32(0)
        w.u64(counter)
        return try AES.GCM.Nonce(data: w.data)
    }
}

// MARK: Redaction

extension NearbyInner.Offer: CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    public var description: String { "‹redacted›" }
    public var debugDescription: String { "‹redacted›" }
    /// No children, so `dump` and debuggers that reflect show nothing of the key pair.
    public var customMirror: Mirror { Mirror(self, children: [:]) }
}

extension NearbyInnerChannel: CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    public var description: String { "‹redacted›" }
    public var debugDescription: String { "‹redacted›" }
    /// No children, so `dump` and debuggers that reflect show nothing of the keys.
    public var customMirror: Mirror { Mirror(self, children: [:]) }
}
