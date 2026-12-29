import QuartzCore
import RemoteProtocol
import simd

/// The Mac on the desk as a room a camera can move in: the flat pieces `MacPainter` paints, each on its own plane
/// in the painter's world (millimetres, the desk is y = 0), and the way of the camera from the home page to the
/// Mac's screen. `u` is 0 on the home page and 1 where the screen fills the display.
/// What the pieces show is painted once; a camera only bends them (one 3 × 3 matrix each).
struct MacScene {
    typealias Part = MacPainter.Part

    /// A point (a, b) of a plane is `o` + a·`x` + b·`y` in the world.
    struct Plane {
        var o: SIMD3<Double>, y: SIMD3<Double>, x = SIMD3(1.0, 0, 0)
        static func level(_ h: Double) -> Plane { Plane(o: [0, h, 0], y: [0, 0, -1]) }
        static func upright(_ z: Double) -> Plane { Plane(o: [0, 0, z], y: [0, 1, 0]) }
    }

    let shape: MacModel.Shape
    let kind: MacPainter.Kind
    /// Without a screen of its own: its displays and where it stands beside them. What follows is then the main one's.
    let desk: MacDesk?
    /// The lit part, and its middle on the plane of the screen.
    let lit: CGSize, middle: Double, aside: Double
    /// Points per millimetre on the 440-point page.
    let k: Double

    init(_ shape: MacModel.Shape, scale: Double, desk: MacDesk? = nil) {
        self.shape = shape
        kind = MacPainter.kind(shape)
        let desk = desk ?? MacDesk(shape, displays: nil, aspect: nil, scale: scale)
        self.desk = desk
        k = desk?.scale(0) ?? kind.px / kind.w * scale
        aside = desk?.panels[0].x ?? 0
        switch kind.body {
        case .laptop:
            lit = CGSize(width: kind.screen.w, height: kind.screen.h)
            middle = kind.lidLength - kind.above - kind.screen.h / 2
        case .iMac:
            let f = MacPainter.iMacFace(shape)
            (lit, middle) = (CGSize(width: f.screen.w, height: f.screen.h), f.mid)
        case .box, .tower:
            let p = desk!.panels[0]
            (lit, middle) = (CGSize(width: p.w, height: p.h), p.h / 2)
        }
    }

    /// From the back to the front.
    var pieces: [Part] {
        switch kind.body {
        case .laptop: [.ground, .lid, .front, .deck]
        case .iMac: [.ground, .neck, .lid]
        case .box: [.ground, .lid, .front, .deck]
        case .tower: [.ground, .neck, .flank, .lid, .front]
        }
    }
    /// Stands before the picture.
    func before(_ p: Part) -> Bool { desk != nil && (p == .front || p == .deck || desk!.alone && p != .lid) }

    /// `lid`: 0 closed … 1 open.
    func plane(_ p: Part, lid: Double = 1) -> Plane {
        if let desk {
            switch p {
            case .ground: return .level(0)
            case .lid, .bezel: return .upright(0)
            case .deck: return .level(kind.h)
            case .front: return .upright(kind.body == .tower ? desk.z : desk.z + kind.d / 2)
            case .neck: return .upright(desk.z - kind.d + 34)
            case .flank: return Plane(o: [desk.x - kind.w / 2, 0, 0], y: [0, 1, 0], x: [0, 0, 1])
            }
        }
        switch (p, kind.body) {
        case (.ground, _): return .level(0)
        case (.lid, .laptop), (.bezel, .laptop):
            let a = MacPainter.angle(lid: lid), sink = 5 * MacPainter.smooth(0.3, 1.6, a), y = SIMD3(0, sin(a), cos(a))
            return Plane(o: SIMD3(0, kind.h - kind.lid, kind.hinge) - sink * y, y: y)
        case (.lid, _), (.bezel, _): return .upright(0)
        case (.neck, _):
            let foot = SIMD3(0.0, 4.5, -68), top = SIMD3(0.0, 124, -14)
            return Plane(o: foot, y: simd_normalize(top - foot))
        case (.front, _), (.flank, _): return .upright(kind.d / 2)
        case (.deck, .laptop): return .level(kind.h - kind.lid)
        case (.deck, _): return .level(kind.h)
        }
    }

    // MARK: The camera

    struct Camera {
        var tilt: Double
        /// What it looks at (the middle of the screen), how far that is, and how far above and beside the axis it stands.
        var target: SIMD3<Double>, distance: Double, rise: Double, side = 0.0
        /// Points on the display per millimetre at the target, and where the target is on the display.
        var scale: Double, at: CGPoint

        /// From a point of the plane to one of the display (times its depth).
        func sees(_ p: Plane) -> simd_double3x3 {
            let s = sin(tilt), c = cos(tilt)
            func turn(_ v: SIMD3<Double>) -> SIMD3<Double> { [v.x, v.y * c - v.z * s, v.y * s + v.z * c] }
            let f = scale * distance, cx = at.x - scale * side, cy = at.y + scale * rise
            // Seen from the camera: x right, y up, z towards it.
            let m = simd_double3x3(turn(p.x), turn(p.y), turn(p.o - target) + [side, rise, -distance])
            return simd_double3x3(rows: [[f, 0, -cx], [0, -f, -cy], [0, 0, -1]]) * m
        }
    }

    /// The home page's camera (the painter's), its page being put on the display by `page`.
    func home(_ page: CGAffineTransform) -> Camera {
        if let desk {
            return Camera(tilt: 0, target: target, distance: desk.away, rise: middle - desk.eye, side: aside,
                          scale: desk.scale(0) * page.a, at: desk.on(aside, middle, 0).applying(page))
        }
        let target = self.target, s = sin(MacPainter.tilt), c = cos(MacPainter.tilt)
        let rise = target.y * c - target.z * s, distance = MacPainter.distance - (target.y * s + target.z * c)
        let scale = k * page.a * MacPainter.distance / distance
        let foot = CGPoint(x: 220, y: kind.floor).applying(page)
        return Camera(tilt: MacPainter.tilt, target: target, distance: distance, rise: rise, scale: scale, at: CGPoint(x: foot.x, y: foot.y - scale * rise))
    }

    /// Straight in front of the screen, the picture filling `place` on the display.
    func close(_ place: CGRect) -> Camera {
        let p = plane(.lid), tilt = atan2(-p.y.z, p.y.y)
        let w = picture(place).width, scale = place.width / w
        // What stands on the desk before the displays stays before the camera.
        let far = desk.map { $0.nearest + 0.3 * ($0.away - $0.nearest) } ?? 0
        return Camera(tilt: tilt, target: target, distance: max(Self.near * w, far), rise: 0, scale: scale, at: CGPoint(x: place.midX, y: place.midY))
    }

    private var target: SIMD3<Double> { let p = plane(.lid); return p.o + aside * p.x + middle * p.y }

    /// How near it comes, in widths of the picture: about where one's eyes are.
    static let near = 1.4

    /// The live picture on the screen, in millimetres: all of it, with black beside it should the shape differ.
    func picture(_ place: CGRect) -> CGSize {
        let r = place.width / max(1, place.height), w = min(lit.width, lit.height * r)
        return CGSize(width: w, height: w / r)
    }

    /// The camera on its way. Sizes and distances change by the same factor every moment, as they do for a camera that
    /// moves evenly towards something.
    static func between(_ a: Camera, _ b: Camera, _ u: Double) -> Camera {
        func mix(_ x: Double, _ y: Double) -> Double { x + (y - x) * u }
        func grow(_ x: Double, _ y: Double) -> Double { x * pow(y / x, u) }
        return Camera(tilt: mix(a.tilt, b.tilt), target: a.target, distance: grow(a.distance, b.distance), rise: mix(a.rise, b.rise), side: mix(a.side, b.side),
                      scale: grow(a.scale, b.scale), at: CGPoint(x: mix(a.at.x, b.at.x), y: mix(a.at.y, b.at.y)))
    }

    /// How a piece painted for `home` has to be bent, in the points of the display, to be what `now` sees of it.
    func bend(_ p: Part, home: Camera, now: Camera, lid: Double = 1, sunk: Double = 0) -> simd_double3x3 {
        var there = plane(p, lid: lid)
        there.o.y -= sunk
        return now.sees(there) * home.sees(plane(p)).inverse
    }

    /// The same for something laid out flat at `place` that is to be on the screen, `width` millimetres wide; `sunk` that
    /// many of them into the desk.
    func bend(flat place: CGRect, width: Double, now: Camera, lid: Double = 1, sunk: Double = 0) -> simd_double3x3 {
        let s = width / place.width
        let onScreen = simd_double3x3(rows: [[s, 0, aside - place.midX * s], [0, -s, middle - sunk + place.midY * s], [0, 0, 1]])
        return now.sees(plane(.lid, lid: lid)) * onScreen
    }
}

/// The movement along that way: a spring that starts without a jerk, never swings past its end, and can be sent the
/// other way in the middle of it without a jump in place, speed or push.
struct Glide {
    let target: Double, pace: Double
    private let a: Double, b: Double, c: Double

    init(from u: Double = 0, speed v: Double = 0, push: Double = 0, to target: Double, pace w: Double) {
        self.target = target
        pace = w
        a = u - target
        b = v + w * a
        c = (push + 2 * w * b - w * w * a) / 2
    }

    func at(_ t: Double) -> (u: Double, speed: Double, push: Double) {
        let t = max(0, t), w = pace, e = exp(-w * t), p = a + b * t + c * t * t, d = b + 2 * c * t
        return (target + p * e, (d - w * p) * e, (2 * c - 2 * w * d + w * w * p) * e)
    }

    /// When nothing more can be seen of it.
    var duration: Double {
        var t = 0.0
        while t < 2, { let s = at(t); return abs(s.u - target) > 0.0005 || abs(s.speed) > 0.02 }() { t += 1.0 / 120 }
        return t
    }

    /// The moment from which it is never further away than `d`.
    func reaches(within d: Double) -> Double {
        var t = duration
        while t > 0, abs(at(t).u - target) < d { t -= 1.0 / 120 }
        return max(0, t)
    }
}

extension CATransform3D {
    /// `m` for a layer standing at `anchor` of its parent.
    init(_ m: simd_double3x3, around anchor: CGPoint) {
        let there = simd_double3x3(rows: [[1, 0, anchor.x], [0, 1, anchor.y], [0, 0, 1]])
        let back = simd_double3x3(rows: [[1, 0, -anchor.x], [0, 1, -anchor.y], [0, 0, 1]])
        var h = back * m * there
        h = h * (1 / h[2][2])
        self.init(m11: h[0][0], m12: h[0][1], m13: 0, m14: h[0][2],
                  m21: h[1][0], m22: h[1][1], m23: 0, m24: h[1][2],
                  m31: 0, m32: 0, m33: 1, m34: 0,
                  m41: h[2][0], m42: h[2][1], m43: 0, m44: 1)
    }
}
