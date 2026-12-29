import Network
import RemoteProtocol

// MARK: - Wake-on-LAN

enum WakeSender {
    /// This iPhone is on a network the Mac was on (the packet doesn't travel further).
    static func isNear(_ info: WakeInfo) -> Bool {
        guard NetworkNow.onLAN else { return false }
        let mine = SkyhandRelay.localIPv4().compactMap(number)
        return info.interfaces.contains { i in
            guard let all = number(i.broadcast) else { return false }
            // In the broadcast address every bit that differs between neighbours is 1.
            let shift = (all &+ 1).trailingZeroBitCount
            return mine.contains { shift < 32 && $0 >> shift == all >> shift }
        }
    }
    private static func number(_ ip: String) -> UInt32? {
        let p = ip.split(separator: ".").compactMap { UInt8($0) }
        return p.count == 4 ? p.reduce(0) { $0 << 8 | UInt32($1) } : nil
    }

    /// Sends the magic packet to every address the Mac reported (its own IPv4 and the subnet broadcast),
    /// a few times. Works on the same Wi-Fi with "Wake for network access" on.
    static func wake(_ info: WakeInfo) {
        for iface in info.interfaces {
            guard let packet = WakeOnLAN.packet(mac: iface.mac) else { continue }
            for target in [iface.broadcast, iface.ipv4] {
                for port: UInt16 in [9, 7] {
                    let conn = NWConnection(host: NWEndpoint.Host(target), port: NWEndpoint.Port(rawValue: port)!, using: .udp)
                    conn.stateUpdateHandler = { state in
                        switch state {
                        case .ready:
                            for i in 0..<3 {
                                DispatchQueue.global().asyncAfter(deadline: .now() + Double(i) * 0.15) {
                                    conn.send(content: packet, completion: .contentProcessed { _ in })
                                }
                            }
                            DispatchQueue.global().asyncAfter(deadline: .now() + 1.5) { conn.cancel() }
                        case .failed, .waiting:
                            conn.cancel()
                        default:
                            break
                        }
                    }
                    conn.start(queue: .global())
                }
            }
        }
    }
}
