import RemoteProtocol
import SwiftUI

/// The desk of a Mac without a screen of its own: its displays as thin panels of their real size, showing its desktop
/// picture, and the Mac in front of them (a Mac Pro beside them). With none connected the Mac stands there alone.
///
/// Millimetres; the desk is y = 0 and the panels stand on z = 0. The camera looks straight ahead through a lens that is
/// moved up instead of being tilted, so a panel is always a plain rectangle.
struct MacDesk: Equatable {
    struct Panel: Equatable {
        /// Its middle, and its size.
        var x: Double, w: Double, h: Double
    }
    let shape: MacModel.Shape
    /// The main display first. Alone: the one that comes up behind the Mac on the way to its screen.
    let panels: [Panel]
    let alone: Bool
    /// Where the Mac stands: its middle, a Mac Pro's front.
    let x: Double, z: Double
    /// How high the camera is and how far from the panels, where the horizon is on the page, and points per millimetre
    /// at a distance of 1 mm.
    let eye: Double, away: Double, horizon: Double, focal: Double

    static func has(_ shape: MacModel.Shape) -> Bool { [.box, .tower].contains(MacPainter.kind(shape).body) }

    /// `displays` nil: not known, so one of the shape of its desktop picture.
    init?(_ shape: MacModel.Shape, displays: [MacDisplay]?, aspect: Double?, scale: Double) {
        guard Self.has(shape) else { return nil }
        let kind = MacPainter.kind(shape), tower = kind.body == .tower, focal = 640.0
        self.shape = shape
        self.focal = focal * scale
        alone = displays?.isEmpty == true
        let lowest: Double
        if alone {
            let k = switch shape { case .macPro: 0.70; case .studio: 1.36; case .miniOld: 1.42; default: 2.02 }
            let a = aspect ?? 1.6, w = min(388, 270 * a) / k
            panels = [Panel(x: 0, w: w, h: w / a)]
            (x, z) = (0, 0)
            away = focal / k
            eye = tower ? 330 : kind.h + 104 / k
            lowest = tower ? 592 : 600
        } else {
            var row = Self.row(displays ?? [MacDisplay(widthMM: nil, heightMM: nil, aspect: aspect ?? 16.0 / 9)])
            let left = row.map { $0.x - $0.w / 2 }.min()!, right = row.map { $0.x + $0.w / 2 }.max()!, high = row.map(\.h).max()!
            let wide = right - left, middle = (left + right) / 2
            if tower {
                let gap = 46.0, all = wide + gap + kind.w, k = min(384 / all, 330 / max(high, kind.h))
                for i in row.indices { row[i].x -= middle + (gap + kind.w) / 2 }
                away = focal / k
                eye = 430
                (x, z) = (all / 2 - kind.w / 2, 70)
                lowest = 592
            } else {
                for i in row.indices { row[i].x -= middle }
                away = focal / min(388 / wide, 296 / high)
                eye = MacPainter.lerp(330, 245, min(1, max(0, (wide - 597) / 600)))
                // As wide on the page beside a big display as beside a small one: it is what this is about.
                (x, z) = (0, away - focal / (kind.px / kind.w))
                lowest = 636
            }
            panels = row
        }
        horizon = lowest - focal * scale * eye / (away - z - (tower ? 0 : kind.d / 2))
    }

    /// The displays from left to right as on the Mac's desktop, all of them standing on the desk, the main one first in
    /// the list. Of many, it and the two nearest to it.
    private static func row(_ displays: [MacDisplay]) -> [Panel] {
        let main = displays.first(where: \.isMain) ?? displays[0]
        func far(_ d: MacDisplay) -> Double { hypot(Double(d.x - main.x), Double(d.y - main.y)) }
        var others = displays
        others.remove(at: displays.firstIndex(of: main)!)
        let seen = ([main] + others.sorted { far($0) < far($1) }.prefix(2)).enumerated().sorted { ($0.element.x, $0.offset) < ($1.element.x, $1.offset) }
        var at = 0.0, out: [(Int, Panel)] = []
        for (i, d) in seen {
            let s = d.size
            out.append((i, Panel(x: at + s.width / 2, w: s.width, h: s.height)))
            at += s.width + 20
        }
        return out.sorted { $0.0 < $1.0 }.map(\.1)
    }

    /// Points per millimetre at a depth.
    func scale(_ z: Double) -> Double { focal / max(1, away - z) }
    func on(_ x: Double, _ y: Double, _ z: Double) -> CGPoint {
        CGPoint(x: 220 + x * scale(z), y: horizon - (y - eye) * scale(z))
    }
    func rect(_ p: Panel) -> CGRect {
        let a = on(p.x - p.w / 2, p.h, 0), b = on(p.x + p.w / 2, 0, 0)
        return CGRect(x: a.x, y: a.y, width: b.x - a.x, height: b.y - a.y)
    }
    /// The Mac on the page, from its left edge to its right one and down to its foot.
    var machine: CGRect {
        let k = MacPainter.kind(shape), f = k.body == .tower ? z : z + k.d / 2, a = on(x - k.w / 2, k.h, f), b = on(x + k.w / 2, 0, f)
        return CGRect(x: a.x, y: a.y, width: b.x - a.x, height: b.y - a.y)
    }
    /// Where the highest display ends on the page.
    var highest: Double {
        if alone { return top }
        let edges: [Double] = panels.map { Double(rect($0).minY) }
        return edges.min()! - 6
    }
    /// The far edge of the Mac's top, or the handles of a Mac Pro.
    var top: Double { MacPainter.kind(shape).body == .tower ? machine.minY : box(.deck).minY + 4 }
    /// The lowest part of the page anything is painted on, and how near that is.
    private static let last = 700.0
    var nearest: Double { away - focal * eye / (Self.last - horizon) }

    /// The part of the page a piece is painted on.
    func box(_ p: MacPainter.Part) -> CGRect {
        let k = MacPainter.kind(shape), tower = k.body == .tower, w = k.w / 2
        func around(_ q: [CGPoint], _ more: Double) -> CGRect {
            let x = q.map(\.x), y = q.map(\.y)
            return CGRect(x: x.min()!, y: y.min()!, width: x.max()! - x.min()!, height: y.max()! - y.min()!).insetBy(dx: -more, dy: -more)
        }
        switch p {
        case .ground:
            let top = alone ? machine.maxY - 62 : on(0, 0, 0).y - (tower ? 60 : 0)
            return CGRect(x: -60, y: max(horizon + 30, top), width: 560, height: Self.last - max(horizon + 30, top))
        case .lid: return panels.map(rect).map { $0.insetBy(dx: -$0.width * 0.23, dy: -$0.height * 0.54) }.reduce(rect(panels[0])) { $0.union($1) }
        case .bezel: return rect(panels[0]).insetBy(dx: -2, dy: -2)
        case .front where tower: return machine.insetBy(dx: -12, dy: -12)
        case .front: return around([on(x - w, k.h, z + w), on(x + w, 0, z + w), on(x, k.h, z - w)], 20)
        case .deck: return around([on(x - w, k.h, z + w), on(x + w, k.h, z + w), on(x, k.h, z - w)], 4)
        case .neck: return around([on(x - w, k.h, z - k.d + 34), on(x + w, 0, z - k.d + 34)], 4)
        case .flank: return around([on(x - w, 0, z), on(x - w, k.h, z), on(x - w, 0, z - k.d), on(x - w, k.h, z - k.d)], 2)
        }
    }

    /// How much room it takes on the page, to either side.
    var half: Double {
        let r = (alone ? [] : panels.map(rect)) + [machine]
        return max(220 - r.map(\.minX).min()!, r.map(\.maxX).max()! - 220)
    }
}

/// How such a Mac looks in each state. `here`: 1 it answers, 0.5 it sleeps, 0 nobody knows.
extension MacPainter {
    private var desk: MacDesk { place! }
    private var tower: Bool { kind.body == .tower }
    /// How bright the Mac itself is, whether its panels are there, and the light they throw.
    private var body: Double { pose.lid < 0.5 ? Self.lerp(0.40, 0.72, pose.lid * 2) : Self.lerp(0.72, 1, pose.lid * 2 - 1) }
    private var pane: Double { Self.smooth(0, 0.5, pose.lid) }
    private var shine: Double { pose.light * pane }
    private var bright: Double { body * (0.55 + 0.45 * shine) }
    private func b(_ dark: Double, _ lit: Double) -> Double { Self.lerp(dark, lit, bright) }

    /// `v` as on silver, in the colour of this Mac.
    private func tone(_ v: Double) -> RGB {
        let c = skin.body
        return known ? (v * c.0 / 213, v * c.1 / 213, (v + 3) * c.2 / 216) : (v, v, min(255, v + 3))
    }
    private func paint(_ c: RGB, _ a: Double = 1) -> Color { Color(.sRGB, red: c.0 / 255, green: c.1 / 255, blue: c.2 / 255, opacity: a) }
    private func mix(_ a: RGB, _ b: RGB, _ t: Double) -> RGB { (Self.lerp(a.0, b.0, t), Self.lerp(a.1, b.1, t), Self.lerp(a.2, b.2, t)) }
    private func times(_ c: RGB, _ v: Double) -> RGB { (c.0 * v / 255, c.1 * v / 255, c.2 * v / 255) }
    private func T(_ x: Double, _ y: Double, _ z: Double) -> CGPoint { desk.on(desk.x + x, y, desk.z + z) }

    func drawDesk() {
        if draws(.ground) { ground() }
        if tower { behind() }
        if draws(.lid) || part == .bezel { panels() }
        if tower { front() } else { boxes() }
    }

    private static let soft = [(0.0, 1.0), (0.25, 0.72), (0.5, 0.36), (0.75, 0.1), (1, 0)]
    private func halo(_ c: GraphicsContext, _ at: CGPoint, _ rx: Double, _ ry: Double, _ color: RGB, _ a: Double) {
        guard a > 0.002 else { return }
        Self.oval(c, at, rx, ry, Self.soft.map { ($0.0, paint(color, a * $0.1)) })
    }

    /// What the desk shows: the panels upside down, or only their light, and the shadow of the Mac.
    private func ground() {
        let foot = T(0, 0, tower ? 0 : kind.d / 2), w = kind.w * desk.scale(desk.z)
        if desk.alone {
            let l = pose.light
            halo(c, CGPoint(x: foot.x, y: foot.y + 8), w * 0.95, 58, glow.low, 0.36 * l)
            halo(c, CGPoint(x: foot.x - w * 0.42, y: foot.y + 4), w * 0.5, 40, glow.left, 0.16 * l)
            halo(c, CGPoint(x: foot.x + w * 0.42, y: foot.y + 4), w * 0.5, 40, glow.right, 0.16 * l)
        } else if shine > 0 {
            for p in desk.panels { reflection(desk.rect(p)) }
        }
        let d = tower ? kind.d * 0.75 : kind.d, z = tower ? -kind.d * 0.4 : 0
        let l = T(-kind.w / 2, 0, z), r = T(kind.w / 2, 0, z), n = T(0, 0, z + d / 2), f = T(0, 0, z - d / 2)
        Self.oval(c, CGPoint(x: (l.x + r.x) / 2, y: (n.y + f.y) / 2), (r.x - l.x) / 2 * 1.2, max(9, (n.y - f.y) / 2 * 1.4),
                  [(0, .black.opacity(0.9)), (0.45, .black.opacity(0.9)), (0.78, .black.opacity(0.45)), (1, .black.opacity(0))])
    }

    private func reflection(_ r: CGRect) {
        let pad = 14.0, all = CGRect(x: r.minX - pad, y: r.maxY, width: r.width + pad * 2, height: min(r.height * 0.9, 150))
        var c = c
        c.opacity = 0.42 * shine
        c.clip(to: Path(all))
        c.drawLayer { l in
            var turned = l
            turned.translateBy(x: 0, y: r.maxY * 2)
            turned.scaleBy(x: 1, y: -1)
            glow.paintSoft(turned, CGRect(x: all.minX, y: r.minY, width: all.width, height: r.height))
            l.blendMode = .destinationIn
            func fade(_ stops: [(Double, Double)], _ to: CGPoint) {
                l.fill(Path(all.insetBy(dx: -1, dy: -1)), with: .linearGradient(Gradient(stops: stops.map { .init(color: .black.opacity($0.1), location: $0.0) }),
                                                                               startPoint: all.origin, endPoint: to))
            }
            fade([(0, 0.85), (0.12, 0.62), (0.4, 0.26), (0.7, 0.07), (1, 0)], CGPoint(x: all.minX, y: all.maxY))
            let e: Double = min(0.4, Double(pad) * 2.2 / Double(all.width))
            fade([(0, 0), (e / 2, 0.4), (e, 1), (1 - e, 1), (1 - e / 2, 0.4), (1, 0)], CGPoint(x: all.maxX, y: all.minY))
        }
    }

    static let corner = 5.0
    private func panels() {
        guard !desk.alone || part != nil else { return }
        let rects = desk.panels.map(desk.rect), behind = part == .bezel ? [] : rects
        for r in behind { halo(c, CGPoint(x: r.midX, y: r.minY + r.height * 0.55), r.width * 0.72, r.height * 0.98, glow.average, (desk.alone ? 0 : 0.13) * shine) }
        for (i, r) in rects.enumerated().reversed() where part != .bezel || i == 0 {
            let edge = Path(roundedRect: r, cornerRadius: Self.corner)
            var c = c
            c.opacity = pane
            if part == .bezel {   // only what is around the live picture, which has square corners
                var outside = c
                outside.clip(to: Path { $0.addRect(r); $0.addPath(edge) }, style: FillStyle(eoFill: true))
                outside.fill(Path(r), with: .color(Color(red: 0.039, green: 0.039, blue: 0.043)))
                halo(outside, CGPoint(x: r.midX, y: r.minY + r.height * 0.55), r.width * 0.72, r.height * 0.98, glow.average, (desk.alone ? 0 : 0.13) * shine)
            } else {
                c.fill(edge, with: .color(Color(red: 15 / 255, green: 16 / 255, blue: 18 / 255)))
                if pose.light < 1 {
                    c.fill(edge, with: gradient(r.origin, CGPoint(x: r.minX + r.width * 0.7, y: r.maxY),
                                                [(0, .white.opacity(0.075 * (1 - pose.light))), (0.5, .white.opacity(0.02 * (1 - pose.light))), (1, .white.opacity(0))]))
                }
                if pose.light > 0 {
                    var lit = c
                    lit.clip(to: edge)
                    lit.opacity = pane * pose.light
                    glow.paint(lit, r)
                }
            }
            c.stroke(Path(roundedRect: r.insetBy(dx: 0.5, dy: 0.5), cornerRadius: Self.corner - 0.5),
                     with: gradient(r.origin, CGPoint(x: r.minX, y: r.maxY), [(0, .white.opacity(Self.lerp(0.20, 0.34, pose.light))), (1, .white.opacity(Self.lerp(0.10, 0.16, pose.light)))]), lineWidth: 1)
        }
    }

    /// Mac mini and Mac Studio.
    private func boxes() {
        guard draws(.front) || draws(.deck) else { return }
        let (w, d, h) = (kind.w, kind.d, kind.h), lift = 4.0, mini = shape == .mini
        let o = rr(w, d, kind.r, 10), hi = o.map { T($0.0, h, $0.1) }, side = hull(o.map { T($0.0, lift, $0.1) } + hi)
        let l = side.map(\.x).min()!, r = side.map(\.x).max()!, y1 = T(0, h, d / 2).y, y0 = T(0, lift, d / 2).y
        if draws(.front) {
            let foot = rr(w * 0.8, d * 0.8, kind.r * 0.9, 10)
            fill(hull(foot.map { T($0.0, 0, $0.1) } + foot.map { T($0.0, lift + 1, $0.1) }), paint((4, 4, 5)))
            // Bright in its middle, darker before the corners turn away, and on their edge the colours of the picture.
            let white = (255.0, 255.0, 255.0), a = mix(white, glow.left, 0.55 * shine), z = mix(white, glow.right, 0.55 * shine)
            func rim(_ c: RGB, _ v: Double) -> Color { let t = tone(v); return paint((t.0 * c.0 / 255, t.1 * c.1 / 255, t.2 * c.2 / 255)) }
            let front: [(Double, Color)] = [
                (0, rim(a, b(26, 62))), (0.035, rim(a, b(58, 150))), (0.12, paint(tone(b(40, 96)))), (0.25, paint(tone(b(62, 168)))), (0.38, paint(tone(b(66, 182)))),
                (0.62, paint(tone(b(66, 180)))), (0.75, paint(tone(b(62, 166)))), (0.88, paint(tone(b(40, 94)))), (0.965, rim(z, b(58, 150))), (1, rim(z, b(26, 62)))]
            fill(side, gradient(CGPoint(x: l, y: 0), CGPoint(x: r, y: 0), front))
            var on = c
            on.clip(to: path(side))
            on.fill(Path(CGRect(x: l - 9, y: y1 - 20, width: r - l + 18, height: y0 - y1 + 40)), with: gradient(CGPoint(x: 0, y: y1), CGPoint(x: 0, y: y0), [
                (0, .white.opacity(0.10 * bright)), (0.10, .white.opacity(0)), (0.35, .black.opacity(0)), (0.92, .black.opacity(0.34)), (1, .black.opacity(0.6))]))
            if part == .front {
                var rest = c
                rest.blendMode = .destinationOut
                rest.fill(path(hi.map { CGPoint(x: $0.x, y: $0.y - 0.7) }), with: .color(.black))
            }
        }
        if draws(.deck) {   // the top mirrors the light behind it
            let far = T(0, h, -d / 2).y
            fill(hi, gradient(CGPoint(x: 0, y: far), CGPoint(x: 0, y: y1), [
                (0, paint(mix(tone(b(44, 104)), glow.low, 0.62 * shine))), (0.45, paint(mix(tone(b(46, 92)), glow.low, 0.30 * shine))), (1, paint(tone(b(54, 112))))]))
            var on = c
            on.clip(to: path(hi))
            on.stroke(path(o.map { T($0.0 * 0.985, h, $0.1 * 0.985) }), with: .color(.white.opacity(0.10 + 0.22 * bright)), lineWidth: 1.1)
            line(hi, .white.opacity(0.05 + 0.13 * bright), 0.8)
        }
        guard draws(.front) else { return }
        let k = desk.scale(desk.z + d / 2), y = T(0, lift + (h - lift) * (mini ? 0.45 : 0.34), d / 2).y
        func hole(_ x: Double, _ pw: Double, _ ph: Double) {
            let q = T(x, 0, d / 2).x, r = CGRect(x: q - pw * k / 2, y: y - ph * k / 2, width: pw * k, height: ph * k)
            c.fill(Path(roundedRect: r, cornerRadius: r.height / 2), with: .color(paint((5, 5, 7), 0.94)))
            c.stroke(Path { $0.move(to: CGPoint(x: r.minX + r.height / 2, y: r.maxY + 0.4)); $0.addLine(to: CGPoint(x: r.maxX - r.height / 2, y: r.maxY + 0.4)) },
                     with: .color(.white.opacity(0.10 + 0.12 * bright)), lineWidth: 0.6)
        }
        switch shape {
        case .mini: hole(-28, 9, 3.3); hole(-8, 9, 3.3); hole(26, 3.6, 3.6)
        case .studio: hole(-62, 9, 3.3); hole(-42, 9, 3.3); hole(-8, 25, 2.7)
        default: break
        }
        small(CGPoint(x: T(mini ? 40 : 66, 0, d / 2).x, y: y), max(1.4, 1.15 * k))
    }

    /// The one bright dot on it.
    private func small(_ p: CGPoint, _ r: Double) {
        dot(p, r + 0.7, .black.opacity(0.55))
        guard pose.lamp > 0 else { return }
        c.fill(Path(ellipseIn: CGRect(x: p.x - r * 6, y: p.y - r * 6, width: r * 12, height: r * 12)),
               with: .radialGradient(Gradient(colors: [paint((255, 252, 244), 0.55 * pose.lamp), paint((255, 252, 244), 0)]), center: p, startRadius: 0, endRadius: r * 6))
        dot(p, r, paint((255, 254, 250), pose.lamp))
    }

    static let feet = 38.0, handles = 52.0
    private func handle(_ z: Double, _ dim: Double) {
        let h = kind.h, x1 = kind.w / 2 - 13, bt = h - Self.handles
        let a = T(-x1, h - 6, z), e = T(x1, h - 6, z), s = desk.scale(desk.z + z), y = T(-x1, bt - 14, z).y, t = 13 * s, r = 15 * s
        let way = Path {
            $0.move(to: CGPoint(x: a.x, y: y))
            $0.addLine(to: CGPoint(x: a.x, y: a.y + r))
            $0.addQuadCurve(to: CGPoint(x: a.x + r, y: a.y), control: a)
            $0.addLine(to: CGPoint(x: e.x - r, y: e.y))
            $0.addQuadCurve(to: CGPoint(x: e.x, y: e.y + r), control: e)
            $0.addLine(to: CGPoint(x: e.x, y: y))
        }
        for (width, color) in [(t, paint(tone(b(46, 120) * dim))), (t * 0.42, paint(mix(tone(b(92, 236) * dim), glow.average, 0.18 * shine))),
                               (t * 0.13, .white.opacity((0.25 + 0.6 * bright) * dim))] {
            c.stroke(way, with: .color(color), style: StrokeStyle(lineWidth: width, lineJoin: .round))
        }
    }
    private func foot(_ z: Double, _ dim: Double) {
        let x1 = kind.w / 2 - 13, by = Self.feet
        for s in [-1.0, 1] {
            let a = T(s * x1, 0, z), e = T(s * x1, by + 3, z), k = desk.scale(desk.z + z) * 6.5
            c.fill(Path(CGRect(x: a.x - k, y: e.y, width: k * 2, height: a.y - e.y)), with: gradient(CGPoint(x: a.x - k, y: 0), CGPoint(x: a.x + k, y: 0), [
                (0, paint(tone(b(40, 90) * dim))), (0.45, paint(tone(b(110, 226) * dim))), (1, paint(tone(b(30, 70) * dim)))]))
        }
    }

    /// Of a Mac Pro, what stands further back than the displays beside it.
    private func behind() {
        let (w, d) = (kind.w, kind.d), by = Self.feet, bt = kind.h - Self.handles
        if draws(.neck) { foot(-d + 34, 0.55); handle(-d + 34, 0.62) }
        if draws(.flank) {
            // Below the camera's height nothing is seen of the top; of the sides, the one towards the middle.
            let x = T(-w / 2, 0, 0).x > T(-w / 2, 0, -d).x ? -w / 2 : w / 2
            let s = [T(x, by, 0), T(x, bt, 0), T(x, bt, -d), T(x, by, -d)]
            if abs(s[0].x - s[2].x) > 1 {
                let color = mix(tone(b(30, 66)), x < 0 ? glow.right : glow.left, 0.34 * shine)
                fill(s, gradient(CGPoint(x: s[2].x, y: 0), CGPoint(x: s[0].x, y: 0), [(0, paint(times(color, 140))), (0.7, paint(times(color, 242))), (1, paint(times(color, 318)))]))
                fill(s, gradient(CGPoint(x: 0, y: s[1].y), CGPoint(x: 0, y: s[0].y), [(0, .white.opacity(0.05 * bright)), (0.25, .black.opacity(0)), (1, .black.opacity(0.5))]))
            }
        }
    }

    private func front() {
        guard draws(.front) else { return }
        let w = kind.w, by = Self.feet, bt = kind.h - Self.handles
        let front = rr(w, bt - by, kind.r, 8).map { T($0.0, $0.1 + (bt + by) / 2, 0) }
        foot(-14, 1)
        fill(front, gradient(CGPoint(x: T(-w / 2, 0, 0).x, y: 0), CGPoint(x: T(w / 2, 0, 0).x, y: 0), [
            (0, paint(tone(b(52, 120)))), (0.06, paint(tone(b(84, 206)))), (0.5, paint(tone(b(80, 196)))), (0.94, paint(tone(b(84, 206)))), (1, paint(tone(b(52, 120))))]))
        var on = c
        on.clip(to: path(front))
        let step = 21.4, k = desk.scale(desk.z), r = 9.7 * k
        var holes = Path(), deep = Path(), rims = Path()
        for j in 0..<26 {
            for i in -6...6 {
                let x = (Double(i) + (j % 2 == 1 ? 0.5 : 0)) * step, y = by + 15 + Double(j) * step * 0.866
                guard y <= bt - 8, abs(x) <= w / 2 - 3 else { continue }
                let p = T(x, y, 0)
                holes.addEllipse(in: CGRect(x: p.x - r, y: p.y - r, width: r * 2, height: r * 2))
                let m = CGPoint(x: p.x - x * k * 0.022, y: p.y - r * 0.16), n = r * 0.72
                deep.addEllipse(in: CGRect(x: m.x - n, y: m.y - n, width: n * 2, height: n * 2))
                rims.move(to: CGPoint(x: p.x + (r - 0.3) * cos(0.2 * .pi), y: p.y + (r - 0.3) * sin(0.2 * .pi)))
                rims.addArc(center: p, radius: r - 0.3, startAngle: .degrees(36), endAngle: .degrees(144), clockwise: false)
            }
        }
        on.fill(holes, with: .color(paint((b(13, 30), b(13, 29), b(14, 31)))))
        on.fill(deep, with: .color(paint((3, 3, 4), 0.92)))
        on.stroke(rims, with: .color(.white.opacity(0.05 + 0.42 * bright)), lineWidth: 0.7)
        let y1 = T(0, bt, 0).y, y0 = T(0, by, 0).y
        on.fill(Path(CGRect(x: 0, y: y1 - 5, width: 700, height: y0 - y1 + 10)), with: gradient(CGPoint(x: 0, y: y1), CGPoint(x: 0, y: y0), [
            (0, .white.opacity(0.05 * bright)), (0.3, .black.opacity(0)), (1, .black.opacity(0.42))]))
        line(front, .white.opacity(0.10 + 0.3 * bright), 0.8)
        handle(-14, 1)
        small(T(w * 0.20, bt - 2, 0), 1.5)
    }
}

#if DEBUG
extension MacDisplay {
    /// For pictures of desks we don't have. nil: an older Mac, which says nothing.
    static func pretended(_ name: String) -> [MacDisplay]? {
        func d(_ w: Int, _ h: Int, _ x: Int = 0, main: Bool = true) -> MacDisplay {
            MacDisplay(widthMM: w, heightMM: h, aspect: Double(w) / Double(h), x: x, isMain: main)
        }
        return switch name {
        case "27": [d(597, 336)]
        case "wide": [d(797, 334)]
        case "tall": [d(336, 597)]
        case "two": [d(597, 336), d(597, 336, 2560, main: false)]
        case "many": [d(597, 336), d(336, 597, 2000, main: false), d(531, 299, -2000, main: false), d(700, 390, 9000, main: false)]
        case "unsized": [MacDisplay(widthMM: nil, heightMM: nil, aspect: 1.6)]
        case "none": []
        default: nil
        }
    }
}
#endif
