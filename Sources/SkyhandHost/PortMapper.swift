import Darwin
import RemoteProtocol
import Foundation

/// Asks the home router to open the media port, the way Tailscale does: PCP first, then NAT-PMP,
/// then UPnP IGD. With a mapping, the router lets in packets from any address to that port, so a
/// phone behind a "hard" carrier NAT (a new port per destination) can reach the Mac directly
/// without guessing. Routers that support none of these (or have them switched off) just don't
/// answer; then the guessing (spray) path and the relay remain.
final class PortMapper: @unchecked Sendable {
    struct Mapping: Equatable {
        var method: String
        var externalIP: String?
        var externalPort: UInt16
    }

    let port: UInt16
    private let queue = DispatchQueue(label: "skyhand.portmap", qos: .utility)
    private let lock = NSLock()
    private var _mapping: Mapping?
    private var timer: DispatchSourceTimer?
    static let lifetime: UInt32 = 3600

    /// The current mapping, if the router gave one.
    var mapping: Mapping? { lock.lock(); defer { lock.unlock() }; return _mapping }

    init(port: UInt16) { self.port = port }

    /// Map now and renew every 25 minutes (mappings last an hour).
    func start() {
        let t = DispatchSource.makeTimerSource(queue: queue)
        t.schedule(deadline: .now() + 1, repeating: 25 * 60)
        t.setEventHandler { [weak self] in self?.refresh() }
        t.resume()
        timer = t
    }

    private func refresh() {
        guard let gateway = Self.defaultGateway(), let lan = Self.lanAddress() else {
            remoteLog("portmap", "no default gateway / LAN address: skipping")
            return
        }
        let m = pcp(gateway: gateway, lan: lan) ?? natpmp(gateway: gateway) ?? upnp(lan: lan)
        lock.lock()
        let old = _mapping
        _mapping = m
        lock.unlock()
        if let m {
            if m != old {
                remoteLog("portmap", "router opened UDP \(m.externalIP ?? "?"):\(m.externalPort) → \(lan):\(port) via \(m.method)")
            }
        } else if old != nil || timer != nil {
            remoteLog("portmap", "router \(gateway) did not open a port (PCP, NAT-PMP and UPnP got no yes); "
                      + "turning on UPnP in the router lets Skyhand connect directly from more networks")
        }
    }

    // MARK: PCP (RFC 6887) and NAT-PMP (RFC 6886), UDP 5351 on the gateway

    private func pcp(gateway: String, lan: String) -> Mapping? {
        var req = Data([2, 1, 0, 0])
        req += be32(Self.lifetime)
        req += v4mapped(lan)
        let nonce = Data((0..<12).map { _ in UInt8.random(in: 0...255) })
        req += nonce
        req += Data([17, 0, 0, 0])
        req += be16(port) + be16(port)
        req += v4mapped("0.0.0.0")
        guard let r = exchange(gateway, 5351, req, minLength: 60), r[0] == 2, r[1] == 0x81, r[3] == 0,
              Data(r[24..<36]) == nonce else { return nil }
        let ext = UInt16(r[42]) << 8 | UInt16(r[43])
        let ip = "\(r[56]).\(r[57]).\(r[58]).\(r[59])"
        return Mapping(method: "PCP", externalIP: ip, externalPort: ext)
    }

    private func natpmp(gateway: String) -> Mapping? {
        var req = Data([0, 1, 0, 0])
        req += be16(port) + be16(port) + be32(Self.lifetime)
        guard let r = exchange(gateway, 5351, req, minLength: 16), r[0] == 0, r[1] == 129, r[2] == 0, r[3] == 0 else { return nil }
        let ext = UInt16(r[10]) << 8 | UInt16(r[11])
        var ip: String?
        if let a = exchange(gateway, 5351, Data([0, 0]), minLength: 12), a[1] == 128, a[2] == 0, a[3] == 0 {
            ip = "\(a[8]).\(a[9]).\(a[10]).\(a[11])"
        }
        return Mapping(method: "NAT-PMP", externalIP: ip, externalPort: ext)
    }

    /// One request, up to 3 tries with a growing wait; nil when nothing (valid) comes back.
    private func exchange(_ host: String, _ port: UInt16, _ payload: Data, minLength: Int) -> [UInt8]? {
        let fd = socket(AF_INET, SOCK_DGRAM, 0)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        var dest = sockaddr_in()
        dest.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        dest.sin_family = sa_family_t(AF_INET)
        dest.sin_port = port.bigEndian
        inet_pton(AF_INET, host, &dest.sin_addr)
        for wait in [250, 500, 1000] {
            _ = payload.withUnsafeBytes { buf in
                withUnsafePointer(to: &dest) {
                    $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                        sendto(fd, buf.baseAddress, buf.count, 0, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
                    }
                }
            }
            var pfd = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            guard poll(&pfd, 1, Int32(wait)) > 0 else { continue }
            var buf = [UInt8](repeating: 0, count: 1100)
            let n = recv(fd, &buf, buf.count, 0)
            if n >= minLength { return Array(buf[0..<n]) }
        }
        return nil
    }

    // MARK: UPnP IGD

    private func upnp(lan: String) -> Mapping? {
        guard let location = ssdpLocation(), let (control, service) = controlURL(location) else { return nil }
        let add = """
        <u:AddPortMapping xmlns:u="\(service)"><NewRemoteHost></NewRemoteHost>\
        <NewExternalPort>\(port)</NewExternalPort><NewProtocol>UDP</NewProtocol>\
        <NewInternalPort>\(port)</NewInternalPort><NewInternalClient>\(lan)</NewInternalClient>\
        <NewEnabled>1</NewEnabled><NewPortMappingDescription>Skyhand</NewPortMappingDescription>\
        <NewLeaseDuration>\(Self.lifetime)</NewLeaseDuration></u:AddPortMapping>
        """
        guard let reply = soap(control, service, "AddPortMapping", add), !reply.contains("Fault") else {
            remoteLog("portmap", "UPnP router at \(location.host ?? "?") refused the port mapping")
            return nil
        }
        let getIP = "<u:GetExternalIPAddress xmlns:u=\"\(service)\"></u:GetExternalIPAddress>"
        let ip = soap(control, service, "GetExternalIPAddress", getIP).flatMap { Self.tag("NewExternalIPAddress", in: $0) }
        return Mapping(method: "UPnP", externalIP: ip, externalPort: port)
    }

    private func ssdpLocation() -> URL? {
        let fd = socket(AF_INET, SOCK_DGRAM, 0)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        let msg = "M-SEARCH * HTTP/1.1\r\nHOST: 239.255.255.250:1900\r\nMAN: \"ssdp:discover\"\r\nMX: 2\r\n"
            + "ST: urn:schemas-upnp-org:device:InternetGatewayDevice:1\r\n\r\n"
        var dest = sockaddr_in()
        dest.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        dest.sin_family = sa_family_t(AF_INET)
        dest.sin_port = UInt16(1900).bigEndian
        inet_pton(AF_INET, "239.255.255.250", &dest.sin_addr)
        let deadline = Date().addingTimeInterval(3)
        for _ in 0..<2 {
            _ = msg.withCString { p in
                withUnsafePointer(to: &dest) {
                    $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                        sendto(fd, p, strlen(p), 0, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
                    }
                }
            }
        }
        while Date() < deadline {
            var pfd = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            guard poll(&pfd, 1, 300) > 0 else { continue }
            var buf = [UInt8](repeating: 0, count: 2048)
            let n = recv(fd, &buf, buf.count, 0)
            guard n > 0 else { continue }
            let text = String(decoding: buf[0..<n], as: UTF8.self)
            for line in text.components(separatedBy: "\r\n") where line.lowercased().hasPrefix("location:") {
                let value = line.dropFirst("location:".count).trimmingCharacters(in: .whitespaces)
                if let url = URL(string: value) { return url }
            }
        }
        return nil
    }

    private func controlURL(_ location: URL) -> (URL, String)? {
        guard let xml = fetch(URLRequest(url: location, timeoutInterval: 3)) else { return nil }
        for service in ["urn:schemas-upnp-org:service:WANIPConnection:2", "urn:schemas-upnp-org:service:WANIPConnection:1",
                        "urn:schemas-upnp-org:service:WANPPPConnection:1"] {
            guard let r = xml.range(of: "<serviceType>\(service)</serviceType>") else { continue }
            let rest = String(xml[r.upperBound...])
            guard let path = Self.tag("controlURL", in: rest), let url = URL(string: path, relativeTo: location) else { continue }
            return (url.absoluteURL, service)
        }
        return nil
    }

    private func soap(_ url: URL, _ service: String, _ action: String, _ body: String) -> String? {
        var req = URLRequest(url: url, timeoutInterval: 3)
        req.httpMethod = "POST"
        req.setValue("text/xml; charset=\"utf-8\"", forHTTPHeaderField: "Content-Type")
        req.setValue("\"\(service)#\(action)\"", forHTTPHeaderField: "SOAPAction")
        req.httpBody = Data(("<?xml version=\"1.0\"?><s:Envelope xmlns:s=\"http://schemas.xmlsoap.org/soap/envelope/\" "
            + "s:encodingStyle=\"http://schemas.xmlsoap.org/soap/encoding/\"><s:Body>\(body)</s:Body></s:Envelope>").utf8)
        return fetch(req)
    }

    private func fetch(_ request: URLRequest) -> String? {
        let done = DispatchSemaphore(value: 0)
        var out: String?
        URLSession.shared.dataTask(with: request) { data, _, _ in
            out = data.map { String(decoding: $0, as: UTF8.self) }
            done.signal()
        }.resume()
        _ = done.wait(timeout: .now() + 4)
        return out
    }

    static func tag(_ name: String, in xml: String) -> String? {
        guard let a = xml.range(of: "<\(name)>"), let b = xml.range(of: "</\(name)>", range: a.upperBound..<xml.endIndex) else { return nil }
        return String(xml[a.upperBound..<b.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: Helpers

    static func defaultGateway() -> String? {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/sbin/route")
        p.arguments = ["-n", "get", "default"]
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return nil }
        let out = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        p.waitUntilExit()
        for line in out.components(separatedBy: "\n") {
            let parts = line.trimmingCharacters(in: .whitespaces).components(separatedBy: ": ")
            if parts.count == 2, parts[0] == "gateway", parts[1].split(separator: ".").count == 4 { return parts[1] }
        }
        return nil
    }

    /// The Mac's LAN IPv4 on the default route's network (192.168.x / 10.x / 172.16–31.x, not Tailscale).
    static func lanAddress() -> String? {
        SkyhandRelay.localIPv4().first { SkyhandRelayIsPrivateLAN($0) }
    }

    private func be16(_ v: UInt16) -> Data { Data([UInt8(v >> 8), UInt8(v & 0xFF)]) }
    private func be32(_ v: UInt32) -> Data { Data([UInt8(v >> 24), UInt8(v >> 16 & 0xFF), UInt8(v >> 8 & 0xFF), UInt8(v & 0xFF)]) }
    private func v4mapped(_ ip: String) -> Data {
        let o = ip.split(separator: ".").compactMap { UInt8($0) }
        return Data(repeating: 0, count: 10) + Data([0xFF, 0xFF]) + Data(o.count == 4 ? o : [0, 0, 0, 0])
    }
}

private func SkyhandRelayIsPrivateLAN(_ ip: String) -> Bool {
    let p = ip.split(separator: ".").compactMap { Int($0) }
    guard p.count == 4 else { return false }
    return p[0] == 10 || (p[0] == 192 && p[1] == 168) || (p[0] == 172 && (16...31).contains(p[1]))
}
