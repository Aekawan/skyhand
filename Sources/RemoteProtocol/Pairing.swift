import CryptoKit
import Foundation

// Device pairing and the authenticated handshake (protocol v3).
//
// Every device (each Mac host, each iPhone/iPad, each test viewer) has a long-term Ed25519 key.
// Pairing: the host shows a QR code / link carrying a one-time 128-bit pairing code and its key
// fingerprint. The client proves it knows the code, the host proves it knows the code too
// (so a client can't be fooled by a look-alike host), and each side stores the other's public key.
// The code itself never crosses the network — only HMACs bound to the handshake transcript.
//
// Every connection (paired or pairing):
//   client → host  hello      { deviceKey, ephemeralKey, nonce, pairing? }
//   host → client  challenge  { hostKey, ephemeralKey, nonce, sig_host(transcript), pairingProof? }
//   client → host  auth       { sig_device(transcript), pairingProof? }
//   host → client  streamConfig (only after the device is verified)
// Both sides then derive session keys from an X25519 exchange of the ephemeral keys
// (forward secrecy), salted with the transcript hash.

public enum PairingConstants {
    public static let urlScheme = "skyhand"
    /// Links made before the rename (a QR code already printed or saved) are still read.
    public static let oldURLScheme = "macremote"
    public static let codeLength = 16
}

/// base64url without padding (safe in URLs and QR codes).
public enum Base64URL {
    public static func encode(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    public static func decode(_ string: String) -> Data? {
        var s = string.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while s.count % 4 != 0 { s += "=" }
        return Data(base64Encoded: s)
    }
}

/// A long-term signing identity. The private key never leaves the device that created it.
public struct DeviceIdentity: Sendable {
    public let privateKey: Curve25519.Signing.PrivateKey

    public init(privateKey: Curve25519.Signing.PrivateKey) { self.privateKey = privateKey }
    public init(rawRepresentation: Data) throws {
        privateKey = try Curve25519.Signing.PrivateKey(rawRepresentation: rawRepresentation)
    }
    public static func generate() -> DeviceIdentity { DeviceIdentity(privateKey: .init()) }

    public var rawRepresentation: Data { privateKey.rawRepresentation }
    public var publicKey: Data { privateKey.publicKey.rawRepresentation }
    public var fingerprint: String { KeyFingerprint.of(publicKey) }
}

public enum KeyFingerprint {
    /// Short, human-comparable fingerprint: first 8 bytes of SHA-256, e.g. "3F2A-91C0-…".
    public static func of(_ publicKey: Data) -> String {
        let hex = SHA256.hash(data: publicKey).prefix(8).map { String(format: "%02X", $0) }.joined()
        return stride(from: 0, to: hex.count, by: 4).map { i in
            let a = hex.index(hex.startIndex, offsetBy: i)
            return String(hex[a..<hex.index(a, offsetBy: 4)])
        }.joined(separator: "-")
    }
}

/// What the host's QR code / link carries.
public struct PairingInvite: Equatable, Sendable {
    public var hostName: String
    /// Addresses to try, best first (Tailscale before LAN).
    public var addresses: [String]
    public var port: UInt16
    public var code: Data
    public var hostFingerprint: String
    /// The Mac's own relay; nil: the one the app comes with. An app from before this passes over it.
    public var relay: RelayServer?

    public init(hostName: String, addresses: [String], port: UInt16, code: Data, hostFingerprint: String, relay: RelayServer? = nil) {
        self.hostName = hostName
        self.addresses = addresses
        self.port = port
        self.code = code
        self.hostFingerprint = hostFingerprint
        self.relay = relay
    }

    /// Public identifier of a code (truncated hash), so the host knows which code a client claims.
    public static func codeID(_ code: Data) -> String {
        Base64URL.encode(Data(SHA256.hash(data: Data("MacRemote code id".utf8) + code).prefix(8)))
    }

    public static func newCode() -> Data {
        var bytes = [UInt8](repeating: 0, count: PairingConstants.codeLength)
        for i in bytes.indices { bytes[i] = UInt8.random(in: 0...255) }
        return Data(bytes)
    }

    /// skyhand://pair?n=<name>&a=<addr,addr>&p=<port>&c=<code>&f=<fingerprint>[&r=<own relay>]
    public var url: URL {
        var c = URLComponents()
        c.scheme = PairingConstants.urlScheme
        c.host = "pair"
        c.queryItems = [
            URLQueryItem(name: "n", value: hostName),
            URLQueryItem(name: "a", value: addresses.joined(separator: ",")),
            URLQueryItem(name: "p", value: String(port)),
            URLQueryItem(name: "c", value: Base64URL.encode(code)),
            URLQueryItem(name: "f", value: hostFingerprint),
        ]
        if let relay { c.queryItems?.append(URLQueryItem(name: "r", value: relay.text)) }
        return c.url!
    }

    public init?(url: URL) {
        guard let c = URLComponents(url: url, resolvingAgainstBaseURL: false),
              [PairingConstants.urlScheme, PairingConstants.oldURLScheme].contains(c.scheme ?? ""), c.host == "pair" else { return nil }
        func item(_ n: String) -> String? { c.queryItems?.first { $0.name == n }?.value }
        guard let addrs = item("a")?.split(separator: ",").map(String.init), !addrs.isEmpty,
              let port = item("p").flatMap(UInt16.init),
              let code = item("c").flatMap(Base64URL.decode), code.count == PairingConstants.codeLength,
              let fp = item("f") else { return nil }
        self.init(hostName: item("n") ?? "Mac", addresses: addrs, port: port, code: code, hostFingerprint: fp,
                  relay: item("r").flatMap(RelayServer.init(own:)))
    }

    public init?(string: String) {
        guard let url = URL(string: string.trimmingCharacters(in: .whitespacesAndNewlines)) else { return nil }
        self.init(url: url)
    }
}

// MARK: - Handshake messages

public struct Hello: Codable, Sendable, Equatable {
    public var version: Int
    public var clientName: String
    /// Requested video/input transport (nil = tcp).
    public var transport: Transport?
    /// Long-term Ed25519 public key of the device (base64url).
    public var deviceKey: String
    /// Ephemeral X25519 public key for this connection (base64url).
    public var ephemeralKey: String
    public var nonce: String
    /// Set when pairing: identifies which pairing code the client holds (a hash, not the code).
    public var pairingCodeID: String?
    /// No video: the phone only wants to send or fetch something (e.g. answer a notification in the background).
    public var servicesOnly: Bool?
    /// No video until the phone asks for it: it opened the agent chats from its home screen. The Mac's display is left
    /// as it is. A Mac from before this sends video at once.
    public var screenLater: Bool?

    public var pairing: Bool { pairingCodeID != nil }

    public init(version: Int = RemoteProtocolConstants.version, clientName: String, transport: Transport?,
                deviceKey: String, ephemeralKey: String, nonce: String, pairingCodeID: String?) {
        self.version = version
        self.clientName = clientName
        self.transport = transport
        self.deviceKey = deviceKey
        self.ephemeralKey = ephemeralKey
        self.nonce = nonce
        self.pairingCodeID = pairingCodeID
    }
}

public struct Challenge: Codable, Sendable, Equatable {
    public var hostName: String
    public var hostKey: String
    public var ephemeralKey: String
    public var nonce: String
    public var signature: String
    /// HMAC(code, "host" ‖ transcript) when the client is pairing.
    public var pairingProof: String?
    /// Pairing through iCloud (ICloudPairing.swift): someone at the Mac has to allow this device before
    /// the session starts, so the client waits instead of timing out. Advice only, not part of the transcript.
    public var needsApproval: Bool?

    public init(hostName: String, hostKey: String, ephemeralKey: String, nonce: String, signature: String,
                pairingProof: String?) {
        self.hostName = hostName
        self.hostKey = hostKey
        self.ephemeralKey = ephemeralKey
        self.nonce = nonce
        self.signature = signature
        self.pairingProof = pairingProof
    }
}

public struct AuthResponse: Codable, Sendable, Equatable {
    public var signature: String
    /// HMAC(code, "client" ‖ transcript) when pairing.
    public var pairingProof: String?

    public init(signature: String, pairingProof: String?) {
        self.signature = signature
        self.pairingProof = pairingProof
    }
}

public enum HandshakeError: Error, Equatable, CustomStringConvertible {
    case malformed(String)
    case badSignature
    case hostKeyMismatch
    case wrongPairingCode
    case notPaired

    public var description: String {
        switch self {
        case .malformed(let what): return "malformed handshake (\(what))"
        case .badSignature: return "signature check failed"
        case .hostKeyMismatch: return "host key changed — this is not the Mac you paired with (pair again if you reinstalled it)"
        case .wrongPairingCode: return "pairing code is wrong or expired"
        case .notPaired: return "not paired"
        }
    }
}

/// Keys both sides derive once the handshake succeeds.
public struct SessionKeys: Sendable {
    /// Identifies the client's UDP datagrams (never sent in the clear).
    public let udpSessionID: SessionID
    /// Authenticates client → host UDP datagrams.
    public let udpMACKey: SymmetricKey
    /// For sealing secrets (e.g. an unlock password) inside the control channel.
    public let sealKey: SymmetricKey
    /// Per-direction transport keys (see SecureChannel.swift).
    let tcpC2H, tcpH2C, udpC2H, udpH2C: SymmetricKey

    init(shared: SharedSecret, transcript: Data) {
        func derive(_ label: String, _ n: Int) -> SymmetricKey {
            shared.hkdfDerivedSymmetricKey(using: SHA256.self, salt: transcript,
                                           sharedInfo: Data("MacRemote v3 \(label)".utf8), outputByteCount: n)
        }
        let idKey = derive("udp session id", UDPConstants.sessionIDLength)
        udpSessionID = SessionID(bytes: idKey.withUnsafeBytes { Data($0) })!
        udpMACKey = derive("udp mac", 32)
        sealKey = derive("seal", 32)
        tcpC2H = derive("tcp client to host", 32)
        tcpH2C = derive("tcp host to client", 32)
        udpC2H = derive("udp client to host", 32)
        udpH2C = derive("udp host to client", 32)
    }

    /// ChaCha20-Poly1305; the associated data binds the payload to its purpose.
    public func seal(_ plaintext: Data, purpose: String) throws -> Data {
        try ChaChaPoly.seal(plaintext, using: sealKey, authenticating: Data(purpose.utf8)).combined
    }

    public func open(_ sealed: Data, purpose: String) throws -> Data {
        try ChaChaPoly.open(ChaChaPoly.SealedBox(combined: sealed), using: sealKey, authenticating: Data(purpose.utf8))
    }
}

enum Transcript {
    static func hash(hello: Hello, hostName: String, hostKey: Data, hostEphemeral: Data, hostNonce: Data) -> Data {
        var h = SHA256()
        func field(_ d: Data) {
            var len = UInt32(d.count).bigEndian
            h.update(data: Data(bytes: &len, count: 4))
            h.update(data: d)
        }
        field(Data("MacRemote handshake v3".utf8))
        field(Data(String(hello.version).utf8))
        field(Data(hello.clientName.utf8))
        field(Data((hello.transport?.rawValue ?? "tcp").utf8))
        field(Data(hello.deviceKey.utf8))
        field(Data(hello.ephemeralKey.utf8))
        field(Data(hello.nonce.utf8))
        field(Data((hello.pairingCodeID ?? "").utf8))
        field(Data(hostName.utf8))
        field(hostKey)
        field(hostEphemeral)
        field(hostNonce)
        return Data(h.finalize())
    }

    static func proof(code: Data, role: String, transcript: Data) -> Data {
        Data(HMAC<SHA256>.authenticationCode(for: Data(role.utf8) + transcript, using: SymmetricKey(data: code)))
    }
}

private func randomNonce() -> Data {
    Data((0..<16).map { _ in UInt8.random(in: 0...255) })
}

private func decodeKey(_ s: String, _ what: String) throws -> Data {
    guard let d = Base64URL.decode(s), d.count == 32 else { throw HandshakeError.malformed(what) }
    return d
}

/// Client side of one handshake.
public final class ClientHandshake: @unchecked Sendable {
    public struct Result: Sendable {
        public let keys: SessionKeys
        public let hostKey: Data
        public let hostName: String
        /// True when this handshake paired the device (the caller should remember `hostKey`).
        public let paired: Bool
    }

    private let identity: DeviceIdentity
    private let pinnedHostKey: Data?
    private let pairingCode: Data?
    private let expectedFingerprint: String?
    private let ephemeral = Curve25519.KeyAgreement.PrivateKey()
    public private(set) var hello: Hello!

    /// `pinnedHostKey`: the host key saved at pairing time (required unless pairing).
    /// `pairingCode` + `expectedFingerprint`: from a PairingInvite.
    public init(identity: DeviceIdentity, pinnedHostKey: Data?, pairingCode: Data?, expectedFingerprint: String?) {
        self.identity = identity
        self.pinnedHostKey = pinnedHostKey
        self.pairingCode = pairingCode
        self.expectedFingerprint = expectedFingerprint
    }

    public func makeHello(clientName: String, transport: Transport, servicesOnly: Bool = false, screenLater: Bool = false,
                          version: Int = RemoteProtocolConstants.version) -> Hello {
        var h = Hello(version: version, clientName: clientName, transport: transport,
                      deviceKey: Base64URL.encode(identity.publicKey),
                      ephemeralKey: Base64URL.encode(ephemeral.publicKey.rawRepresentation),
                      nonce: Base64URL.encode(randomNonce()),
                      pairingCodeID: pairingCode.map(PairingInvite.codeID))
        if servicesOnly { h.servicesOnly = true }
        if screenLater { h.screenLater = true }
        hello = h
        return h
    }

    public func respond(to c: Challenge) throws -> (AuthResponse, Result) {
        let hostKey = try decodeKey(c.hostKey, "host key")
        let hostEph = try decodeKey(c.ephemeralKey, "host ephemeral key")
        guard let nonce = Base64URL.decode(c.nonce), nonce.count == 16 else { throw HandshakeError.malformed("nonce") }
        let transcript = Transcript.hash(hello: hello, hostName: c.hostName, hostKey: hostKey,
                                         hostEphemeral: hostEph, hostNonce: nonce)
        guard let sig = Base64URL.decode(c.signature),
              try Curve25519.Signing.PublicKey(rawRepresentation: hostKey).isValidSignature(sig, for: transcript)
        else { throw HandshakeError.badSignature }

        var proof: String?
        if let code = pairingCode {
            // The host must prove it knows the code too, and its key must match the QR's fingerprint.
            guard let p = c.pairingProof.flatMap(Base64URL.decode),
                  constantTimeEqual(p, Transcript.proof(code: code, role: "host", transcript: transcript))
            else { throw HandshakeError.wrongPairingCode }
            if let fp = expectedFingerprint, fp != KeyFingerprint.of(hostKey) { throw HandshakeError.hostKeyMismatch }
            proof = Base64URL.encode(Transcript.proof(code: code, role: "client", transcript: transcript))
        } else {
            guard let pinned = pinnedHostKey else { throw HandshakeError.notPaired }
            guard pinned == hostKey else { throw HandshakeError.hostKeyMismatch }
        }

        let mySig = try identity.privateKey.signature(for: transcript)
        let shared = try ephemeral.sharedSecretFromKeyAgreement(
            with: Curve25519.KeyAgreement.PublicKey(rawRepresentation: hostEph))
        let result = Result(keys: SessionKeys(shared: shared, transcript: transcript), hostKey: hostKey,
                            hostName: c.hostName, paired: pairingCode != nil)
        return (AuthResponse(signature: Base64URL.encode(mySig), pairingProof: proof), result)
    }
}

/// Host side of one handshake.
public final class HostHandshake: @unchecked Sendable {
    public struct Result: Sendable {
        public let keys: SessionKeys
        public let deviceKey: Data
        public let deviceName: String
        /// The pairing code this device used, when it paired in this handshake.
        public let usedPairingCode: Data?
    }

    private let identity: DeviceIdentity
    private let hostName: String
    private let ephemeral = Curve25519.KeyAgreement.PrivateKey()
    private var hello: Hello?
    private var transcript = Data()
    private var deviceKey = Data()
    private var clientEphemeral = Data()
    private var pairingCode: Data?

    public init(identity: DeviceIdentity, hostName: String) {
        self.identity = identity
        self.hostName = hostName
    }

    /// `activeCodes`: pairing codes currently accepted (only consulted when the client is pairing).
    public func challenge(for hello: Hello, activeCodes: [Data]) throws -> Challenge {
        deviceKey = try decodeKey(hello.deviceKey, "device key")
        clientEphemeral = try decodeKey(hello.ephemeralKey, "ephemeral key")
        guard let n = Base64URL.decode(hello.nonce), n.count == 16 else { throw HandshakeError.malformed("nonce") }
        self.hello = hello
        let nonce = randomNonce()
        let eph = ephemeral.publicKey.rawRepresentation
        transcript = Transcript.hash(hello: hello, hostName: hostName, hostKey: identity.publicKey,
                                     hostEphemeral: eph, hostNonce: nonce)
        let sig = try identity.privateKey.signature(for: transcript)
        var proof: String?
        if let id = hello.pairingCodeID {
            // Proves the host knows the code the client holds.
            guard let code = activeCodes.first(where: { PairingInvite.codeID($0) == id }) else {
                throw HandshakeError.wrongPairingCode
            }
            pairingCode = code
            proof = Base64URL.encode(Transcript.proof(code: code, role: "host", transcript: transcript))
        }
        return Challenge(hostName: hostName, hostKey: Base64URL.encode(identity.publicKey),
                         ephemeralKey: Base64URL.encode(eph), nonce: Base64URL.encode(nonce),
                         signature: Base64URL.encode(sig), pairingProof: proof)
    }

    /// `isPaired`: whether a device key is already trusted.
    public func verify(_ auth: AuthResponse, isPaired: (Data) -> Bool) throws -> Result {
        guard let hello else { throw HandshakeError.malformed("auth before hello") }
        guard let sig = Base64URL.decode(auth.signature),
              try Curve25519.Signing.PublicKey(rawRepresentation: deviceKey).isValidSignature(sig, for: transcript)
        else { throw HandshakeError.badSignature }

        var used: Data?
        if hello.pairing {
            guard let code = pairingCode, let p = auth.pairingProof.flatMap(Base64URL.decode),
                  constantTimeEqual(p, Transcript.proof(code: code, role: "client", transcript: transcript))
            else { throw HandshakeError.wrongPairingCode }
            used = code
        } else if !isPaired(deviceKey) {
            throw HandshakeError.notPaired
        }
        let shared = try ephemeral.sharedSecretFromKeyAgreement(
            with: Curve25519.KeyAgreement.PublicKey(rawRepresentation: clientEphemeral))
        return Result(keys: SessionKeys(shared: shared, transcript: transcript), deviceKey: deviceKey,
                      deviceName: hello.clientName, usedPairingCode: used)
    }
}
