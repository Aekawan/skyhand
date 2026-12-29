import Foundation

// Live Preview (one window instead of the whole display) and waking the Mac from the phone.

/// A Mac window, for the window picker and for "this agent runs in that window".
public struct MacWindow: Codable, Sendable, Identifiable, Equatable, Hashable {
    /// CGWindowID.
    public var id: UInt32
    public var app: String
    public var bundleID: String?
    public var title: String
    /// Size in points.
    public var width: Int
    public var height: Int
    /// Small JPEG preview (window picker only).
    public var thumbnail: Data?

    public init(id: UInt32, app: String, bundleID: String?, title: String, width: Int, height: Int, thumbnail: Data? = nil) {
        self.id = id; self.app = app; self.bundleID = bundleID; self.title = title
        self.width = width; self.height = height; self.thumbnail = thumbnail
    }

    /// "Terminal · claude — skyhand", or just the app when the window has no title.
    public var label: String { title.isEmpty ? app : "\(app) · \(title)" }
}

/// How the phone can wake this Mac from sleep: a Wake-on-LAN packet to one of these hardware addresses.
public struct WakeInfo: Codable, Sendable, Equatable, Hashable {
    public struct Interface: Codable, Sendable, Equatable, Hashable {
        /// "aa:bb:cc:dd:ee:ff"
        public var mac: String
        public var ipv4: String
        public var broadcast: String
        public init(mac: String, ipv4: String, broadcast: String) { self.mac = mac; self.ipv4 = ipv4; self.broadcast = broadcast }
    }
    public var interfaces: [Interface]
    /// The Mac wakes for network packets ("Wake for network access" is on).
    public var wakeOnNetwork: Bool
    public init(interfaces: [Interface], wakeOnNetwork: Bool) { self.interfaces = interfaces; self.wakeOnNetwork = wakeOnNetwork }
}

/// Wake-on-LAN magic packet: 6 × 0xFF, then the hardware address 16 times.
public enum WakeOnLAN {
    public static func packet(mac: String) -> Data? {
        let bytes = mac.split(whereSeparator: { $0 == ":" || $0 == "-" }).compactMap { UInt8($0, radix: 16) }
        guard bytes.count == 6 else { return nil }
        var d = Data(repeating: 0xFF, count: 6)
        for _ in 0..<16 { d.append(contentsOf: bytes) }
        return d
    }
}
