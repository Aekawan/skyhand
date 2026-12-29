import CryptoKit
import Foundation
import Network
import Security

/// TLS to the relay (L7). Everything inside is already end-to-end encrypted; TLS hides the relay
/// protocol itself (host ids, session ids) from the path. The relay's key is pinned: the app ships the
/// SHA-256 of its raw public key(s) (Info.plist `SkyhandRelayPins`, comma-separated base64), so no
/// certificate authority is involved.
///
/// The relay this build names (SkyhandRelay.defaultAddress, nextAddress) is TLS only, from the very first
/// connection: it is the relay the pins belong to. A person's own relay (RelayServer.isOwn) is TLS only as well,
/// checked against its own key or its certificate. Any other address (`--relay`, the relay file, a build without
/// pins) is spoken to plain until it has once answered in TLS with a pinned key, and TLS only after.
public enum RelayTLS {
    /// Tests only.
    nonisolated(unsafe) public static var pinOverride: [Data]?
    public static var pins: [Data] {
        if let pinOverride { return pinOverride }
        let raw = (Bundle.main.object(forInfoDictionaryKey: "SkyhandRelayPins") as? String) ?? ""
        return raw.split(separator: ",").compactMap { Data(base64Encoded: $0.trimmingCharacters(in: .whitespaces)) }
    }

    nonisolated(unsafe) private static let defaults = UserDefaults.standard
    private static func key(_ host: String, _ port: UInt16) -> String { "relayTLS.\(host.lowercased()):\(port)" }

    /// This relay has proven it speaks TLS with a pinned key.
    public static func confirmed(_ host: String, _ port: UInt16) -> Bool { defaults.bool(forKey: key(host, port)) }

    /// Tests only: stands in for the build's own relay addresses.
    nonisolated(unsafe) static var builtInOverride: [String]?

    /// Whether plain is never used with this relay: it is the build's own, or has spoken TLS before.
    public static func required(_ host: String, _ port: UInt16) -> Bool {
        guard !pins.isEmpty else { return false }
        return confirmed(host, port) || (builtInOverride ?? [SkyhandRelay.defaultAddress, SkyhandRelay.nextAddress]).contains {
            guard let (h, p) = SkyhandRelay.split($0) else { return false }
            return h.lowercased() == host.lowercased() && p == port
        }
    }

    nonisolated(unsafe) private static var probing: [String: Date] = [:]
    private static let lock = NSLock()

    /// Parameters for a TCP connection to the relay: pinned TLS when `required`, else plain (and
    /// then a TLS probe in the background, at most every 10 minutes).
    public static func parameters(host: String, port: UInt16) -> NWParameters {
        guard !pins.isEmpty else { return MessageConnection.tcpParameters() }
        if required(host, port) { return tlsParameters(host: host) }
        probe(host: host, port: port)
        return MessageConnection.tcpParameters()
    }

    public static func parameters(_ server: RelayServer) -> NWParameters {
        switch server.trust {
        case .build: parameters(host: server.host, port: server.port)
        case .key(let key): tlsParameters(host: server.host, pins: [key])
        case .certificate: tlsParameters(host: server.host, certificate: true)
        }
    }

    /// `certificate`: the system checks the relay's certificate and its name, in place of a pinned key.
    public static func tlsParameters(host: String, pins: [Data]? = nil, certificate: Bool = false) -> NWParameters {
        let pins = pins ?? Self.pins
        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = true
        tcp.enableKeepalive = true
        tcp.keepaliveIdle = 10
        tcp.keepaliveInterval = 5
        tcp.keepaliveCount = 3
        let tls = NWProtocolTLS.Options()
        let opts = tls.securityProtocolOptions
        sec_protocol_options_set_min_tls_protocol_version(opts, .TLSv13)
        sec_protocol_options_add_tls_application_protocol(opts, "skyhand-relay")
        sec_protocol_options_set_tls_server_name(opts, host)
        if !certificate {
            let pinned = Set(pins)
            sec_protocol_options_set_verify_block(opts, { _, trust, complete in
                complete(matches(sec_trust_copy_ref(trust).takeRetainedValue(), pins: pinned))
            }, DispatchQueue.global(qos: .userInitiated))
        }
        let params = NWParameters(tls: tls, tcp: tcp)
        params.serviceClass = .interactiveVideo
        return params
    }

    /// The leaf certificate's raw public key hashes to one of the pins (expiry and issuer don't matter).
    static func matches(_ trust: SecTrust, pins: Set<Data>) -> Bool {
        guard let chain = SecTrustCopyCertificateChain(trust) as? [SecCertificate], let leaf = chain.first,
              let key = SecCertificateCopyKey(leaf),
              let raw = SecKeyCopyExternalRepresentation(key, nil) as Data? else { return false }
        return pins.contains(Data(SHA256.hash(data: raw)))
    }

    private static func probe(host: String, port: UInt16) {
        let k = key(host, port)
        lock.lock()
        if let at = probing[k], Date().timeIntervalSince(at) < 600 { lock.unlock(); return }
        probing[k] = Date()
        lock.unlock()
        let q = DispatchQueue(label: "relay-tls-probe")
        let c = NWConnection(host: NWEndpoint.Host(host), port: NWEndpoint.Port(rawValue: port)!, using: tlsParameters(host: host))
        c.stateUpdateHandler = { state in
            switch state {
            case .ready:
                defaults.set(true, forKey: k)
                c.cancel()
            case .failed, .waiting:
                c.cancel()
            default: break
            }
        }
        c.start(queue: q)
        q.asyncAfter(deadline: .now() + 8) { c.cancel() }
    }
}

extension MessageConnection {
    /// To the relay, secured as RelayTLS says.
    public static func relay(_ server: RelayServer, queue: DispatchQueue) -> MessageConnection {
        let nw = NWConnection(host: NWEndpoint.Host(server.host), port: NWEndpoint.Port(rawValue: server.port)!,
                              using: RelayTLS.parameters(server))
        return MessageConnection(connection: nw, queue: queue)
    }
}
