import Foundation

/// Which Mac this is: sent in `HostStatus` (after the handshake, over the encrypted connection) and
/// remembered by the phone, so its home screen can show the right machine before it connects.
///
/// Reading one never fails. It sits inside `HostStatus` and inside the phone's saved Macs, and a family
/// or a shape this version doesn't know must cost neither the status nor the list of paired Macs.
public struct MacModel: Codable, Sendable, Equatable, Hashable {
    public enum Family: String, Sendable, CaseIterable {
        case macBookPro, macBookAir
        /// A MacBook that is neither Pro nor Air, or a laptop of unknown name.
        case macBook
        case iMac, macMini, macStudio, macPro
        /// A virtual machine, or a Mac this version can't place.
        case unknown

        public var isLaptop: Bool { self == .macBookPro || self == .macBookAir || self == .macBook }
        /// Has a screen of its own.
        public var hasScreen: Bool { isLaptop || self == .iMac }
    }

    public var family: Family
    /// Apple's own name, "MacBook Pro (14-inch, Nov 2023)"; nil when the Mac doesn't say (Intel).
    public var name: String?
    /// "Mac15,6"
    public var identifier: String
    /// The colour of its body in macOS's words, "space-black"; nil when the Mac can't tell. See `finish`.
    public var color: String?
    /// The displays connected to a Mac that has none of its own; empty: none is. nil: not known (yet), an older Mac,
    /// or one with its own screen.
    public var displays: [MacDisplay]?

    public init(family: Family, name: String?, identifier: String, color: String? = nil) {
        self.family = family
        self.name = name
        self.identifier = identifier
        self.color = color
    }

    /// From what the system says about itself. The name decides: identifiers since 2022 ("Mac15,6") don't
    /// tell the family. Older ones do ("MacBookPro18,3"); a battery still tells a laptop, a screen of its own an iMac.
    public init(name: String?, identifier: String, hasBattery: Bool, hasOwnScreen: Bool = false, color: String? = nil) {
        let name = name.flatMap { $0.isEmpty ? nil : $0 }
        let family = name.flatMap(Self.family(in:)) ?? Self.family(in: identifier) ?? (hasBattery ? .macBook : hasOwnScreen ? .iMac : .unknown)
        self.init(family: family, name: name, identifier: identifier, color: color)
    }

    /// "MacBook Pro", "MacBookPro18,3" and "Macmini9,1" alike.
    private static func family(in text: String) -> Family? {
        let t = text.lowercased().filter { !$0.isWhitespace }
        let starts: [(String, Family)] = [
            ("macbookpro", .macBookPro), ("macbookair", .macBookAir), ("macbook", .macBook),
            ("macmini", .macMini), ("macstudio", .macStudio), ("macpro", .macPro), ("imac", .iMac),
        ]
        return starts.first { t.hasPrefix($0.0) }?.1
    }

    /// What was known before stays known where this one doesn't say: a Mac that has just started needs a moment to be
    /// sure of its displays.
    public func keeping(_ old: MacModel?) -> MacModel {
        guard displays == nil, let old, old.identifier == identifier else { return self }
        var m = self
        m.displays = old.displays
        return m
    }

    /// "MacBook Pro", without size and year; nil when neither name nor family is known.
    public var shortName: String? {
        if let n = name?.components(separatedBy: " (").first, !n.isEmpty { return n }
        switch family {
        case .macBookPro: return "MacBook Pro"
        case .macBookAir: return "MacBook Air"
        case .macBook: return "MacBook"
        case .iMac: return "iMac"
        case .macMini: return "Mac mini"
        case .macStudio: return "Mac Studio"
        case .macPro: return "Mac Pro"
        case .unknown: return nil
        }
    }

    /// The size in the name, for the machines with a screen: 13, 14, 16, 24…
    public var screenInches: Int? {
        guard family.hasScreen, let name, let r = name.range(of: #"[0-9]+(?=(\.[0-9]+)?-inch)"#, options: .regularExpression) else { return nil }
        return Int(name[r])
    }

    private enum CodingKeys: String, CodingKey { case family, name, identifier, color, displays }

    public init(from decoder: Decoder) throws {
        let c = try? decoder.container(keyedBy: CodingKeys.self)
        let text = { (k: CodingKeys) -> String? in (try? c?.decodeIfPresent(String.self, forKey: k)).flatMap { $0 }.map { String($0.prefix(80)) } }
        name = text(.name)
        identifier = text(.identifier) ?? ""
        color = text(.color)
        displays = (try? c?.decodeIfPresent([MacDisplay].self, forKey: .displays)).flatMap { $0 }.map { Array($0.prefix(16)) }
        family = text(.family).flatMap(Family.init(rawValue:)) ?? .unknown
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(family.rawValue, forKey: .family)
        try c.encodeIfPresent(name, forKey: .name)
        try c.encode(identifier, forKey: .identifier)
        try c.encodeIfPresent(color, forKey: .color)
        try c.encodeIfPresent(displays, forKey: .displays)
    }
}
