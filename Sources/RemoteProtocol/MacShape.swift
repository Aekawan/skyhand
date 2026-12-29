import Foundation

public extension MacModel {
    /// The body to draw for this Mac. Several models share one.
    enum Shape: String, Sendable, CaseIterable {
        case pro14, pro16, air13, air15
        /// The laptops from before the notch: tapered, with a Touch Bar (Pro) or like a wedge (Air).
        case pro13, pro16Old, airOld
        /// MacBook Neo: no notch, keys in its own colour.
        case neo
        /// The thin one in seven colours, and the Intel ones with black glass.
        case iMac, iMacOld
        /// The small one from 2024 on, and the wide one before it.
        case mini, miniOld
        case studio, macPro

        /// A Mac whose model isn't known yet: the words in the name people gave it. nil when they don't say.
        public init?(guessedFrom name: String) {
            let t = name.lowercased().filter { !$0.isWhitespace }
            let words: [(String, Shape)] = [
                ("macbookpro", .pro14), ("macbookair", .air13), ("macbookneo", .neo), ("macbook", .air13), ("macmini", .mini),
                ("macstudio", .studio), ("imac", .iMac), ("macpro", .macPro),
            ]
            guard let hit = words.first(where: { t.contains($0.0) }) else { return nil }
            self = hit.1
        }
    }

    /// Apple's identifiers (support.apple.com 108052, 102869, 108054, 102852, 102231, 102887). Only needed
    /// where the Mac doesn't give its name and size; a new Mac says them itself.
    private static let known: [(Shape, Int?, [String])] = [
        (.pro14, 14, ["Mac14,5", "Mac14,9", "Mac15,3", "Mac15,6", "Mac15,8", "Mac15,10", "Mac16,1", "Mac16,6", "Mac16,8",
                      "Mac17,2", "Mac17,7", "Mac17,9", "Mac17,11", "Mac17,13", "Mac18,1", "MacBookPro18,3", "MacBookPro18,4"]),
        (.pro16, 16, ["Mac14,6", "Mac14,10", "Mac15,7", "Mac15,9", "Mac15,11", "Mac16,5", "Mac16,7", "Mac17,6", "Mac17,8",
                      "Mac17,10", "Mac17,12", "MacBookPro18,1", "MacBookPro18,2"]),
        (.pro16Old, 16, ["MacBookPro16,1", "MacBookPro16,4"]),
        (.pro16Old, 15, ["MacBookPro15,1", "MacBookPro15,3"]),
        (.pro13, 13, ["Mac14,7", "MacBookPro17,1", "MacBookPro15,2", "MacBookPro15,4", "MacBookPro16,2", "MacBookPro16,3"]),
        (.air13, 13, ["Mac14,2", "Mac15,12", "Mac16,12", "Mac17,3"]),
        (.air15, 15, ["Mac14,15", "Mac15,13", "Mac16,13", "Mac17,4"]),
        (.airOld, 13, ["MacBookAir10,1", "MacBookAir9,1", "MacBookAir8,1", "MacBookAir8,2"]),
        (.neo, 13, ["Mac17,5"]),
        (.iMac, 24, ["Mac15,4", "Mac15,5", "Mac16,2", "Mac16,3", "Mac18,3", "Mac18,4", "iMac21,1", "iMac21,2"]),
        (.mini, nil, ["Mac16,10", "Mac16,11", "Mac17,16", "Mac18,5"]),
        (.miniOld, nil, ["Mac14,3", "Mac14,12", "Macmini9,1", "Macmini8,1"]),
        (.studio, nil, ["Mac13,1", "Mac13,2", "Mac14,13", "Mac14,14", "Mac15,14", "Mac16,9", "Mac17,14", "Mac17,15"]),
        (.macPro, nil, ["Mac14,8", "MacPro7,1"]),
    ]

    private var row: (Shape, Int?, [String])? { Self.known.first { $0.2.contains(identifier) } }

    /// The size of its screen, from its name or its identifier; nil when neither tells.
    var inches: Int? { screenInches ?? row?.1 }

    var shape: Shape {
        switch family {
        case .macBookPro:
            if let old = row?.0, old == .pro13 || old == .pro16Old { return old }
            return (inches ?? 14) >= 15 ? .pro16 : inches == 13 ? .pro13 : .pro14
        case .macBookAir: return row?.0 == .airOld ? .airOld : (inches ?? 13) >= 15 ? .air15 : .air13
        case .macBook: return row?.0 == .neo || name?.localizedCaseInsensitiveContains("neo") == true ? .neo : .air13
        case .iMac: return identifier.hasPrefix("iMac") && row == nil ? .iMacOld : .iMac
        case .macMini:
            if let year { return year < 2024 ? .miniOld : .mini }
            return identifier.hasPrefix("Macmini") ? .miniOld : row?.0 ?? .mini
        case .macStudio: return .studio
        case .macPro: return .macPro
        case .unknown: return row?.0 ?? .mini
        }
    }

    /// The year in "Mac mini (M4 Pro, 2024)".
    private var year: Int? {
        guard let name, let r = name.range(of: #"\b20[0-9]{2}\b"#, options: .regularExpression) else { return nil }
        return Int(name[r])
    }
}

/// The colours of a Mac's desktop picture, averaged to 12 (4 across, 3 down): what the light of the drawn Mac
/// is made of. (The picture itself is `MacPicture`.) Sent like `MacModel` and, like it, never fails to read.
public struct MacLight: Codable, Sendable, Equatable, Hashable {
    public static let columns = 4, rows = 3
    /// 0xRRGGBB, row by row from the top left. 12, or nothing.
    public let colors: [Int]

    /// nil for anything but 12 colours, and for a picture so dark that it would give no light.
    public init?(colors: [Int]) {
        guard colors.count == Self.columns * Self.rows, colors.allSatisfy({ (0...0xFFFFFF).contains($0) }) else { return nil }
        self.colors = colors
        guard average.max()! >= 24 else { return nil }
    }

    /// Sent when the picture is too dark to give light, so that colours sent earlier are forgotten.
    public static let none = MacLight()
    private init() { colors = [] }

    /// Red, green, blue, 0…255.
    public var average: [Double] {
        [16, 8, 0].map { s in colors.reduce(0) { $0 + Double(($1 >> s) & 255) } / Double(max(1, colors.count)) }
    }

    /// False for `none`, and for a value that could not be read.
    public var isValid: Bool { colors.count == Self.columns * Self.rows }

    public init(from decoder: Decoder) throws {
        let list = (try? decoder.singleValueContainer().decode([Int].self)) ?? []
        colors = MacLight(colors: list)?.colors ?? []
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        try c.encode(colors)
    }
}
