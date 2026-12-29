import CryptoKit
import Foundation

/// The Skyhand relay (see relay/main.go): a meeting point that only pipes already-encrypted bytes.
public enum SkyhandRelay {
    /// What a relay challenge must look like (64 lowercase hex digits) before the Mac signs it: the Mac
    /// never signs arbitrary relay-chosen text with its identity key.
    public static func isChallenge(_ s: String) -> Bool {
        s.utf8.count == 64 && s.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }

    /// The relay this build uses unless the user sets another ("host:port"), from the app's
    /// Info.plist key `SkyhandRelayFallback` (set at build time from Config/, see README). Empty = none:
    /// Skyhand then works on the same Wi-Fi, over Tailscale, and directly where the network allows.
    public static var defaultAddress: String {
        (Bundle.main.object(forInfoDictionaryKey: "SkyhandRelayFallback") as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    }
    public static let defaultPort: UInt16 = 7443

    /// The relay's Skyhand name (Info.plist `SkyhandRelayAddress`), for the same server as `defaultAddress`.
    /// Used in place of the old name once its DNS record exists; until then the old name keeps working.
    public static var nextAddress: String {
        (Bundle.main.object(forInfoDictionaryKey: "SkyhandRelayAddress") as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    }

    nonisolated(unsafe) private static var resolved: (name: String, ok: Bool, at: Date)?
    private static let resolveLock = NSLock()

    /// `address`, or the Skyhand name when `address` is the build's old default and the new name resolves.
    /// The DNS answer is remembered for 10 minutes.
    public static func preferred(_ address: String) -> String {
        let next = nextAddress
        guard !next.isEmpty, address.trimmingCharacters(in: .whitespacesAndNewlines) == defaultAddress,
              let (name, _) = split(next) else { return address }
        resolveLock.lock()
        if let r = resolved, r.name == name, Date().timeIntervalSince(r.at) < 600 {
            resolveLock.unlock()
            return r.ok ? next : address
        }
        resolveLock.unlock()
        var hints = addrinfo(ai_flags: 0, ai_family: AF_UNSPEC, ai_socktype: SOCK_STREAM, ai_protocol: 0,
                             ai_addrlen: 0, ai_canonname: nil, ai_addr: nil, ai_next: nil)
        var res: UnsafeMutablePointer<addrinfo>?
        let ok = getaddrinfo(name, nil, &hints, &res) == 0
        if let res { freeaddrinfo(res) }
        resolveLock.lock()
        resolved = (name, ok, Date())
        resolveLock.unlock()
        return ok ? next : address
    }

    /// What a phone writes first at the relay: "DIAL <id>\n", or with a Skyhand Pro pass (an App Store
    /// signed transaction, JWS) "DIALP <id> <n>\n" and its n bytes. The relay checks the pass's Apple
    /// signature, product and expiry; without one it only carries a short session to set up the direct path.
    public static func dialPreamble(hostID: String, pass: Data?) -> Data {
        guard let pass, !pass.isEmpty, pass.count <= 16384 else { return Data("DIAL \(hostID)\n".utf8) }
        return Data("DIALP \(hostID) \(pass.count)\n".utf8) + pass
    }

    /// The id phones dial: hex of the first 16 bytes of SHA-256(Mac public key).
    public static func hostID(publicKey: Data) -> String {
        SHA256.hash(data: publicKey).prefix(16).map { String(format: "%02x", $0) }.joined()
    }

    /// Names one session at the relay's UDP meeting point; derived from the session keys, so only the
    /// two devices in the session can compute it.
    public static func punchID(macKey: SymmetricKey) -> String {
        Data(HMAC<SHA256>.authenticationCode(for: Data("kite-punch".utf8), using: macKey)).prefix(16)
            .map { String(format: "%02x", $0) }.joined()
    }

    /// "PEER <public ip:port> [local ip:port,...]" → every address to try, public first.
    public static func parsePeerLine(_ text: String) -> [(String, UInt16)] {
        let parts = text.split(separator: " ")
        guard parts.first == "PEER", parts.count >= 2 else { return [] }
        var out: [(String, UInt16)] = []
        for item in [parts[1]] + (parts.count > 2 ? parts[2].split(separator: ",") : []) {
            if let p = parsePeer(String(item)), !out.contains(where: { $0 == p }) { out.append(p) }
            if out.count >= 6 { break }
        }
        return out
    }

    /// 10/8, 172.16/12, 192.168/16, 100.64/10 (carrier NAT and Tailscale), 127/8.
    public static func isPrivate(_ ip: String) -> Bool {
        let p = ip.split(separator: ".").compactMap { Int($0) }
        guard p.count == 4 else { return false }
        return p[0] == 10 || p[0] == 127 || (p[0] == 172 && (16...31).contains(p[1])) || (p[0] == 192 && p[1] == 168)
            || (p[0] == 100 && (64...127).contains(p[1]))
    }

    /// This device's IPv4 addresses on its networks (no loopback, no link-local), for meeting on a LAN.
    public static func localIPv4() -> [String] {
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0, let first = list else { return [] }
        defer { freeifaddrs(list) }
        var out: [String] = []
        var p: UnsafeMutablePointer<ifaddrs>? = first
        while let a = p {
            defer { p = a.pointee.ifa_next }
            guard let sa = a.pointee.ifa_addr, sa.pointee.sa_family == UInt8(AF_INET),
                  a.pointee.ifa_flags & UInt32(IFF_UP) != 0, a.pointee.ifa_flags & UInt32(IFF_LOOPBACK) == 0 else { continue }
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            guard getnameinfo(sa, socklen_t(sa.pointee.sa_len), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0
            else { continue }
            let ip = String(cString: host)
            if !ip.hasPrefix("169.254."), !out.contains(ip) { out.append(ip) }
        }
        return Array(out.prefix(4))
    }

    /// Global IPv6 addresses (2000::/3) on this device: reachable from the internet without NAT,
    /// if the router's firewall lets them in. Not link-local, not unique-local (Tailscale's fd7a::).
    public static func globalIPv6() -> [String] {
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0, let first = list else { return [] }
        defer { freeifaddrs(list) }
        var out: [String] = []
        var p: UnsafeMutablePointer<ifaddrs>? = first
        while let a = p {
            defer { p = a.pointee.ifa_next }
            guard let sa = a.pointee.ifa_addr, sa.pointee.sa_family == UInt8(AF_INET6),
                  a.pointee.ifa_flags & UInt32(IFF_UP) != 0, a.pointee.ifa_flags & UInt32(IFF_LOOPBACK) == 0 else { continue }
            let first = sa.withMemoryRebound(to: sockaddr_in6.self, capacity: 1) { s in
                withUnsafeBytes(of: s.pointee.sin6_addr) { $0[0] }
            }
            guard first & 0xE0 == 0x20 else { continue }   // 2000::/3
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            guard getnameinfo(sa, socklen_t(sa.pointee.sa_len), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0
            else { continue }
            let ip = String(cString: host)
            if !out.contains(ip) { out.append(ip) }
        }
        return Array(out.prefix(2))
    }

    public static func isIPv6(_ address: String) -> Bool { address.contains(":") }

    /// "1.2.3.4:5678" or "[::1]:5678" from the relay's PEER answer.
    public static func parsePeer(_ s: String) -> (String, UInt16)? {
        guard let i = s.lastIndex(of: ":"), let port = UInt16(s[s.index(after: i)...]), port > 0 else { return nil }
        var host = String(s[..<i])
        if host.hasPrefix("["), host.hasSuffix("]") { host = String(host.dropFirst().dropLast()) }
        return host.isEmpty ? nil : (host, port)
    }

    /// "host:port" → (host, port); port defaults to 7443.
    public static func split(_ address: String) -> (String, UInt16)? {
        let a = address.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !a.isEmpty else { return nil }
        if let i = a.lastIndex(of: ":"), !a.hasPrefix("["), let p = UInt16(a[a.index(after: i)...]) {
            return (String(a[..<i]), p)
        }
        return (a, defaultPort)
    }
}

/// Health of the Mac, sent on connect and every 15 s.
public struct HostStatus: Codable, Sendable, Equatable {
    /// 0…100, nil on desktops without a battery.
    public var batteryPercent: Int?
    public var charging: Bool?
    public var onACPower: Bool
    public var diskFreeBytes: Int64
    public var diskTotalBytes: Int64
    public var uptimeSeconds: Int
    public var macOSVersion: String
    /// Screen locked (or at the login window): remote input can't unlock it yet.
    public var screenLocked: Bool
    public var keepingAwake: Bool
    /// The Mac's current addresses (LAN, Tailscale), so the phone keeps finding it after an IP change.
    public var addresses: [String]?
    /// The relay it uses: `RelayServer.text` of its own, "" for Skyhand's; nil from an older Mac.
    public var relay: String?
    /// macOS permissions Skyhand still needs on the Mac: "screenRecording", "accessibility".
    public var missingPermissions: [String]?
    /// Which Mac this is (MacBook Pro, Mac mini…). Not sent by older versions.
    public var model: MacModel?
    /// The colours of its desktop picture; nil when they can't be read, or from older versions.
    public var light: MacLight?

    public init(batteryPercent: Int?, charging: Bool?, onACPower: Bool, diskFreeBytes: Int64, diskTotalBytes: Int64,
                uptimeSeconds: Int, macOSVersion: String, screenLocked: Bool, keepingAwake: Bool) {
        self.batteryPercent = batteryPercent
        self.charging = charging
        self.onACPower = onACPower
        self.diskFreeBytes = diskFreeBytes
        self.diskTotalBytes = diskTotalBytes
        self.uptimeSeconds = uptimeSeconds
        self.macOSVersion = macOSVersion
        self.screenLocked = screenLocked
        self.keepingAwake = keepingAwake
    }
}

public enum PowerAction: String, Codable, Sendable, CaseIterable {
    case lockScreen, sleep, restart, shutDown
}

/// A notification from the Mac (e.g. "Claude Code finished"), queued while no device is connected.
public struct HostNotification: Codable, Sendable, Equatable {
    public var id: String
    public var title: String
    public var body: String
    /// Where it came from, e.g. "claude", "codex".
    public var source: String?
    public var date: Date

    public init(id: String = UUID().uuidString, title: String, body: String, source: String?, date: Date = Date()) {
        self.id = id
        self.title = title
        self.body = body
        self.source = source
        self.date = date
    }
}

// MARK: - Unlock helper (root LaunchDaemon on port + 1)

/// What the phone asks the root helper to do. Always sent sealed with the session key
/// (`SessionKeys.seal(_, purpose: SecureAction.sealPurpose)`), so the password is never on the wire in clear.
/// The helper never stores or logs the password.
public struct SecureAction: Codable, Sendable {
    public enum Kind: String, Codable, Sendable {
        /// Report lock state only (no password).
        case status
        /// Wake the display and type the password into the lock screen / login window.
        case unlock
        /// Restart once without stopping at the FileVault screen (fdesetup authrestart).
        case authRestart
    }
    public static let sealPurpose = "secure-action"
    public var kind: Kind
    public var password: String?
    /// Answer with `secureResultSealed` (sealed with the session key, purpose `SecureResult.sealPurpose`).
    /// Old apps leave it out and get the plain answer.
    public var sealReply: Bool?

    public init(kind: Kind, password: String? = nil, sealReply: Bool = true) {
        self.kind = kind
        self.password = password
        self.sealReply = sealReply
    }
}

public struct SecureResult: Codable, Sendable, Equatable {
    public static let sealPurpose = "secure-result"
    /// Set by the client: the answer came sealed (an up-to-date helper). Never sent.
    public var sealed: Bool?
    public var ok: Bool
    public var message: String
    /// Who is at the console now: a user name, or nil at the login window.
    public var consoleUser: String?
    public var fileVault: Bool?

    public init(ok: Bool, message: String, consoleUser: String? = nil, fileVault: Bool? = nil) {
        self.ok = ok
        self.message = message
        self.consoleUser = consoleUser
        self.fileVault = fileVault
    }
}

public enum UnlockHelperConstants {
    /// The helper listens on the host's port + 1 (7421 by default).
    public static let portOffset: UInt16 = 1
    /// Helpers from this version on seal their answers when asked (L6).
    /// The helper's own channel version. It only carries already-sealed secureAction messages, so it
    /// stayed at 3 when the main channel moved to full encryption (4) — no helper reinstall needed.
    public static let protocolVersion = 3
}
