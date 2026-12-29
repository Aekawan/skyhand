import Foundation

/// A relay and how its key is checked: the one this build names, or one a person runs for their own Macs.
public struct RelayServer: Codable, Hashable, Sendable {
    public enum Trust: Codable, Hashable, Sendable {
        /// The relay this build names: the keys it ships with (RelayTLS.pins).
        case build
        /// Somebody's own relay, by the SHA-256 of its raw public key.
        case key(Data)
        /// Somebody's own relay with an ordinary certificate for its name.
        case certificate
    }
    public var host: String
    public var port: UInt16
    public var trust: Trust

    /// The relay this build names, or one given to a test run.
    public init(host: String, port: UInt16) {
        self.host = host; self.port = port; trust = .build
    }

    /// Somebody's own, always over TLS: "relay.example.com", with ":port" when it isn't 7443, and "#key" when the
    /// server made its key itself. nil: not an address, or a key that isn't one.
    public init?(own text: String) {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard t.utf8.count <= 330 else { return nil }
        let parts = t.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
        guard let address = parts.first, let (host, port) = Self.address(address) else { return nil }
        if parts.count == 2 {
            let plain = parts[1].replacingOccurrences(of: "=", with: "")
            guard let key = Base64URL.decode(plain), key.count == 32 else { return nil }
            trust = .key(key)
        } else {
            trust = .certificate
        }
        self.host = host
        self.port = port
    }

    /// `--relay` and the relay file: with "#key" somebody's own, without one spoken to the way it always was.
    public init?(option text: String) {
        if text.contains("#") { self.init(own: text); return }
        guard let (h, p) = SkyhandRelay.split(SkyhandRelay.preferred(text)) else { return nil }
        self.init(host: h, port: p)
    }

    /// Whether this is the relay the build comes with, typed in: then its own keys are the ones to check.
    public var isBuilds: Bool {
        [SkyhandRelay.defaultAddress, SkyhandRelay.nextAddress].contains { SkyhandRelay.split($0).map { $0.0.lowercased() == host } ?? false }
    }

    /// Somebody's own, not the build's.
    public var isOwn: Bool { trust != .build }

    /// What is shown, without the key.
    public var address: String {
        let h = host.contains(":") ? "[\(host)]" : host
        return port == SkyhandRelay.defaultPort ? h : "\(h):\(port)"
    }

    /// The whole of it, for a pairing code or a copy: `init(own:)` reads it back.
    public var text: String {
        if case .key(let k) = trust { return "\(address)#\(Base64URL.encode(k))" }
        return address
    }

    /// The key in short, to compare by eye.
    public var fingerprint: String? {
        guard case .key(let k) = trust else { return nil }
        let hex = k.prefix(8).map { String(format: "%02X", $0) }.joined()
        return stride(from: 0, to: 16, by: 4).map { i in
            let a = hex.index(hex.startIndex, offsetBy: i)
            return String(hex[a..<hex.index(a, offsetBy: 4)])
        }.joined(separator: "-")
    }

    /// "name", "name:port", "1.2.3.4:port" or "[v6]:port". Letters, digits, dots and hyphens only: this ends up on
    /// screen and in a connection, and may come from a code somebody else made.
    private static func address(_ s: String) -> (String, UInt16)? {
        var name = s, port = SkyhandRelay.defaultPort
        func number(_ p: Substring) -> UInt16? { p.allSatisfy { $0.isASCII && $0.isNumber } ? UInt16(p).flatMap { $0 == 0 ? nil : $0 } : nil }
        if s.hasPrefix("[") {
            guard let end = s.firstIndex(of: "]") else { return nil }
            name = String(s[s.index(after: s.startIndex)..<end])
            let rest = s[s.index(after: end)...]
            if !rest.isEmpty {
                guard rest.first == ":", let p = number(rest.dropFirst()) else { return nil }
                port = p
            }
            var v6 = in6_addr()
            guard inet_pton(AF_INET6, name, &v6) == 1 else { return nil }
            return (name.lowercased(), port)
        }
        if let i = s.firstIndex(of: ":") {
            guard let p = number(s[s.index(after: i)...]) else { return nil }
            name = String(s[..<i]); port = p
        }
        guard !name.isEmpty, name.utf8.count <= 253,
              name.split(separator: ".", omittingEmptySubsequences: false).allSatisfy({ label in
                  (1...63).contains(label.utf8.count) && label.first != "-" && label.last != "-"
                      && label.utf8.allSatisfy { (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || $0 == 45 }
              }) else { return nil }
        return (name.lowercased(), port)
    }
}
