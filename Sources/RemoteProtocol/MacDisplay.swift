import CoreGraphics
import Foundation

/// A display connected to a Mac that has none of its own: how big it is and where it stands, so the phone can put it
/// on the desk. Never its name, its serial number or who made it: the phone has no use for them.
public struct MacDisplay: Codable, Sendable, Equatable, Hashable {
    /// The size of the picture as the display stands (portrait: narrower than high); nil when it doesn't say.
    public var widthMM: Int?, heightMM: Int?
    /// Width by height.
    public var aspect: Double
    /// Its middle on the Mac's desktop, in points.
    public var x: Int, y: Int
    public var isMain: Bool

    public init(widthMM: Int?, heightMM: Int?, aspect: Double, x: Int = 0, y: Int = 0, isMain: Bool = true) {
        (self.widthMM, self.heightMM, self.aspect, self.x, self.y, self.isMain) = (widthMM, heightMM, aspect, x, y, isMain)
    }

    /// From what macOS says. `size` in millimetres; it is believed only when it can be true: a display that doesn't
    /// tell its size gets one from macOS that is nothing but its pixels at 72 to the inch.
    public init?(bounds: CGRect, size: CGSize, isMain: Bool) {
        guard bounds.width >= 1, bounds.height >= 1, Self.shapes.contains(bounds.width / bounds.height) else { return nil }
        self.init(widthMM: nil, heightMM: nil, aspect: Double((bounds.width / bounds.height * 1000).rounded() / 1000),
                  x: Int(bounds.midX), y: Int(bounds.midY), isMain: isMain)
        // Turned on its side, a display may still give the size it has standing normally.
        let turned = (size.width < size.height) != (bounds.width < bounds.height) && size.width != size.height
        let w = turned ? size.height : size.width, h = turned ? size.width : size.height
        guard w > 0, h > 0 else { return }
        let guess = 2.80...2.87, inches = (w * w + h * h).squareRoot() / 25.4
        guard !(guess.contains(bounds.width / w) && guess.contains(bounds.height / h)),
              abs(w / h / (bounds.width / bounds.height) - 1) <= 0.06, (10...100).contains(inches) else { return }
        (widthMM, heightMM) = (Int(w.rounded()), Int(h.rounded()))
    }

    private static let shapes = 0.1...10.0

    /// "27": the diagonal, as it is sold; nil when its size isn't known.
    public var inches: Int? {
        guard let w = widthMM, let h = heightMM else { return nil }
        return Int((Double(w * w + h * h).squareRoot() / 25.4).rounded())
    }
    public var isPortrait: Bool { aspect < 1 }

    /// In millimetres; as a 27-inch one of its shape when it doesn't say.
    public var size: CGSize {
        if let w = widthMM, let h = heightMM { return CGSize(width: w, height: h) }
        let h = 685.8 / (aspect * aspect + 1).squareRoot()
        return CGSize(width: h * aspect, height: h)
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        aspect = try c.decode(Double.self, forKey: .aspect)
        guard Self.shapes.contains(aspect) else { throw DecodingError.dataCorruptedError(forKey: .aspect, in: c, debugDescription: "not a display") }
        let mm = { (k: CodingKeys) in (try? c.decodeIfPresent(Int.self, forKey: k)).flatMap { $0 }.flatMap { (50...5000).contains($0) ? $0 : nil } }
        (widthMM, heightMM) = (mm(.widthMM), mm(.heightMM))
        let place = { (k: CodingKeys) in min(1_000_000, max(-1_000_000, (try? c.decode(Int.self, forKey: k)) ?? 0)) }
        (x, y) = (place(.x), place(.y))
        isMain = (try? c.decode(Bool.self, forKey: .isMain)) ?? false
    }
}
