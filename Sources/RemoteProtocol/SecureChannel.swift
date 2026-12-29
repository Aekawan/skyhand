import CryptoKit
import Foundation

// Everything after the handshake is encrypted and authenticated (ChaCha20-Poly1305) with keys that
// exist only for this session and only for one direction of one transport:
//
//   TCP:  every frame becomes  [0x1D][len][ciphertext+tag]  — the nonce is an implicit per-direction
//         counter (TCP is ordered), so a frame cannot be dropped, reordered, replayed or reflected
//         without the connection failing.
//   UDP:  every datagram becomes  [counter: u64][ciphertext+tag]  — the receiver keeps a sliding window
//         of counters it has accepted and drops anything older or already seen.
//
// Plaintext frames are refused once encryption is on.
//
// Keys move forward during a session (v5): every 65,536 TCP frames / 262,144 datagrams ("an epoch")
// each side replaces the key with HKDF(key) and forgets the old one. Someone who steals the keys from
// memory later cannot read what was sent in earlier epochs (forward secrecy inside a session; each
// session already starts from a fresh X25519 exchange). Counters never wrap: a direction stops at
// 2^60 messages, like WireGuard's REJECT_AFTER_MESSAGES.

/// Session keys for one side of the connection, split by direction and transport.
public struct ChannelKeys: Sendable {
    public let tcpSend: SymmetricKey
    public let tcpReceive: SymmetricKey
    public let udpSend: SymmetricKey
    public let udpReceive: SymmetricKey
}

extension SessionKeys {
    /// The keys for the host (`isHost`) or the client. Both sides derive the same four keys.
    public func channel(isHost: Bool) -> ChannelKeys {
        isHost
            ? ChannelKeys(tcpSend: tcpH2C, tcpReceive: tcpC2H, udpSend: udpH2C, udpReceive: udpC2H)
            : ChannelKeys(tcpSend: tcpC2H, tcpReceive: tcpH2C, udpSend: udpC2H, udpReceive: udpH2C)
    }
}

/// The one-way key schedule shared by both sides.
public enum KeyRatchet {
    public static let tcpEpoch: UInt64 = 1 << 16
    public static let udpEpoch: UInt64 = 1 << 18
    public static let rejectAfter: UInt64 = 1 << 60

    public static func next(_ key: SymmetricKey) -> SymmetricKey {
        HKDF<SHA256>.deriveKey(inputKeyMaterial: key, info: Data("kite ratchet v1".utf8), outputByteCount: 32)
    }
}

@inline(__always) func counterNonce(_ n: UInt64) -> ChaChaPoly.Nonce {
    var bytes = [UInt8](repeating: 0, count: 12)
    var be = n.bigEndian
    withUnsafeBytes(of: &be) { for i in 0..<8 { bytes[4 + i] = $0[i] } }
    return try! ChaChaPoly.Nonce(data: bytes)
}

/// One direction of the TCP stream. Not thread-safe: use from the connection's queue.
public struct StreamCipher {
    private var key: SymmetricKey
    private var counter: UInt64 = 0

    public init(key: SymmetricKey) { self.key = key }
    init(key: SymmetricKey, counter: UInt64) { self.key = key; self.counter = counter }   // tests

    /// Start of a new epoch: step the key (TCP is ordered, so both sides step at the same frame).
    private mutating func step() throws {
        guard counter < KeyRatchet.rejectAfter else { throw ProtocolError.invalid("session too long: reconnect") }
        if counter > 0, counter % KeyRatchet.tcpEpoch == 0 { key = KeyRatchet.next(key) }
    }

    public mutating func seal(_ plaintext: Data) throws -> Data {
        try step()
        let box = try ChaChaPoly.seal(plaintext, using: key, nonce: counterNonce(counter))
        counter += 1
        var out = Data(box.ciphertext)
        out.append(box.tag)
        return out
    }

    public mutating func open(_ data: Data) throws -> Data {
        guard data.count >= 16 else { throw ProtocolError.truncated("encrypted frame") }
        try step()
        let box = try ChaChaPoly.SealedBox(nonce: counterNonce(counter),
                                           ciphertext: data.prefix(data.count - 16), tag: data.suffix(16))
        let plain = try ChaChaPoly.open(box, using: key)
        counter += 1
        return plain
    }
}

/// Seals outgoing datagrams for one direction.
public final class DatagramSealer: @unchecked Sendable {
    public static let overhead = 8 + 16
    private var key: SymmetricKey
    private let lock = NSLock()
    private var counter: UInt64 = 0

    public init(key: SymmetricKey) { self.key = key }
    init(key: SymmetricKey, counter: UInt64) { self.key = key; self.counter = counter }   // tests

    public func seal(_ plaintext: Data) -> Data? {
        lock.lock()
        let n = counter
        guard n < KeyRatchet.rejectAfter else { lock.unlock(); return nil }
        if n > 0, n % KeyRatchet.udpEpoch == 0 { key = KeyRatchet.next(key) }
        let key = self.key
        counter += 1
        lock.unlock()
        var header = ByteWriter(capacity: Self.overhead + plaintext.count)
        header.u64(n)
        guard let box = try? ChaChaPoly.seal(plaintext, using: key, nonce: counterNonce(n), authenticating: header.data)
        else { return nil }
        var out = header.data
        out.append(box.ciphertext)
        out.append(box.tag)
        return out
    }
}

/// Opens incoming datagrams for one direction and rejects replays. Use from one queue.
public final class DatagramOpener: @unchecked Sendable {
    /// Key for `epoch`, and the one before it (datagrams arrive a little out of order around a step).
    private var key: SymmetricKey
    private var previous: SymmetricKey?
    private var epoch: UInt64 = 0
    private var window = ReplayWindow()

    public init(key: SymmetricKey) { self.key = key }

    /// The key for a datagram's epoch without changing anything (a forgery must not move us forward).
    private func candidate(for e: UInt64) -> SymmetricKey? {
        if e == epoch { return key }
        if e + 1 == epoch { return previous }
        guard e > epoch, e - epoch <= 4 else { return nil }
        var k = key
        for _ in 0..<(e - epoch) { k = KeyRatchet.next(k) }
        return k
    }

    /// The plaintext, or nil if the datagram is forged, corrupted or a replay.
    public func open(_ data: Data) -> Data? {
        guard data.count >= DatagramSealer.overhead else { return nil }
        let base = data.startIndex
        var n: UInt64 = 0
        for i in 0..<8 { n = n << 8 | UInt64(data[base + i]) }
        guard n < KeyRatchet.rejectAfter, window.mayAccept(n), let key = candidate(for: n / KeyRatchet.udpEpoch)
        else { return nil }
        let header = data.subdata(in: base..<(base + 8))
        guard let box = try? ChaChaPoly.SealedBox(nonce: counterNonce(n),
                                                  ciphertext: data.subdata(in: (base + 8)..<(data.endIndex - 16)),
                                                  tag: data.suffix(16)),
              let plain = try? ChaChaPoly.open(box, using: key, authenticating: header)
        else { return nil }
        window.accept(n)   // only after the tag checked out, so forgeries can't move the window
        let e = n / KeyRatchet.udpEpoch
        if e > epoch {
            previous = e == epoch + 1 ? self.key : nil
            self.key = key
            epoch = e
        }
        return plain
    }
}

/// Sliding window (like IPsec/WireGuard): accepts each counter at most once, and nothing older than
/// `size` behind the newest accepted one.
public struct ReplayWindow: Sendable {
    public static let size: UInt64 = 4096
    private var highest: UInt64 = 0
    private var any = false
    private var bits = [UInt64](repeating: 0, count: Int(size / 64))

    public init() {}

    public func mayAccept(_ n: UInt64) -> Bool {
        guard any else { return true }
        if n > highest { return true }
        let age = highest - n
        if age >= Self.size { return false }
        return !bit(n)
    }

    public mutating func accept(_ n: UInt64) {
        if !any || n > highest {
            let shift = any ? n - highest : Self.size
            if shift >= Self.size {
                for i in bits.indices { bits[i] = 0 }
            } else {
                var k = highest + 1
                while k <= n { clear(k); k += 1 }
            }
            highest = n
            any = true
        }
        set(n)
    }

    private func bit(_ n: UInt64) -> Bool {
        let i = Int(n % Self.size)
        return bits[i / 64] & (1 << UInt64(i % 64)) != 0
    }
    private mutating func set(_ n: UInt64) {
        let i = Int(n % Self.size)
        bits[i / 64] |= 1 << UInt64(i % 64)
    }
    private mutating func clear(_ n: UInt64) {
        let i = Int(n % Self.size)
        bits[i / 64] &= ~(1 << UInt64(i % 64))
    }
}
