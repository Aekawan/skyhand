import RemoteProtocol
import SwiftUI

/// Draws a Mac on a desk. The world is in millimetres (x right, y up, z towards the viewer, the desk is
/// y = 0), seen from 17° above; the result is in points, on a page 440 points wide.
///
/// The sizes are Apple's (support.apple.com, Tech Specs; the lit part of a screen from its pixels), the colour is the
/// Mac's own (`MacFinish`), neutral graphite when it isn't known. No logo, no lettering, and nothing of Apple's in it:
/// shape and colour say which Mac it is, its light says how it is.
struct MacPainter {
    typealias Shape = MacModel.Shape
    typealias RGB = (Double, Double, Double)

    enum Body { case laptop, iMac, box, tower }
    struct Kind {
        var body: Body
        /// Width, depth, height, corner radius.
        var w: Double, d: Double, h: Double, r: Double
        /// Its width on the page (Macs without a screen: in front of their displays, see `MacDesk`).
        var px: Double

        // Laptops.
        var lid = 4.0
        /// The lit part, and the black above it.
        var screen = (w: 0.0, h: 0.0), above = 5.0
        var notch = false
        var pad = (w: 0.0, d: 0.0)
        /// Black ground under the keys, and the width of the holes beside them.
        var well = false, speakers = 0.0
        var touchBar = false
        /// Bodies that get thinner towards the front: how much of the edge is seen there.
        var lip: Double?
        /// Laptops: the length of the lid, and where it turns.
        var lidLength: Double { d * 0.985 }
        var hinge: Double { -d / 2 + 2 }
        /// Where it stands, from the top of a 956-point page.
        var floor: Double { switch body { case .laptop: 590; case .iMac: 606; case .box, .tower: 636 } }
    }

    static func kind(_ s: Shape) -> Kind {
        switch s {
        case .pro14: Kind(body: .laptop, w: 312.6, d: 221.2, h: 15.5, r: 12, px: 372, lid: 4.4, screen: (302.4, 196.4), above: 4.6,
                          notch: true, pad: (130, 81), well: true, speakers: 9)
        case .pro16: Kind(body: .laptop, w: 355.7, d: 248.1, h: 16.8, r: 12, px: 396, lid: 4.6, screen: (345.6, 223.4), above: 4.6,
                          notch: true, pad: (160, 100), well: true, speakers: 28)
        case .air13: Kind(body: .laptop, w: 304.1, d: 215, h: 11.3, r: 12, px: 362, lid: 3.8, screen: (290.3, 188.7), above: 6.4,
                          notch: true, pad: (125, 81))
        case .air15: Kind(body: .laptop, w: 340.4, d: 237.6, h: 11.5, r: 12, px: 386, lid: 3.8, screen: (326.6, 211.4), above: 6.4,
                          notch: true, pad: (150, 96))
        case .pro13: Kind(body: .laptop, w: 304.1, d: 212.4, h: 15.6, r: 10, px: 362, lid: 4.4, screen: (286.4, 179), above: 11,
                          pad: (134, 83), speakers: 8, touchBar: true, lip: 6.5)
        case .pro16Old: Kind(body: .laptop, w: 357.9, d: 245.9, h: 16.2, r: 10, px: 396, lid: 4.4, screen: (345.3, 215.8), above: 8,
                             pad: (160, 100), speakers: 28, touchBar: true, lip: 7)
        case .airOld: Kind(body: .laptop, w: 304.1, d: 212.4, h: 16.1, r: 10, px: 362, lid: 4, screen: (286.4, 179), above: 11,
                           pad: (121, 81), speakers: 6, lip: 2.6)
        case .neo: Kind(body: .laptop, w: 297.5, d: 206.4, h: 12.7, r: 14, px: 356, lid: 4.2, screen: (279.3, 174.7), above: 8.5,
                        pad: (122, 76))
        case .iMac: Kind(body: .iMac, w: 547, d: 147, h: 461, r: 11, px: 352)
        case .iMacOld: Kind(body: .iMac, w: 650, d: 203, h: 516, r: 17, px: 366)
        case .mini: Kind(body: .box, w: 127, d: 127, h: 50, r: 30, px: 120)
        case .miniOld: Kind(body: .box, w: 197, d: 197, h: 36, r: 32, px: 160)
        case .studio: Kind(body: .box, w: 197, d: 197, h: 95, r: 33, px: 160)
        case .macPro: Kind(body: .tower, w: 218, d: 450, h: 529, r: 9, px: 98)
        }
    }

    /// What a body is made of. `body`: its colour where the light falls on it.
    struct Skin {
        var body: RGB
        /// Dark metal shows its shape by what it mirrors, not by its own colour.
        var mirror = 0.0
        /// The iMac's front, below the screen.
        var chin: RGB?

        static let graphite = Skin(body: (150, 150, 153))
        static func of(_ f: MacFinish?) -> Skin {
            switch f {
            case nil: graphite
            case .silver?: Skin(body: (212, 213, 216), chin: (233, 234, 235))
            case .spaceGray?: Skin(body: (146, 146, 151), mirror: 10)
            case .spaceBlack?: Skin(body: (60, 59, 62), mirror: 46)
            case .starlight?: Skin(body: (220, 211, 198))
            case .midnight?: Skin(body: (56, 66, 84), mirror: 44)
            case .skyBlue?: Skin(body: (180, 199, 217))
            case .gold?: Skin(body: (230, 193, 173))
            case .roseGold?: Skin(body: (226, 184, 176))
            case .indigo?: Skin(body: (78, 92, 121), mirror: 26)
            case .citrus?: Skin(body: (222, 220, 136))
            case .blush?: Skin(body: (230, 203, 201))
            case .blue?: Skin(body: (170, 194, 224), chin: (220, 230, 243))
            case .green?: Skin(body: (172, 208, 187), chin: (220, 236, 226))
            case .pink?: Skin(body: (246, 190, 204), chin: (255, 230, 236))
            case .yellow?: Skin(body: (245, 227, 172), chin: (253, 246, 218))
            case .orange?: Skin(body: (237, 178, 150), chin: (255, 228, 215))
            case .purple?: Skin(body: (193, 189, 227), chin: (227, 225, 242))
            }
        }
    }

    static func lerp(_ a: Double, _ b: Double, _ t: Double) -> Double { a + (b - a) * t }
    static func smooth(_ a: Double, _ b: Double, _ t: Double) -> Double {
        let t = min(1, max(0, (t - a) / (b - a)))
        return t * t * (3 - 2 * t)
    }

    /// `lid` 0 closed … 1 open (laptops); for a Mac without a screen see `MacDesk`. `light` 0…1: the screen.
    /// `lamp`: the little light on the front; `slit`: light through a lid that is almost closed.
    struct Pose { var lid = 1.0, light = 1.0, lamp = 1.0, slit = 0.0 }

    /// The flat pieces of a Mac, for a camera that moves around it (`MacScene`): all of them together, in the order of
    /// `MacScene.pieces`, are the whole drawing.
    enum Part { case ground, lid, neck, flank, front, deck, bezel }

    let c: GraphicsContext
    let shape: Shape, kind: Kind, skin: Skin, known: Bool
    private let cx: Double, floor: Double, k: Double
    private let light: Double
    let pose: Pose, glow: MacGlow, part: Part?
    /// A Mac without a screen of its own: its displays, and where it stands.
    let place: MacDesk?
    static let tilt = 17 * Double.pi / 180, distance = 1700.0
    private static let sn = sin(tilt), cs = cos(tilt)
    /// How far a lid opens.
    static let opened = 109 * Double.pi / 180

    /// Draws it and returns the frame of its screen on the page (nil: it has none).
    @discardableResult
    static func draw(_ shape: Shape, _ finish: MacFinish?, in c: GraphicsContext, cx: Double, scale: Double = 1, pose: Pose, glow: MacGlow) -> CGRect? {
        MacPainter(shape, finish, c, cx, scale, pose, glow, nil).draw()
    }

    /// One piece of it, open and lit, where it is in the whole drawing.
    static func draw(_ part: Part, of shape: Shape, _ finish: MacFinish?, in c: GraphicsContext, cx: Double, scale: Double, glow: MacGlow) {
        MacPainter(shape, finish, c, cx, scale, Pose(), glow, part).draw()
    }

    /// The Macs without a screen of their own, and what stands around them.
    static func draw(_ desk: MacDesk, _ finish: MacFinish?, in c: GraphicsContext, pose: Pose = Pose(), glow: MacGlow, part: Part? = nil) {
        MacPainter(desk.shape, finish, c, 220, 1, pose, glow, part, desk).drawDesk()
    }

    private init(_ shape: Shape, _ finish: MacFinish?, _ c: GraphicsContext, _ cx: Double, _ scale: Double, _ pose: Pose, _ glow: MacGlow, _ part: Part?,
                 _ place: MacDesk? = nil) {
        self.c = c
        self.place = place
        self.part = part
        skin = Skin.of(finish)
        known = finish != nil
        self.shape = shape
        kind = Self.kind(shape)
        self.cx = cx
        floor = kind.floor
        k = kind.px / kind.w * scale
        self.pose = pose
        self.glow = glow
        light = kind.body == .laptop ? Self.smooth(0.08, 0.7, pose.lid) * pose.light : pose.light
    }

    func draws(_ p: Part) -> Bool { part == nil || part == p }

    // MARK: Geometry

    private func P(_ x: Double, _ y: Double, _ z: Double) -> CGPoint {
        let Y = y * Self.cs - z * Self.sn, Z = y * Self.sn + z * Self.cs, s = Self.distance / (Self.distance - Z)
        return CGPoint(x: cx + x * s * k, y: floor - Y * s * k)
    }

    /// A rounded rectangle around the origin.
    func rr(_ w: Double, _ h: Double, _ r: Double, _ n: Int = 9) -> [(Double, Double)] {
        var p: [(Double, Double)] = []
        for (q, (a, b)) in [(1.0, 1.0), (-1, 1), (-1, -1), (1, -1)].enumerated() {
            for i in 0...n {
                let t = (Double(q) + Double(i) / Double(n)) * .pi / 2
                p.append((a * (w / 2 - r) + cos(t) * r, b * (h / 2 - r) + sin(t) * r))
            }
        }
        return p
    }

    /// The same, with other corners at the top than at the bottom.
    private func plate(_ w: Double, _ h: Double, top: Double, bottom: Double) -> [(Double, Double)] {
        let n = 6
        var p: [(Double, Double)] = []
        for (q, (a, b)) in [(1.0, 1.0), (-1, 1), (-1, -1), (1, -1)].enumerated() {
            let r = b > 0 ? top : bottom
            for i in 0...n {
                let t = (Double(q) + Double(i) / Double(n)) * .pi / 2
                p.append((a * (w / 2 - r) + cos(t) * r, b * (h / 2 - r) + sin(t) * r))
            }
        }
        return p
    }

    func hull(_ points: [CGPoint]) -> [CGPoint] {
        let p = points.sorted { $0.x != $1.x ? $0.x < $1.x : $0.y < $1.y }
        func half(_ q: [CGPoint]) -> [CGPoint] {
            var h: [CGPoint] = []
            for v in q {
                while h.count > 1, case let a = h[h.count - 2], case let b = h[h.count - 1],
                      (b.x - a.x) * (v.y - a.y) - (b.y - a.y) * (v.x - a.x) <= 0 { h.removeLast() }
                h.append(v)
            }
            h.removeLast()
            return h
        }
        return half(p) + half(p.reversed())
    }

    private func box(_ p: [CGPoint]) -> CGRect {
        let x = p.map(\.x), y = p.map(\.y)
        return CGRect(x: x.min()!, y: y.min()!, width: x.max()! - x.min()!, height: y.max()! - y.min()!)
    }

    func path(_ p: [CGPoint]) -> Path { Path { $0.addLines(p); $0.closeSubpath() } }

    // MARK: Paint

    /// Everything the light touches gets brighter with it.
    private func v(_ dark: Double, _ lit: Double) -> Double { Self.lerp(dark, lit, light) }
    private func gray(_ v: Double, _ a: Double = 1) -> Color { Color(.sRGB, red: v / 255, green: v / 255, blue: min(255, v + 3) / 255, opacity: a) }
    /// The body: `v` as for the graphite one (150 is full light), in the colour of this Mac.
    private func metal(_ v: Double, _ a: Double = 1) -> Color {
        // Dark metal would be lost in a dark room: it keeps more of its little light.
        let t = skin.mirror > 20 ? pow(v / 150, 0.6) : v / 150, m = skin.mirror * max(0, v - 118) / 40
        func one(_ x: Double) -> Double { min(255, x * t + m) / 255 }
        return Color(.sRGB, red: one(skin.body.0), green: one(skin.body.1), blue: one(skin.body.2), opacity: a)
    }
    private func shade(_ c: RGB, _ t: Double) -> Color { Color(.sRGB, red: min(1, c.0 * t / 255), green: min(1, c.1 * t / 255), blue: min(1, c.2 * t / 255)) }
    private func white(_ a: Double) -> Color { .white.opacity(a) }
    private func tint(_ a: Double) -> Color { glow.color(a) }

    func fill(_ p: [CGPoint], _ s: GraphicsContext.Shading) { c.fill(path(p), with: s) }
    func fill(_ p: [CGPoint], _ color: Color) { c.fill(path(p), with: .color(color)) }
    func line(_ p: [CGPoint], _ color: Color, _ w: Double = 1) { c.stroke(path(p), with: .color(color), lineWidth: w) }

    private func across(_ half: Double, _ stops: [(Double, Double)]) -> GraphicsContext.Shading {
        gradient(CGPoint(x: cx - half, y: 0), CGPoint(x: cx + half, y: 0), stops.map { ($0.0, metal($0.1)) })
    }
    private func down(_ y0: Double, _ y1: Double, _ stops: [(Double, Double)]) -> GraphicsContext.Shading {
        gradient(CGPoint(x: 0, y: y0), CGPoint(x: 0, y: y1), stops.map { ($0.0, metal($0.1)) })
    }
    func gradient(_ a: CGPoint, _ b: CGPoint, _ stops: [(Double, Color)]) -> GraphicsContext.Shading {
        .linearGradient(Gradient(stops: stops.map { .init(color: $0.1, location: $0.0) }), startPoint: a, endPoint: b)
    }

    private func shadow(_ w: Double, _ d: Double, _ z: Double = 0) {
        let a = P(-w / 2, 0, z), b = P(w / 2, 0, z), f = P(0, 0, z + d / 2), q = P(0, 0, z - d / 2)
        Self.oval(c, CGPoint(x: (a.x + b.x) / 2, y: (f.y + q.y) / 2), (b.x - a.x) / 2 * 1.12, (f.y - q.y) / 2 * 1.35,
                  [(0, .black.opacity(0.85)), (0.55, .black.opacity(0.85)), (1, .black.opacity(0))])
    }

    static func oval(_ c: GraphicsContext, _ center: CGPoint, _ rx: Double, _ ry: Double, _ stops: [(Double, Color)]) {
        var c = c
        c.translateBy(x: center.x, y: center.y)
        c.scaleBy(x: rx, y: ry)
        c.fill(Path(ellipseIn: CGRect(x: -1, y: -1, width: 2, height: 2)),
               with: .radialGradient(Gradient(stops: stops.map { .init(color: $0.1, location: $0.0) }), center: .zero, startRadius: 0, endRadius: 1))
    }

    /// Its light on the desk.
    private func spill(_ y: Double, _ rx: Double, _ ry: Double, _ a: Double) {
        guard a > 0 else { return }
        Self.oval(c, CGPoint(x: cx, y: y), rx, ry, [(0, 1), (0.3, 0.62), (0.6, 0.22), (1, 0)].map { ($0.0, tint(a * $0.1)) })
    }

    private func slab(_ w: Double, _ d: Double, _ r: Double, _ y0: Double, _ y1: Double, _ side: GraphicsContext.Shading, _ top: GraphicsContext.Shading) {
        let q = rr(w, d, r), hi = q.map { P($0.0, y1, $0.1) }
        fill(hull(q.map { P($0.0, y0, $0.1) } + hi), side)
        fill(hi, top)
    }

    func dot(_ p: CGPoint, _ r: Double, _ color: Color) {
        c.fill(Path(ellipseIn: CGRect(x: p.x - r, y: p.y - r, width: r * 2, height: r * 2)), with: .color(color))
    }

    // MARK: The Macs

    private func draw() -> CGRect? {
        switch kind.body {
        case .laptop: laptop()
        case .iMac: iMac()
        case .box, .tower: nil   // `MacDesk`
        }
    }

    /// The screen: dark glass, or the Mac's desktop picture.
    private func lit(_ screen: [CGPoint]) -> CGRect {
        let b = box(screen)
        fill(screen, gray(13))
        if light > 0 {
            var c = c
            c.clip(to: path(screen))
            c.opacity = light
            glow.paint(c, b)
        } else {
            fill(screen, gradient(b.origin, CGPoint(x: b.maxX, y: b.maxY), [(0, white(0.05)), (0.45, white(0.02)), (0.451, white(0)), (1, white(0))]))
        }
        return b
    }

    private func laptop() -> CGRect? {
        let w = kind.w, d = kind.d, r = kind.r, lh = kind.lid, bh = kind.h - lh, half = kind.px / 2
        let wake = pose.lid
        let a = Self.angle(lid: wake)
        let front = P(0, 0, d / 2).y
        if draws(.ground) {
            spill(front + 16, kind.px * 0.62, 58, 0.34 * light)
            shadow(w, d)
        }
        // The lid turns around the back edge; the shell is always on the far side of the glass. The further it is
        // open, the deeper its lower edge goes down behind the body.
        let open = a > 0.30   // from there on the viewer looks at the glass, and the lid is behind everything else
        let vy = sin(a), vz = cos(a), L = kind.lidLength, z0 = kind.hinge, sink = 5 * Self.smooth(0.3, 1.6, a), o = rr(w, L, r)
        func on(_ x: Double, _ t: Double) -> CGPoint { P(x, bh + (t - sink) * vy, z0 + (t - sink) * vz) }   // t: from the hinge up
        let shell = o.map { P($0.0, bh + ($0.1 + L / 2 - sink) * vy + lh * vz, z0 + ($0.1 + L / 2 - sink) * vz - lh * vy) }
        let glass = o.map { on($0.0, $0.1 + L / 2) }
        var screen: CGRect?
        if open, draws(.lid) {
            fill(hull(shell + glass), across(half, [(0, v(34, 62)), (0.5, v(84, 130)), (1, v(34, 62))]))
            screen = openLid(on, L)
        }
        if part == .bezel { bezel(on, L) }
        guard draws(.front) || draws(.deck) else { return screen }

        // The body, down to its feet; one that gets thinner towards the front stands clear of the desk there.
        let under = kind.lip.map { bh - $0 } ?? 1.2
        if part == .deck {
        } else if kind.lip == nil {
            for s in [-1.0, 1] {
                let q = P(s * w * 0.4, 0, d * 0.42)
                c.fill(Path(CGRect(x: q.x - 13, y: q.y - 3, width: 26, height: 3.4)), with: .color(.black))
            }
        } else {
            fill(hull(rr(w * 0.96, d * 0.9, r).map { P($0.0, 1, $0.1) } + rr(w * 0.98, d * 0.98, r).map { P($0.0, under + 0.5, $0.1) }), metal(v(9, 15)))
        }
        let top = rr(w, d, r).map { P($0.0, bh, $0.1) }, bend = min(4, (bh - under) * 0.5)
        let body = hull(top + rr(w, d, r).map { P($0.0, under + bend, $0.1) } + rr(w - bend * 1.3, d - bend * 1.3, r).map { P($0.0, under, $0.1) })
        if draws(.front) {
            fill(body, across(half, [(0, v(30, 58)), (0.035, v(66, 150)), (0.10, v(54, 108)), (0.5, v(64, 134)), (0.90, v(54, 108)), (0.965, v(66, 150)), (1, v(30, 58))]))
            edge(body, bh, under)
        }
        if part == .front {   // what lies on the top belongs to the deck, but for a hair under its edge
            var rest = c
            rest.blendMode = .destinationOut
            rest.fill(path(top.map { CGPoint(x: $0.x, y: $0.y - 0.7) }), with: .color(.black))
            return screen
        }
        fill(top, down(P(0, bh, -d / 2).y, P(0, bh, d / 2).y, [(0, v(40, 122)), (0.55, v(47, 108)), (1, v(56, 100))]))
        if a > 0.02 { deck(bh) }
        if !open {
            fill(hull(shell + glass), across(half, [(0, v(34, 62)), (0.5, v(84, 130)), (1, v(34, 62))]))
            let b = box(shell)
            fill(shell, gradient(CGPoint(x: cx - kind.px * 0.4, y: b.minY), CGPoint(x: cx + kind.px * 0.4, y: b.maxY),
                                 [(0, metal(70)), (0.42, metal(56)), (0.5, metal(50)), (1, metal(40))]))
            line(shell, white(skin.mirror > 20 ? 0.22 : 0.14), 0.8)
            if pose.slit > 0 {
                let e0 = P(-w * 0.47, bh + 1, d / 2), e1 = P(w * 0.47, bh + 1, d / 2)
                let height = max(1.6, L * sin(a) * k * 0.92)
                c.fill(Path(CGRect(x: e0.x, y: e0.y - height, width: e1.x - e0.x, height: height)),
                       with: gradient(CGPoint(x: e0.x, y: 0), CGPoint(x: e1.x, y: 0),
                                      [(0, 0), (0.18, 1), (0.82, 1), (1, 0)].map { ($0.0, tint($0.1 * pose.slit)) }))
                spill(front + 10, kind.px * 0.5, 30, 0.30 * pose.slit)
            }
        }
        return screen
    }

    /// The angle between the screen and the keyboard, in radians.
    static func angle(lid: Double) -> Double { lerp(0, opened, lid < 0.12 ? lid * 0.6 : lerp(0.072, 1, (lid - 0.12) / 0.88)) }

    /// The black glass around the lit part, the notch and the camera: what stays in front of a live picture.
    private func bezel(_ on: (Double, Double) -> CGPoint, _ L: Double) {
        let low = L - kind.above - kind.screen.h, round = kind.notch ? 3.4 : shape == .neo ? 3.0 : 0.3
        // Further down the lid is behind the body.
        let end = low * 0.62
        var c = c
        c.clip(to: path([on(-kind.w, end), on(kind.w, end), on(kind.w, L + 20), on(-kind.w, L + 20)]))
        var p = path(rr(kind.w - 1.8, L - 1.8, kind.r - 0.9).map { on($0.0, $0.1 + L / 2) })
        p.addPath(path(plate(kind.screen.w, kind.screen.h, top: round, bottom: 0.3).map { on($0.0, $0.1 + low + kind.screen.h / 2) }))
        c.fill(p, with: .color(gray(4)), style: FillStyle(eoFill: true))
        eye(on, low + kind.screen.h)
    }

    private func openLid(_ on: (Double, Double) -> CGPoint, _ L: Double) -> CGRect {
        let w = kind.w, r = kind.r
        // A thin rim of metal, black glass, and below the screen the darker cover of the hinge.
        fill(rr(w, L, r).map { on($0.0, $0.1 + L / 2) }, metal(v(60, 138)))
        fill(rr(w - 1.8, L - 1.8, r - 0.9).map { on($0.0, $0.1 + L / 2) }, gray(4))
        let low = L - kind.above - kind.screen.h
        fill([on(-w / 2 + r, 1), on(w / 2 - r, 1), on(w / 2 - 2, low * 0.62), on(-w / 2 + 2, low * 0.62)], gray(v(9, 14)))
        let round = kind.notch ? 3.4 : shape == .neo ? 3.0 : 0.3
        let b = lit(plate(kind.screen.w, kind.screen.h, top: round, bottom: 0.3).map { on($0.0, $0.1 + low + kind.screen.h / 2) })
        eye(on, low + kind.screen.h)
        return b
    }

    /// Notch and camera; `top`: the upper edge of the lit part.
    private func eye(_ on: (Double, Double) -> CGPoint, _ top: Double) {
        if kind.notch {
            fill(plate(37, 7.4, top: 0.1, bottom: 1.8).map { on($0.0, $0.1 + top - 2.6) }, gray(4))
            dot(on(0, top - 2.6), 1.5, Color(.sRGB, red: 0.10, green: 0.11, blue: 0.15))
        } else {
            dot(on(0, top + kind.above / 2), 1.3, Color(.sRGB, red: 0.11, green: 0.12, blue: 0.16))
        }
    }

    /// The front edge: round at the top and the bottom, with the notch for the thumb.
    private func edge(_ body: [CGPoint], _ bh: Double, _ under: Double) {
        let d = kind.d, y0 = P(0, bh, d / 2).y, y1 = P(0, under, d / 2).y
        var side = c
        side.clip(to: path(body))
        // Only what is below the deck.
        side.fill(Path(CGRect(x: cx - kind.px, y: y0, width: kind.px * 2, height: y1 - y0 + 2)),
                  with: gradient(CGPoint(x: 0, y: y0), CGPoint(x: 0, y: y1),
                                 [(0, white(0.30 * light + 0.05)), (0.13, white(0.06 * light)), (0.4, .black.opacity(0.02)), (0.78, .black.opacity(0.30)), (1, .black.opacity(0.62))]))
        let deep = min(3.6, (bh - under) * 0.5), e = P(26, bh, d / 2).x - cx, h = P(0, bh - deep, d / 2).y - y0, r = min(h, 3.5)
        let cut = Path {
            $0.move(to: CGPoint(x: cx - e, y: y0 - 0.4))
            $0.addLine(to: CGPoint(x: cx + e, y: y0 - 0.4))
            $0.addQuadCurve(to: CGPoint(x: cx + e - r * 1.6, y: y0 + h), control: CGPoint(x: cx + e - r * 0.7, y: y0 + h))
            $0.addLine(to: CGPoint(x: cx - e + r * 1.6, y: y0 + h))
            $0.addQuadCurve(to: CGPoint(x: cx - e, y: y0 - 0.4), control: CGPoint(x: cx - e + r * 0.7, y: y0 + h))
        }
        c.fill(cut, with: down(y0, y0 + h, [(0, v(26, 52)), (0.45, v(56, 116)), (1, v(84, 190))]))
        c.stroke(cut, with: .color(.black.opacity(0.35)), lineWidth: 0.5)
    }

    /// The rows of an American keyboard, in key widths: 14.5 to a row, on every MacBook.
    private static let rows: [[Double]] = [
        [1.5] + Array(repeating: 1, count: 13),
        Array(repeating: 1, count: 13) + [1.5],
        [1.5] + Array(repeating: 1, count: 13),
        [1.75] + Array(repeating: 1, count: 11) + [1.75],
        [2.25] + Array(repeating: 1, count: 10) + [2.25],
        [1, 1, 1, 1.25, 5, 1.25, 1],
    ]

    /// Keyboard, speakers, trackpad, and the screen's light on them.
    private func deck(_ bh: Double) {
        let w = kind.w, d = kind.d
        func face(_ x0: Double, _ x1: Double, _ z0: Double, _ z1: Double, _ r: Double, _ n: Int = 9) -> [CGPoint] {
            rr(x1 - x0, z1 - z0, r, n).map { P($0.0 + (x0 + x1) / 2, bh + 0.1, $0.1 + (z0 + z1) / 2) }
        }
        if light > 0 {
            let q = face(-w / 2, w / 2, -d / 2, d / 2, kind.r)
            let y0 = CGPoint(x: 0, y: P(0, bh, -d / 2).y), y1 = CGPoint(x: 0, y: P(0, bh, d * 0.35).y)
            var soft = c
            soft.blendMode = .softLight
            soft.fill(path(q), with: gradient(y0, y1, [(0, tint(0.42 * light)), (1, tint(0))]))
            fill(q, gradient(y0, y1, [(0, tint(0.2 * light)), (1, tint(0))]))
        }
        // Trackpad at the front, the keys behind it.
        let unit = 19.0, row = 18.4, pad = kind.pad, p1 = d / 2 - 5, p0 = p1 - pad.d, z1 = p0 - 7, z0 = z1 - row * 6 - 2, kw = unit * 14.5 / 2
        fill(face(-w * 0.435, w * 0.435, -d / 2 + 1, min(-d / 2 + 8, z0 - 2.5), 1.5), gray(v(5, 9)))   // the hinge
        let ground = face(-kw - 1.6, kw + 1.6, z0, z1, 3.4)
        if kind.well { fill(ground, gray(v(5, 8))) } else { fill(ground, .black.opacity(0.16)); line(ground, .black.opacity(0.20), 0.5) }
        var keys = Path(), shine = Path()
        func key(_ x: Double, _ width: Double, _ a: Double, _ b: Double) {
            let q = face(x + 1.2, x + width * unit - 1.2, a, b, 2, 3)
            keys.addPath(path(q))
            let l = P(x + 3, bh, a + 0.4), r = P(x + width * unit - 3, bh, a + 0.4)
            shine.move(to: l); shine.addLine(to: r)
        }
        for (i, widths) in Self.rows.enumerated() {
            let a = z0 + 1 + Double(i) * row + 1.1, b = a + row - 2.2
            var x = -kw
            if i == 0, kind.touchBar {
                fill(face(-kw + 1.2 + unit * 1.1, kw - 1.2 - unit * 1.1, a + 2, b - 1, 1.5), gray(v(6, 11)))
                key(-kw, 1, a + 2, b - 1); key(kw - unit, 1, a + 2, b - 1)
                continue
            }
            for width in widths { key(x, width, a, b); x += width * unit }
            if i == 5 {   // the arrows
                let m = (a + b) / 2
                key(x, 1, m + 0.4, b); key(x + unit, 1, a, m - 0.4); key(x + unit, 1, m + 0.4, b); key(x + unit * 2, 1, m + 0.4, b)
            }
        }
        if shape == .neo {
            let pale = (Self.lerp(skin.body.0, 255, 0.25), Self.lerp(skin.body.1, 255, 0.25), Self.lerp(skin.body.2, 255, 0.25))
            c.fill(keys, with: .color(shade(known ? pale : skin.body, v(0.26, 0.84))))
        } else {
            c.fill(keys, with: .color(gray(v(17, 27))))
            c.stroke(shine, with: .color(tint(0.20 * light)), lineWidth: 0.5)
        }
        if kind.speakers > 0 {
            var holes = Path()
            let columns = Int(kind.speakers / 2.2)
            for s in [-1.0, 1] {
                for i in 0...columns {
                    for j in 0..<34 {
                        let p = P(s * (kw + 4.5 + Double(i) * 2.2), bh, z0 + 1.5 + Double(j) * (row * 6 - 1) / 33)
                        holes.addEllipse(in: CGRect(x: p.x - 0.55, y: p.y - 0.32, width: 1.1, height: 0.64))
                    }
                }
            }
            c.fill(holes, with: .color(.black.opacity(0.62)))
        }
        let q = face(-pad.w / 2, pad.w / 2, p0, p1, 5)
        fill(q, gradient(CGPoint(x: 0, y: P(0, bh, p0).y), CGPoint(x: 0, y: P(0, bh, p1).y), [(0, white(0.02)), (1, white(0.02 + 0.06 * light))]))
        line(q, .black.opacity(0.42), 0.7)
        let e = [P(-pad.w / 2 + 5, bh, p1 + 0.5), P(pad.w / 2 - 5, bh, p1 + 0.5)]
        c.stroke(Path { $0.addLines(e) }, with: .color(white(0.05 + 0.22 * light)), lineWidth: 0.6)
    }

    /// An iMac's front in millimetres: its lower edge, height, the metal below the glass, and the lit part with its middle.
    static func iMacFace(_ shape: Shape) -> (y0: Double, h: Double, chin: Double, screen: (w: Double, h: Double), mid: Double) {
        let old = shape == .iMacOld, h = old ? 450.0 : 377, y0 = old ? 66.0 : 84, chin = old ? 61.0 : 57
        let sw = kind(shape).w - (old ? 52 : 25)
        return (y0, h, chin, (sw, old ? sw * 9 / 16 : 293.6), y0 + chin + (h - chin) / 2)
    }

    private func iMac() -> CGRect? {
        let old = shape == .iMacOld
        let w = kind.w, (y0, h, chin, (sw, sh), mid) = Self.iMacFace(shape), thick = 11.5, half = kind.px / 2, foot = kind.d
        if draws(.ground) {
            spill(P(0, 0, foot / 2).y + 22, kind.px * 0.6, 56, 0.32 * light)
            shadow(old ? 218 : 150, foot)
        }
        if !draws(.neck) {
        } else if old {   // the foot curves up into the neck
            slab(218, foot, 12, 0, 3, across(80, [(0, v(34, 70)), (0.5, v(78, 170)), (1, v(34, 70))]),
                 down(P(0, 3, -foot / 2).y, P(0, 3, foot / 2).y, [(0, v(34, 60)), (1, v(60, 156))]))
            let l = P(-62, y0 + 30, -30), r = P(62, y0 + 30, -30), bl = P(-92, 3, -10), br = P(92, 3, -10)
            c.fill(Path {
                $0.move(to: l); $0.addLine(to: r)
                $0.addQuadCurve(to: br, control: CGPoint(x: r.x + 1, y: br.y - 6)); $0.addLine(to: bl)
                $0.addQuadCurve(to: l, control: CGPoint(x: l.x - 1, y: bl.y - 6))
            }, with: down(l.y, bl.y, [(0, v(16, 26)), (0.5, v(34, 64)), (1, v(54, 128))]))
        } else {
            slab(130, foot, 5, 0, 4.5, across(50, [(0, v(40, 90)), (0.5, v(78, 165)), (1, v(40, 90))]),
                 down(P(0, 5, -foot / 2).y, P(0, 5, foot / 2).y, [(0, v(34, 66)), (1, v(56, 142))]))
            let neck = [P(-65, 4.5, -68), P(65, 4.5, -68), P(65, y0 + 40, -14), P(-65, y0 + 40, -14)]
            fill(neck, down(neck[2].y, neck[0].y, [(0, v(18, 34)), (0.6, v(34, 70)), (1, v(50, 112))]))
        }
        guard draws(.lid) || part == .bezel else { return nil }
        let q = rr(w, h, kind.r).map { ($0.0, $0.1 + y0 + h / 2) }
        let face = q.map { P($0.0, $0.1, 0) }
        fill(hull(q.map { P($0.0, $0.1, -thick) } + face), across(half, [(0, v(60, 100)), (0.5, v(96, 140)), (1, v(60, 100))]))
        // White around the screen on the coloured ones, black glass on the old ones.
        let pale = known && !old, glass = pale ? shade((238, 239, 241), v(0.20, 0.86)) : gray(old ? 5 : 11)
        fill(face, glass)
        let top = P(0, y0 + chin, 0).y, bottom = P(0, y0, 0).y
        var clipped = c
        clipped.clip(to: path(face))
        let band = Path(CGRect(x: cx - kind.px, y: top, width: kind.px * 2, height: bottom - top + 4))
        if pale, let chin = skin.chin {
            // The front is paler than the rest of the body, and between the two is what a photograph shows.
            let tone = (Self.lerp(skin.body.0, chin.0, 0.45), Self.lerp(skin.body.1, chin.1, 0.45), Self.lerp(skin.body.2, chin.2, 0.45))
            clipped.fill(band, with: gradient(CGPoint(x: 0, y: top), CGPoint(x: 0, y: bottom), [(0, shade(tone, v(0.22, 0.86))), (1, shade(tone, v(0.18, 0.74)))]))
        } else {
            clipped.fill(band, with: across(half, [(0, v(52, 96)), (0.5, v(66, old ? 138 : 122)), (1, v(52, 96))]))
        }
        clipped.fill(Path(CGRect(x: cx - kind.px, y: top - 0.4, width: kind.px * 2, height: 0.8)), with: .color(.black.opacity(pale ? 0.16 : 0.5)))
        line(face, white(Self.lerp(0.18, 0.3, light)))
        let screen = plate(sw, sh, top: 0.5, bottom: 0.5).map { P($0.0, $0.1 + mid, 0) }
        if part == .bezel {   // the same front with a hole where the live picture is
            var hole = c
            hole.blendMode = .destinationOut
            hole.fill(path(screen), with: .color(.black))
            return nil
        }
        let b = lit(screen)
        if pale { line(screen, .black.opacity(0.55), 0.8) }
        dot(P(0, y0 + h - (h - chin - sh) / 4, 0), 1.3, gray(pale ? 40 : 30))
        return b
    }
}

/// The light of one Mac: its desktop picture, or that picture's colours spread into a soft image where only those are
/// known, or plain ivory.
struct MacGlow {
    static let ivory = MacGlow(nil)
    private struct Source: Equatable { var light: MacLight?, picture: String? }
    @MainActor private static var made: [SavedHost.ID: (Source, MacGlow)] = [:]
    /// The same light is only worked out once.
    @MainActor static func of(_ host: SavedHost?) -> MacGlow {
        guard let host else { return ivory }
        let source = Source(light: host.light, picture: host.picture)
        if let (s, g) = made[host.id], s == source { return g }
        guard let name = host.picture else {
            let g = MacGlow(host.light)
            made[host.id] = (source, g)
            return g
        }
        guard let p = MacPictures.image(host.id) else { return MacGlow(host.light) }   // not while the iPhone is locked
        // Too dark to give light: it would look like a screen that is off.
        let g = MacLight(of: p).map { MacGlow($0, picture: p, name: name) } ?? ivory
        made[host.id] = (source, g)
        return g
    }

    /// Which desktop picture this is; nil: only its colours.
    let name: String?
    /// The same for the same light.
    let key: String

    private static let ivoryRGB: MacPainter.RGB = (235, 231, 222)
    /// Its colours, all as bright as a lit screen: on the whole, of its lower third, and at its sides.
    let average: MacPainter.RGB, low: MacPainter.RGB, left: MacPainter.RGB, right: MacPainter.RGB
    private let image: CGImage?, blurred: CGImage?
    /// Width by height; nil: only its colours are known.
    let aspect: Double?

    init(_ light: MacLight?, picture: CGImage? = nil, name: String? = nil) {
        self.name = name
        key = name ?? light.map { "\($0.colors)" } ?? ""
        aspect = picture.map { Double($0.width) / Double(max(1, $0.height)) }
        guard let light, light.isValid else {
            (average, low, left, right) = (Self.ivoryRGB, Self.ivoryRGB, Self.ivoryRGB, Self.ivoryRGB)
            (image, blurred) = (nil, nil)
            return
        }
        func mean(_ i: [Int], _ top: Double) -> MacPainter.RGB {
            let c = i.map { light.colors[$0] }, n = Double(i.count)
            let m = [16, 8, 0].map { s in c.reduce(0.0) { $0 + Double($1 >> s & 255) } / n }, k = top / max(1, m.max()!)
            return (min(255, m[0] * k), min(255, m[1] * k), min(255, m[2] * k))
        }
        /// Metal and wood take on a colour, but never all of it.
        func pale(_ c: MacPainter.RGB) -> MacPainter.RGB {
            let top = max(c.0, c.1, c.2), t = max(0.4, 1 - 0.2 * top / max(1, top - min(c.0, c.1, c.2)))   // dark green hills would turn it olive
            return (c.0 + (top - c.0) * t, c.1 + (top - c.1) * t, c.2 + (top - c.2) * t)
        }
        let w = MacLight.columns, all = Array(light.colors.indices)
        average = mean(all, 225)
        low = pale(mean(all.filter { $0 / w == MacLight.rows - 1 }, 210))
        left = pale(mean(all.filter { $0 % w == 0 && $0 >= w }, 225))
        right = pale(mean(all.filter { $0 % w == w - 1 && $0 >= w }, 225))
        let spread = Self.spread(light)
        image = picture ?? spread
        blurred = picture.flatMap(Self.blur) ?? spread
    }

    func color(_ a: Double) -> Color { Color(.sRGB, red: average.0 / 255, green: average.1 / 255, blue: average.2 / 255, opacity: a) }

    func paint(_ c: GraphicsContext, _ r: CGRect) {
        if let image {
            // Colours can be stretched; a picture is cut to the shape of the screen.
            let w = Double(image.width), h = Double(image.height), k = max(r.width / w, r.height / h)
            c.draw(Image(decorative: image, scale: 1).interpolation(.high),
                   in: name == nil ? r : CGRect(x: r.midX - w * k / 2, y: r.midY - h * k / 2, width: w * k, height: h * k))
        } else {
            c.fill(Path(r), with: .linearGradient(Gradient(colors: [color(1), Color(.sRGB, red: average.0 * 0.78 / 255, green: average.1 * 0.78 / 255, blue: average.2 * 0.78 / 255)]),
                                                  startPoint: r.origin, endPoint: CGPoint(x: r.minX, y: r.maxY)))
        }
    }

    /// The same as a polished desk mirrors it.
    func paintSoft(_ c: GraphicsContext, _ r: CGRect) {
        guard let blurred else { paint(c, r); return }
        c.draw(Image(decorative: blurred, scale: 1).interpolation(.high), in: r)
    }

    /// Made small and big again, once for each picture.
    private static func blur(_ image: CGImage) -> CGImage? {
        guard let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        var now = image
        for (w, h) in [(320, 192), (80, 48), (20, 12), (48, 29), (120, 72)] {
            guard let c = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
            c.interpolationQuality = .high
            c.draw(now, in: CGRect(x: 0, y: 0, width: w, height: h))
            guard let next = c.makeImage() else { return nil }
            now = next
        }
        return now
    }

    /// 12 colours → 96 × 64 pixels, through a cubic B-spline: no edges between them.
    private static func spread(_ light: MacLight) -> CGImage? {
        let w = 96, h = 64, n = MacLight.columns, m = MacLight.rows
        let px = light.colors.map { [Double($0 >> 16 & 255), Double($0 >> 8 & 255), Double($0 & 255)] }
        func basis(_ t: Double) -> [Double] {
            let u = 1 - t, t2 = t * t, t3 = t2 * t
            return [u * u * u / 6, (3 * t3 - 6 * t2 + 4) / 6, (-3 * t3 + 3 * t2 + 3 * t + 1) / 6, t3 / 6]
        }
        var out = [UInt8](repeating: 255, count: w * h * 4)
        for y in 0..<h {
            for x in 0..<w {
                let u = Double(x) / Double(w - 1) * Double(n - 1), v = Double(y) / Double(h - 1) * Double(m - 1)
                let bx = basis(u - u.rounded(.down)), by = basis(v - v.rounded(.down))
                var sum = [0.0, 0, 0]
                for a in 0..<4 {
                    for b in 0..<4 {
                        let p = px[min(m - 1, max(0, Int(v) + b - 1)) * n + min(n - 1, max(0, Int(u) + a - 1))], weight = bx[a] * by[b]
                        for i in 0..<3 { sum[i] += p[i] * weight }
                    }
                }
                for i in 0..<3 { out[(y * w + x) * 4 + i] = UInt8(min(255, max(0, sum[i]))) }
            }
        }
        guard let space = CGColorSpace(name: CGColorSpace.sRGB), let data = CGDataProvider(data: Data(out) as CFData) else { return nil }
        return CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: w * 4, space: space,
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue), provider: data,
                       decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }
}
