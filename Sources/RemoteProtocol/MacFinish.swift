import Foundation

/// The colour of a Mac's body. The raw values are macOS's own words for it, as in its type
/// "com.apple.macbookpro-14-late-2023-2-space-black".
public enum MacFinish: String, Sendable, CaseIterable {
    case silver, starlight, midnight, gold, indigo, citrus, blush
    case spaceGray = "space-gray", spaceBlack = "space-black", skyBlue = "sky-blue", roseGold = "rose-gold"
    /// iMac.
    case blue, green, pink, yellow, orange, purple

    /// From the name of the type macOS has for this very Mac; nil when it names no colour we know.
    public init?(typeName: String) {
        let t = typeName.lowercased() + "-"
        // Two names were used inside macOS only: "stardust" is sold as Starlight, the "red" iMac as Pink.
        let words = Self.allCases.map { ($0.rawValue, $0) } + [("stardust", .starlight), ("red", .pink)]
        // The longest first: "rose-gold" isn't "gold", "sky-blue" isn't "blue".
        guard let hit = words.sorted(by: { $0.0.count > $1.0.count }).first(where: { t.contains("-\($0.0)-") }) else { return nil }
        self = hit.1
    }
}

public extension MacModel {
    /// The colour of its body: what the Mac said, or the only one this model was made in. nil: not known.
    var finish: MacFinish? {
        if let f = color.flatMap(MacFinish.init(rawValue:)) { return f }
        if color != nil { return nil }   // a colour from after this version
        switch shape {
        case .mini, .studio, .macPro: return family == .unknown ? nil : .silver
        case .miniOld: return identifier == "Macmini8,1" ? .spaceGray : .silver
        case .iMacOld: return identifier == "iMacPro1,1" ? .spaceGray : .silver
        default: return nil
        }
    }
}
