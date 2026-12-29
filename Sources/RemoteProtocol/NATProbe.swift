import Darwin
import Foundation

/// Learns how this device's NAT behaves, the way Tailscale's netcheck does: from one UDP socket,
/// ask two STUN servers on different networks what address they see. Same address and port from
/// both = an "easy" NAT (endpoint-independent mapping: a peer can reach the port others see).
/// Different ports = "hard" (a new port per destination: only guessing, or port mapping, gets through).
///
/// Uses a dual-stack IPv6 socket so it also works on IPv6-only carrier networks (NAT64/464XLAT),
/// where IPv4 servers are reached through synthesized addresses.
public enum NATProbe {
    public static let servers: [(String, UInt16)] = [("stun.cloudflare.com", 3478), ("stun.l.google.com", 19302)]

    public struct Mapping: Sendable, Equatable, CustomStringConvertible {
        public var server: String
        public var address: String
        public var port: UInt16
        public var description: String { "\(server)→\(address):\(port)" }
    }

    public enum Kind: String, Sendable {
        case easy          // same public address and port to every destination
        case hardPort      // same address, a new port per destination
        case hardAddress   // even the public address changes per destination
        case unknown       // fewer than two answers (UDP blocked, or no network)
    }

    public struct Result: Sendable, CustomStringConvertible {
        public var localPort: UInt16
        public var mappings: [Mapping]
        public var kind: Kind {
            // Compare like with like: on IPv6-only carrier networks one server may answer over IPv6
            // (no NAT) and the other over IPv4 (through NAT64); those differ by design.
            func kind(_ m: [Mapping]) -> Kind? {
                var seen = Set<String>()
                let list = m.filter { seen.insert($0.server).inserted }   // one per server, in order
                guard list.count >= 2 else { return nil }
                let a = list[0], b = list[1]
                if a.address != b.address { return .hardAddress }
                return a.port == b.port ? .easy : .hardPort
            }
            return kind(mappings.filter { !$0.address.contains(":") })
                ?? kind(mappings.filter { $0.address.contains(":") }) ?? .unknown
        }
        /// The NAT kept our local port as the public port (helps guessing on the other side).
        public var preservesPort: Bool { mappings.contains { $0.port == localPort } }
        public var description: String {
            let note: String
            switch kind {
            case .easy: note = "easy NAT (same public port to everyone)"
            case .hardPort: note = "hard NAT (new public port per destination)"
            case .hardAddress: note = "hard NAT (public address changes per destination)"
            case .unknown: note = "unknown (STUN got fewer than 2 answers)"
            }
            return "\(note); local port \(localPort)\(preservesPort ? " kept" : ""); "
                + mappings.map(\.description).joined(separator: ", ")
        }
    }

    /// Blocking: run off the main thread. `bindPort` 0 = any port; otherwise shares that port
    /// (SO_REUSEPORT) to learn its mapping. Waits at most `timeout` seconds.
    public static func run(bindPort: UInt16 = 0, timeout: Double = 2) -> Result {
        let fd = socket(AF_INET6, SOCK_DGRAM, IPPROTO_UDP)
        guard fd >= 0 else { return Result(localPort: 0, mappings: []) }
        defer { close(fd) }
        var off: Int32 = 0, on: Int32 = 1
        setsockopt(fd, IPPROTO_IPV6, IPV6_V6ONLY, &off, socklen_t(MemoryLayout<Int32>.size))
        setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &on, socklen_t(MemoryLayout<Int32>.size))
        setsockopt(fd, SOL_SOCKET, SO_REUSEPORT, &on, socklen_t(MemoryLayout<Int32>.size))
        var local = sockaddr_in6()
        local.sin6_family = sa_family_t(AF_INET6)
        local.sin6_len = UInt8(MemoryLayout<sockaddr_in6>.size)
        local.sin6_port = bindPort.bigEndian
        local.sin6_addr = in6addr_any
        let bound = withUnsafePointer(to: &local) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in6>.size)) }
        }
        guard bound == 0 else { return Result(localPort: bindPort, mappings: []) }
        var got = sockaddr_in6()
        var len = socklen_t(MemoryLayout<sockaddr_in6>.size)
        _ = withUnsafeMutablePointer(to: &got) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(fd, $0, &len) } }
        let localPort = UInt16(bigEndian: got.sin6_port)

        // Send a binding request to each server (a few times: UDP may drop one).
        var pending: [Data: String] = [:]   // transaction id → server name
        var targets: [(Data, sockaddr_in6, String)] = []
        for (name, port) in servers {
            // Both families, each with its own transaction: IPv4 and IPv6 answers are compared separately.
            for addr in resolve(name, port) {
                let txid = Data((0..<12).map { _ in UInt8.random(in: 0...255) })
                pending[txid] = name
                targets.append((txid, addr, name))
            }
        }
        var mappings: [Mapping] = []
        let deadline = Date().addingTimeInterval(timeout)
        var nextSend = Date()
        while Date() < deadline, !pending.isEmpty {
            if Date() >= nextSend {
                for (txid, addr, _) in targets where pending[txid] != nil {
                    var a = addr
                    let req = request(txid)
                    _ = req.withUnsafeBytes { buf in
                        withUnsafePointer(to: &a) {
                            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                                sendto(fd, buf.baseAddress, buf.count, 0, $0, socklen_t(MemoryLayout<sockaddr_in6>.size))
                            }
                        }
                    }
                }
                nextSend = Date().addingTimeInterval(0.4)
            }
            var pfd = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            guard poll(&pfd, 1, 100) > 0 else { continue }
            var buf = [UInt8](repeating: 0, count: 1500)
            let n = recv(fd, &buf, buf.count, 0)
            guard n >= 20, let (txid, address, port) = parse(Data(buf[0..<n])), let name = pending[txid] else { continue }
            pending[txid] = nil
            mappings.append(Mapping(server: name, address: address, port: port))
        }
        // Keep the server order stable (cloudflare first) for the comparison.
        mappings.sort { a, b in
            (servers.firstIndex { $0.0 == a.server } ?? 0) < (servers.firstIndex { $0.0 == b.server } ?? 0)
        }
        return Result(localPort: localPort, mappings: mappings)
    }

    static func request(_ txid: Data) -> Data {
        var d = Data([0x00, 0x01, 0x00, 0x00, 0x21, 0x12, 0xA4, 0x42])
        d.append(txid)
        return d
    }

    /// A STUN binding success response → (transaction id, address, port) from XOR-MAPPED-ADDRESS.
    static func parse(_ d: Data) -> (Data, String, UInt16)? {
        let b = [UInt8](d)
        guard b.count >= 20, b[0] == 0x01, b[1] == 0x01, b[4...7] == [0x21, 0x12, 0xA4, 0x42] else { return nil }
        let txid = Data(b[8..<20])
        var i = 20
        while i + 4 <= b.count {
            let type = Int(b[i]) << 8 | Int(b[i + 1]), len = Int(b[i + 2]) << 8 | Int(b[i + 3])
            let v = i + 4
            guard v + len <= b.count else { return nil }
            if type == 0x0020, len >= 8 {
                let port = (UInt16(b[v + 2]) << 8 | UInt16(b[v + 3])) ^ 0x2112
                let magic: [UInt8] = [0x21, 0x12, 0xA4, 0x42]
                if b[v + 1] == 0x01 {
                    let ip = (0..<4).map { String(b[v + 4 + $0] ^ magic[$0]) }.joined(separator: ".")
                    return (txid, ip, port)
                } else if b[v + 1] == 0x02, len >= 20 {
                    let key = magic + [UInt8](txid)
                    var raw = in6_addr()
                    withUnsafeMutableBytes(of: &raw) { r in for k in 0..<16 { r[k] = b[v + 4 + k] ^ key[k] } }
                    var out = [CChar](repeating: 0, count: Int(INET6_ADDRSTRLEN))
                    inet_ntop(AF_INET6, &raw, &out, socklen_t(out.count))
                    return (txid, String(cString: out), port)
                }
            }
            i = v + (len + 3) / 4 * 4
        }
        return nil
    }

    /// IPv6 socket addresses to try: a real (or NAT64-synthesized) IPv6 one and/or an IPv4-mapped
    /// one (::ffff:a.b.c.d) for the dual-stack socket.
    static func resolve(_ host: String, _ port: UInt16) -> [sockaddr_in6] {
        var hints = addrinfo()
        hints.ai_family = AF_UNSPEC
        hints.ai_socktype = SOCK_DGRAM
        hints.ai_flags = AI_DEFAULT
        var res: UnsafeMutablePointer<addrinfo>?
        guard getaddrinfo(host, String(port), &hints, &res) == 0, let first = res else { return [] }
        defer { freeaddrinfo(res) }
        var v6: sockaddr_in6?, v4: sockaddr_in?
        var p: UnsafeMutablePointer<addrinfo>? = first
        while let a = p {
            if a.pointee.ai_family == AF_INET6, v6 == nil {
                v6 = a.pointee.ai_addr.withMemoryRebound(to: sockaddr_in6.self, capacity: 1) { $0.pointee }
            } else if a.pointee.ai_family == AF_INET, v4 == nil {
                v4 = a.pointee.ai_addr.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee }
            }
            p = a.pointee.ai_next
        }
        var out: [sockaddr_in6] = []
        if var s = v6 { s.sin6_port = port.bigEndian; out.append(s) }
        guard let s4 = v4 else { return out }
        var m = sockaddr_in6()
        m.sin6_family = sa_family_t(AF_INET6)
        m.sin6_len = UInt8(MemoryLayout<sockaddr_in6>.size)
        m.sin6_port = port.bigEndian
        withUnsafeMutableBytes(of: &m.sin6_addr) { r in
            r[10] = 0xFF; r[11] = 0xFF
            withUnsafeBytes(of: s4.sin_addr) { for k in 0..<4 { r[12 + k] = $0[k] } }
        }
        out.append(m)
        return out
    }
}
