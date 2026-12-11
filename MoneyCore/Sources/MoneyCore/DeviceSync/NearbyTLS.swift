import CryptoKit
import Foundation
import Network
import Security

/// How Nearby connections are made: TLS keyed with a pre-shared key (ECDHE-PSK), so only a device holding the key
/// completes the handshake, and each session has its own ephemeral keys (forward secrecy). A session is keyed with the
/// group's keys for its epoch (`parameters(_ keys:)`), a join with its code's secret. Every byte is encrypted and
/// authenticated; anything else is dropped.
public enum NearbyTLS {
    public static let serviceType = "_finsync._tcp"

    /// The PSK identity of every join connection. The key, not the identity, tells one join from another.
    public static let joinIdentity = Data("finsync-join-v2".utf8)

    /// TLS 1.2 with `TLS_ECDHE_PSK_WITH_CHACHA20_POLY1305_SHA256` only, keyed with `psk` exactly as given (no further
    /// HKDF) under `identity`: each session's keys come from a fresh ephemeral key exchange, authenticated by the PSK,
    /// so a recorded session stays unreadable even if the key leaks later. Resumption and tickets are off, so every
    /// connection proves it holds the current key. Peer-to-peer Wi-Fi is allowed, so no router is needed. A session
    /// passes the group's keys (`parameters(_ keys:)`); a join passes `derive(secret, .joinTLS)` and `joinIdentity`.
    public static func parameters(psk: SymmetricKey, identity: Data) -> NWParameters {
        let tlsOptions = NWProtocolTLS.Options()
        let security = tlsOptions.securityProtocolOptions
        let key = psk.withUnsafeBytes { DispatchData(bytes: $0) }
        sec_protocol_options_add_pre_shared_key(security, key as __DispatchData,
                                                dispatchData(identity) as __DispatchData)
        // 0xCCAC isn't in tls_ciphersuite_t's named cases, so build it from its value.
        if let suite = tls_ciphersuite_t(rawValue: UInt16(TLS_ECDHE_PSK_WITH_CHACHA20_POLY1305_SHA256)) {
            sec_protocol_options_append_tls_ciphersuite(security, suite)
        }
        // PSK cipher suites are TLS 1.2 suites.
        sec_protocol_options_set_min_tls_protocol_version(security, .TLSv12)
        sec_protocol_options_set_tls_resumption_enabled(security, false)
        sec_protocol_options_set_tls_tickets_enabled(security, false)

        let tcpOptions = NWProtocolTCP.Options()
        let parameters = NWParameters(tls: tlsOptions, tcp: tcpOptions)
        parameters.includePeerToPeer = true
        return parameters
    }

    /// TLS_ECDHE_PSK_WITH_CHACHA20_POLY1305_SHA256, the only suite a Nearby session may use.
    static let forwardSecretSuite = UInt16(TLS_ECDHE_PSK_WITH_CHACHA20_POLY1305_SHA256)

    /// Once a PSK is set, Network.framework also keeps the plain PSK suites (no forward secrecy) enabled, and
    /// `append_tls_ciphersuite` can't remove them. Both ends prefer the ECDHE suite and a third party can't change that
    /// (TLS 1.2's Finished messages are keyed with the PSK), but a peer holding the key could still pick a plain suite.
    /// So each side checks the negotiated suite right after the handshake, before sending or reading a byte, and drops
    /// anything else.
    static func requireForwardSecrecy(_ connection: NWConnection) throws {
        guard let tls = connection.metadata(definition: NWProtocolTLS.definition) as? NWProtocolTLS.Metadata,
              sec_protocol_metadata_get_negotiated_tls_ciphersuite(tls.securityProtocolMetadata).rawValue
                == forwardSecretSuite
        else { throw DeviceSyncError.connectionFailed }
    }

    /// The label of the keying material each Nearby session exports (RFC 5705), for the post-quantum inner layer.
    static let exporterLabel = "EXPORTER-finsync-v2-nearby"
    static let exporterByteCount = 32

    /// 32 bytes of keying material exported from this connection's TLS session under `exporterLabel`, with no
    /// context: both ends of one session get the same bytes, and every session its own. Nil if the connection has no
    /// TLS session (yet) or the export fails. Secret to the session, like a key: never logged or turned into text.
    static func exporter(_ c: NWConnection) -> Data? {
        guard let tls = c.metadata(definition: NWProtocolTLS.definition) as? NWProtocolTLS.Metadata else { return nil }
        let metadata = tls.securityProtocolMetadata
        let label = exporterLabel
        let secret = label.withCString { cLabel in
            sec_protocol_metadata_create_secret(metadata, label.utf8.count, cLabel, exporterByteCount)
        }
        guard let secret else { return nil }
        let bytes = Data(secret as DispatchData)
        return bytes.count == exporterByteCount ? bytes : nil
    }

    /// The `_finsync._tcp` Bonjour service called `serviceName`, such as a join code's one-time service.
    public static func endpoint(serviceName: String) -> NWEndpoint {
        .service(name: serviceName, type: serviceType, domain: "local.", interface: nil)
    }

    private static func dispatchData(_ data: Data) -> DispatchData {
        data.withUnsafeBytes { DispatchData(bytes: $0) }
    }
}
